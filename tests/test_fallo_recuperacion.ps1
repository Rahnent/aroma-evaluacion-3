[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$GW = "http://localhost:8000/api"
$GQL = "http://localhost:8002/graphql"

Write-Host "`n=== PRUEBA P12: FALLO CONTROLADO Y RECUPERACION (orders-service) ===" -ForegroundColor Cyan

$loginBody = @{ email="camila@aroma.cl"; password="123456" } | ConvertTo-Json
$token = (Invoke-RestMethod "$GW/auth/login" -Method Post -ContentType "application/json" -Body $loginBody -Headers @{"X-Correlation-ID"="RUN03-P12-LOGIN"}).token

Write-Host "1) Deteniendo contenedor orders-service..." -ForegroundColor Yellow
docker compose stop orders-service | Out-Null
Start-Sleep -Seconds 2

$q = @{ query = 'query { perfilCliente(clientId: "cliente_1") { id nombre pedidos { id } } }' } | ConvertTo-Json
$gqlRes = Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="RUN03-P12-FALLO-GQL"}
if ($null -ne $gqlRes.errors -and $null -eq $gqlRes.data) {
    Write-Host "[PASS] P12A - GraphQL rechazo correctamente ante caida de orders-service: $($gqlRes.errors[0].message) (CID=RUN03-P12-FALLO-GQL)" -ForegroundColor Green
} else {
    Write-Host "[FAIL] P12A - GraphQL devolvio datos incompletos sin error." -ForegroundColor Red
}

try {
    $buyBody = @{ producto="latte"; cantidad=1 } | ConvertTo-Json
    Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $buyBody -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="RUN03-P12-FALLO-BUY"; "X-Idempotency-Key"="RUN03-IDEM-P12-FALLO"} | Out-Null
    Write-Host "[FAIL] P12B - La compra no fallo estando orders-service caido." -ForegroundColor Red
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    if ($code -eq 503) {
        Write-Host "[PASS] P12B - API Gateway devolvio 503 Service Unavailable controlado con X-Idempotency-Key (CID=RUN03-P12-FALLO-BUY)." -ForegroundColor Green
    } else {
        Write-Host "[FAIL] P12B - Codigo inesperado: HTTP $code" -ForegroundColor Red
    }
}

Write-Host "2) Reiniciando contenedor orders-service..." -ForegroundColor Yellow
docker compose start orders-service | Out-Null
Start-Sleep -Seconds 3

$gqlRec = Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="RUN03-P12-RECUP"}
if ($null -eq $gqlRec.errors -and $gqlRec.data.perfilCliente.id -eq "cliente_1") {
    Write-Host "[PASS] P12C - Recuperacion exitosa en GraphQL tras levantar orders-service (CID=RUN03-P12-RECUP)." -ForegroundColor Green
} else {
    Write-Host "[FAIL] P12C - No se recupero correctamente." -ForegroundColor Red
}
