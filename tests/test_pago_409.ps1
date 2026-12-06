# P28 - Idempotencia de payments-service y 409 sobre una orden real.
# La orden se crea por el flujo normal (login y POST /api/comprar en el gateway), que reenvia X-Idempotency-Key a
# payments como idempotency_key. Desde v4 payments responde 404 si la orden no existe, asi que no sirve un order_id inventado.
# Luego se llama directo a payments con esa misma clave. payments-service no esta publicado en el host, por eso se usa
# `docker compose exec` desde su propio contenedor a 127.0.0.1:9001. El secreto interno es INTERNAL_SECRET de .env, que
# compose entrega al contenedor como variable de entorno; python lo lee de ahi: no pasa por este script ni se imprime.
# Comportamiento esperado (payments-service/main.py de v4):
#   - compra por el gateway: 200, orden PAGADO y 1 pago con la clave enviada;
#   - misma clave y mismos datos: 200, duplicado=true, mismo id de pago, sigue 1 fila;
#   - misma clave con order_id distinto o monto distinto: 409, sin fila nueva ni cambios en la existente.
# v4 tiene otros 409 (cliente distinto, orden no pendiente; ver P29): aqui se exige ademas que el detalle sea el de la clave.
# Independiente: resetea la BD al inicio (verifica precondicion) y al final.
param([string]$RunId)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$ErrorActionPreference = "Stop"

if ($RunId -notmatch '^RUN[0-9]+$') { throw "Indica un RunId no reutilizado con formato RUNxx, por ejemplo -RunId RUN30." }

$GW = "http://localhost:8000/api"
$script:passed = 0
$script:failed = 0

function Check($id, $desc, $ok, $detail = "") {
    if ($ok) { $script:passed++; Write-Host "[PASS] $id - $desc $detail" -ForegroundColor Green }
    else     { $script:failed++; Write-Host "[FAIL] $id - $desc $detail" -ForegroundColor Red }
}

# Devuelve @{ Code = <http>; Json = <objeto o $null> } sin lanzar excepcion en 4xx/5xx.
function Llamar($metodo, $url, $headers, $body) {
    try {
        $p = @{ Uri = $url; Method = $metodo; UseBasicParsing = $true; ContentType = "application/json" }
        if ($headers) { $p.Headers = $headers }
        if ($body)    { $p.Body = $body }
        $r = Invoke-WebRequest @p
        $j = $null
        try { $j = $r.Content | ConvertFrom-Json } catch { }
        return @{ Code = [int]$r.StatusCode; Json = $j }
    } catch {
        $code = 0
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode.value__ }
        return @{ Code = $code; Json = $null }
    }
}

function Sql($q) {
    $db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
    $r = docker compose exec -T postgres-db psql -U $db -d aroma_db -t -A -c $q
    return (($r | Out-String).Trim())
}

# POST /api/payments directo. Devuelve @{ Code = <http>; Json = <objeto o $null> }.
function Pagar($orderId, $monto, $key, $cid) {
    $ErrorActionPreference = "Continue"
    $py = "import os, json, http.client; d = json.dumps({'order_id': $orderId, 'client_id': 'cliente_1', 'monto': $monto, 'idempotency_key': '$key'}); c = http.client.HTTPConnection('127.0.0.1', 9001, timeout=4); c.request('POST', '/api/payments', body=d, headers={'Content-Type': 'application/json', 'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '$cid'}); r = c.getresponse(); print(r.status); print(r.read().decode())"
    $out = docker compose exec -T payments-service python -c $py
    if ($LASTEXITCODE -ne 0 -or -not $out) { return @{ Code = 0; Json = $null } }
    $lineas = @($out)
    $j = $null
    try { $j = ($lineas[1..($lineas.Count - 1)] -join "`n") | ConvertFrom-Json } catch { }
    return @{ Code = [int]$lineas[0]; Json = $j }
}

# True solo si es el 409 por clave reutilizada (no el de cliente distinto ni el de orden no pendiente).
function EsConflictoDeClave($r) {
    return ($r.Code -eq 409 -and $r.Json -and "$($r.Json.detail)" -match "clave de idempotencia")
}

function Filas {
    return Sql "SELECT id || '|' || idempotency_key || '|' || order_id || '|' || client_id || '|' || monto || '|' || estado FROM payments ORDER BY id;"
}

Write-Host "`n=== PRUEBA P28: PAYMENTS IDEMPOTENTE Y 409 CON DATOS DISTINTOS ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null
try {
    $pre = Sql "SELECT (SELECT COUNT(*) FROM orders) || '/' || (SELECT COUNT(*) FROM payments) || '/' || (SELECT stock FROM inventory WHERE producto='latte');"
    Write-Host "Precondicion (ordenes/pagos/stock latte): $pre (esperado 0/0/15)"
    if ($pre -ne "0/0/15") { throw "Precondicion no cumplida tras reset_db ($pre)" }

    $key = "$RunId-IDEM-P28"

    # 1) Orden real por el flujo normal
    $b = @{ email = "camila@aroma.cl"; password = "123456" } | ConvertTo-Json
    $login = Llamar "POST" "$GW/auth/login" @{ "X-Correlation-ID" = "$RunId-P28-LOGIN" } $b
    $token = if ($login.Json) { $login.Json.token } else { "" }
    $body = @{ producto = "latte"; cantidad = 1 } | ConvertTo-Json
    $hdrs = @{ "Authorization" = "Bearer $token"; "X-Correlation-ID" = "$RunId-P28A"; "X-Idempotency-Key" = $key }
    $r = Llamar "POST" "$GW/comprar" $hdrs $body
    $orderId = if ($r.Json) { $r.Json.order.id } else { $null }
    $payId   = if ($r.Json) { $r.Json.payment.id } else { $null }
    $filas1 = Filas
    Write-Host "BD payments (id|clave|order_id|client_id|monto|estado): $filas1"
    $esperada = "$payId|$key|$orderId|cliente_1|3500|APROBADO"
    Check "P28A" "Compra por el gateway: 200, orden PAGADO y 1 pago con la clave enviada" ($r.Code -eq 200 -and $r.Json.order.estado -eq "PAGADO" -and $filas1 -eq $esperada) "(HTTP $($r.Code), Order #$orderId, pago #$payId | CID=$RunId-P28A)"
    if (-not $orderId -or -not $payId) { throw "Sin orden y pago reales no se puede probar el 409" }

    # 2) Llamadas directas a payments con la misma clave
    $r = Pagar $orderId 3500 $key "$RunId-P28B"
    $filas = Filas
    Check "P28B" "Misma clave y mismos datos: 200 idempotente (duplicado=true, mismo id), sin fila nueva" ($r.Code -eq 200 -and $r.Json.duplicado -eq $true -and $r.Json.payment.id -eq $payId -and $filas -eq $filas1) "(HTTP $($r.Code), duplicado=$($r.Json.duplicado), id=$($r.Json.payment.id) | CID=$RunId-P28B)"

    $otra = [int]$orderId + 1
    $r = Pagar $otra 3500 $key "$RunId-P28C"
    $filas = Filas
    Check "P28C" "Misma clave con order_id distinto ($otra): 409 por clave reutilizada, sin fila nueva ni cambios" ((EsConflictoDeClave $r) -and $filas -eq $filas1) "(HTTP $($r.Code) | CID=$RunId-P28C)"

    $r = Pagar $orderId 1 $key "$RunId-P28D"
    $filas = Filas
    Write-Host "BD payments al final: $filas"
    Check "P28D" "Misma clave con monto distinto (1): 409 por clave reutilizada, sin fila nueva y monto sigue en 3500" ((EsConflictoDeClave $r) -and $filas -eq $filas1) "(HTTP $($r.Code) | CID=$RunId-P28D)"
}
catch { Check "P28" "Ejecucion interrumpida" $false "($($_.Exception.Message) | CID=$RunId-P28)" }
finally {
    & ".\scripts\reset_db.ps1" | Out-Null
    Write-Host "Entorno restaurado con reset_db.ps1."
}

Write-Host "`n=== RESUMEN P28 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
