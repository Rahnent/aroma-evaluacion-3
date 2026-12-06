# Captura de evidencias de P25-P28 en un solo RunId. Uso (desde la raiz del repo, con el sistema levantado
# desde el tag):
#   .\scripts\capturar_evidencias_p25_p28.ps1 -Tag v3-sistema -RunId RUN20
# Ejecuta cada prueba una vez y guarda en evidencias\v3\ <RunId>_<Pxx>_salida.txt y <RunId>_<Pxx>_logs.txt
# (logs filtrados por el Correlation ID <RunId>-<Pxx>), un ENTORNO_<RunId>.txt y resumen_corridas_<RunId>.csv.
# Oculta tokens y los valores de INTERNAL_SECRET, AUTH_PASSWORD_PEPPER, VAULT_TOKEN y DB_PASSWORD.
# No sobrescribe evidencias: si ya existe alguna de ese RunId, se detiene.
param(
    [string]$Tag = "v3-sistema",
    [string]$RunId = "RUN20",
    [string]$OutDir = ".\evidencias\v3"
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$Utf8SinBom = New-Object System.Text.UTF8Encoding $false

$plan = @(
    @{ Prueba = "P25"; Script = "test_precio_manipulado.ps1" },
    @{ Prueba = "P26"; Script = "test_cantidad_invalida.ps1" },
    @{ Prueba = "P27"; Script = "test_reinicio_persistencia.ps1" },
    @{ Prueba = "P28"; Script = "test_pago_409.ps1" }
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

# ---------- Comprobaciones previas: si fallan NO se genera evidencia ----------
$commit = (git rev-parse --short "${Tag}^{commit}" 2>$null)
if (-not $commit) { Write-Host "ERROR: el tag '$Tag' no existe." -ForegroundColor Red; exit 1 }
$commitLargo = (git rev-parse "${Tag}^{commit}")

$dif = git diff --stat $Tag -- . ":(exclude)evidencias" ":(exclude)tests" ":(exclude)scripts" ":(exclude)*.md" | Out-String
if ($dif.Trim().Length -gt 0) {
    Write-Host "ERROR: el codigo actual difiere del tag $Tag. Evidencia NO generada:`n$dif" -ForegroundColor Red
    exit 1
}
foreach ($url in @("http://localhost:8000/api/inventory/productos", "http://localhost:8002/graphql")) {
    if (-not (Responde $url)) { Write-Host "ERROR: $url no responde. Levanta el sistema (docker compose up -d) y reintenta." -ForegroundColor Red; exit 1 }
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
if (Get-ChildItem $OutDir -Filter "${RunId}_*" -ErrorAction SilentlyContinue) {
    Write-Host "ERROR: ya existen evidencias de $RunId en $OutDir. No se sobrescribe; usa otro -RunId." -ForegroundColor Red
    exit 1
}

# ---------- Entorno ----------
$entorno = "Tag: $Tag`nCommit: $commitLargo`nHEAD: $(git rev-parse HEAD)`nFecha: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')`n`n=== git diff --stat $Tag (codigo) ===`n(vacio = codigo identico al tag)`n$dif`n=== docker compose images ===`n" +
           (docker compose images | Out-String) + "`n=== docker compose ps ===`n" + (docker compose ps | Out-String)
EscribirArchivo "$OutDir\ENTORNO_$RunId.txt" (Sanitizar $entorno)

$iniTotal = $null
$okTotal = 0
$koTotal = 0
foreach ($p in $plan) {
    $cid = "$RunId-$($p.Prueba)"
    Write-Host "Ejecutando $cid ($($p.Script)) sobre $Tag ($commit)..." -ForegroundColor Cyan
    $desde = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    $ini = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    if (-not $iniTotal) { $iniTotal = $ini }
    $salida = & ".\tests\$($p.Script)" -RunId $RunId 6>&1 | Out-String
    $fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $ok = ([regex]::Matches($salida, "\[PASS\]")).Count
    $ko = ([regex]::Matches($salida, "\[FAIL\]")).Count
    $okTotal += $ok
    $koTotal += $ko
    Write-Host "  -> $ok aprobadas / $ko falladas" -ForegroundColor $(if ($ko -eq 0 -and $ok -gt 0) { "Green" } else { "Red" })
    EscribirArchivo "$OutDir\$($RunId)_$($p.Prueba)_salida.txt" (Sanitizar "Tag: $Tag ($commit)`nEjecucion: $RunId ($($p.Prueba), $($p.Script))`nInicio: $ini`nFin:    $fin`n`n$salida")

    $logs = docker compose logs --since $desde api-gateway auth-service inventory-service clients-service orders-service payments-service graphql-gateway 2>&1 | Select-String $cid | ForEach-Object { $_.Line } | Out-String
    EscribirArchivo "$OutDir\$($RunId)_$($p.Prueba)_logs.txt" (Sanitizar "Tag: $Tag ($commit)`nEjecucion: $RunId ($($p.Prueba))`nLogs filtrados por correlation ID '$cid' desde $desde`n`n$logs")
    Start-Sleep -Seconds 2
}
$finTotal = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
$resumen = @("RunId,Prueba,Inicio,Fin,Aprobadas,Falladas", "$RunId,P25-P28,$iniTotal,$finTotal,$okTotal,$koTotal")
EscribirArchivo "$OutDir\resumen_corridas_$RunId.csv" ($resumen -join "`n")
Write-Host "`nEvidencias en $OutDir para $Tag ($commit). NO subas .env." -ForegroundColor Green
$resumen | ForEach-Object { Write-Host $_ }
