# P28 - Idempotencia de payments-service con llamada directa (sin pasar por el gateway).
# payments-service no esta publicado en el host, por eso se llama con `docker compose exec` desde su propio
# contenedor a 127.0.0.1:9001. El secreto interno es INTERNAL_SECRET de .env, que compose entrega al contenedor
# como variable de entorno; python lo lee de ahi: no pasa por este script ni se imprime.
# Comportamiento esperado (payments-service/main.py de v3-sistema):
#   - primera llamada con una clave nueva: 200, duplicado=false, 1 fila;
#   - misma clave y mismos datos: 200, duplicado=true, mismo id de pago, sigue 1 fila;
#   - misma clave con order_id distinto o monto distinto: 409, sin fila nueva ni cambios en la existente.
# Independiente: resetea la BD al inicio (verifica precondicion) y al final.
param([string]$RunId = "RUN20")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$ErrorActionPreference = "Stop"

$script:passed = 0
$script:failed = 0

function Check($id, $desc, $ok, $detail = "") {
    if ($ok) { $script:passed++; Write-Host "[PASS] $id - $desc $detail" -ForegroundColor Green }
    else     { $script:failed++; Write-Host "[FAIL] $id - $desc $detail" -ForegroundColor Red }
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

function Filas {
    return Sql "SELECT id || '|' || idempotency_key || '|' || order_id || '|' || client_id || '|' || monto || '|' || estado FROM payments ORDER BY id;"
}

Write-Host "`n=== PRUEBA P28: PAYMENTS IDEMPOTENTE Y 409 CON DATOS DISTINTOS ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null
try {
    $pre = Sql "SELECT COUNT(*) FROM payments;"
    Write-Host "Precondicion (pagos): $pre (esperado 0)"
    if ($pre -ne "0") { throw "Precondicion no cumplida tras reset_db ($pre)" }

    $key = "$RunId-IDEM-P28"

    $r = Pagar 1 3500 $key "$RunId-P28A"
    $payId = if ($r.Json) { $r.Json.payment.id } else { $null }
    $filas1 = Filas
    Write-Host "BD payments (id|clave|order_id|client_id|monto|estado): $filas1"
    Check "P28A" "Primer pago con clave nueva: 200, duplicado=false, 1 fila" ($r.Code -eq 200 -and $r.Json.duplicado -eq $false -and (Sql "SELECT COUNT(*) FROM payments;") -eq "1") "(HTTP $($r.Code), pago #$payId | CID=$RunId-P28A)"

    $r = Pagar 1 3500 $key "$RunId-P28B"
    $n = Sql "SELECT COUNT(*) FROM payments;"
    Check "P28B" "Misma clave y mismos datos: 200 idempotente (duplicado=true, mismo id), sin fila nueva" ($r.Code -eq 200 -and $r.Json.duplicado -eq $true -and $r.Json.payment.id -eq $payId -and $n -eq "1") "(HTTP $($r.Code), duplicado=$($r.Json.duplicado), id=$($r.Json.payment.id), filas=$n | CID=$RunId-P28B)"

    $r = Pagar 2 3500 $key "$RunId-P28C"
    $n = Sql "SELECT COUNT(*) FROM payments;"
    $filas = Filas
    Check "P28C" "Misma clave con order_id distinto (2): 409, sin fila nueva ni cambios" ($r.Code -eq 409 -and $n -eq "1" -and $filas -eq $filas1) "(HTTP $($r.Code), filas=$n | CID=$RunId-P28C)"

    $r = Pagar 1 1 $key "$RunId-P28D"
    $n = Sql "SELECT COUNT(*) FROM payments;"
    $filas = Filas
    Write-Host "BD payments al final: $filas"
    Check "P28D" "Misma clave con monto distinto (1): 409, sin fila nueva y monto sigue en 3500" ($r.Code -eq 409 -and $n -eq "1" -and $filas -eq $filas1) "(HTTP $($r.Code), filas=$n | CID=$RunId-P28D)"
}
catch { Check "P28" "Ejecucion interrumpida" $false "($($_.Exception.Message) | CID=$RunId-P28)" }
finally {
    & ".\scripts\reset_db.ps1" | Out-Null
    Write-Host "Entorno restaurado con reset_db.ps1."
}

Write-Host "`n=== RESUMEN P28 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
