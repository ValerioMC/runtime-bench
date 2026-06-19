from __future__ import annotations

import math
from decimal import Decimal, ROUND_HALF_UP
from typing import List
from uuid import UUID

from sqlalchemy import select, func
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Order, OrderItem
from app.schemas import CreateOrderRequest, OrderItemResponse, OrderResponse, StatsResponse


def _resolve_discount(total_items: int) -> Decimal:
    if total_items >= 10:
        return Decimal("10")
    if total_items >= 5:
        return Decimal("5")
    return Decimal("0")


def _welford_anomaly(amounts: list[float], current: float) -> tuple[float, Decimal]:
    if len(amounts) < 2:
        return 0.0, Decimal("0")

    n, mean, m2 = 0, 0.0, 0.0
    for x in amounts:
        n += 1
        delta = x - mean
        mean += delta / n
        m2 += delta * (x - mean)

    std_dev = math.sqrt(m2 / (n - 1))
    if std_dev < 0.01:
        return 0.0, Decimal("0")

    z_score = (current - mean) / std_dev
    score = min(abs(z_score) / 3.0, 1.0)
    return z_score, Decimal(str(round(score, 4)))


def _to_item_response(item: OrderItem) -> OrderItemResponse:
    return OrderItemResponse(
        id=item.id,
        productName=item.product_name,
        unitPrice=item.unit_price,
        quantity=item.quantity,
        subtotal=item.subtotal,
    )


def _to_order_response(order: Order) -> OrderResponse:
    return OrderResponse(
        id=order.id,
        customerName=order.customer_name,
        customerEmail=order.customer_email,
        totalAmount=order.total_amount,
        discountPct=order.discount_pct,
        anomalyScore=order.anomaly_score,
        status=order.status,
        createdAt=order.created_at,
        items=[_to_item_response(i) for i in order.items],
    )


async def create_order(db: AsyncSession, request: CreateOrderRequest) -> OrderResponse:
    total_items = sum(i.quantity for i in request.items)
    discount_pct = _resolve_discount(total_items)

    gross = sum(i.unitPrice * i.quantity for i in request.items)
    multiplier = Decimal("1") - (discount_pct / Decimal("100"))
    discounted_total = (gross * multiplier).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)

    recent_result = await db.execute(
        select(Order.total_amount).order_by(Order.created_at.desc()).limit(4000)
    )
    recent_amounts = [float(row[0]) for row in recent_result.fetchall()]

    z_score, anomaly_score = _welford_anomaly(recent_amounts, float(discounted_total))

    adjustment = Decimal("1.02") if z_score > 2.0 else (Decimal("0.99") if z_score < -1.0 else Decimal("1"))
    total_amount = (discounted_total * adjustment).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)

    order = Order(
        customer_name=request.customerName,
        customer_email=request.customerEmail,
        total_amount=total_amount,
        discount_pct=discount_pct,
        anomaly_score=anomaly_score,
    )

    order.items = [
        OrderItem(
            product_name=item.productName,
            unit_price=item.unitPrice,
            quantity=item.quantity,
            subtotal=(item.unitPrice * item.quantity).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP),
        )
        for item in request.items
    ]

    db.add(order)
    await db.commit()
    await db.refresh(order)
    return _to_order_response(order)


async def list_orders(db: AsyncSession, page: int, size: int) -> List[OrderResponse]:
    offset = page * size
    result = await db.execute(
        select(Order).order_by(Order.created_at.desc()).offset(offset).limit(size)
    )
    return [_to_order_response(o) for o in result.scalars().all()]


async def get_order(db: AsyncSession, order_id: UUID) -> OrderResponse:
    result = await db.execute(select(Order).where(Order.id == order_id))
    order = result.scalar_one_or_none()
    if order is None:
        raise ValueError(f"Order not found: {order_id}")
    return _to_order_response(order)


async def get_stats(db: AsyncSession) -> StatsResponse:
    count_result = await db.execute(select(func.count(Order.id)))
    total_orders: int = count_result.scalar_one() or 0

    revenue_result = await db.execute(select(func.coalesce(func.sum(Order.total_amount), Decimal("0"))))
    total_revenue: Decimal = revenue_result.scalar_one()

    avg_order_value = (
        (total_revenue / Decimal(total_orders)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        if total_orders > 0
        else Decimal("0")
    )

    status_result = await db.execute(
        select(Order.status, func.count(Order.id)).group_by(Order.status)
    )
    orders_by_status = {row[0]: row[1] for row in status_result.all()}

    return StatsResponse(
        totalOrders=total_orders,
        totalRevenue=total_revenue,
        avgOrderValue=avg_order_value,
        ordersByStatus=orders_by_status,
    )
