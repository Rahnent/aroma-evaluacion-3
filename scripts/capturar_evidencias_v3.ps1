# Captura de evidencias sobre un tag. Uso (desde la raiz del repo, con el sistema ya reconstruido desde ese tag):
#   .\scripts\capturar_evidencias_v3.ps1 -Tag v3-sistema -FirstRun 11
# No sobrescribe evidencias: si ya existe alguna del rango de RUN, se detiene.
param(
    [string]$Tag = "v3-sistema",
    [int]$FirstRun = 11,
    [string]$OutDir = ".\evidencias\v3",
    [switch]$IgnorarDiferenciasDeCodigo
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$Utf8SinBom = New-Object System.Text.UTF8Encoding $false

function Rn($i) { return ("RUN{0:D2}" -f ($FirstRun + $i)) }
# Plan: +0,+1 suite P01-P11 | +2 P12 | +3,+4 P13 | +5,+6 P22-P24
$plan = @(
    @{ Run = (Rn 0); Prueba = "P01-P11"; Script = "test_integracion.ps1";            Persistencia = $true  },
    @{ Run = (Rn 1); Prueba = "P01-P11"; Script = "test_integracion.ps1";            Persistencia = $true  },
    @{ Run = (Rn 2); Prueba = "P12";     Script = "test_fallo_recuperacion.ps1";     Persistencia = $false },
    @{ Run = (Rn 3); Prueba = "P13";     Script = "test_pago_caido_recuperacion.ps1"; Persistencia = $false },
    @{ Run = (Rn 4); Prueba = "P13";     Script = "test_pago_caido_recuperacion.ps1"; Persistencia = $false },
    @{ Run = (Rn 5); Prueba = "P22-P24"; Script = "test_v3_identidad_vault.ps1";    Persistencia = $false },
    @{ Run = (Rn 6); Prueba = "P22-P24"; Script = "test_v3_identidad_vault.ps1";    Persistencia = $false }
)

function EscribirArchivo($ruta, $texto) { [System.IO.File]::WriteAllText((Join-Path (Get-Location) $ruta), $texto, $Utf8SinBom) }

function Sanitizar($texto) {
    $t = $texto -replace "token-[a-zA-Z0-9\-]+", "[TOKEN_OCULTO]"
    $t = $t -replace "gateway-api-secret-[0-9]+", "[SECRETO_OCULTO]"
    if (Test-Path ".\.env") {
        $pares = @()
        foreach ($line in Get-Content ".\.env") {
            if ($line -match "^(INTERNAL_SECRET|AUTH_PASSWORD_PEPPER|VAULT_TOKEN|DB_PASSWORD)=(.+)$") {
                $pares += [pscustomobject]@{ K = $Matches[1]; V = $Matches[2].Trim() }
            }
        }
        foreach ($p in ($pares | Sort-Object { $_.V.Length } -Descending)) {
            if ($p.V.Length -ge 4) { $t = $t.Replace($p.V, "[$($p.K)_OCULTO]") }
        }
    }
    return $t
}

function Responde($url) {
    try { Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 5 | Out-Null; return $true }
    catch { return ($null -ne $_.Exception.Response) }
}

# ---------- Comprobaciones previas: si fallan NO se genera evidencia (leccion de INC-01) ----------
$commit = (git rev-parse --short "${Tag}^{commit}" 2>$null)
if (-not $commit) { Write-Host "ERROR: el tag '$Tag' no existe." -ForegroundColor Red; exit 1 }
$commitLargo = (git rev-parse "${Tag}^{commit}")

$dif = git diff --stat $Tag -- . ":(exclude)evidencias" ":(exclude)tests" ":(exclude)scripts" ":(exclude)*.md" | Out-String
if ($dif.Trim().Length -gt 0 -and -not $IgnorarDiferenciasDeCodigo) {
    Write-Host "ERROR: el codigo actual difiere del tag $Tag. Evidencia NO generada:`n$dif" -ForegroundColor Red
    exit 1
}
foreach ($url in @("http://localhost:8000/api/inventory/productos", "http://localhost:8002/graphql")) {
    if (-not (Responde $url)) { Write-Host "ERROR: $url no responde. Levanta el sistema (docker compose up -d --build) y reintenta." -ForegroundColor Red; exit 1 }
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
foreach ($p in $plan) {
    if (Get-ChildItem $OutDir -Filter "$($p.Run)_*" -ErrorAction SilentlyContinue) {
        Write-Host "ERROR: ya existen evidencias de $($p.Run) en $OutDir. No se sobrescribe; usa otro -FirstRun." -ForegroundColor Red
        exit 1
    }
}

# ---------- Entorno ----------
$entorno = "Tag: $Tag`nCommit: $commitLargo`nFecha: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')`n`n=== git diff --stat $Tag (codigo) ===`n(vacio = codigo identico al tag)`n$dif`n=== docker compose images ===`n" +
           (docker compose images | Out-String) + "`n=== docker compose ps ===`n" + (docker compose ps | Out-String)
EscribirArchivo "$OutDir\ENTORNO_$($plan[0].Run)-$($plan[-1].Run).txt" (Sanitizar $entorno)

function VerificarPersistencia($runTag) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
    $pyOrd = "import os, urllib.request; req = urllib.request.Request('http://127.0.0.1:9001/api/orders/1', headers={'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '$runTag-VERIFY-ORD'}); print(urllib.request.urlopen(req, timeout=4).read().decode())"
    $pyPay = "import os, urllib.request; req = urllib.request.Request('http://127.0.0.1:9001/api/payments/order/1', headers={'X-Gateway-Secret': os.environ['INTERNAL_SECRET'], 'X-Correlation-ID': '$runTag-VERIFY-PAY'}); print(urllib.request.urlopen(req, timeout=4).read().decode())"
    $apiOrd = docker compose exec -T orders-service python -c $pyOrd | Out-String
    $apiPay = docker compose exec -T payments-service python -c $pyPay | Out-String
    $bd = docker compose exec -T postgres-db psql -U $db -d aroma_db -c "SELECT * FROM inventory ORDER BY producto; SELECT id, client_id, producto, cantidad, total, estado FROM orders ORDER BY id; SELECT id, order_id, monto, estado, proveedor FROM payments ORDER BY id;" | Out-String
    return "Tag: $Tag ($commit)`nEjecucion: $runTag`nVerificado: $ts`n`n=== GET /api/orders/1 (red privada) ===`n$apiOrd`n=== GET /api/payments/order/1 (red privada) ===`n$apiPay`n=== PostgreSQL (aroma_db) ===`n$bd"
}

$resumen = @("RunId,Prueba,Inicio,Fin,Aprobadas,Falladas")
foreach ($p in $plan) {
    $run = $p.Run
    Write-Host "Ejecutando $run ($($p.Prueba)) sobre $Tag ($commit)..." -ForegroundColor Cyan
    $desde = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    $ini = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $salida = & ".\tests\$($p.Script)" -RunId $run 6>&1 | Out-String
    $fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $ok = ([regex]::Matches($salida, "\[PASS\]")).Count
    $ko = ([regex]::Matches($salida, "\[FAIL\]")).Count
    Write-Host "  -> $ok aprobadas / $ko falladas" -ForegroundColor $(if ($ko -eq 0 -and $ok -gt 0) { "Green" } else { "Red" })
    EscribirArchivo "$OutDir\$($run)_$($p.Prueba)_salida.txt" (Sanitizar "Tag: $Tag ($commit)`nEjecucion: $run`nInicio: $ini`nFin:    $fin`n`n$salida")

    $logs = docker compose logs --since $desde api-gateway auth-service inventory-service clients-service orders-service payments-service graphql-gateway 2>&1 | Select-String $run | ForEach-Object { $_.Line } | Out-String
    EscribirArchivo "$OutDir\$($run)_$($p.Prueba)_logs.txt" (Sanitizar "Tag: $Tag ($commit)`nEjecucion: $run`nLogs filtrados por correlation ID '$run' desde $desde`n`n$logs")
    if ($p.Persistencia) {
        EscribirArchivo "$OutDir\$($run)_$($p.Prueba)_persistencia.txt" (Sanitizar (VerificarPersistencia $run))
    }
    $resumen += "$run,$($p.Prueba),$ini,$fin,$ok,$ko"
    Start-Sleep -Seconds 2
}
EscribirArchivo "$OutDir\resumen_corridas_$($plan[0].Run)-$($plan[-1].Run).csv" ($resumen -join "`n")
Write-Host "`nEvidencias en $OutDir para $Tag ($commit). Revisa resumen_corridas_*.csv y NO subas .env." -ForegroundColor Green
$resumen | ForEach-Object { Write-Host $_ }
