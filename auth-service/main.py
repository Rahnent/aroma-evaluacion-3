from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel
from hashlib import pbkdf2_hmac
import logging
import os
import secrets

logging.basicConfig(level=logging.INFO, format="%(asctime)s [AUTH-SERVICE] %(message)s")
app = FastAPI(title="Auth Service - Aroma y Café")

# Sin valor por defecto: si falta AUTH_PASSWORD_PEPPER el servicio no arranca.
PEPPER = os.environ["AUTH_PASSWORD_PEPPER"]
ITERACIONES = 120_000


def hash_password(password: str, salt: str) -> str:
    return pbkdf2_hmac("sha256", (password + PEPPER).encode(), salt.encode(), ITERACIONES).hex()


# DOBLE DE PRUEBA DECLARADO: cuentas ficticias con contraseña de fixture ("123456") y tokens fijos.
# Las contraseñas no se guardan en claro (solo su hash), pero esto no es un proveedor de identidad real.
_FIXTURE_PASSWORD = "123456"
_CUENTAS = {
    "camila@aroma.cl": ("salt-camila", "token-cliente-aroma-2026", "cliente_1", "cliente"),
    "diego@aroma.cl": ("salt-diego", "token-cliente2-aroma-2026", "cliente_2", "cliente"),
    "admin@aroma.cl": ("salt-admin", "token-admin-aroma-2026", "admin_1", "admin"),
}

USUARIOS = {
    email: {
        "salt": salt,
        "password_hash": hash_password(_FIXTURE_PASSWORD, salt),
        "token": token,
        "client_id": client_id,
        "rol": rol,
    }
    for email, (salt, token, client_id, rol) in _CUENTAS.items()
}

USUARIOS_POR_TOKEN = {
    u["token"]: {"client_id": u["client_id"], "user": email, "rol": u["rol"]}
    for email, u in USUARIOS.items()
}


class LoginRequest(BaseModel):
    email: str
    password: str


@app.post("/api/auth/login")
def login(datos: LoginRequest, x_correlation_id: str = Header(default="SIN-ID")):
    email = datos.email.strip().lower()
    logging.info(f"[{x_correlation_id}] Intento de login para '{email}'.")

    usuario = USUARIOS.get(email)
    # Se calcula el hash siempre para que el tiempo de respuesta no revele si el correo existe.
    calculado = hash_password(datos.password, usuario["salt"] if usuario else "salt-inexistente")
    if not usuario or not secrets.compare_digest(calculado, usuario["password_hash"]):
        logging.warning(f"[{x_correlation_id}] Login RECHAZADO para '{email}'.")
        raise HTTPException(status_code=401, detail="Credenciales inválidas.")

    logging.info(f"[{x_correlation_id}] Login EXITOSO -> client_id='{usuario['client_id']}', rol='{usuario['rol']}'.")
    return {"token": usuario["token"], "user": email, "client_id": usuario["client_id"], "rol": usuario["rol"]}


@app.post("/api/auth/validate")
def validar_acceso(
    authorization: str = Header(default=""),
    x_correlation_id: str = Header(default="SIN-ID"),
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
