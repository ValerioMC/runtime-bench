package com.vmcforge.javabench.dto;

import java.math.BigDecimal;
import java.util.Map;

public record StatsResponse(
        Long totalOrders,
        BigDecimal totalRevenue,
        BigDecimal avgOrderValue,
        Map<String, Long> ordersByStatus
) {}
