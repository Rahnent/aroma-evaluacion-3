# Protocolo manual de interfaz (P14–P21)

Sistema evaluado: tag `v3-sistema` (completar el hash al etiquetar). URL: http://localhost:8080
Datos ficticios. Cuenta: camila@aroma.cl (cliente_1).

**Regla:** completa "Observado" ANTES de interpretar. Si algo falla, déjalo escrito tal cual; no lo borres.
Una ejecución = un viewport completo. Antes de cada ejecución: `.\scripts\reset_db.ps1` y recarga la página.

| Campo | RUN06 (escritorio) | RUN07 (móvil emulado) |
|---|---|---|
| Ejecutor | | |
| Fecha y hora (zona) | | |
| Navegador y versión | | |
| Viewport (ancho×alto) | 1280×800 | 375×667 (emulación DevTools, no dispositivo físico) |
| Commit/tag | v3-sistema | v3-sistema |

## Pruebas

### P14 — Catálogo carga con datos reales (F01)
- **Pasos:** abrir la página sin sesión.
- **Esperado:** 3 tarjetas (Latte, Espresso, Capuchino) con stock 15, 20 y 5. Sin mensaje de error.
- **Verificación independiente:** `docker compose exec -T postgres-db psql -U aroma_user -d aroma_db -c "SELECT * FROM inventory;"`
- **Observado:** RUN06: ______ RUN07: ______
- **Estado (aprobada/fallida/bloqueada):** RUN06: ___ RUN07: ___
- **Evidencia (captura + ruta):** ______

### P15 — Compra sin sesión es rechazada (F03)
- **Pasos:** sin iniciar sesión, agregar un producto y pulsar el carrito.
- **Esperado:** mensaje "Inicia sesión"; ninguna orden creada.
- **Verificación:** `SELECT COUNT(*) FROM orders;` → 0.
- **Observado / Estado / Evidencia:** ______

### P16 — Login válido (F02)
- **Pasos:** botón Login, correo camila@aroma.cl, contraseña de prueba.
- **Esperado:** modal de bienvenida; el botón pasa a mostrar `cliente_1`.
- **Observado / Estado / Evidencia:** ______

### P17 — Compra exitosa y persistencia (F03, crítico)
- **Pasos:** agregar 1 Capuchino, pulsar carrito, confirmar. Anotar el Correlation ID del modal. Luego recargar la página.
- **Esperado:** modal con orden `PAGADO` y el Correlation ID; stock de capuchino 4 tras recargar.
- **Verificación independiente:** `docker compose logs --tail=300 api-gateway inventory-service orders-service payments-service | Select-String "<CID del modal>"` debe mostrar INSERT PENDIENTE → PAGADO, pago APROBADO y `stock=4`; más `SELECT id, estado FROM orders;`
- **Observado / Estado / Evidencia:** ______ CID: ______

### P18 — Mis Pedidos (GraphQL) muestra lo mismo que la BD (F05, crítico)
- **Pasos:** menú → Mis Pedidos.
- **Esperado:** perfil Camila Rojas y la orden #1 `PAGADO`, capuchino ×1.
- **Verificación:** comparar con `SELECT id, producto, cantidad, estado FROM orders;`
- **Observado / Estado / Evidencia:** ______

### P19 — Límite de stock (F03, regla de negocio)
- **Pasos:** con capuchino en 4, agregar 5 capuchinos (un clic cada uno) y confirmar.
- **Esperado:** las primeras 4 se procesan; la 5.ª muestra "Stock insuficiente" y su orden queda `CANCELADO` sin pago.
- **Riesgo a observar (no asumas el resultado):** tras el error, el producto sigue en el carrito con la misma clave. Pulsa confirmar de nuevo y anota qué mensaje aparece; el gateway podría responder 409 "orden cancelada" en cada reintento. Si ocurre, es un hallazgo (incidencia), no un fallo de la prueba.
- **Verificación:** `SELECT id, estado FROM orders ORDER BY id;` y `SELECT * FROM payments;`
- **Observado / Estado / Evidencia:** ______

### P20 — Pago caído y reintento desde la interfaz (F03, recuperación)
- **Preparación:** `docker compose stop payments-service`
- **Pasos:** iniciar sesión, agregar 1 Latte, confirmar. Anotar CID₁ y el mensaje. Luego `docker compose start payments-service`, esperar ~5 s y volver a pulsar el carrito (el producto debe seguir en el carrito). Anotar CID₂.
- **Esperado:** primer intento: mensaje de error comprensible, Latte sigue en el carrito, orden `PENDIENTE`, stock latte 14. Segundo intento: orden `PAGADO` (marcada como reanudada), stock latte sigue en 14, 1 sola orden y 1 solo pago de latte.
- **Verificación:** logs con CID₁ y CID₂ (el CID cambia entre intentos; únelos por el número de orden) + `SELECT` de orders y payments.
- **Observado / Estado / Evidencia:** ______ CID₁: ____ CID₂: ____

### P21 — Sesión expirada / acceso ajeno desde la interfaz (identidad y permisos)
- **Pasos:** con sesión activa, abrir DevTools → Application → Local Storage → cambiar `token` a `token-expirado` (valor ficticio de prueba). Pulsar "Actualizar" en Mis Pedidos y luego intentar comprar.
- **Esperado:** mensaje de sesión inválida o expirada, la sesión local se limpia (el botón vuelve a "Login") y no se crea ninguna orden.
- **Verificación:** `SELECT COUNT(*) FROM orders;` sin cambios.
- **Observado / Estado / Evidencia:** ______

## Reglas de evidencia
- Una captura por prueba, con el Correlation ID visible cuando exista.
- Nombra los archivos `E-UI-RUN06-P17.png`, etc., y anota aquí la ruta.
- No combines capturas de RUN06 y RUN07 como si fueran un mismo recorrido.
- Enmascara tokens si aparecen en DevTools.
- Limitación a declarar: el viewport móvil es emulación del navegador.
