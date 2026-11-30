param([string]$RunId = "RUN01")
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$ErrorActionPreference = "Stop"
$GW = "http://localhost:8000/api"
$GQL = "http://localhost:8002/graphql"
$INV = "http://localhost:9000/api/inventario"

$passed = 0
$failed = 0

function Check($id, $desc, $ok, $detail = "") {
    if ($ok) {
        $script:passed++
        Write-Host "[PASS] $id - $desc $detail" -ForegroundColor Green
    } else {
        $script:failed++
        Write-Host "[FAIL] $id - $desc $detail" -ForegroundColor Red
    }
}

Write-Host "`n=== INICIANDO SUITE DE PRUEBAS AROMA Y CAFE ($RunId) ===" -ForegroundColor Cyan
& ".\scripts\reset_db.ps1" | Out-Null

# P01: Consulta de catalogo
try {
    $res = Invoke-RestMethod "$GW/inventory/productos" -Headers @{"X-Correlation-ID"="${RunId}-P01"}
    Check "P01" "Consulta de catalogo (GET /api/inventory/productos)" ($res.Count -eq 3) "($($res.Count) productos | CID=${RunId}-P01)"
} catch { Check "P01" "Consulta de catalogo" $false $_.Exception.Message }

# P02: Login cliente_1
$token = ""
try {
    $body = @{ email="camila@aroma.cl"; password="123456" } | ConvertTo-Json
    $res = Invoke-RestMethod "$GW/auth/login" -Method Post -ContentType "application/json" -Body $body -Headers @{"X-Correlation-ID"="${RunId}-P02"}
    $token = $res.token
    Check "P02" "Login valido cliente_1" ($res.client_id -eq "cliente_1" -and $token.Length -gt 0) "(CID=${RunId}-P02)"
} catch { Check "P02" "Login valido cliente_1" $false $_.Exception.Message }

# P03: Compra sin sesion (401)
try {
    $body = @{ producto="latte"; cantidad=1 } | ConvertTo-Json
    Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $body -Headers @{"X-Correlation-ID"="${RunId}-P03"; "X-Idempotency-Key"="${RunId}-IDEM-P03"} | Out-Null
    Check "P03" "Rechazo compra sin sesion (401)" $false "Permitio compra sin token"
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    Check "P03" "Rechazo compra sin sesion (401)" ($code -eq 401) "(HTTP $code | CID=${RunId}-P03)"
}

# P04: Compra con sesion expirada (401)
try {
    $body = @{ producto="latte"; cantidad=1 } | ConvertTo-Json
    Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $body -Headers @{"Authorization"="Bearer token-expirado"; "X-Correlation-ID"="${RunId}-P04"; "X-Idempotency-Key"="${RunId}-IDEM-P04"} | Out-Null
    Check "P04" "Rechazo sesion expirada (401)" $false "Acepto token expirado"
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    Check "P04" "Rechazo sesion expirada (401)" ($code -eq 401) "(HTTP $code | CID=${RunId}-P04)"
}

# P05: Acceso directo a inventory-service sin secreto (403)
try {
    Invoke-RestMethod "$INV/stock/latte" -Headers @{"X-Correlation-ID"="${RunId}-P05"} | Out-Null
    Check "P05" "Bloqueo acceso directo a inventory sin secreto (403)" $false "Permitio acceso directo"
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    Check "P05" "Bloqueo acceso directo a inventory sin secreto (403)" ($code -eq 403) "(HTTP $code | CID=${RunId}-P05)"
}

# P06: Compra exitosa E2E (Order + Payment Sandbox + Inventory)
try {
    $body = @{ producto="capuchino"; cantidad=2 } | ConvertTo-Json
    $hdrs = @{ "Authorization"="Bearer $token"; "X-Correlation-ID"="${RunId}-P06"; "X-Idempotency-Key"="${RunId}-IDEM-001" }
    $res = Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $body -Headers $hdrs
    $ok = ($res.status -eq "success" -and $res.order.estado -eq "PAGADO" -and $res.inventario_actualizado.stock_restante -eq 3 -and $res.payment.proveedor -eq "SANDBOX_LOCAL")
    Check "P06" "Compra E2E persistente (stock 5 -> 3)" $ok "(Order #$($res.order.id) $($res.order.estado), stock=$($res.inventario_actualizado.stock_restante) | CID=${RunId}-P06)"
} catch { Check "P06" "Compra E2E persistente" $false $_.Exception.Message }

# P07: Idempotencia ante reintento
try {
    $body = @{ producto="capuchino"; cantidad=2 } | ConvertTo-Json
    $hdrs = @{ "Authorization"="Bearer $token"; "X-Correlation-ID"="${RunId}-P07"; "X-Idempotency-Key"="${RunId}-IDEM-001" }
    $res = Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $body -Headers $hdrs
    Check "P07" "Control de idempotencia ante reintento" ($res.duplicado -eq $true) "(duplicado=$($res.duplicado) | CID=${RunId}-P07)"
} catch { Check "P07" "Control de idempotencia" $false $_.Exception.Message }

# P08: Stock insuficiente (400 y orden CANCELADO)
try {
    $body = @{ producto="capuchino"; cantidad=99 } | ConvertTo-Json
    $hdrs = @{ "Authorization"="Bearer $token"; "X-Correlation-ID"="${RunId}-P08"; "X-Idempotency-Key"="${RunId}-IDEM-002" }
    Invoke-RestMethod "$GW/comprar" -Method Post -ContentType "application/json" -Body $body -Headers $hdrs | Out-Null
    Check "P08" "Rechazo por stock insuficiente (400)" $false "Permitio comprar sin stock"
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    Check "P08" "Rechazo por stock insuficiente (400)" ($code -eq 400) "(HTTP $code | CID=${RunId}-P08)"
}

# P09: Agregacion GraphQL propia (Clients + Orders)
try {
    $q = @{ query = 'query { perfilCliente(clientId: "cliente_1") { id nombre pedidos { id producto cantidad estado } } }' } | ConvertTo-Json
    $res = Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="${RunId}-P09"}
    $pedidos = @($res.data.perfilCliente.pedidos)
    $pagados = @($pedidos | Where-Object { $_.estado -eq "PAGADO" }).Count
    $cancelados = @($pedidos | Where-Object { $_.estado -eq "CANCELADO" }).Count
    $ok = ($res.data.perfilCliente.nombre -eq "Camila Rojas" -and $pagados -eq 1 -and $cancelados -eq 1)
    Check "P09" "Agregacion GraphQL autorizada (Clients + Orders)" $ok "(total=$($pedidos.Count), PAGADO=$pagados, CANCELADO=$cancelados | CID=${RunId}-P09)"
} catch { Check "P09" "Agregacion GraphQL autorizada" $false $_.Exception.Message }

# P10: GraphQL bloqueo de recurso ajeno
try {
    $q = @{ query = 'query { perfilCliente(clientId: "cliente_2") { id nombre pedidos { id } } }' } | ConvertTo-Json
    $res = Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="${RunId}-P10"}
    $ok = ($null -ne $res.errors -and $res.errors.Count -gt 0 -and $null -eq $res.data)
    Check "P10" "GraphQL bloqueo de recurso ajeno" $ok "($($res.errors[0].message) | CID=${RunId}-P10)"
} catch { Check "P10" "GraphQL bloqueo de recurso ajeno" $false $_.Exception.Message }

# P11: GraphQL rechazo limite de consulta (400)
try {
    $pad = " " * 1050
    $q = @{ query = "query { perfilCliente(clientId: `"cliente_1`") { id } $pad }" } | ConvertTo-Json
    Invoke-RestMethod $GQL -Method Post -ContentType "application/json" -Body $q -Headers @{"Authorization"="Bearer $token"; "X-Correlation-ID"="${RunId}-P11"} | Out-Null
    Check "P11" "GraphQL rechazo limite de consulta (400)" $false "Acepto consulta sobre limite"
} catch {
    $code = $_.Exception.Response.StatusCode.value__
    Check "P11" "GraphQL rechazo limite de consulta (400)" ($code -eq 400) "(HTTP $code | CID=${RunId}-P11)"
}

Write-Host "`n=== RESUMEN ($RunId): $passed APROBADAS / $failed FALLIDAS ===" -ForegroundColor Yellow

