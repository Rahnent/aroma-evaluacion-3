# P29 - Integridad de pagos: payments-service valida la orden contra orders-service antes de cobrar.
# Llamada directa desde el contenedor de payments: orden inexistente 404, cliente distinto 409, monto distinto 400,
# orden ya pagada con clave nueva 409; el pago valido y sus reintentos idempotentes responden 200.
# No es P25 (precio manipulado en el body, test_precio_manipulado.ps1).
# INC-07: Windows PowerShell alteraba las comillas del codigo Python multilinea pasado a `python -c`; por eso
# el codigo se envia en Base64 y se decodifica dentro del contenedor.
param([string]$RunId)

$ErrorActionPreference = "Stop"

if ($RunId -notmatch '^RUN[0-9]+$') {
    throw "Indica un RunId no reutilizado con formato RUNxx, por ejemplo -RunId RUN30."
}

$python = @"
import json
import os
from urllib.error import HTTPError
from urllib.request import Request, urlopen

import psycopg2

run_id = "$RunId"
secret = os.environ["INTERNAL_SECRET"]
orders_url = os.getenv("ORDERS_SERVICE_URL", "http://orders-service:9001")
payments_url = "http://127.0.0.1:9001"
order_key = run_id + "-P29-ORDER"
payment_key = run_id + "-P29-PAYMENT"
correlation_id = run_id + "-P29"
order_id = None

def call(url, method, payload=None, headers=None):
    request_headers = dict(headers or {})
    body = None
    if payload is not None:
        request_headers["Content-Type"] = "application/json"
        body = json.dumps(payload).encode("utf-8")
    request = Request(url, data=body, headers=request_headers, method=method)
    try:
        with urlopen(request, timeout=5) as response:
            return response.status, json.loads(response.read().decode("utf-8"))
    except HTTPError as error:
        return error.code, json.loads(error.read().decode("utf-8"))

def check(name, actual, expected):
    if actual != expected:
        raise RuntimeError(name + ": esperado " + repr(expected) + ", recibido " + repr(actual))
    print("[PASS] " + name)

headers = {
    "X-Gateway-Secret": secret,
    "X-Correlation-ID": correlation_id,
}

try:
    status, created = call(
        orders_url + "/api/orders",
        "POST",
        {
            "client_id": "cliente_1",
            "producto": "latte",
            "cantidad": 1,
            "total": 1234,
            "idempotency_key": order_key,
        },
        headers,
    )
    check("P29 prepara orden pendiente", status, 200)
    order_id = created["order"]["id"]
    base_payment = {
        "order_id": order_id,
        "client_id": "cliente_1",
        "monto": 1234,
        "idempotency_key": payment_key,
    }

    missing_order = dict(base_payment)
    missing_order.update({"order_id": 99999999, "idempotency_key": run_id + "-P29-MISSING"})
    check("P29 rechaza orden inexistente", call(payments_url + "/api/payments", "POST", missing_order, headers)[0], 404)

    wrong_client = dict(base_payment)
    wrong_client.update({"client_id": "cliente_2", "idempotency_key": run_id + "-P29-CLIENT"})
    check("P29 rechaza cliente distinto", call(payments_url + "/api/payments", "POST", wrong_client, headers)[0], 409)

    wrong_amount = dict(base_payment)
    wrong_amount.update({"monto": 1235, "idempotency_key": run_id + "-P29-AMOUNT"})
    check("P29 rechaza monto distinto", call(payments_url + "/api/payments", "POST", wrong_amount, headers)[0], 400)

    status, paid = call(payments_url + "/api/payments", "POST", base_payment, headers)
    check("P29 acepta pago valido", status, 200)
    check("P29 primer pago no duplicado", paid["duplicado"], False)

    status, duplicate = call(payments_url + "/api/payments", "POST", base_payment, headers)
    check("P29 conserva idempotencia", status, 200)
    check("P29 reintento marcado duplicado", duplicate["duplicado"], True)

    status, _ = call(
        orders_url + "/api/orders/" + str(order_id) + "/estado",
        "PATCH",
        {"estado": "PAGADO"},
        headers,
    )
    check("P29 marca orden como pagada", status, 200)

    paid_order_payment = dict(base_payment)
    paid_order_payment["idempotency_key"] = run_id + "-P29-PAID-ORDER"
    check("P29 rechaza nueva clave para orden pagada", call(payments_url + "/api/payments", "POST", paid_order_payment, headers)[0], 409)

    status, duplicate_after_paid = call(payments_url + "/api/payments", "POST", base_payment, headers)
    check("P29 permite reintento idempotente tras pago", status, 200)
    check("P29 pago existente sigue siendo duplicado", duplicate_after_paid["duplicado"], True)

    with psycopg2.connect(
        host=os.getenv("DB_HOST", "postgres-db"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "aroma_db"),
        user=os.getenv("DB_USER", "postgres"),
        password=os.environ["DB_PASSWORD"],
    ) as conn, conn.cursor() as cur:
        cur.execute("SELECT COUNT(*) FROM payments WHERE order_id = %s;", (order_id,))
        count = cur.fetchone()[0]
    check("P29 solo registra un pago para la orden probada", count, 1)
finally:
    if order_id is not None:
        with psycopg2.connect(
            host=os.getenv("DB_HOST", "postgres-db"),
            port=os.getenv("DB_PORT", "5432"),
            dbname=os.getenv("DB_NAME", "aroma_db"),
            user=os.getenv("DB_USER", "postgres"),
            password=os.environ["DB_PASSWORD"],
        ) as conn, conn.cursor() as cur:
            cur.execute("DELETE FROM payments WHERE order_id = %s;", (order_id,))
            cur.execute("DELETE FROM orders WHERE id = %s;", (order_id,))
"@

$pythonEncoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($python))
$runner = "import base64,sys; exec(base64.b64decode(sys.argv[1]))"
docker compose exec -T payments-service python -c $runner $pythonEncoded
if ($LASTEXITCODE -ne 0) {
    throw "La prueba de integridad de pagos fallo."
}
