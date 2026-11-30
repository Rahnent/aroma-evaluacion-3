param([string]$RunId = "RUN04")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$GW = "http://localhost:8000/api"
$db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
$idemKey = "${RunId}-IDEM-P13"

Write-Host "`n=== PRUEBA P13: PAGO CAIDO Y RECUPERACION IDEMPOTENTE ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null

$loginBody = @{ email="camila@aroma.cl"; password="123456" } | ConvertTo-Json
$token = (Invoke-RestMethod "$GW/auth/login" -Method Post -ContentType "application/json" -Body $loginBody -Headers @{"X-Correlation-ID"="${RunId}-P13-LOGIN"}).token

try {
    Write-Host "1) Deteniendo payments-service..." -ForegroundColor Yellow
    docker compose stop payments-service | Out-Null
    Start-Sleep -Seconds 2

    $buyBody = @{ producto="latte"; cantidad=1 } | ConvertTo-Json
    $httpCode = $null
    try {
        Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $buyBody -Headers @{
            "Authorization"="Bearer $token"
            "X-Correlation-ID"="${RunId}-P13A"
            "X-Idempotency-Key"=$idemKey
        } | Out-Null
    } catch {
        $httpCode = $_.Exception.Response.StatusCode.value__
    }

    $pyOrd = "import os, urllib.request; req = urllib.request.Request('http://127.0.0.1:9001/api/orders/1', headers={'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '${RunId}-P13A-VERIFY'}); print(urllib.request.urlopen(req, timeout=4).read().decode())"
    $ordA = (docker compose exec -T orders-service python -c $pyOrd | ConvertFrom-Json).order
    $stockA = (docker compose exec -T postgres-db psql -U $db -d aroma_db -t -A -c "SELECT stock FROM inventory WHERE producto='latte';").Trim()

    if ($httpCode -eq 503 -and $ordA.estado -eq "PENDIENTE" -and $stockA -eq "14") {
        Write-Host "[PASS] P13A - HTTP 503 controlado, Order #$($ordA.id) estado=$($ordA.estado), stock latte=$stockA (CID=${RunId}-P13A)" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] P13A - HTTP=$httpCode, estado=$($ordA.estado), stock=$stockA (CID=${RunId}-P13A)" -ForegroundColor Red
    }

    Write-Host "2) Reiniciando payments-service y reintentando con la MISMA clave ($idemKey)..." -ForegroundColor Yellow
    docker compose start payments-service | Out-Null
    Start-Sleep -Seconds 3

    $resB = Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $buyBody -Headers @{
        "Authorization"="Bearer $token"
        "X-Correlation-ID"="${RunId}-P13B"
        "X-Idempotency-Key"=$idemKey
    }

    $stockB = (docker compose exec -T postgres-db psql -U $db -d aroma_db -t -A -c "SELECT stock FROM inventory WHERE producto='latte';").Trim()
    $cntOrd = (docker compose exec -T postgres-db psql -U $db -d aroma_db -t -A -c "SELECT COUNT(*) FROM orders;").Trim()
    $cntPay = (docker compose exec -T postgres-db psql -U $db -d aroma_db -t -A -c "SELECT COUNT(*) FROM payments;").Trim()

    if ($resB.order.estado -eq "PAGADO" -and $resB.reanudado -eq $true -and $stockB -eq "14" -and $cntOrd -eq "1" -and $cntPay -eq "1") {
        Write-Host "[PASS] P13B - Reanudado=$($resB.reanudado), Order #$($resB.order.id) estado=$($resB.order.estado), stock latte=$stockB, ordenes=$cntOrd, pagos=$cntPay (CID=${RunId}-P13B)" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] P13B - estado=$($resB.order.estado), reanudado=$($resB.reanudado), stock=$stockB, ordenes=$cntOrd, pagos=$cntPay" -ForegroundColor Red
    }
} finally {
    docker compose start payments-service | Out-Null
}
