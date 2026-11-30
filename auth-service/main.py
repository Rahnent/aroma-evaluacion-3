from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel
import logging

logging.basicConfig(level=logging.INFO, format="%(asctime)s [AUTH-SERVICE] %(message)s")
app = FastAPI(title="Auth Service - Aroma y Café")

USUARIOS_POR_TOKEN = {
    "token-cliente-aroma-2026": {"client_id": "cliente_1", "user": "camila@aroma.cl", "rol": "cliente"},
    "token-cliente2-aroma-2026": {"client_id": "cliente_2", "user": "diego@aroma.cl", "rol": "cliente"},
    "token-admin-aroma-2026": {"client_id": "admin_1", "user": "admin@aroma.cl", "rol": "admin"},
}

TOKENS_POR_EMAIL = {
    "camila@aroma.cl": ("token-cliente-aroma-2026", "cliente_1", "cliente"),
    "cliente@aromaycafe.cl": ("token-cliente-aroma-2026", "cliente_1", "cliente"),
    "diego@aroma.cl": ("token-cliente2-aroma-2026", "cliente_2", "cliente"),
    "admin@aroma.cl": ("token-admin-aroma-2026", "admin_1", "admin"),
}

class LoginRequest(BaseModel):
    email: str = "camila@aroma.cl"
    password: str = ""

@app.post("/api/auth/login")
def login(datos: LoginRequest, x_correlation_id: str = Header(default="SIN-ID")):
    email = datos.email.strip().lower()
    logging.info(f"[{x_correlation_id}] Intento de login para '{email}'.")

    if datos.password == "incorrecta" or email == "invalido@aroma.cl":
        logging.warning(f"[{x_correlation_id}] Login RECHAZADO para '{email}'.")
        raise HTTPException(status_code=401, detail="Credenciales inválidas.")

    token, client_id, rol = TOKENS_POR_EMAIL.get(
        email, ("token-cliente-aroma-2026", "cliente_1", "cliente")
    )
    logging.info(f"[{x_correlation_id}] Login EXITOSO -> client_id='{client_id}', rol='{rol}'.")
    return {"token": token, "user": email, "client_id": client_id, "rol": rol}

@app.post("/api/auth/validate")
def validar_acceso(
    authorization: str = Header(default=""),
    x_correlation_id: str = Header(default="SIN-ID")
):
    logging.info(f"[{x_correlation_id}] Recibida solicitud de validación de autenticación/autorización antes del enrutamiento.")

    if not authorization.startswith("Bearer "):
        logging.warning(f"[{x_correlation_id}] Validación RECHAZADA: Token ausente o formato inválido.")
        raise HTTPException(status_code=401, detail="No autorizado: Token ausente.")

    token = authorization.replace("Bearer ", "").strip()

    if token == "token-expirado":
        logging.warning(f"[{x_correlation_id}] Validación RECHAZADA: Sesión expirada.")
        raise HTTPException(status_code=401, detail="Sesión expirada. Inicia sesión nuevamente.")

    usuario = USUARIOS_POR_TOKEN.get(token)
    if usuario:
        logging.info(f"[{x_correlation_id}] Validación APROBADA (client_id: {usuario['client_id']}, rol: {usuario['rol']}). Se autoriza el enrutamiento.")
        return {
            "authorized": True,
            "client_id": usuario["client_id"],
            "user": usuario["user"],
            "rol": usuario["rol"],
            "role": usuario["rol"],
        }

    logging.warning(f"[{x_correlation_id}] Validación RECHAZADA: Token inválido.")
    raise HTTPException(status_code=401, detail="No autorizado: Token inválido.")
