import logging
import os
import secrets
import time
from contextlib import closing

import psycopg2
from psycopg2.extras import RealDictCursor
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, Field

logging.basicConfig(level=logging.INFO, format="%(asctime)s [ORDERS-SERVICE] %(message)s")
logger = logging.getLogger("orders-service")

app = FastAPI(title="Orders Service")

GATEWAY_SECRET = os.environ["INTERNAL_SECRET"]

ESTADOS_VALIDOS = {"PENDIENTE", "PAGADO", "CANCELADO"}


class OrderCreate(BaseModel):
    client_id: str = Field(min_length=1, max_length=50)
    producto: str = Field(min_length=1, max_length=100)
    cantidad: int = Field(gt=0)
    total: int = Field(gt=0)
    idempotency_key: str = Field(min_length=1, max_length=100)


class EstadoUpdate(BaseModel):
    estado: str


def get_db():
    return psycopg2.connect(
        host=os.getenv("DB_HOST", "postgres-db"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "aroma_db"),
        user=os.getenv("DB_USER", "postgres"),
        password=os.getenv("DB_PASSWORD", "postgres"),
    )


def init_db():
    for _ in range(10):
        try:
            with closing(get_db()) as conn, conn, conn.cursor() as cur:
                cur.execute("""
                    CREATE TABLE IF NOT EXISTS orders (
                        id SERIAL PRIMARY KEY,
                        idempotency_key VARCHAR(100) UNIQUE NOT NULL,
                        client_id VARCHAR(50) NOT NULL,
                        producto VARCHAR(100) NOT NULL,
                        cantidad INT NOT NULL CHECK (cantidad > 0),
                        total INT NOT NULL CHECK (total > 0),
                        estado VARCHAR(30) NOT NULL DEFAULT 'PENDIENTE',
                        creado_en TIMESTAMP DEFAULT CURRENT_TIMESTAMP
                    );
                """)
            logger.info("[PERSISTENCIA-BD] Tabla 'orders' inicializada correctamente.")
            return
        except Exception as e:
            logger.warning(f"Esperando PostgreSQL... ({e})")
            time.sleep(2)
    raise RuntimeError("No se pudo conectar a PostgreSQL tras 10 intentos.")


@app.on_event("startup")
def startup():
    init_db()


def verificar_secreto(x_gateway_secret: str | None):
    if not x_gateway_secret or not secrets.compare_digest(x_gateway_secret.encode(), GATEWAY_SECRET.encode()):
        raise HTTPException(status_code=403, detail="Acceso denegado: secreto interno inválido.")


@app.post("/api/orders")
def crear_orden(
    order: OrderCreate,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)
    with closing(get_db()) as conn, conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
        cur.execute(
            """
            INSERT INTO orders (idempotency_key, client_id, producto, cantidad, total, estado)
            VALUES (%s, %s, %s, %s, %s, 'PENDIENTE')
            ON CONFLICT (idempotency_key) DO NOTHING
            RETURNING *;
            """,
            (order.idempotency_key, order.client_id, order.producto, order.cantidad, order.total),
        )
        nueva = cur.fetchone()
        if nueva:
            logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] INSERT orders -> ID={nueva['id']} estado=PENDIENTE ({order.producto}).")
            return {"duplicado": False, "order": nueva}

        cur.execute("SELECT * FROM orders WHERE idempotency_key = %s;", (order.idempotency_key,))
        existente = cur.fetchone()

    if (existente["client_id"], existente["producto"], existente["cantidad"], existente["total"]) != \
       (order.client_id, order.producto, order.cantidad, order.total):
        logger.warning(f"[{x_correlation_id}] [IDEMPOTENCIA] Clave reutilizada con datos distintos (orden ID={existente['id']}).")
        raise HTTPException(status_code=409, detail="La clave de idempotencia ya se usó con datos distintos.")

    logger.info(f"[{x_correlation_id}] [IDEMPOTENCIA] Orden ya existía (ID={existente['id']}, estado={existente['estado']}). No se duplica.")
    return {"duplicado": True, "order": existente}


@app.patch("/api/orders/{order_id}/estado")
def actualizar_estado(
    order_id: int,
    body: EstadoUpdate,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)
    if body.estado not in ESTADOS_VALIDOS:
        raise HTTPException(status_code=400, detail=f"Estado inválido. Usa uno de: {sorted(ESTADOS_VALIDOS)}.")
    with closing(get_db()) as conn, conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
        cur.execute("SELECT * FROM orders WHERE id = %s FOR UPDATE;", (order_id,))
        actual = cur.fetchone()
        if not actual:
            raise HTTPException(status_code=404, detail="Orden no encontrada.")
        if actual["estado"] == body.estado:
            return {"order": actual}
        if actual["estado"] != "PENDIENTE":
            raise HTTPException(status_code=409, detail=f"Transición inválida: {actual['estado']} -> {body.estado}.")
        cur.execute("UPDATE orders SET estado = %s WHERE id = %s RETURNING *;", (body.estado, order_id))
        actualizada = cur.fetchone()
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] UPDATE orders ID={order_id}: {actual['estado']} -> {body.estado}.")
    return {"order": actualizada}


@app.get("/api/orders/{order_id}")
def obtener_orden(
    order_id: int,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)
    with closing(get_db()) as conn, conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
        cur.execute("SELECT * FROM orders WHERE id = %s;", (order_id,))
        fila = cur.fetchone()
    if not fila:
        raise HTTPException(status_code=404, detail="Orden no encontrada.")
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] SELECT orders ID={order_id}.")
    return {"order": fila}


@app.get("/api/orders/client/{client_id}")
def listar_ordenes_cliente(
    client_id: str,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] SELECT orders para client_id='{client_id}'.")
    with closing(get_db()) as conn, conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
        cur.execute("SELECT * FROM orders WHERE client_id = %s ORDER BY creado_en DESC;", (client_id,))
        ordenes = cur.fetchall()
    return {"client_id": client_id, "orders": ordenes}
