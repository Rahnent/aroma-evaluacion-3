# P26 - Cantidad invalida (0 y -1) en la compra.
# Comportamiento esperado (api-gateway/main.py de v3-sistema): tras validar la sesion, el gateway rechaza
# cantidad <= 0 con HTTP 400 ANTES de leer Vault y de llamar a orders/inventory/payments. Se acepta 400 o 422.
# Se verifica que no se crea orden, pago ni movimiento y que el stock no cambia (conteos antes/despues).
# Independiente: resetea la BD al inicio (verifica precondicion) y al final.
param([string]$RunId = "RUN20")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$ErrorActionPreference = "Stop"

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

# ordenes/pagos/movimientos/stock latte,espresso,capuchino
function Estado {
    return Sql "SELECT (SELECT COUNT(*) FROM orders) || '/' || (SELECT COUNT(*) FROM payments) || '/' || (SELECT COUNT(*) FROM inventory_movements) || '/' || (SELECT string_agg(producto || '=' || stock, ',' ORDER BY producto) FROM inventory);"
}

Write-Host "`n=== PRUEBA P26: CANTIDAD INVALIDA (0 y -1) ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null
try {
    $esperado = "0/0/0/capuchino=5,espresso=20,latte=15"
    $antes = Estado
    Write-Host "Estado antes (ordenes/pagos/movimientos/stock): $antes"
    if ($antes -ne $esperado) { throw "Precondicion no cumplida tras reset_db ($antes)" }

    $b = @{ email = "camila@aroma.cl"; password = "123456" } | ConvertTo-Json
    $login = Llamar "POST" "$GW/auth/login" @{ "X-Correlation-ID" = "$RunId-P26-LOGIN" } $b
    $token = if ($login.Json) { $login.Json.token } else { "" }

    $casos = @(
        @{ Id = "P26A"; Cantidad = 0 },
        @{ Id = "P26B"; Cantidad = -1 }
    )
    foreach ($c in $casos) {
        $cid = "$RunId-$($c.Id)"
        $body = @{ producto = "latte"; cantidad = $c.Cantidad } | ConvertTo-Json
        $hdrs = @{ "Authorization" = "Bearer $token"; "X-Correlation-ID" = $cid; "X-Idempotency-Key" = "$RunId-IDEM-$($c.Id)" }
        $r = Llamar "POST" "$GW/comprar" $hdrs $body
        $despues = Estado
        $ok = (($r.Code -eq 400 -or $r.Code -eq 422) -and $despues -eq $antes)
        Check $c.Id "Cantidad $($c.Cantidad) rechazada (400/422) sin orden, pago, movimiento ni cambio de stock" $ok "(HTTP $($r.Code), estado=$despues | CID=$cid)"
    }
}
catch { Check "P26" "Ejecucion interrumpida" $false "($($_.Exception.Message) | CID=$RunId-P26)" }
finally {
    & ".\scripts\reset_db.ps1" | Out-Null
    Write-Host "Entorno restaurado con reset_db.ps1."
}

Write-Host "`n=== RESUMEN P26 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
