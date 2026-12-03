# Restaura la BD al estado inicial. El secreto de Vault lo carga el servicio vault-init del compose.
Write-Host "Restaurando base de datos a estado inicial..." -ForegroundColor Cyan
$db = if ($env:DB_USER) { $env:DB_USER } else { "aroma_user" }
# UTF-8 sin BOM: en PowerShell 5.1, [Text.Encoding]::UTF8 antepone un BOM al pipe y psql
# rechaza la primera sentencia (el TRUNCATE), dejando ordenes de corridas anteriores.
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
Get-Content ".\scripts\reset_db.sql" | docker compose exec -T postgres-db psql -U $db -d aroma_db
if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: no se pudo restaurar la BD (contenedores arriba? tablas creadas?)" -ForegroundColor Red; exit 1 }
Write-Host "Estado inicial restaurado (latte=15, espresso=20, capuchino=5; orders, payments y movimientos vacios)." -ForegroundColor Green
