import secrets
import logging
import os
import time
import psycopg2
from psycopg2.extras import RealDictCursor
from fastapi import FastAPI, Header, HTTPException

logging.basicConfig(level=logging.INFO, format="%(asctime)s [CLIENTS-SERVICE] %(message)s")
logger = logging.getLogger("clients-service")

app = FastAPI(title="Clients Service")

GATEWAY_SECRET = os.environ["INTERNAL_SECRET"]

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
                CREATE TABLE IF NOT EXISTS clients (
                    id VARCHAR(50) PRIMARY KEY,
                    nombre VARCHAR(100) NOT NULL,
                    email VARCHAR(100) UNIQUE NOT NULL,
                    rol VARCHAR(20) NOT NULL DEFAULT 'cliente'
                );
            """)
            cur.execute("""
                INSERT INTO clients (id, nombre, email, rol) VALUES
                ('cliente_1', 'Camila Rojas', 'camila@aroma.cl', 'cliente'),
                ('cliente_2', 'Diego Muñoz', 'diego@aroma.cl', 'cliente'),
                ('admin_1', 'Admin Aroma', 'admin@aroma.cl', 'admin')
                ON CONFLICT (id) DO NOTHING;
            """)
            conn.commit()
            cur.close()
            conn.close()
            logger.info("[PERSISTENCIA-BD] Tabla 'clients' inicializada correctamente.")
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

@app.get("/api/clients/{client_id}")
def obtener_cliente(
    client_id: str,
    x_correlation_id: str = Header(default="NO-ID"),
    x_gateway_secret: str | None = Header(default=None),
):
    verificar_secreto(x_gateway_secret)
    logger.info(f"[{x_correlation_id}] Consultando cliente '{client_id}' en PostgreSQL.")
    conn = get_db()
    cur = conn.cursor(cursor_factory=RealDictCursor)
    cur.execute("SELECT id, nombre, email, rol FROM clients WHERE id = %s;", (client_id,))
    cliente = cur.fetchone()
    cur.close()
    conn.close()

    if not cliente:
        raise HTTPException(status_code=404, detail="Cliente no encontrado.")
    return cliente
