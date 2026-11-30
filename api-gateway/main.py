from fastapi import FastAPI, HTTPException, Header
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
import requests
import logging
import os

logging.basicConfig(level=logging.INFO, format="%(asctime)s [API-GATEWAY] %(message)s")
app = FastAPI(title="API Gateway con Auth y Vault - Aroma y Café")

ALLOWED_ORIGINS = os.getenv("ALLOWED_ORIGINS", "http://localhost:3000,http://localhost:8080,http://127.0.0.1:5500").split(",")
app.add_middleware(
    CORSMiddleware,
    allow_origins=ALLOWED_ORIGINS,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

VAULT_ADDR = os.getenv("VAULT_ADDR", "http://vault:8200")
VAULT_TOKEN = os.environ["VAULT_TOKEN"]
AUTH_SERVICE_URL = os.getenv("AUTH_SERVICE_URL", "http://auth-service:8001/api/auth/validate")
AUTH_LOGIN_URL = os.getenv("AUTH_LOGIN_URL", "http://auth-service:8001/api/auth/login")
INVENTORY_URL = os.getenv("INVENTORY_SERVICE_URL", "http://inventory-service:9000")
ORDERS_URL = os.getenv("ORDERS_SERVICE_URL", "http://orders-service:9001")
PAYMENTS_URL = os.getenv("PAYMENTS_SERVICE_URL", "http://payments-service:9001")

PRECIOS = {"latte": 3500, "espresso": 2500, "capuchino": 3200}


class ItemCompra(BaseModel):
    producto: str
    cantidad: int


def obtener_secreto_de_vault(cid: str) -> str:
    """Lee el secreto de Vault. SIN fallback: si Vault falla, el gateway responde 503."""
    url = f"{VAULT_ADDR}/v1/secret/data/gateway"
    logging.info(f"[{cid}] Solicitando secreto interno a Vault...")
    try:
        r = requests.get(url, headers={"X-Vault-Token": VAULT_TOKEN}, timeout=3)
    except requests.exceptions.RequestException:
        logging.error(f"[{cid}] Vault no disponible.")
        raise HTTPException(status_code=503, detail="Administrador de secretos no disponible.")
    if r.status_code != 200:
        logging.error(f"[{cid}] Vault respondió {r.status_code} al leer el secreto.")
        raise HTTPException(status_code=503, detail="No se pudo obtener el secreto interno.")
    secreto = r.json().get("data", {}).get("data", {}).get("backend_shared_secret")
    if not secreto:
        logging.error(f"[{cid}] Vault no contiene 'backend_shared_secret'.")
        raise HTTPException(status_code=503, detail="Secreto interno no configurado.")
    logging.info(f"[{cid}] Secreto obtenido desde Vault (valor oculto).")
    return secreto


def llamar(method: str, url: str, servicio: str, cid: str, **kwargs):
    try:
        return requests.request(method, url, timeout=4, **kwargs)
    except requests.exceptions.RequestException:
        logging.error(f"[{cid}] {servicio} no disponible ({url}).")
        raise HTTPException(status_code=503, detail=f"Servicio de {servicio} no disponible.")


def error_upstream(r, servicio: str, cid: str):
    """Errores de negocio (400/404/409) se propagan; los demás (403 de secreto, 500...) son 502."""
    try:
        detalle = r.json().get("detail")
    except Exception:
        detalle = None
    logging.warning(f"[{cid}] {servicio} respondió {r.status_code}: {detalle}")
    if r.status_code in (400, 404, 409, 422):
        raise HTTPException(status_code=r.status_code, detail=detalle or f"Solicitud rechazada por {servicio}.")
    raise HTTPException(status_code=502, detail=f"Error interno entre servicios ({servicio}, HTTP {r.status_code}).")


@app.get("/")
def read_root():
    return {"message": "API Gateway en línea."}


@app.get("/api/inventory/productos")
def obtener_productos(x_correlation_id: str = Header(default="REQ-CAT")):
    cid = x_correlation_id
    logging.info(f"[{cid}] GET /api/inventory/productos")
    secret = obtener_secreto_de_vault(cid)
    headers = {"X-Gateway-Secret": secret, "X-Correlation-ID": cid}
    catalogo = [
        {"id": 1, "nombre": "Latte", "clave": "latte", "descripcion": "Café espresso con leche vaporizada.", "precio": 3500, "imagen": "https://images.unsplash.com/photo-1570968915860-54d5c301fa9f?w=400&h=300&fit=crop"},
        {"id": 2, "nombre": "Espresso", "clave": "espresso", "descripcion": "Extracción intensa de grano arábica.", "precio": 2500, "imagen": "https://images.unsplash.com/photo-1510591509098-f4fdc6d0ff04?w=400&h=300&fit=crop"},
        {"id": 3, "nombre": "Capuchino", "clave": "capuchino", "descripcion": "Equilibrio de espresso, leche y espuma.", "precio": 3200, "imagen": "https://images.unsplash.com/photo-1534778101976-62847782c213?w=400&h=300&fit=crop"},
    ]
    for p in catalogo:
        try:
            r = requests.get(f"{INVENTORY_URL}/api/inventario/stock/{p['clave']}", headers=headers, timeout=3)
            p["stock"] = r.json().get("stock") if r.status_code == 200 else None
            if r.status_code != 200:
                logging.warning(f"[{cid}] Inventory respondió {r.status_code} para '{p['clave']}'.")
        except Exception:
            p["stock"] = None
    return catalogo


@app.post("/api/auth/login")
def login(datos: dict, x_correlation_id: str = Header(default="REQ-LOGIN")):
    logging.info(f"[{x_correlation_id}] POST /api/auth/login")
    try:
        resp = requests.post(AUTH_LOGIN_URL, json=datos, headers={"X-Correlation-ID": x_correlation_id}, timeout=4)
    except requests.exceptions.RequestException:
        raise HTTPException(status_code=503, detail="Servicio de autenticación no disponible.")
    if resp.status_code != 200:
        raise HTTPException(status_code=resp.status_code, detail=resp.json().get("detail", "Error de autenticación."))
    return resp.json()


@app.post("/api/comprar")
def procesar_compra(
    item: ItemCompra,
    authorization: str = Header(default=""),
    x_correlation_id: str = Header(default="REQ-COMPRA"),
    x_idempotency_key: str | None = Header(default=None),
):
    cid = x_correlation_id
    logging.info(f"[{cid}] POST /api/comprar")

    # 1. Auth antes de enrutar
    try:
        auth_resp = requests.post(AUTH_SERVICE_URL, headers={"Authorization": authorization, "X-Correlation-ID": cid}, timeout=4)
    except requests.exceptions.RequestException:
        raise HTTPException(status_code=503, detail="Servicio de autenticación no disponible.")
    if auth_resp.status_code != 200:
        logging.warning(f"[{cid}] Auth rechazó la llamada ({auth_resp.status_code}).")
        raise HTTPException(status_code=401, detail=auth_resp.json().get("detail", "Acceso denegado por Auth Service."))
    client_id = auth_resp.json().get("client_id")
    if not client_id:
        raise HTTPException(status_code=502, detail="Auth Service no entregó client_id.")
    logging.info(f"[{cid}] Auth aprobó (client_id={client_id}).")

    # 1b. Validaciones de entrada
    if not x_idempotency_key:
        raise HTTPException(status_code=400, detail="Falta el header X-Idempotency-Key.")
    if item.cantidad <= 0:
        raise HTTPException(status_code=400, detail="La cantidad debe ser mayor a cero.")
    producto = item.producto.strip().lower()
    if producto not in PRECIOS:
        raise HTTPException(status_code=404, detail=f"Producto '{item.producto}' no existe en el catálogo.")
    total = PRECIOS[producto] * item.cantidad
    idem = x_idempotency_key

    # 2. Secreto interno (sin fallback)
    secret = obtener_secreto_de_vault(cid)
    h = {"X-Gateway-Secret": secret, "X-Client-Source": "Web-Aroma-Client", "X-Correlation-ID": cid}

    # 3. Orden PENDIENTE
    r = llamar("POST", f"{ORDERS_URL}/api/orders", "pedidos", cid, headers=h,
               json={"client_id": client_id, "producto": producto, "cantidad": item.cantidad, "total": total, "idempotency_key": idem})
    if r.status_code != 200:
        error_upstream(r, "pedidos", cid)
    order_data = r.json()
    order = order_data["order"]
    order_id = order["id"]

    if order_data.get("duplicado") and order["estado"] == "PAGADO":
        logging.info(f"[{cid}] [IDEMPOTENCIA] Orden #{order_id} ya estaba PAGADO. Sin nuevos efectos.")
        return {"status": "success", "duplicado": True, "reanudado": False, "order": order,
                "message": "Pedido ya procesado previamente. No se repitió cobro ni descuento.", "correlation_id": cid}

    reanudado = bool(order_data.get("duplicado"))
    if reanudado:
        logging.info(f"[{cid}] [RECUPERACION] Orden #{order_id} estaba {order['estado']}; se reanuda el flujo.")
    if order["estado"] == "CANCELADO":
        raise HTTPException(status_code=409, detail=f"La orden #{order_id} fue cancelada. Genera un nuevo pedido.")

    # 4. Descuento de stock (idempotente)
    r = llamar("POST", f"{INVENTORY_URL}/api/inventario/descontar/{producto}", "inventario", cid, headers=h,
               json={"cantidad": item.cantidad, "idempotency_key": idem})
    if r.status_code == 400:
        llamar("PATCH", f"{ORDERS_URL}/api/orders/{order_id}/estado", "pedidos", cid, headers=h, json={"estado": "CANCELADO"})
        logging.warning(f"[{cid}] Stock insuficiente: orden #{order_id} CANCELADA.")
        raise HTTPException(status_code=400, detail="Stock insuficiente. El pedido fue cancelado y no se cobró.")
    if r.status_code != 200:
        error_upstream(r, "inventario", cid)
    inventario = r.json()

    # 5. Pago (idempotente)
    r = llamar("POST", f"{PAYMENTS_URL}/api/payments", "pagos", cid, headers=h,
               json={"order_id": order_id, "client_id": client_id, "monto": total, "idempotency_key": idem})
    if r.status_code != 200:
        logging.error(f"[{cid}] Pago falló ({r.status_code}). Orden #{order_id} queda PENDIENTE (reintentable).")
        raise HTTPException(status_code=402, detail=f"El pago no pudo procesarse. La orden #{order_id} quedó PENDIENTE; puedes reintentar sin duplicar.")
    payment = r.json()["payment"]

    # 6. Cerrar orden
    r = llamar("PATCH", f"{ORDERS_URL}/api/orders/{order_id}/estado", "pedidos", cid, headers=h, json={"estado": "PAGADO"})
    if r.status_code != 200:
        error_upstream(r, "pedidos", cid)
    order = r.json()["order"]

    logging.info(f"[{cid}] Flujo completo: Orden #{order_id} PAGADO, pago #{payment['id']}, stock={inventario.get('stock_restante')}.")
    return {"status": "success", "duplicado": False, "reanudado": reanudado,
            "message": f"Compra exitosa de {item.cantidad} {producto}(s).",
            "order": order, "payment": payment, "inventario_actualizado": inventario, "correlation_id": cid}
