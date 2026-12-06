# P27 - Persistencia tras reinicio de los servicios con estado.
# Se crea un pedido, se ejecuta `docker compose restart` de postgres-db, orders-service, payments-service e
# inventory-service (carpeta backend-api), se espera a que el gateway responda y se verifica que la orden y el
# pago siguen en BD y que la orden es visible con el token del cliente (GraphQL perfilCliente).
# NO se usa `docker compose down`: el docker-compose.yml no define volumen para Postgres, por lo que `down`
# elimina el contenedor y los datos se pierden. Es una limitacion declarada en el readme, no se prueba aqui.
# Independiente: resetea la BD al inicio (verifica precondicion) y al final; si algun servicio queda detenido,
# el bloque finally lo vuelve a iniciar.
param([string]$RunId = "RUN20")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$ErrorActionPreference = "Stop"

$GW  = "http://localhost:8000/api"
$GQL = "http://localhost:8002/graphql"
$servicios = @("postgres-db", "orders-service", "payments-service", "inventory-service")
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

# GET interno a orders/payments desde su propio contenedor (no estan publicados). El secreto lo lee
# python desde la variable de entorno del contenedor; no pasa por este script ni se imprime.
function GetInterno($servicio, $ruta, $cid) {
    $ErrorActionPreference = "Continue"
    $py = "import os, http.client; c = http.client.HTTPConnection('127.0.0.1', 9001, timeout=4); c.request('GET', '$ruta', headers={'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '$cid'}); r = c.getresponse(); print(r.status); print(r.read().decode())"
    $out = docker compose exec -T $servicio python -c $py 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $out) { return @{ Code = 0; Json = $null } }
    $lineas = @($out)
    $j = $null
    try { $j = ($lineas[1..($lineas.Count - 1)] -join "`n") | ConvertFrom-Json } catch { }
    return @{ Code = [int]$lineas[0]; Json = $j }
}

Write-Host "`n=== PRUEBA P27: PERSISTENCIA TRAS docker compose restart ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null
try {
    $pre = Sql "SELECT (SELECT COUNT(*) FROM orders) || '/' || (SELECT COUNT(*) FROM payments) || '/' || (SELECT stock FROM inventory WHERE producto='latte');"
    Write-Host "Precondicion (ordenes/pagos/stock latte): $pre (esperado 0/0/15)"
    if ($pre -ne "0/0/15") { throw "Precondicion no cumplida tras reset_db ($pre)" }

    $b = @{ email = "camila@aroma.cl"; password = "123456" } | ConvertTo-Json
    $login = Llamar "POST" "$GW/auth/login" @{ "X-Correlation-ID" = "$RunId-P27-LOGIN" } $b
    $token = if ($login.Json) { $login.Json.token } else { "" }

    # 1) Pedido antes del reinicio
    $body = @{ producto = "latte"; cantidad = 1 } | ConvertTo-Json
    $hdrs = @{ "Authorization" = "Bearer $token"; "X-Correlation-ID" = "$RunId-P27A"; "X-Idempotency-Key" = "$RunId-IDEM-P27" }
    $r = Llamar "POST" "$GW/comprar" $hdrs $body
    $orderId = if ($r.Json) { $r.Json.order.id } else { $null }
    $payId   = if ($r.Json) { $r.Json.payment.id } else { $null }
    Check "P27A" "Pedido creado antes del reinicio (HTTP 200, PAGADO)" ($r.Code -eq 200 -and $r.Json.order.estado -eq "PAGADO") "(HTTP $($r.Code), Order #$orderId, pago #$payId | CID=$RunId-P27A)"
    $ordAntes = Sql "SELECT id || '|' || client_id || '|' || producto || '|' || total || '|' || estado FROM orders ORDER BY id;"
    $payAntes = Sql "SELECT id || '|' || order_id || '|' || monto || '|' || estado FROM payments ORDER BY id;"
    Write-Host "BD antes  orders:   $ordAntes"
    Write-Host "BD antes  payments: $payAntes"

    # 2) Reinicio de los servicios con estado
    Write-Host "1) docker compose restart $($servicios -join ' ')..." -ForegroundColor Yellow
    docker compose restart @servicios | Out-Null
    Write-Host "   codigo de salida de restart: $LASTEXITCODE"

    # 3) Espera a que el gateway responda con stock de los 3 productos (inventory y Postgres de vuelta)
    $listo = $false
    for ($i = 1; $i -le 30; $i++) {
        Start-Sleep -Seconds 2
        $c = Llamar "GET" "$GW/inventory/productos" @{ "X-Correlation-ID" = "$RunId-P27-WAIT" } $null
        if ($c.Code -eq 200 -and @($c.Json | Where-Object { $null -ne $_.stock }).Count -eq 3) { $listo = $true; break }
        Write-Host "   espera $i (HTTP $($c.Code)), gateway/inventory aun no listos..." -ForegroundColor DarkGray
    }
    Write-Host "   gateway listo: $listo"
    # Espera a orders y payments (arrancan con init_db y reintentos)
    for ($i = 1; $i -le 30; $i++) {
        $o = GetInterno "orders-service" "/api/orders/$orderId" "$RunId-P27-WAIT"
        $p = GetInterno "payments-service" "/api/payments/order/$orderId" "$RunId-P27-WAIT"
        if ($o.Code -ne 0 -and $p.Code -ne 0) { break }
        Write-Host "   espera $i, orders/payments aun no responden..." -ForegroundColor DarkGray
        Start-Sleep -Seconds 2
    }

    # 4) Verificacion en BD y por las APIs internas
    $ordDesp = Sql "SELECT id || '|' || client_id || '|' || producto || '|' || total || '|' || estado FROM orders ORDER BY id;"
    $payDesp = Sql "SELECT id || '|' || order_id || '|' || monto || '|' || estado FROM payments ORDER BY id;"
    Write-Host "BD despues orders:   $ordDesp"
    Write-Host "BD despues payments: $payDesp"
    $o = GetInterno "orders-service" "/api/orders/$orderId" "$RunId-P27B"
    $p = GetInterno "payments-service" "/api/payments/order/$orderId" "$RunId-P27B"
    # @() envuelve todo el if: en PS 5.1 un arreglo de 1 elemento devuelto por if se desenrolla (INC-06).
    $pagos = @(if ($p.Json) { $p.Json.payments })
    $okB = ($listo -and $ordDesp -eq $ordAntes -and $payDesp -eq $payAntes -and $ordDesp -ne "" -and
            $o.Code -eq 200 -and $o.Json.order.estado -eq "PAGADO" -and $p.Code -eq 200 -and $pagos.Count -eq 1 -and $pagos[0].monto -eq 3500)
    Check "P27B" "Tras el reinicio la orden y el pago siguen en BD (iguales a antes) y en las APIs de orders/payments" $okB "(orders HTTP $($o.Code) estado=$($o.Json.order.estado), payments HTTP $($p.Code) pagos=$($pagos.Count) | CID=$RunId-P27B)"

    # 5) Visible con el token del cliente (GraphQL agrega clients + orders)
    $q = @{ query = 'query { perfilCliente(clientId: "cliente_1") { id pedidos { id producto total estado } } }' } | ConvertTo-Json
    $g = Llamar "POST" $GQL @{ "Authorization" = "Bearer $token"; "X-Correlation-ID" = "$RunId-P27C" } $q
    $ped = @(if ($g.Json -and $g.Json.data) { $g.Json.data.perfilCliente.pedidos | Where-Object { $_.id -eq $orderId } })
    $okC = ($g.Code -eq 200 -and $ped.Count -eq 1 -and $ped[0].estado -eq "PAGADO" -and $ped[0].total -eq 3500)
    Check "P27C" "Tras el reinicio el cliente ve su pedido con su token (GraphQL)" $okC "(HTTP $($g.Code), pedidos con id=${orderId}: $($ped.Count) | CID=$RunId-P27C)"
}
catch { Check "P27" "Ejecucion interrumpida" $false "($($_.Exception.Message) | CID=$RunId-P27)" }
finally {
    docker compose start @servicios | Out-Null
    for ($i = 1; $i -le 30; $i++) {
        & ".\scripts\reset_db.ps1" | Out-Null
        if ($LASTEXITCODE -eq 0) { break }
        Start-Sleep -Seconds 2
    }
    Write-Host "Entorno restaurado con reset_db.ps1."
}

Write-Host "`n=== RESUMEN P27 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
