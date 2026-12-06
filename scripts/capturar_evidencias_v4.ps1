# Captura de evidencias de v4: P01-P13 y P22-P29. Uso (desde la raiz del repo, con el sistema ya reconstruido
# desde el tag con docker compose down -v; docker compose up -d --build):
#   .\scripts\capturar_evidencias_v4.ps1 -Tag v4-sistema -FirstRun 30
# Nueve RUN consecutivos: +0,+1 P01-P11 | +2 P12 | +3,+4 P13 | +5,+6 P22-P24 | +7,+8 P25 a P29 (una prueba por archivo).
# Guarda en evidencias\v4\ por cada prueba: salida, logs filtrados por Correlation ID y, en P01-P11, persistencia.
# Ademas: ENTORNO_*.txt, resumen_corridas_*.csv y cids_*.csv (cada CID con su numero de lineas de log).
# Cada prueba corre en un powershell hijo para capturar tambien stderr y el codigo de salida (P29 falla con throw,
# sin imprimir [FAIL]). Si una prueba falla, guarda su evidencia tal cual y SE DETIENE: no ejecuta las siguientes.
# No sobrescribe evidencias: si ya existe alguna del rango de RUN, se detiene sin escribir nada.
param(
    [string]$Tag = "v4-sistema",
    [int]$FirstRun = 30,
    [string]$OutDir = ".\evidencias\v4"
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$Utf8SinBom = New-Object System.Text.UTF8Encoding $false

function Rn($i) { return ("RUN{0:D2}" -f ($FirstRun + $i)) }
$plan = @(
    @{ Run = (Rn 0); Prueba = "P01-P11"; Script = "test_integracion.ps1"; Persistencia = $true },
    @{ Run = (Rn 1); Prueba = "P01-P11"; Script = "test_integracion.ps1"; Persistencia = $true },
    @{ Run = (Rn 2); Prueba = "P12";     Script = "test_fallo_recuperacion.ps1" },
    @{ Run = (Rn 3); Prueba = "P13";     Script = "test_pago_caido_recuperacion.ps1" },
    @{ Run = (Rn 4); Prueba = "P13";     Script = "test_pago_caido_recuperacion.ps1" },
    @{ Run = (Rn 5); Prueba = "P22-P24"; Script = "test_v3_identidad_vault.ps1" },
    @{ Run = (Rn 6); Prueba = "P22-P24"; Script = "test_v3_identidad_vault.ps1" }
)
foreach ($i in 7, 8) {
    $plan += @{ Run = (Rn $i); Prueba = "P25"; Script = "test_precio_manipulado.ps1" }
    $plan += @{ Run = (Rn $i); Prueba = "P26"; Script = "test_cantidad_invalida.ps1" }
    $plan += @{ Run = (Rn $i); Prueba = "P27"; Script = "test_reinicio_persistencia.ps1" }
    $plan += @{ Run = (Rn $i); Prueba = "P28"; Script = "test_pago_409.ps1" }
    $plan += @{ Run = (Rn $i); Prueba = "P29"; Script = "test_integridad_pagos_P29.ps1" }
}
$rango = "$($plan[0].Run)-$($plan[-1].Run)"

function EscribirArchivo($ruta, $texto) { [System.IO.File]::WriteAllText((Join-Path (Get-Location) $ruta), $texto, $Utf8SinBom) }

function Sanitizar($texto) {
    $t = $texto -replace "token-[a-zA-Z0-9\-]+", "[TOKEN_OCULTO]"
    $t = $t -replace "gateway-api-secret-[0-9]+", "[SECRETO_OCULTO]"
    $pares = @()
    foreach ($line in Get-Content ".\.env") {
        if ($line -match "^(INTERNAL_SECRET|AUTH_PASSWORD_PEPPER|VAULT_TOKEN|DB_PASSWORD)=(.+)$") {
            $pares += [pscustomobject]@{ K = $Matches[1]; V = $Matches[2].Trim() }
        }
    }
    foreach ($p in ($pares | Sort-Object { $_.V.Length } -Descending)) {
        if ($p.V.Length -ge 4) { $t = $t.Replace($p.V, "[$($p.K)_OCULTO]") }
    }
    return $t
}

function Responde($url) {
    try { Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 5 | Out-Null; return $true }
    catch { return ($null -ne $_.Exception.Response) }
}

# ---------- Comprobaciones previas: si fallan NO se genera evidencia ----------
if (-not (Test-Path ".\.env")) { Write-Host "ERROR: falta .env; no se podrian ocultar los secretos." -ForegroundColor Red; exit 1 }
$commit = (git rev-parse --short "${Tag}^{commit}" 2>$null)
if (-not $commit) { Write-Host "ERROR: el tag '$Tag' no existe." -ForegroundColor Red; exit 1 }
$commitLargo = (git rev-parse "${Tag}^{commit}")
$dif = git diff --stat $Tag -- . ":(exclude)evidencias" ":(exclude)tests" ":(exclude)scripts" ":(exclude)*.md" | Out-String
if ($dif.Trim().Length -gt 0) {
    Write-Host "ERROR: el codigo actual difiere del tag $Tag. Evidencia NO generada:`n$dif" -ForegroundColor Red
    exit 1
}
foreach ($url in @("http://localhost:8000/api/inventory/productos", "http://localhost:8002/graphql")) {
    if (-not (Responde $url)) { Write-Host "ERROR: $url no responde. Levanta el sistema y reintenta." -ForegroundColor Red; exit 1 }
}
foreach ($p in $plan) {
    if (Get-ChildItem ".\evidencias" -Recurse -Filter "$($p.Run)_*" -ErrorAction SilentlyContinue) {
        Write-Host "ERROR: ya existen evidencias de $($p.Run). No se sobrescribe; usa otro -FirstRun." -ForegroundColor Red
        exit 1
    }
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# ---------- Entorno ----------
$entorno = "Tag: $Tag`nCommit: $commitLargo`nHEAD: $(git rev-parse HEAD)`nFecha: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')`n`n=== git diff --stat $Tag (codigo) ===`n(vacio = codigo identico al tag)`n$dif`n=== git status --short ===`n" +
           (git status --short | Out-String) + "`n=== docker compose images ===`n" + (docker compose images | Out-String) + "`n=== docker compose ps -a ===`n" + (docker compose ps -a | Out-String)
EscribirArchivo "$OutDir\ENTORNO_$rango.txt" (Sanitizar $entorno)

function VerificarPersistencia($runTag) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
    $bd = docker compose exec -T postgres-db psql -U $db -d aroma_db -c "SELECT * FROM inventory ORDER BY producto; SELECT id, client_id, producto, cantidad, total, estado FROM orders ORDER BY id; SELECT id, order_id, monto, estado, proveedor FROM payments ORDER BY id;" | Out-String
    return "Tag: $Tag ($commit)`nEjecucion: $runTag`nVerificado: $ts`n`n=== PostgreSQL (aroma_db) ===`n$bd"
}

$resumen = @("RunId,Prueba,Inicio,Fin,Aprobadas,Falladas,CodigoSalida")
$cids = @("RunId,Prueba,CID,LineasDeLog")
$fallo = $null
foreach ($p in $plan) {
    $run = $p.Run
    $base = "$OutDir\$($run)_$($p.Prueba)"
    # P01-P11 y P22-P24 son los unicos RUN con varias pruebas en un script: se filtra por el RUN completo.
    $filtro = if ($p.Prueba -match "-") { "$run-" } else { "$run-$($p.Prueba)" }
    Write-Host "Ejecutando $run $($p.Prueba) ($($p.Script)) sobre $Tag ($commit)..." -ForegroundColor Cyan
    $desde = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    $ini = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $salida = cmd /c "powershell -NoProfile -File .\tests\$($p.Script) -RunId $run 2>&1" | Out-String
    $codigo = $LASTEXITCODE
    $fin = Get-Date -Format "yyyy-MM-dd HH:mm:ss K"
    $ok = ([regex]::Matches($salida, "\[PASS\]")).Count
    $ko = ([regex]::Matches($salida, "\[FAIL\]")).Count
    if ($codigo -ne 0 -and $ko -eq 0) { $ko = 1 }
    EscribirArchivo "$($base)_salida.txt" (Sanitizar "Tag: $Tag ($commit)`nEjecucion: $run ($($p.Prueba), $($p.Script))`nInicio: $ini`nFin:    $fin`nCodigo de salida: $codigo`n`n$salida")

    $lineas = @(docker compose logs --no-color --since $desde api-gateway auth-service inventory-service clients-service orders-service payments-service graphql-gateway 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Contains($filtro) })
    EscribirArchivo "$($base)_logs.txt" (Sanitizar "Tag: $Tag ($commit)`nEjecucion: $run ($($p.Prueba))`nLogs filtrados por correlation ID '$filtro' desde $desde`n`n$($lineas -join "`n")`n")

    # CID = los declarados en la salida (CID=...) mas los que aparecen como [CID] en los logs
    $vistos = @([regex]::Matches($salida, "CID=($run-[A-Za-z0-9\-]+)") | ForEach-Object { $_.Groups[1].Value })
    $vistos += @([regex]::Matches(($lineas -join "`n"), "\[($run-[A-Za-z0-9\-]+)\]") | ForEach-Object { $_.Groups[1].Value })
    foreach ($c in ($vistos | Sort-Object -Unique)) {
        $n = @($lineas | Where-Object { $_.Contains("[$c]") }).Count
        $cids += "$run,$($p.Prueba),$c,$n"
    }
    if ($p.Persistencia) { EscribirArchivo "$($base)_persistencia.txt" (Sanitizar (VerificarPersistencia $run)) }
    $resumen += "$run,$($p.Prueba),$ini,$fin,$ok,$ko,$codigo"
    # Se reescriben tras cada prueba para que existan aunque la captura se detenga
    EscribirArchivo "$OutDir\resumen_corridas_$rango.csv" (($resumen -join "`n") + "`n")
    EscribirArchivo "$OutDir\cids_$rango.csv" (($cids -join "`n") + "`n")
    Write-Host "  -> $ok aprobadas / $ko falladas (codigo $codigo)"
    if ($ko -gt 0 -or $ok -eq 0) { $fallo = "$run $($p.Prueba)"; break }
    Start-Sleep -Seconds 2
}

$resumen | ForEach-Object { Write-Host $_ }
if ($fallo) {
    Write-Host "`nDETENIDO: fallo $fallo. Evidencia guardada; las pruebas siguientes NO se ejecutaron." -ForegroundColor Red
    exit 1
}
Write-Host "`nEvidencias en $OutDir para $Tag ($commit). NO subas .env." -ForegroundColor Green
