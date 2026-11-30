import logging
import os
import secrets
import time
from contextlib import closing

import psycopg2
from psycopg2.extras import RealDictCursor
from fastapi import FastAPI, HTTPException, Header, Depends
from pydantic import BaseModel, Field

logging.basicConfig(level=logging.INFO, format="%(asctime)s [INVENTORY-SERVICE] %(message)s")
logger = logging.getLogger("inventory-service")

app = FastAPI(title="Backend Inventory - Aroma y Cafe")

INTERNAL_SECRET = os.environ["INTERNAL_SECRET"]


def get_db():
    return psycopg2.connect(
        host=os.getenv("DB_HOST", "postgres-db"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "aroma_db"),
        user=os.getenv("DB_USER", "postgres"),
        password=os.getenv("DB_PASSWORD", "postgres"),
    )


@app.on_event("startup")
def init_db():
    for _ in range(10):
        try:
            with closing(get_db()) as conn, conn, conn.cursor() as cur:
                cur.execute("""
                    CREATE TABLE IF NOT EXISTS inventory (
                        producto VARCHAR(50) PRIMARY KEY,
                        stock INT NOT NULL CHECK (stock >= 0)
                    );
                """)
                cur.execute("""
                    CREATE TABLE IF NOT EXISTS inventory_movements (
                        idempotency_key VARCHAR(100) PRIMARY KEY,
                        producto VARCHAR(50) NOT NULL,
                        cantidad INT NOT NULL,
                        creado_en TIMESTAMP DEFAULT CURRENT_TIMESTAMP
                    );
                """)
                cur.execute("""
                    INSERT INTO inventory (producto, stock) VALUES
                    ('latte', 15), ('espresso', 20), ('capuchino', 5)
                    ON CONFLICT (producto) DO NOTHING;
                """)
            logger.info("[PERSISTENCIA-BD] Tablas 'inventory' e 'inventory_movements' listas.")
            return
        except Exception as e:
            logger.warning(f"Esperando PostgreSQL... ({e})")
            time.sleep(2)
    raise RuntimeError("No se pudo conectar a PostgreSQL tras 10 intentos.")


def verify_gateway(
    x_gateway_secret: str = Header(default=""),
    x_correlation_id: str = Header(default="SIN-ID"),
):
    if not secrets.compare_digest(x_gateway_secret.encode(), INTERNAL_SECRET.encode()):
        logger.warning(f"[{x_correlation_id}] Acceso RECHAZADO (403): secreto inválido.")
        raise HTTPException(status_code=403, detail="Acceso denegado sin API Gateway.")
    logger.info(f"[{x_correlation_id}] Secreto X-Gateway-Secret verificado.")


class DescuentoStock(BaseModel):
    cantidad: int = Field(gt=0)
    idempotency_key: str = Field(min_length=1, max_length=100)


@app.get("/api/inventario/stock/{producto}", dependencies=[Depends(verify_gateway)])
def consultar_stock(producto: str, x_correlation_id: str = Header(default="SIN-ID")):
    p = producto.strip().lower()
    with closing(get_db()) as conn, conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
        cur.execute("SELECT producto, stock FROM inventory WHERE producto = %s;", (p,))
        fila = cur.fetchone()
    if not fila:
        raise HTTPException(status_code=404, detail="Producto no encontrado.")
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] SELECT inventory '{p}' -> {fila['stock']}.")
    return {"producto": p, "stock": fila["stock"]}


@app.post("/api/inventario/descontar/{producto}", dependencies=[Depends(verify_gateway)])
def descontar_stock(producto: str, item: DescuentoStock, x_correlation_id: str = Header(default="SIN-ID")):
    """Descuento idempotente: la misma idempotency_key solo descuenta una vez."""
    p = producto.strip().lower()
    with closing(get_db()) as conn, conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
        cur.execute("SELECT stock FROM inventory WHERE producto = %s FOR UPDATE;", (p,))
        fila = cur.fetchone()
        if not fila:
            raise HTTPException(status_code=404, detail="Producto no encontrado.")

        cur.execute("SELECT 1 FROM inventory_movements WHERE idempotency_key = %s;", (item.idempotency_key,))
        if cur.fetchone():
            logger.info(f"[{x_correlation_id}] [IDEMPOTENCIA] Descuento ya aplicado ({item.idempotency_key}). No se repite.")
            return {"status": "success", "duplicado": True, "producto": p, "stock_restante": fila["stock"]}

        if fila["stock"] < item.cantidad:
            raise HTTPException(status_code=400, detail="Stock insuficiente.")

        cur.execute("UPDATE inventory SET stock = stock - %s WHERE producto = %s RETURNING stock;", (item.cantidad, p))
        nuevo = cur.fetchone()["stock"]
        cur.execute(
            "INSERT INTO inventory_movements (idempotency_key, producto, cantidad) VALUES (%s, %s, %s);",
            (item.idempotency_key, p, item.cantidad),
        )
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] UPDATE inventory '{p}' -> stock={nuevo}.")
    return {"status": "success", "duplicado": False, "producto": p, "stock_restante": nuevo}
