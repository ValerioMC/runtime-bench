package com.vmcforge.javabench.dto;

import java.math.BigDecimal;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;

public record OrderResponse(
        UUID id,
        String customerName,
        String customerEmail,
        BigDecimal totalAmount,
        BigDecimal discountPct,
        BigDecimal anomalyScore,
        String status,
        OffsetDateTime createdAt,
        List<OrderItemResponse> items
) {}
