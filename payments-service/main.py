import logging
import os
import time
import psycopg2
from psycopg2.extras import RealDictCursor
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel
import secrets
GATEWAY_SECRET = os.environ["INTERNAL_SECRET"]

logging.basicConfig(level=logging.INFO, format="%(asctime)s [PAYMENTS-SERVICE] %(message)s")
logger = logging.getLogger("payments-service")

app = FastAPI(title="Payments Service (Sandbox)")

GATEWAY_SECRET = os.environ["INTERNAL_SECRET"]

class PaymentRequest(BaseModel):
    order_id: int
    client_id: str
    monto: int
    idempotency_key: str

def verificar_secreto(x_gateway_secret: str | None):
    if not x_gateway_secret or not secrets.compare_digest(x_gateway_secret.encode(), GATEWAY_SECRET.encode()):
        raise HTTPException(status_code=403, detail="Acceso denegado: secreto interno inválido.")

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
            conn = get_db()
            cur = conn.cursor()
            cur.execute("""
                CREATE TABLE IF NOT EXISTS payments (
                    id SERIAL PRIMARY KEY,
                    idempotency_key VARCHAR(100) UNIQUE NOT NULL,
                    order_id INT NOT NULL,
                    client_id VARCHAR(50) NOT NULL,
                    monto INT NOT NULL,
                    estado VARCHAR(30) NOT NULL,
                    proveedor VARCHAR(50) NOT NULL DEFAULT 'SANDBOX_LOCAL',
                    creado_en TIMESTAMP DEFAULT CURRENT_TIMESTAMP
                );
            """)
            conn.commit()
            cur.close()
            conn.close()
            logger.info("[PERSISTENCIA-BD] Tabla 'payments' inicializada correctamente.")
            return
        except Exception as e:
            logger.warning(f"Esperando PostgreSQL... ({e})")
            time.sleep(2)
    raise RuntimeError("No se pudo conectar a PostgreSQL tras 10 intentos.")

@app.on_event("startup")
def startup():
    init_db()

def verificar_secreto(x_gateway_secret: str | None):
    if x_gateway_secret != GATEWAY_SECRET:
        raise HTTPException(status_code=403, detail="Acceso denegado: secreto interno inválido.")

@app.post("/api/payments")
def procesar_pago(
    payment: PaymentRequest,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)

    if payment.monto <= 0:
        raise HTTPException(status_code=400, detail="Monto de pago inválido.")

    conn = get_db()
    cur = conn.cursor(cursor_factory=RealDictCursor)

    cur.execute("SELECT * FROM payments WHERE idempotency_key = %s;", (payment.idempotency_key,))
    existente = cur.fetchone()
    if existente:
        logger.info(f"[{x_correlation_id}] [IDEMPOTENCIA] Pago ya registrado (ID={existente['id']}).")
        cur.close()
        conn.close()
        return {"duplicado": True, "payment": existente}

    cur.execute(
        """
        INSERT INTO payments (idempotency_key, order_id, client_id, monto, estado, proveedor)
        VALUES (%s, %s, %s, %s, 'APROBADO', 'SANDBOX_LOCAL')
        RETURNING *;
        """,
        (payment.idempotency_key, payment.order_id, payment.client_id, payment.monto),
    )
    nuevo = cur.fetchone()
    conn.commit()
    cur.close()
    conn.close()
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] Pago APROBADO en SANDBOX_LOCAL -> ID={nuevo['id']}, monto=${payment.monto}.")
    return {"duplicado": False, "payment": nuevo}

@app.get("/api/payments/order/{order_id}")
def pagos_de_orden(
    order_id: int,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute("SELECT * FROM payments WHERE order_id = %s ORDER BY id;", (order_id,))
        filas = cur.fetchall()
    finally:
        conn.close()
    logger.info(f"[{x_correlation_id}] [PERSISTENCIA-BD] SELECT payments order_id={order_id} -> {len(filas)} fila(s).")
    return {"order_id": order_id, "payments": filas}

