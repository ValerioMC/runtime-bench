from __future__ import annotations
from decimal import Decimal
from typing import List
from uuid import UUID
from datetime import datetime
from pydantic import BaseModel, EmailStr, field_validator


class OrderItemRequest(BaseModel):
    productName: str
    unitPrice: Decimal
    quantity: int

    @field_validator("unitPrice")
    @classmethod
    def unit_price_positive(cls, v: Decimal) -> Decimal:
        if v <= 0:
            raise ValueError("unitPrice must be greater than 0")
        return v

    @field_validator("quantity")
    @classmethod
    def quantity_positive(cls, v: int) -> int:
        if v < 1:
            raise ValueError("quantity must be at least 1")
        return v


class CreateOrderRequest(BaseModel):
    customerName: str
    customerEmail: EmailStr
    items: List[OrderItemRequest]

    @field_validator("items")
    @classmethod
    def items_not_empty(cls, v: List[OrderItemRequest]) -> List[OrderItemRequest]:
        if not v:
            raise ValueError("items must not be empty")
        return v


class OrderItemResponse(BaseModel):
    id: UUID
    productName: str
    unitPrice: Decimal
    quantity: int
    subtotal: Decimal

    model_config = {"from_attributes": True}


class OrderResponse(BaseModel):
    id: UUID
    customerName: str
    customerEmail: str
    totalAmount: Decimal
    discountPct: Decimal
    anomalyScore: Decimal
    status: str
    createdAt: datetime
    items: List[OrderItemResponse]

    model_config = {"from_attributes": True}


class StatsResponse(BaseModel):
    totalOrders: int
    totalRevenue: Decimal
    avgOrderValue: Decimal
    ordersByStatus: dict[str, int]
