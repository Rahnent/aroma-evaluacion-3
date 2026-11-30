import logging, os, httpx, strawberry
from typing import List
from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from strawberry.fastapi import GraphQLRouter
from graphql import parse


logging.basicConfig(level=logging.INFO, format="%(asctime)s [GRAPHQL-GATEWAY] %(message)s")
logger = logging.getLogger("graphql-gateway")

INTERNAL_SECRET = os.environ["INTERNAL_SECRET"]
AUTH_URL = os.getenv("AUTH_SERVICE_URL", "http://auth-service:8001/api/auth/validate")
CLIENTS_URL = os.getenv("CLIENTS_SERVICE_URL", "http://clients-service:9001")
ORDERS_URL = os.getenv("ORDERS_SERVICE_URL", "http://orders-service:9001")
INTERNAL_SECRET = os.environ["INTERNAL_SECRET"]
MAX_QUERY_DEPTH = int(os.getenv("MAX_QUERY_DEPTH", "4"))
MAX_QUERY_LENGTH = int(os.getenv("MAX_QUERY_LENGTH", "1000"))

def calcular_profundidad(node, profundidad=0) -> int:
    if not hasattr(node, "selection_set") or node.selection_set is None:
        return profundidad
    return max(calcular_profundidad(sel, profundidad + 1) for sel in node.selection_set.selections)

@strawberry.type
class PedidoType:
    id: int
    producto: str
    cantidad: int
    total: int
    estado: str

@strawberry.type
class PerfilClienteType:
    id: str
    nombre: str
    email: str
    rol: str
    pedidos: List[PedidoType]

@strawberry.type
class Query:
    @strawberry.field
    async def perfil_cliente(self, info: strawberry.Info, client_id: str) -> PerfilClienteType:
        request: Request = info.context["request"]
        corr_id = request.headers.get("X-Correlation-ID", "GQL-NO-ID")
        auth_header = request.headers.get("Authorization")

        if not auth_header:
            logger.warning(f"[{corr_id}] Acceso denegado: falta header Authorization.")
            raise Exception("No autorizado: debes iniciar sesión.")

        async with httpx.AsyncClient(timeout=4.0) as client:
            # 1. Validar sesión y rol en Auth Service
            try:
                auth_resp = await client.post(
                    AUTH_URL,
                    headers={"Authorization": auth_header, "X-Correlation-ID": corr_id},
                )
            except Exception:
                raise Exception("Servicio de autenticación no disponible.")

            if auth_resp.status_code != 200:
                logger.warning(f"[{corr_id}] Auth Service rechazó el token ({auth_resp.status_code}).")
                raise Exception("Sesión inválida o expirada.")

            auth_data = auth_resp.json()
            rol = auth_data.get("rol")
            usuario_actual = auth_data.get("client_id")
            if not rol or not usuario_actual:
                logger.error(f"[{corr_id}] Auth Service respondió sin rol/client_id.")
                raise Exception("Respuesta de autenticación incompleta.")

            # Control de acceso a recursos ajenos
            if rol != "admin" and client_id != usuario_actual:
                logger.warning(f"[{corr_id}] Acceso denegado: '{usuario_actual}' intentó ver datos de '{client_id}'.")
                raise Exception("Acceso denegado: no tienes permiso para consultar recursos de otro cliente.")

            internal_headers = {
                "X-Correlation-ID": corr_id,
                "X-Gateway-Secret": INTERNAL_SECRET,
            }

            # 2. Consultar subsistema privado Clients
            try:
                logger.info(f"[{corr_id}] Consultando clients-service para '{client_id}'...")
                c_resp = await client.get(f"{CLIENTS_URL}/api/clients/{client_id}", headers=internal_headers)
                if c_resp.status_code != 200:
                    raise Exception(f"Error en clients-service ({c_resp.status_code}).")
                cliente = c_resp.json()
            except httpx.RequestError:
                logger.error(f"[{corr_id}] Fallo de dependencia: clients-service indisponible.")
                raise Exception("Error de agregación: el servicio de clientes no está disponible.")

            # 3. Consultar subsistema privado Orders (si falla, NO se devuelven datos parciales como válidos)
            try:
                logger.info(f"[{corr_id}] Consultando orders-service para '{client_id}'...")
                o_resp = await client.get(f"{ORDERS_URL}/api/orders/client/{client_id}", headers=internal_headers)
                if o_resp.status_code != 200:
                    raise Exception(f"Error en orders-service ({o_resp.status_code}).")
                ordenes_raw = o_resp.json().get("orders", [])
            except httpx.RequestError:
                logger.error(f"[{corr_id}] Fallo de dependencia: orders-service indisponible.")
                raise Exception("Error de agregación: el servicio de pedidos no está disponible. No se puede entregar información incompleta.")

        pedidos = [
            PedidoType(
                id=o["id"],
                producto=o["producto"],
                cantidad=o["cantidad"],
                total=o["total"],
                estado=o["estado"],
            )
            for o in ordenes_raw
        ]

        logger.info(f"[{corr_id}] Agregación GraphQL exitosa para '{client_id}' ({len(pedidos)} pedidos).")
        return PerfilClienteType(
            id=cliente["id"],
            nombre=cliente["nombre"],
            email=cliente["email"],
            rol=cliente["rol"],
            pedidos=pedidos,
        )

schema = strawberry.Schema(query=Query)
graphql_app = GraphQLRouter(schema)

app = FastAPI(title="Aroma GraphQL Gateway")
app.add_middleware(
    CORSMiddleware,
    allow_origins=os.getenv("ALLOWED_ORIGINS", "http://localhost:8080,http://127.0.0.1:8080").split(","),
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

@app.middleware("http")
async def validar_limites_graphql(request: Request, call_next):
    if request.url.path == "/graphql" and request.method == "POST":
        body = await request.body()
        if len(body) > MAX_QUERY_LENGTH:
            return JSONResponse(
                status_code=400,
                content={"errors": [{"message": f"Consulta rechazada: excede el límite de tamaño ({MAX_QUERY_LENGTH} bytes)."}]},
            )
        try:
            payload = await request.json()
            query_str = payload.get("query", "")
            if query_str:
                ast = parse(query_str)
                max_depth = max(calcular_profundidad(defn) for defn in ast.definitions)
                if max_depth > MAX_QUERY_DEPTH:
                    return JSONResponse(
                        status_code=400,
                        content={"errors": [{"message": f"Consulta rechazada: profundidad {max_depth} excede el límite configurado ({MAX_QUERY_DEPTH})."}]},
                    )
        except Exception:
            pass
    return await call_next(request)

app.include_router(graphql_app, prefix="/graphql")

