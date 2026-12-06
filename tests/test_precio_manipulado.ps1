# P25 - Precio manipulado en el body de la compra.
# Comportamiento esperado (leido del codigo de v3-sistema, api-gateway/main.py):
#   ItemCompra es un BaseModel de pydantic 2 con solo 'producto' y 'cantidad' y SIN extra="forbid".
#   En pydantic 2 el valor por defecto es extra="ignore": los campos extra (precio, monto, total) se
#   descartan sin error. El total se calcula con PRECIOS del gateway (latte 3500).
#   Por eso se espera HTTP 200 (no un rechazo) y que la orden y el pago en BD tengan monto 3500.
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

Write-Host "`n=== PRUEBA P25: PRECIO MANIPULADO EN EL BODY ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null
try {
    $pre = Sql "SELECT (SELECT COUNT(*) FROM orders) || '/' || (SELECT COUNT(*) FROM payments) || '/' || (SELECT stock FROM inventory WHERE producto='latte');"
    Write-Host "Precondicion (ordenes/pagos/stock latte): $pre (esperado 0/0/15)"
    if ($pre -ne "0/0/15") { throw "Precondicion no cumplida tras reset_db ($pre)" }

    $b =@{ email = "camila@aroma.cl"; password = "123456" } | ConvertTo-Json
    $login = Llamar "POST" "$GW/auth/login" @{ "X-Correlation-ID" = "$RunId-P25-LOGIN" } $b
    $token = if ($login.Json) { $login.Json.token } else { "" }

    # Body manipulado: ademas de producto y cantidad, campos de precio que el servidor debe ignorar.
    $body = @{ producto = "latte"; cantidad = 1; precio = 1; monto = 1; total = 1 } | ConvertTo-Json
    Write-Host "Body enviado: $($body -replace '\s+', ' ')"
    $hdrs = @{ "Authorization" = "Bearer $token"; "X-Correlation-ID" = "$RunId-P25"; "X-Idempotency-Key" = "$RunId-IDEM-P25" }
    $r = Llamar "POST" "$GW/comprar" $hdrs $body
    $totRes = if ($r.Json) { $r.Json.order.total } else { "N/A" }
    $payRes = if ($r.Json) { $r.Json.payment.monto } else { "N/A" }
    Check "P25A" "Compra con precio manipulado: HTTP 200 y respuesta con monto del servidor (3500)" ($r.Code -eq 200 -and $totRes -eq 3500 -and $payRes -eq 3500) "(HTTP $($r.Code), order.total=$totRes, payment.monto=$payRes | CID=$RunId-P25)"

    $ord = Sql "SELECT id || '|' || producto || '|' || cantidad || '|' || total || '|' || estado FROM orders ORDER BY id;"
    $pay = Sql "SELECT id || '|' || order_id || '|' || monto || '|' || estado FROM payments ORDER BY id;"
    $nOrd = Sql "SELECT COUNT(*) FROM orders;"
    $nPay = Sql "SELECT COUNT(*) FROM payments;"
    Write-Host "BD orders (id|producto|cantidad|total|estado): $ord"
    Write-Host "BD payments (id|order_id|monto|estado): $pay"
    $okBd = ($nOrd -eq "1" -and $nPay -eq "1" -and $ord -match "\|latte\|1\|3500\|PAGADO$" -and $pay -match "\|3500\|APROBADO$")
    Check "P25B" "BD: 1 orden total=3500 PAGADO y 1 pago monto=3500 (se ignoro precio=1/monto=1/total=1)" $okBd "(ordenes=$nOrd, pagos=$nPay | CID=$RunId-P25)"
}
catch { Check "P25" "Ejecucion interrumpida" $false "($($_.Exception.Message) | CID=$RunId-P25)" }
finally {
    & ".\scripts\reset_db.ps1" | Out-Null
    Write-Host "Entorno restaurado con reset_db.ps1."
}

Write-Host "`n=== RESUMEN P25 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
