# Protocolo manual de interfaz (P14–P21)

Sistema evaluado: tag `v3-sistema` (commit 8fa1949). URL: http://localhost:8080
Datos ficticios. Cuenta: camila@aroma.cl (cliente_1).

**Regla:** completa "Observado" ANTES de interpretar. Si algo falla, déjalo escrito tal cual; no lo borres.
Una ejecución = un viewport completo. Antes de cada ejecución: `.\scripts\reset_db.ps1` y recarga la página.

| Campo | RUN18 (escritorio) | RUN19 (móvil emulado) |
|---|---|---|
| Ejecutor | Matias Castillo | PENDIENTE |
| Fecha y hora (zona) | 2026-12-03, inicio 14:06 (America/Santiago, UTC-3). Logs de RUN18 entre 17:09:39 y 17:24:03 UTC = 14:09–14:24 hora local | PENDIENTE |
| Navegador y versión | Microsoft Edge [COMPLETAR versión exacta] | PENDIENTE |
| Viewport (ancho×alto) | 1280×800 | 375×667 (emulación DevTools, no dispositivo físico) |
| Commit/tag | v3-sistema | v3-sistema |
| Estado de la ejecución | Ejecutada (logs en `evidencias/v3/ui/RUN18_*_logs.txt`) | PENDIENTE (no ejecutada) |

Los logs de los contenedores están en UTC; la hora local (America/Santiago) es UTC-3. Los Correlation ID de la
interfaz tienen la forma `REQ-<timestamp>-<sufijo>` (los genera el frontend), no `<RUNxx>-<Pxx>`.

### Desviaciones conocidas de RUN18
- **P17:** se compró 1 Espresso en lugar de 1 Capuchino (el Espresso venía en el carrito desde P15).
- **P19:** rehecho con 6 capuchinos (en vez de 5 sobre stock 4): como P17 compró espresso, el stock de capuchino partió en 5 (el log muestra el primer descuento a stock=4).
- **P20:** se usó Espresso en lugar de Latte.
- **P21:** el primer intento fue inválido (se renombró la clave `token` en Local Storage en lugar de cambiar su
  valor); se conserva como registro (no hay archivo de log de ese intento en `evidencias/v3/ui/`) y se repitió
  correctamente como P21A (Mis Pedidos) y P21B (compra).

## Pruebas

### P14 — Catálogo carga con datos reales (F01)
- **Pasos:** abrir la página sin sesión.
- **Esperado:** 3 tarjetas (Latte, Espresso, Capuchino) con stock 15, 20 y 5. Sin mensaje de error.
- **Verificación independiente:** `docker compose exec -T postgres-db psql -U aroma_user -d aroma_db -c "SELECT * FROM inventory;"`
- **Observado:** RUN18: [COMPLETAR] sin log en `evidencias/v3/ui/` para P14. RUN19: PENDIENTE
- **Estado (aprobada/fallida/bloqueada):** RUN18: [COMPLETAR] RUN19: PENDIENTE
- **Evidencia (captura + ruta):** RUN18: captura pendiente de copiar. RUN19: PENDIENTE

### P15 — Compra sin sesión es rechazada (F03)
- **Pasos:** sin iniciar sesión, agregar un producto y pulsar el carrito.
- **Esperado:** mensaje "Inicia sesión"; ninguna orden creada.
- **Verificación:** `SELECT COUNT(*) FROM orders;` → 0.
- **Observado / Estado / Evidencia:** RUN18: [COMPLETAR] sin log en `evidencias/v3/ui/` para P15 (el log de P17
  muestra que la primera orden de RUN18 es la #1, creada en P17: no hay orden anterior). Captura pendiente de
  copiar. RUN19: PENDIENTE

### P16 — Login válido (F02)
- **Pasos:** botón Login, correo camila@aroma.cl, contraseña de prueba.
- **Esperado:** modal de bienvenida; el botón pasa a mostrar `cliente_1`.
- **Observado / Estado / Evidencia:** RUN18: [COMPLETAR] sin log en `evidencias/v3/ui/` para P16 (las compras
  posteriores se validan con `client_id: cliente_1`). Captura pendiente de copiar. RUN19: PENDIENTE

### P17 — Compra exitosa y persistencia (F03, crítico)
- **Pasos:** agregar 1 Capuchino, pulsar carrito, confirmar. Anotar el Correlation ID del modal. Luego recargar la página.
- **Esperado:** modal con orden `PAGADO` y el Correlation ID; stock de capuchino 4 tras recargar.
- **Verificación independiente:** `docker compose logs --tail=300 api-gateway inventory-service orders-service payments-service | Select-String "<CID del modal>"` debe mostrar INSERT PENDIENTE → PAGADO, pago APROBADO y `stock=4`; más `SELECT id, estado FROM orders;`
- **Observado / Estado / Evidencia:** RUN18: desviación, se compró 1 **Espresso** (venía del carrito de P15).
  Logs: auth aprueba cliente_1, orden #1 INSERT PENDIENTE (espresso), inventario espresso → stock=19, pago #1
  APROBADO monto $2500 en SANDBOX_LOCAL, orden #1 PENDIENTE → PAGADO ("Flujo completo: Orden #1 PAGADO, pago #1,
  stock=19"). Estado: [COMPLETAR: aprobada con desviación / según criterio del equipo]. Log:
  `evidencias/v3/ui/RUN18_P17_logs.txt`. Captura pendiente de copiar. CID: REQ-1796317779376-X610S.
  RUN19: PENDIENTE

### P18 — Mis Pedidos (GraphQL) muestra lo mismo que la BD (F05, crítico)
- **Pasos:** menú → Mis Pedidos.
- **Esperado:** perfil Camila Rojas y la orden #1 `PAGADO`, capuchino ×1.
- **Verificación:** comparar con `SELECT id, producto, cantidad, estado FROM orders;`
- **Observado / Estado / Evidencia:** RUN18: [COMPLETAR] sin log en `evidencias/v3/ui/` para P18. Por la
  desviación de P17, la orden #1 esperada es espresso ×1 `PAGADO`, no capuchino. Captura pendiente de copiar.
  RUN19: PENDIENTE

### P19 — Límite de stock (F03, regla de negocio)
- **Pasos:** con capuchino en 4, agregar 5 capuchinos (un clic cada uno) y confirmar.
- **Esperado:** las primeras 4 se procesan; la 5.ª muestra "Stock insuficiente" y su orden queda `CANCELADO` sin pago.
- **Verificación:** `SELECT id, estado FROM orders ORDER BY id;` y `SELECT * FROM payments;`
- **Observado / Estado / Evidencia:** RUN18: rehecho con **6 capuchinos** (stock de capuchino en 5, porque P17
  compró espresso). Logs (un solo CID para las 6 compras): órdenes #2 a #6 `PAGADO` con pagos #2 a #6 de $3200
  cada uno y stock de capuchino 4 → 3 → 2 → 1 → 0; la 6.ª, orden #7, pasa PENDIENTE → `CANCELADO` ("Stock
  insuficiente: orden #7 CANCELADA") y no tiene pago registrado. Resultado observado sobre el riesgo previo: tras
  el fix de INC-04 el carrito ya no queda bloqueado tras un rechazo (ver INC-04); este punto no aparece en
  `RUN18_P19_logs.txt`, que no registra ningún reintento posterior al rechazo. Estado: [COMPLETAR]. Log:
  `evidencias/v3/ui/RUN18_P19_logs.txt`. Captura pendiente de copiar. CID: REQ-1796317868772-LC1ZU.
  RUN19: PENDIENTE

### P20 — Pago caído y reintento desde la interfaz (F03, recuperación)
- **Preparación:** `docker compose stop payments-service`
- **Pasos:** iniciar sesión, agregar 1 Latte, confirmar. Anotar CID₁ y el mensaje. Luego `docker compose start payments-service`, esperar ~5 s y volver a pulsar el carrito (el producto debe seguir en el carrito). Anotar CID₂.
- **Esperado:** primer intento: mensaje de error comprensible, Latte sigue en el carrito, orden `PENDIENTE`, stock latte 14. Segundo intento: orden `PAGADO` (marcada como reanudada), stock latte sigue en 14, 1 sola orden y 1 solo pago de latte.
- **Verificación:** logs con CID₁ y CID₂ (el CID cambia entre intentos; únelos por el número de orden) + `SELECT` de orders y payments.
- **Observado / Estado / Evidencia:** RUN18: desviación, se usó **Espresso** en lugar de Latte. Intento 1 (log):
  orden #8 INSERT `PENDIENTE` (espresso), stock espresso → 18, y el gateway registra "pagos no disponible"
  (código de v3: responde 503; el código HTTP no figura en el log). Intento 2 (log): "Orden ya existía (ID=8,
  estado=PENDIENTE). No se duplica", "Descuento ya aplicado ... No se repite", "[RECUPERACION] Orden #8 estaba
  PENDIENTE; se reanuda el flujo", pago #7 APROBADO $2500, orden #8 `PAGADO`, stock espresso sigue en 18. El
  mensaje mostrado en la interfaz no figura en los logs: [COMPLETAR]. Estado: [COMPLETAR]. Logs:
  `evidencias/v3/ui/RUN18_P20_intento1_logs.txt` y `RUN18_P20_intento2_logs.txt`. Captura pendiente de copiar.
  CID₁: REQ-1796317914352-VETD4 CID₂: REQ-1796317943926-7J1KL. RUN19: PENDIENTE

### P21 — Sesión expirada / acceso ajeno desde la interfaz (identidad y permisos)
- **Pasos:** con sesión activa, abrir DevTools → Application → Local Storage → cambiar `token` a `token-expirado` (valor ficticio de prueba). Pulsar "Actualizar" en Mis Pedidos y luego intentar comprar.
- **Esperado:** mensaje de sesión inválida o expirada, la sesión local se limpia (el botón vuelve a "Login") y no se crea ninguna orden.
- **Verificación:** `SELECT COUNT(*) FROM orders;` sin cambios.
- **Observado / Estado / Evidencia:** RUN18: primer intento inválido (se renombró la clave en lugar del valor),
  conservado como registro y repetido. P21A (Mis Pedidos, log): auth "Validación RECHAZADA: Sesión expirada" y
  graphql-gateway "Auth Service rechazó el token (401)"; CID REQ-1796318146883-WU8HH, log
  `evidencias/v3/ui/RUN18_P21A_logs.txt`. P21B (compra, log): auth "Sesión expirada" y api-gateway "Auth rechazó
  la llamada (401)", sin llamadas a orders, inventory ni payments; CID REQ-1796318643976-BATJU, log
  `evidencias/v3/ui/RUN18_P21B_logs.txt`. La limpieza de la sesión local y el mensaje mostrado no figuran en los
  logs: [COMPLETAR]. Estado: [COMPLETAR]. Captura pendiente de copiar. RUN19: PENDIENTE

## Reglas de evidencia
- Una captura por prueba, con el Correlation ID visible cuando exista.
- Nombra los archivos `E-UI-RUN18-P17.png`, etc., y anota aquí la ruta.
- No combines capturas de RUN18 y RUN19 como si fueran un mismo recorrido.
- Enmascara tokens si aparecen en DevTools.
- Limitación a declarar: el viewport móvil es emulación del navegador.
