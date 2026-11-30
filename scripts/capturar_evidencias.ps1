[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

New-Item -ItemType Directory -Force -Path ".\evidencias" | Out-Null
$commit = (git rev-parse --short v2-sistema 2>$null)
if (-not $commit) { $commit = "SIN-COMMIT" }

function Sanitizar($texto) {
    $t = $texto -replace "token-[a-zA-Z0-9\-]+", "[TOKEN_OCULTO]"
    $t = $t -replace "gateway-api-secret-[0-9]+", "[SECRETO_OCULTO]"
    $t = $t -replace "aroma_pass", "[PASS_OCULTA]"
    if (Test-Path ".\.env") {
        foreach ($line in Get-Content ".\.env") {
            if ($line -match "^(INTERNAL_SECRET|VAULT_TOKEN|DB_PASSWORD)=(.+)$") {
                $val = $Matches[2].Trim()
                if ($val.Length -gt 0) { $t = $t.Replace($val, "[$($Matches[1])_OCULTO]") }
            }
        }
    }
    return $t
}

function VerificarPersistencia($runTag) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
    $pyOrd = "import os, urllib.request; req = urllib.request.Request('http://127.0.0.1:9001/api/orders/1', headers={'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '$runTag-VERIFY-ORD'}); print(urllib.request.urlopen(req, timeout=4).read().decode())"
    $pyPay = "import os, urllib.request; req = urllib.request.Request('http://127.0.0.1:9001/api/payments/order/1', headers={'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '$runTag-VERIFY-PAY'}); print(urllib.request.urlopen(req, timeout=4).read().decode())"
    $apiOrd = docker compose exec -T orders-service python -c $pyOrd | Out-String
    $apiPay = docker compose exec -T payments-service python -c $pyPay | Out-String
    $bd = docker compose exec -T postgres-db psql -U $db -d aroma_db -c "SELECT * FROM inventory ORDER BY producto; SELECT id, client_id, producto, cantidad, total, estado FROM orders ORDER BY id; SELECT id, order_id, monto, estado, proveedor FROM payments ORDER BY id;" | Out-String
    return "Commit: $commit`nEjecucion: $runTag`nVerificado: $ts`n`n=== GET /api/orders/1 (red privada) ===`n$apiOrd`n=== GET /api/payments/order/1 (red privada) ===`n$apiPay`n=== PostgreSQL (aroma_db) ===`n$bd"
}

Write-Host "Ejecutando RUN01 (commit $commit)..." -ForegroundColor Cyan
$ts1 = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$run1 = & ".\tests\test_integracion.ps1" -RunId "RUN01" 6>&1 | Out-String
$ts1Fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
"Commit: $commit`nEjecucion: RUN01`nInicio: $ts1`nFin:    $ts1Fin`n`n" + (Sanitizar $run1) | Set-Content ".\evidencias\E01_RUN01_suite.txt" -Encoding UTF8
(Sanitizar (VerificarPersistencia "RUN01")) | Set-Content ".\evidencias\E05a_verificacion_persistencia_RUN01.txt" -Encoding UTF8

Start-Sleep -Seconds 2

Write-Host "Ejecutando RUN02 (repeticion independiente, commit $commit)..." -ForegroundColor Cyan
$ts2 = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$run2 = & ".\tests\test_integracion.ps1" -RunId "RUN02" 6>&1 | Out-String
$ts2Fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
"Commit: $commit`nEjecucion: RUN02`nInicio: $ts2`nFin:    $ts2Fin`n`n" + (Sanitizar $run2) | Set-Content ".\evidencias\E02_RUN02_suite.txt" -Encoding UTF8
(Sanitizar (VerificarPersistencia "RUN02")) | Set-Content ".\evidencias\E05b_verificacion_persistencia_RUN02.txt" -Encoding UTF8

Start-Sleep -Seconds 2

Write-Host "Ejecutando RUN03-P12 (fallo y recuperacion orders, commit $commit)..." -ForegroundColor Cyan
$ts3 = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$p12 = & ".\tests\test_fallo_recuperacion.ps1" 6>&1 | Out-String
$ts3Fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
"Commit: $commit`nEjecucion: RUN03-P12`nInicio: $ts3`nFin:    $ts3Fin`n`n" + (Sanitizar $p12) | Set-Content ".\evidencias\E03_P12_fallo_recuperacion.txt" -Encoding UTF8

Write-Host "Exportando logs depurados de RUN01-RUN03..." -ForegroundColor Cyan
$ts4 = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$logs = docker compose logs --tail=350 api-gateway auth-service inventory-service clients-service orders-service payments-service graphql-gateway | Out-String
"Commit: $commit`nExportado: $ts4`n`n" + (Sanitizar $logs) | Set-Content ".\evidencias\E04_logs_backend_depurados.txt" -Encoding UTF8

Start-Sleep -Seconds 2

Write-Host "Ejecutando RUN04-P13 (pago caido y recuperacion, commit $commit)..." -ForegroundColor Cyan
$ts5 = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$p13a = & ".\tests\test_pago_caido_recuperacion.ps1" -RunId "RUN04" 6>&1 | Out-String
$ts5Fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
"Commit: $commit`nEjecucion: RUN04-P13`nInicio: $ts5`nFin:    $ts5Fin`n`n" + (Sanitizar $p13a) | Set-Content ".\evidencias\E06_RUN04_P13_pago_caido.txt" -Encoding UTF8
$logsR4 = docker compose logs --tail=600 api-gateway inventory-service orders-service payments-service | Select-String "RUN04" | ForEach-Object { $_.Line } | Out-String
"Commit: $commit`nEjecucion: RUN04-P13`nExportado: $ts5Fin`n`n" + (Sanitizar $logsR4) | Set-Content ".\evidencias\E07_logs_RUN04_P13.txt" -Encoding UTF8

Start-Sleep -Seconds 2

Write-Host "Ejecutando RUN05-P13 (repeticion independiente pago caido, commit $commit)..." -ForegroundColor Cyan
$ts6 = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$p13b = & ".\tests\test_pago_caido_recuperacion.ps1" -RunId "RUN05" 6>&1 | Out-String
$ts6Fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
"Commit: $commit`nEjecucion: RUN05-P13`nInicio: $ts6`nFin:    $ts6Fin`n`n" + (Sanitizar $p13b) | Set-Content ".\evidencias\E06b_RUN05_P13_pago_caido.txt" -Encoding UTF8
$logsR5 = docker compose logs --tail=600 api-gateway inventory-service orders-service payments-service | Select-String "RUN05" | ForEach-Object { $_.Line } | Out-String
"Commit: $commit`nEjecucion: RUN05-P13`nExportado: $ts6Fin`n`n" + (Sanitizar $logsR5) | Set-Content ".\evidencias\E07b_logs_RUN05_P13.txt" -Encoding UTF8

Write-Host "`nEvidencias completas (P01-P13) generadas para commit $commit." -ForegroundColor Green

