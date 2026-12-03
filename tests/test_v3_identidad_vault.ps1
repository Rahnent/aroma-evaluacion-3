param([string]$RunId = "RUN08")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"

# Compatible con Windows PowerShell 5.1 (no usa -SkipHttpErrorCheck).
$GW  = "http://localhost:8000/api"
$GQL = "http://localhost:8002/graphql"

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

function Login($email, $password, $cid) {
    $b = @{ email = $email; password = $password } | ConvertTo-Json
    return Llamar "POST" "$GW/auth/login" @{ "X-Correlation-ID" = $cid } $b
}

function ContarOrdenes {
    $db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
    $n = docker compose exec -T postgres-db psql -U $db -d aroma_db -t -A -c "SELECT COUNT(*) FROM orders;"
    return [int](($n | Out-String).Trim())
}

function Perfil($token, $clientId, $cid) {
    $q = @{ query = "query { perfilCliente(clientId: `"$clientId`") { id nombre rol } }" } | ConvertTo-Json
    return Llamar "POST" $GQL @{ "Authorization" = "Bearer $token"; "X-Correlation-ID" = $cid } $q
}

Write-Host "`n=== SUITE v3: IDENTIDAD, ROLES Y VAULT ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null

# ---------------- P22: autenticacion individual ----------------
$r = Login "camila@aroma.cl" "contrasena-mala" "$RunId-P22A"
Check "P22A" "Login con contrasena incorrecta es rechazado (401)" ($r.Code -eq 401) "(HTTP $($r.Code) | CID=$RunId-P22A)"

$r = Login "nadie@aroma.cl" "123456" "$RunId-P22B"
Check "P22B" "Login con correo desconocido es rechazado (401), sin token de otro usuario" ($r.Code -eq 401) "(HTTP $($r.Code) | CID=$RunId-P22B)"

$r = Login "camila@aroma.cl" "123456" "$RunId-P22C"
$tokCliente = if ($r.Json) { $r.Json.token } else { "" }
Check "P22C" "Login valido entrega token y cliente_1" ($r.Code -eq 200 -and $r.Json.client_id -eq "cliente_1" -and $tokCliente.Length -gt 0) "(HTTP $($r.Code) | CID=$RunId-P22C)"

# ---------------- P23: roles (acceso a recursos ajenos en GraphQL) ----------------
$ra = Login "admin@aroma.cl" "123456" "$RunId-P23-LOGIN-ADMIN"
$tokAdmin = if ($ra.Json) { $ra.Json.token } else { "" }
$p = Perfil $tokAdmin "cliente_1" "$RunId-P23A"
$okA = ($p.Code -eq 200 -and $null -ne $p.Json.data -and $p.Json.data.perfilCliente.id -eq "cliente_1" -and $null -eq $p.Json.errors)
Check "P23A" "Admin puede consultar el perfil de otro cliente (cliente_1)" $okA "(rol admin | CID=$RunId-P23A)"

$rd = Login "diego@aroma.cl" "123456" "$RunId-P23-LOGIN-DIEGO"
$tokDiego = if ($rd.Json) { $rd.Json.token } else { "" }
$p = Perfil $tokDiego "cliente_1" "$RunId-P23B"
$okB = ($null -ne $p.Json.errors -and $p.Json.errors.Count -gt 0 -and $null -eq $p.Json.data.perfilCliente)
Check "P23B" "Cliente (cliente_2) NO puede consultar el perfil de cliente_1" $okB "(CID=$RunId-P23B)"

# ---------------- P24: Vault caido -> 503 sin efectos; recuperacion ----------------
# Se usa pause/unpause (no stop/start): Vault dev guarda el secreto en memoria y un reinicio lo borraria.
$key  = "$RunId-IDEM-P24"
$body = @{ producto = "latte"; cantidad = 1 } | ConvertTo-Json
$hdrs = @{ "Authorization" = "Bearer $tokCliente"; "X-Correlation-ID" = "$RunId-P24A"; "X-Idempotency-Key" = $key }

Write-Host "1) Pausando vault..." -ForegroundColor Yellow
docker compose pause vault | Out-Null
try {
    $r = Llamar "POST" "$GW/comprar" $hdrs $body
    $ordenes = ContarOrdenes
    Check "P24A" "Vault caido: compra rechazada con 503 y sin orden creada" ($r.Code -eq 503 -and $ordenes -eq 0) "(HTTP $($r.Code), ordenes=$ordenes | CID=$RunId-P24A)"
}
finally {
    Write-Host "2) Reanudando vault..." -ForegroundColor Yellow
    docker compose unpause vault | Out-Null
}

$res = $null
$hdrs["X-Correlation-ID"] = "$RunId-P24B"
for ($i = 1; $i -le 10; $i++) {
    Start-Sleep -Seconds 2
    $r = Llamar "POST" "$GW/comprar" $hdrs $body
    if ($r.Code -eq 200) { $res = $r.Json; break }
    Write-Host "   reintento $i (HTTP $($r.Code)), esperando a vault..." -ForegroundColor DarkGray
}
$ordenes2 = ContarOrdenes
$estado = if ($res) { $res.order.estado } else { "SIN-RESPUESTA" }
Check "P24B" "Vault de vuelta: el reintento con la misma clave completa la compra (PAGADO, 1 orden)" ($null -ne $res -and $estado -eq "PAGADO" -and $ordenes2 -eq 1) "(estado=$estado, ordenes=$ordenes2 | CID=$RunId-P24B)"

Write-Host "`n=== RESUMEN v3 ($RunId): $script:passed APROBADAS / $script:failed FALLIDAS ===" -ForegroundColor Yellow
