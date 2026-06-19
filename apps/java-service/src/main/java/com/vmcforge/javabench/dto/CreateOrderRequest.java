package com.vmcforge.javabench.dto;

import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotEmpty;
import java.util.List;

public record CreateOrderRequest(
        @NotBlank(message = "customerName must not be blank")
        String customerName,

        @NotBlank(message = "customerEmail must not be blank")
        @Email(message = "customerEmail must be a valid email")
        String customerEmail,

        @NotEmpty(message = "items must not be empty")
        @Valid
        List<OrderItemRequest> items
) {}
