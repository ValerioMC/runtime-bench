package com.vmcforge.javabench.service;

import com.vmcforge.javabench.dto.*;
import com.vmcforge.javabench.model.Order;
import com.vmcforge.javabench.model.OrderItem;
import com.vmcforge.javabench.repository.OrderRepository;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.PageRequest;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.util.*;

record AnomalyResult(double zScore, BigDecimal anomalyScore) {}

@Service
public class OrderService {

    private final OrderRepository orderRepository;

    public OrderService(OrderRepository orderRepository) {
        this.orderRepository = orderRepository;
    }

    @Transactional
    public OrderResponse createOrder(CreateOrderRequest request) {
        int totalItems = request.items().stream()
                .mapToInt(OrderItemRequest::quantity)
                .sum();

        BigDecimal discountPct = resolveDiscount(totalItems);

        BigDecimal gross = request.items().stream()
                .map(item -> item.unitPrice().multiply(BigDecimal.valueOf(item.quantity())))
                .reduce(BigDecimal.ZERO, BigDecimal::add);

        BigDecimal discountMultiplier = BigDecimal.ONE.subtract(
                discountPct.divide(BigDecimal.valueOf(100), 4, RoundingMode.HALF_UP)
        );
        BigDecimal discountedTotal = gross.multiply(discountMultiplier).setScale(2, RoundingMode.HALF_UP);

        List<BigDecimal> recentAmounts = orderRepository.findRecentTotalAmounts(PageRequest.of(0, 4000));
        AnomalyResult anomaly = computeAnomaly(recentAmounts, discountedTotal);

        BigDecimal adjustment = BigDecimal.ONE;
        if (anomaly.zScore() > 2.0) {
            adjustment = BigDecimal.valueOf(1.02);
        } else if (anomaly.zScore() < -1.0) {
            adjustment = BigDecimal.valueOf(0.99);
        }
        BigDecimal totalAmount = discountedTotal.multiply(adjustment).setScale(2, RoundingMode.HALF_UP);

        Order order = new Order();
        order.setCustomerName(request.customerName());
        order.setCustomerEmail(request.customerEmail());
        order.setTotalAmount(totalAmount);
        order.setDiscountPct(discountPct);
        order.setAnomalyScore(anomaly.anomalyScore());

        List<OrderItem> items = request.items().stream().map(itemReq -> {
            OrderItem item = new OrderItem();
            item.setOrder(order);
            item.setProductName(itemReq.productName());
            item.setUnitPrice(itemReq.unitPrice());
            item.setQuantity(itemReq.quantity());
            item.setSubtotal(itemReq.unitPrice()
                    .multiply(BigDecimal.valueOf(itemReq.quantity()))
                    .setScale(2, RoundingMode.HALF_UP));
            return item;
        }).toList();

        order.setItems(items);
        Order saved = orderRepository.save(order);
        return toResponse(saved);
    }

    @Transactional(readOnly = true)
    public List<OrderResponse> listOrders(int page, int size) {
        Page<Order> ordersPage = orderRepository.findAll(PageRequest.of(page, size));
        return ordersPage.getContent().stream().map(this::toResponse).toList();
    }

    @Transactional(readOnly = true)
    public OrderResponse getOrder(UUID id) {
        Order order = orderRepository.findById(id)
                .orElseThrow(() -> new NoSuchElementException("Order not found: " + id));
        return toResponse(order);
    }

    @Transactional(readOnly = true)
    public StatsResponse getStats() {
        long totalOrders = orderRepository.count();
        BigDecimal totalRevenue = orderRepository.sumTotalAmount();
        BigDecimal avgOrderValue = totalOrders == 0
                ? BigDecimal.ZERO
                : totalRevenue.divide(BigDecimal.valueOf(totalOrders), 2, RoundingMode.HALF_UP);

        List<Object[]> statusCounts = orderRepository.countByStatus();
        Map<String, Long> ordersByStatus = new LinkedHashMap<>();
        for (Object[] row : statusCounts) {
            ordersByStatus.put((String) row[0], (Long) row[1]);
        }

        return new StatsResponse(totalOrders, totalRevenue, avgOrderValue, ordersByStatus);
    }

    private AnomalyResult computeAnomaly(List<BigDecimal> amounts, BigDecimal current) {
        if (amounts.size() < 2) return new AnomalyResult(0.0, BigDecimal.ZERO);

        int n = 0;
        double mean = 0.0, m2 = 0.0;
        for (BigDecimal amount : amounts) {
            n++;
            double x = amount.doubleValue();
            double delta = x - mean;
            mean += delta / n;
            m2 += delta * (x - mean);
        }

        double stdDev = Math.sqrt(m2 / (n - 1));
        if (stdDev < 0.01) return new AnomalyResult(0.0, BigDecimal.ZERO);

        double zScore = (current.doubleValue() - mean) / stdDev;
        double score = Math.min(Math.abs(zScore) / 3.0, 1.0);
        return new AnomalyResult(zScore, BigDecimal.valueOf(score).setScale(4, RoundingMode.HALF_UP));
    }

    private BigDecimal resolveDiscount(int totalItems) {
        if (totalItems >= 10) return BigDecimal.valueOf(10);
        if (totalItems >= 5) return BigDecimal.valueOf(5);
        return BigDecimal.ZERO;
    }

    private OrderResponse toResponse(Order order) {
        List<OrderItemResponse> itemResponses = order.getItems().stream()
                .map(item -> new OrderItemResponse(
                        item.getId(),
                        item.getProductName(),
                        item.getUnitPrice(),
                        item.getQuantity(),
                        item.getSubtotal()
                ))
                .toList();

        return new OrderResponse(
                order.getId(),
                order.getCustomerName(),
                order.getCustomerEmail(),
                order.getTotalAmount(),
                order.getDiscountPct(),
                order.getAnomalyScore(),
                order.getStatus(),
                order.getCreatedAt(),
                itemResponses
        );
    }
}
