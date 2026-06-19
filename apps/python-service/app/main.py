from contextlib import asynccontextmanager
from uuid import UUID

from fastapi import FastAPI, Depends, HTTPException
from prometheus_fastapi_instrumentator import Instrumentator
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from app import service
from app.config import settings
from app.database import engine, get_db
from app.models import Base
from app.schemas import CreateOrderRequest, OrderResponse, StatsResponse
from typing import List


@asynccontextmanager
async def lifespan(application: FastAPI):
    async with engine.begin() as conn:
        await conn.execute(text(f"CREATE SCHEMA IF NOT EXISTS {settings.db_schema}"))
        await conn.run_sync(Base.metadata.create_all)
        await conn.execute(text(
            f"ALTER TABLE {settings.db_schema}.orders "
            f"ADD COLUMN IF NOT EXISTS anomaly_score DECIMAL(5,4) NOT NULL DEFAULT 0"
        ))
    yield


app = FastAPI(title="python-bench", lifespan=lifespan)

Instrumentator().instrument(app).expose(app, endpoint="/metrics")


@app.get("/health")
async def health():
    return {"status": "ok"}


@app.post("/api/orders", response_model=OrderResponse, status_code=201)
async def create_order(request: CreateOrderRequest, db: AsyncSession = Depends(get_db)):
    return await service.create_order(db, request)


@app.get("/api/orders", response_model=List[OrderResponse])
async def list_orders(
    page: int = 0,
    size: int = 20,
    db: AsyncSession = Depends(get_db),
):
    return await service.list_orders(db, page, size)


@app.get("/api/orders/{order_id}", response_model=OrderResponse)
async def get_order(order_id: UUID, db: AsyncSession = Depends(get_db)):
    try:
        return await service.get_order(db, order_id)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc


@app.get("/api/stats", response_model=StatsResponse)
async def get_stats(db: AsyncSession = Depends(get_db)):
    return await service.get_stats(db)
