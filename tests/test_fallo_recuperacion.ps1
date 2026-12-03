param([string]$RunId = "RUN03")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

$GW = "http://localhost:8000/api"
$GQL = "http://localhost:8002/graphql"
$script:passed = 0
$script:failed = 0

function Check($id, $desc, $ok, $detail = "") {
    if ($ok) { $script:passed++; Write-Host "[PASS] $id - $desc $detail" -ForegroundColor Green }
    else     { $script:failed++; Write-Host "[FAIL] $id - $desc $detail" -ForegroundColor Red }
}

Write-Host "`n=== PRUEBA P12: FALLO CONTROLADO Y RECUPERACION (orders-service) ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null

$loginBody = @{ email="camila@aroma.cl"; password="123456" } | ConvertTo-Json
$token = (Invoke-RestMethod "$GW/auth/login" -Method Post -ContentType "application/json" -Body $loginBody -Headers @{"X-Correlation-ID"="$RunId-P12-LOGIN"}).token
$q = @{ query = 'query { perfilCliente(clientId: "cliente_1") { id nombre pedidos { id } } }' } | ConvertTo-Json

try {
    Write-Host "1) Deteniendo contenedor orders-service..." -ForegroundColor Yellow
    docker compose stop orders-service | Out-Null
    Start-Sleep -Seconds 2

    # P12A: GraphQL debe responder con error controlado, no con datos incompletos
    $gqlOk = $false; $msg = ""
    try {
        $gqlRes = Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="$RunId-P12-FALLO-GQL"}
        if ($null -ne $gqlRes.errors -and $null -eq $gqlRes.data) { $gqlOk = $true; $msg = $gqlRes.errors[0].message }
    } catch { $gqlOk = $true; $msg = "HTTP " + $_.Exception.Response.StatusCode.value__ }
    Check "P12A" "GraphQL rechazo correctamente ante caida de orders-service: $msg" $gqlOk "(CID=$RunId-P12-FALLO-GQL)"

    # P12B: la compra debe fallar con 503 controlado
    $code = 0
    try {
        $buyBody = @{ producto="latte"; cantidad=1 } | ConvertTo-Json
        Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $buyBody -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="$RunId-P12-FALLO-BUY"; "X-Idempotency-Key"="$RunId-IDEM-P12-FALLO"} | Out-Null
        $code = 200
    } catch { $code = $_.Exception.Response.StatusCode.value__ }
    Check "P12B" "API Gateway devolvio 503 controlado con X-Idempotency-Key estando orders-service caido" ($code -eq 503) "(HTTP $code | CID=$RunId-P12-FALLO-BUY)"
}
finally {
    Write-Host "2) Reiniciando contenedor orders-service..." -ForegroundColor Yellow
    docker compose start orders-service | Out-Null
}

# P12C: recuperacion (se reintenta unos segundos hasta que orders-service responda)
$okRec = $false
for ($i = 1; $i -le 10 -and -not $okRec; $i++) {
    Start-Sleep -Seconds 2
    try {
        $gqlRec = Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="$RunId-P12-RECUP"}
        if ($null -eq $gqlRec.errors -and $gqlRec.data.perfilCliente.id -eq "cliente_1") { $okRec = $true }
    } catch { }
    if (-not $okRec) { Write-Host "   reintento $i, esperando a orders-service..." -ForegroundColor DarkGray }
}
Check "P12C" "Recuperacion exitosa en GraphQL tras levantar orders-service" $okRec "(CID=$RunId-P12-RECUP)"

Write-Host "`n=== RESUMEN P12 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
