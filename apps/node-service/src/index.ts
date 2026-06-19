import Fastify from "fastify";
import { PrismaClient } from "@prisma/client";
import { Registry, collectDefaultMetrics, Counter, Histogram } from "prom-client";
import Decimal from "decimal.js";

const PORT = parseInt(process.env["PORT"] ?? "8083", 10);
const DATABASE_URL = process.env["DATABASE_URL"] ?? "postgresql://bench:bench@localhost:5432/bench?schema=node_bench";

const prisma = new PrismaClient({
  datasources: { db: { url: DATABASE_URL } },
});

// Prometheus setup
const register = new Registry();
collectDefaultMetrics({ register });

const httpRequestsTotal = new Counter({
  name: "http_requests_total",
  help: "Total HTTP requests",
  labelNames: ["method", "route", "status_code"] as const,
  registers: [register],
});

const httpRequestDurationSeconds = new Histogram({
  name: "http_request_duration_seconds",
  help: "HTTP request duration in seconds",
  labelNames: ["method", "route", "status_code"] as const,
  buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
  registers: [register],
});

const fastify = Fastify({ logger: true });

// Metrics middleware
fastify.addHook("onResponse", async (request, reply) => {
  const route = request.routeOptions.url ?? request.url;
  const labels = {
    method: request.method,
    route,
    status_code: String(reply.statusCode),
  };
  httpRequestsTotal.inc(labels);
  const duration = reply.elapsedTime / 1000;
  httpRequestDurationSeconds.observe(labels, duration);
});

type OrderItemInput = {
  productName: string;
  unitPrice: string | number;
  quantity: number;
};

type CreateOrderBody = {
  customerName: string;
  customerEmail: string;
  items: OrderItemInput[];
};

function resolveDiscount(totalItems: number): Decimal {
  if (totalItems >= 10) return new Decimal("10");
  if (totalItems >= 5) return new Decimal("5");
  return new Decimal("0");
}

function welfordAnomaly(amounts: Decimal[], current: Decimal): { zScore: number; anomalyScore: Decimal } {
  if (amounts.length < 2) return { zScore: 0, anomalyScore: new Decimal(0) };

  let n = 0, mean = 0, m2 = 0;
  for (const a of amounts) {
    n++;
    const x = a.toNumber();
    const delta = x - mean;
    mean += delta / n;
    m2 += delta * (x - mean);
  }

  const stdDev = Math.sqrt(m2 / (n - 1));
  if (stdDev < 0.01) return { zScore: 0, anomalyScore: new Decimal(0) };

  const zScore = (current.toNumber() - mean) / stdDev;
  const score = Math.min(Math.abs(zScore) / 3.0, 1.0);
  return { zScore, anomalyScore: new Decimal(score).toDecimalPlaces(4) };
}

// Health
fastify.get("/health", async () => ({ status: "ok" }));

// Metrics
fastify.get("/metrics", async (_req, reply) => {
  reply.header("Content-Type", register.contentType);
  return register.metrics();
});

// POST /api/orders
fastify.post<{ Body: CreateOrderBody }>("/api/orders", async (request, reply) => {
  const { customerName, customerEmail, items } = request.body;

  if (!items || items.length === 0) {
    return reply.status(400).send({ error: "items must not be empty" });
  }

  for (const item of items) {
    if (!item.productName) return reply.status(400).send({ error: "productName required" });
    const price = new Decimal(item.unitPrice);
    if (price.lte(0)) return reply.status(400).send({ error: "unitPrice must be > 0" });
    if (item.quantity < 1) return reply.status(400).send({ error: "quantity must be >= 1" });
  }

  const totalItems = items.reduce((sum, i) => sum + i.quantity, 0);
  const discountPct = resolveDiscount(totalItems);

  const gross = items.reduce(
    (sum, i) => sum.plus(new Decimal(i.unitPrice).times(i.quantity)),
    new Decimal(0)
  );
  const multiplier = new Decimal(1).minus(discountPct.div(100));
  const discountedTotal = gross.times(multiplier).toDecimalPlaces(2);

  const recentRows = await prisma.order.findMany({
    select: { totalAmount: true },
    orderBy: { createdAt: "desc" },
    take: 4000,
  });
  const recentAmounts = recentRows.map((r) => new Decimal(r.totalAmount.toString()));
  const { zScore, anomalyScore } = welfordAnomaly(recentAmounts, discountedTotal);

  const adjustmentFactor = zScore > 2.0 ? new Decimal("1.02") : zScore < -1.0 ? new Decimal("0.99") : new Decimal("1");
  const totalAmount = discountedTotal.times(adjustmentFactor).toDecimalPlaces(2);

  const order = await prisma.order.create({
    data: {
      customerName,
      customerEmail,
      totalAmount: totalAmount.toString(),
      discountPct: discountPct.toString(),
      anomalyScore: anomalyScore.toString(),
      items: {
        create: items.map((i) => ({
          productName: i.productName,
          unitPrice: new Decimal(i.unitPrice).toString(),
          quantity: i.quantity,
          subtotal: new Decimal(i.unitPrice).times(i.quantity).toDecimalPlaces(2).toString(),
        })),
      },
    },
    include: { items: true },
  });

  return reply.status(201).send(formatOrder(order));
});

// GET /api/orders
fastify.get<{ Querystring: { page?: string; size?: string } }>("/api/orders", async (request) => {
  const page = parseInt(request.query.page ?? "0", 10);
  const size = parseInt(request.query.size ?? "20", 10);

  const orders = await prisma.order.findMany({
    skip: page * size,
    take: size,
    orderBy: { createdAt: "desc" },
    include: { items: true },
  });

  return orders.map(formatOrder);
});

// GET /api/orders/:id
fastify.get<{ Params: { id: string } }>("/api/orders/:id", async (request, reply) => {
  const order = await prisma.order.findUnique({
    where: { id: request.params.id },
    include: { items: true },
  });

  if (!order) return reply.status(404).send({ error: "Order not found" });
  return formatOrder(order);
});

// GET /api/stats
fastify.get("/api/stats", async () => {
  const [totalOrders, revenueResult, statusGroups] = await Promise.all([
    prisma.order.count(),
    prisma.order.aggregate({ _sum: { totalAmount: true } }),
    prisma.order.groupBy({ by: ["status"], _count: { id: true } }),
  ]);

  const totalRevenue = new Decimal(revenueResult._sum.totalAmount?.toString() ?? "0");
  const avgOrderValue = totalOrders > 0
    ? totalRevenue.div(totalOrders).toDecimalPlaces(2)
    : new Decimal("0");

  const ordersByStatus: Record<string, number> = {};
  for (const group of statusGroups) {
    ordersByStatus[group.status] = group._count.id;
  }

  return {
    totalOrders,
    totalRevenue: totalRevenue.toString(),
    avgOrderValue: avgOrderValue.toString(),
    ordersByStatus,
  };
});

type PrismaOrder = Awaited<ReturnType<typeof prisma.order.findUniqueOrThrow>>;
type PrismaOrderWithItems = PrismaOrder & {
  items: Array<{
    id: string;
    productName: string;
    unitPrice: object;
    quantity: number;
    subtotal: object;
    orderId: string;
  }>;
};

function formatOrder(order: PrismaOrderWithItems) {
  return {
    id: order.id,
    customerName: order.customerName,
    customerEmail: order.customerEmail,
    totalAmount: order.totalAmount.toString(),
    discountPct: order.discountPct.toString(),
    anomalyScore: order.anomalyScore.toString(),
    status: order.status,
    createdAt: order.createdAt,
    items: order.items.map((item) => ({
      id: item.id,
      productName: item.productName,
      unitPrice: item.unitPrice.toString(),
      quantity: item.quantity,
      subtotal: item.subtotal.toString(),
    })),
  };
}

async function start() {
  await prisma.$executeRawUnsafe(`CREATE SCHEMA IF NOT EXISTS node_bench`);
  await fastify.listen({ port: PORT, host: "0.0.0.0" });
}

start().catch((err) => {
  fastify.log.error(err);
  process.exit(1);
});
