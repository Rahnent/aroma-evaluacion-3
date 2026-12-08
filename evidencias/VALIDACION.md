# Expediente de validación — Aroma & Café

Versión final evaluada: **`v4-sistema`** (commit `41b77c2`). Este documento complementa el `readme.md`
(instrucciones, arquitectura, limitaciones y ADR) con el plan, la trazabilidad, los resultados y las conclusiones.
Equipo XPL4, sección 555: Freddy Jeldres y Matías Castillo.

Cadena de cada afirmación: **requisito → criterio de aceptación → prueba → ejecución → evidencia → conclusión**.
Identificadores: `R` requisito, `F` flujo, `CA` criterio, `P` prueba, `RUN` ejecución, `INC` incidencia.

## 1. Flujos y riesgo

| Flujo | Objetivo del usuario | Rol | Pantalla | Servicios | Datos afectados | Criticidad | Criterio |
|---|---|---|---|---|---|---|---|
| F01 | Consultar catálogo y stock | Visitante | Catálogo | frontend, api-gateway, inventory | inventory (lectura) | Media: sin pérdida de datos | CA01 |
| F02 | Iniciar sesión | Cliente, admin | Modal de login | frontend, api-gateway, auth-service | Ninguno | Alta: sin sesión no hay compra | CA02 |
| F03 | Comprar | Cliente | Carrito y modal de pedido | api-gateway, auth, Vault, orders, inventory, payments | orders, payments, inventory | **Crítica**: cambia datos y cobra; puede duplicar cobros o vender sin stock | CA03–CA07 |
| F04 | Impedir acceso directo a servicios internos | Sistema | (sin pantalla) | inventory, Vault, api-gateway, payments | Ninguno | Alta: evitaría la autenticación | CA08 |
| F05 | Consultar perfil y pedidos propios | Cliente, admin | Mis Pedidos | frontend, graphql-gateway, clients, orders | clients, orders (lectura) | Alta: expone datos personales | CA09 |
| F06 | Manejar sesión expirada | Cliente | Cualquiera con sesión | frontend, api-gateway, auth-service | Ninguno | Media | CA03 |

Recorridos críticos (validación profunda): **F03** (cambio persistente y acceso protegido), **F05** (lectura protegida por rol) y
**F01** (lectura). Tipo de cada dependencia: auth-service es un **doble de prueba**; payments es un **sandbox local**
(`SANDBOX_LOCAL`); Vault está en modo DEV; el resto (gateway, inventory, orders, clients, GraphQL, PostgreSQL) corre de verdad.
Analítica y gRPC no se implementan (ADR-2, `readme.md` sección 7).

## 2. Requisitos y criterios de aceptación

Los criterios se definieron antes de ejecutar y no se cambiaron para adaptarlos a los resultados.

| Req. | Requisito | CA | Criterio observable |
|---|---|---|---|
| R01 | El catálogo viene de la API real | CA01 | Sin sesión, se ven los 3 productos con el stock de la API, igual al de la tabla `inventory`, sin error. |
| R02 | Solo credenciales válidas obtienen sesión | CA02 | Credenciales válidas devuelven token y `cliente_1`; contraseña incorrecta o correo desconocido, 401 sin token. |
| R03 | Operar exige sesión vigente | CA03 | Comprar sin sesión o con `token-expirado` da 401; la interfaz pide iniciar sesión; no se crea orden. |
| R04 | La compra queda registrada de forma persistente | CA04 | Compra válida deja orden `PAGADO`, pago aprobado y stock descontado; coincide con la base y sobrevive a la recarga y a `docker compose restart`. El precio lo fija el servidor. |
| R05 | Un reintento no duplica efectos | CA05 | La misma `X-Idempotency-Key` devuelve la orden existente (`duplicado=true`); una clave de pago reutilizada con datos distintos da 409. |
| R06 | No se vende sobre existencias ni con cantidades inválidas | CA06 | Más que el stock: 400, orden `CANCELADO`, sin pago; cantidad 0 o −1: 400 sin efectos; la interfaz no queda bloqueada. |
| R07 | Recuperación ante la caída de una dependencia | CA07 | Con orders, payments o Vault caídos, respuesta controlada (503 o 402) sin datos incompletos; al volver, el reintento completa el flujo sin duplicar. |
| R08 | Los servicios internos solo se alcanzan con el secreto del gestor | CA08 | Acceso directo a inventory sin `X-Gateway-Secret`: 403; con Vault caído, 503 antes de crear la orden. Payments valida la orden antes de cobrar. |
| R09 | GraphQL agrega servicios respetando permisos | CA09 | `perfilCliente` agrega clients y orders del cliente; un cliente no ve otro perfil, un admin sí; consulta sobre el límite: 400; si orders cae, error y no datos incompletos. |
| R10 | La interfaz es responsiva | CA10 | P14–P21 dan los mismos resultados en escritorio (1280×800) y móvil emulado (375×667) con el mismo backend. |

## 3. Pruebas P01–P29

Las 29 pruebas están planificadas (cobertura del diseño 29/29). Verificación independiente de la pantalla: consulta SQL posterior
con `psql` y logs filtrados por Correlation ID (`<RUNxx>-<Pxx>` en las automáticas, `REQ-<timestamp>-<sufijo>` en la interfaz).
Restauración antes de repetir: `.\scripts\reset_db.ps1`.

| ID | Script o protocolo | Qué verifica | Resultado esperado | Aserciones en v4 | Tipo | Req. |
|---|---|---|---|---|---|---|
| P01 | `test_integracion.ps1:26` | Catálogo por el gateway | 3 productos | 1 | Éxito | R01 |
| P02 | `test_integracion.ps1:32` | Login válido de Camila | `cliente_1` y token | 1 | Éxito | R02 |
| P03 | `test_integracion.ps1:41` | Compra sin `Authorization` | 401 | 1 | Rechazo | R03 |
| P04 | `test_integracion.ps1:51` | Compra con `token-expirado` | 401 | 1 | Rechazo | R03 |
| P05 | `test_integracion.ps1:61` | Acceso directo a inventory sin secreto | 403 | 1 | Rechazo | R08 |
| P06 | `test_integracion.ps1:70` | Compra completa de 2 capuchinos | `success`, `PAGADO`, stock 3, `SANDBOX_LOCAL` | 1 | Éxito | R04 |
| P07 | `test_integracion.ps1:79` | Repetir la compra de P06 con la misma clave | `duplicado=true` | 1 | Éxito (idempotencia) | R05 |
| P08 | `test_integracion.ps1:87` | 99 capuchinos, sobre el stock | 400 | 1 | Límite | R06 |
| P09 | `test_integracion.ps1:98` | Perfil y pedidos propios por GraphQL | Camila Rojas, 1 `PAGADO` y 1 `CANCELADO` | 1 | Éxito | R09 |
| P10 | `test_integracion.ps1:109` | `cliente_1` pide el perfil de `cliente_2` | `errors` y `data` nulo | 1 | Rechazo | R09 |
| P11 | `test_integracion.ps1:117` | Consulta GraphQL alargada (1050 espacios) | 400 | 1 | Límite | R09 |
| P12 | `test_fallo_recuperacion.ps1:28/36/50` | Caída de orders-service y vuelta | A: GraphQL con error sin datos; B: compra 503; C: GraphQL se recupera | 3 | Recuperación | R07, R09 |
| P13 | `test_pago_caido_recuperacion.ps1:16/43` | Caída de payments y reintento con la misma clave | A: 503, `PENDIENTE`, stock 14. B: `PAGADO`, `reanudado=true`, 1 orden y 1 pago | 2 | Recuperación | R07 |
| P14 | `protocolo_ui_manual.md` | Catálogo sin sesión | 3 tarjetas con stock 15, 20 y 5 | manual | Éxito | R01, R10 |
| P15 | `protocolo_ui_manual.md` | Compra sin sesión desde la interfaz | Mensaje "Inicia sesión" y 0 órdenes | manual | Rechazo | R03, R10 |
| P16 | `protocolo_ui_manual.md` | Login desde la interfaz | Modal de bienvenida y `cliente_1` | manual | Éxito | R02, R10 |
| P17 | `protocolo_ui_manual.md` | Compra y persistencia tras recargar | Modal `PAGADO` con CID; stock descontado | manual | Éxito | R04, R10 |
| P18 | `protocolo_ui_manual.md` | Mis Pedidos coincide con la base | Perfil y pedidos iguales al SQL | manual | Éxito | R09, R10 |
| P19 | `protocolo_ui_manual.md` | Compra sobre el stock desde la interfaz | Procesa hasta el stock; el resto `CANCELADO`, sin pago; carrito no se bloquea | manual | Límite | R06, R10 |
| P20 | `protocolo_ui_manual.md` | Pago caído y reintento desde la interfaz | 1.º error con orden `PENDIENTE`; 2.º `PAGADO` sin duplicados | manual | Recuperación | R07, R10 |
| P21 | `protocolo_ui_manual.md` | `token-expirado` en Mis Pedidos y en compra | Sesión inválida, sesión local limpia, 0 órdenes nuevas | manual | Rechazo | R03, R10 |
| P22 | `test_v3_identidad_vault.ps1:54` | Contraseña mala, correo desconocido y login válido | A y B: 401. C: 200 | 3 | Rechazo y éxito | R02 |
| P23 | `test_v3_identidad_vault.ps1:65` | Acceso por rol al perfil de `cliente_1` | A: admin con datos. B: Diego sin perfil | 2 | Éxito y rechazo | R09 |
| P24 | `test_v3_identidad_vault.ps1:78` | Compra con Vault pausado y reintento | A: 503 y 0 órdenes. B: `PAGADO`, 1 orden | 2 | Recuperación | R07, R08 |
| P25 | `test_precio_manipulado.ps1:56` | Precio, monto y total en 1 dentro del body | Cobra 3500; 1 orden y 1 pago de 3500 en la base | 2 | Éxito (ignora el precio enviado) | R04 |
| P26 | `test_cantidad_invalida.ps1:60` | Cantidad 0 y −1 | 400 o 422 sin cambios en la base | 2 | Límite | R06 |
| P27 | `test_reinicio_persistencia.ps1:72/107/120` | Datos tras `docker compose restart` | Orden, pago y pedido GraphQL se conservan | 3 | Recuperación | R04 |
| P28 | `test_pago_409.ps1:82/97` | Reutilizar una clave de pago | Datos iguales: 200 y `duplicado=true`. Orden o monto distintos: 409 | 4 | Éxito y rechazo | R05 |
| P29 | `test_integridad_pagos_P29.ps1:55` | Payments valida la orden antes de cobrar | Orden inexistente 404; cliente distinto 409; monto distinto 400; orden pagada 409; 1 solo pago | 13 | Rechazo y éxito | R08, R05 |

Observaciones de las pruebas: P07 solo comprueba `duplicado=true` (stock y órdenes se cubren en P13 y P28); P08 comprueba el 400 y el estado `CANCELADO`
se comprueba en P09; P12A acepta cualquier excepción de la llamada como rechazo; en P29, 2 de las 13 aserciones son pasos de preparación;
la columna Tipo la asignó el equipo, los scripts no la traen.

## 4. Ejecuciones

| RUN | Versión | Fecha | Pruebas | Aprobadas | Falladas | Dónde |
|---|---|---|---|---|---|---|
| RUN30, RUN31 | v4-sistema | 2026-12-06 | P01–P11 | 11 y 11 | 0 | `evidencias/v4/RUN30_*`, `RUN31_*` |
| RUN32 | v4-sistema | 2026-12-06 | P12 | 3 | 0 | `evidencias/v4/RUN32_*` |
| RUN33, RUN34 | v4-sistema | 2026-12-06 | P13 | 2 y 2 | 0 | `evidencias/v4/RUN33_*`, `RUN34_*` |
| RUN35, RUN36 | v4-sistema | 2026-12-06 | P22–P24 | 7 y 7 | 0 | `evidencias/v4/RUN35_*`, `RUN36_*` |
| RUN37, RUN38 | v4-sistema | 2026-12-06 | P25–P29 | 24 y 24 | 0 | `evidencias/v4/RUN37_*`, `RUN38_*` |
| RUN39 | v4-sistema | 2026-12-06 | P17, P19, P20 (escritorio) | ver sección 7 | — | `evidencias/v4/ui/` |
| RUN18 | v3-sistema | 2026-12-03, 14:06 (UTC−3) | P14–P21 (escritorio 1280×800, Microsoft Edge 158) | 8 | 0 | `evidencias/v3/ui/`, protocolo |
| RUN19 | v3-sistema | — | P14–P21 (móvil emulado 375×667) | — | — | **No ejecutada** |

Las corridas de v3 automatizadas (RUN11–RUN17, RUN20, RUN21) y las de v2 (RUN01–RUN05) se conservan en `evidencias/v3/` y `evidencias/`;
no se suman a la muestra de v4. Entre las ejecuciones se restauró el estado con `reset_db.ps1` o con `docker compose down -v` y `up --build`.
Hubo dos ejecuciones independientes de cada recorrido crítico (RUN30/31, RUN33/34, RUN35/36, RUN37/38). Ninguna fue intermitente.

## 5. Resultados e indicadores (versión final `v4-sistema`)

Regla de consolidación: no se suman ejecuciones de versiones distintas. Una prueba distinta cuenta una vez, aunque se repita;
si una repetición fallara, la prueba contaría como fallida (no hubo casos).

| Conjunto | Planificadas | Aprobadas | Falladas | Bloqueadas | No ejecutadas |
|---|---|---|---|---|---|
| Automatizadas en v4 (P01–P13, P22–P29) | 21 | 21 | 0 | 0 | 0 |
| Interfaz P14–P21 en v4 | 8 | — | — | — | 8 (RUN39 ejecutó P17, P19 y P20, pero su resultado no está cerrado en el protocolo; no se cuentan) |
| **Total del plan (29 pruebas distintas)** | **29** | **21** | **0** | **0** | **8** |

Aserciones en v4: 91 `[PASS]` en RUN30–RUN38 y 0 `[FAIL]`; 47 son distintas (las demás son repeticiones).

| Indicador | Cálculo | Resultado |
|---|---|---|
| Cobertura del diseño | 10 requisitos con criterios y pruebas / 10 | **100,0 %** (mide planificación) |
| Ejecución del plan | pruebas distintas aprobadas o falladas en v4 / planificadas: 21 / 29 | **72,4 %** (8 no ejecutadas en v4) |
| Aprobación observada | aprobadas / ejecutadas en v4: 21 / 21 | **100,0 %** |
| Logro demostrado | requisitos con criterio cumplido y evidencia suficiente: 8 / 10 (R01–R07 y R09) | **80,0 %** (R08 y R10 parciales) |

Evidencia de interfaz heredada: P14–P21 se ejecutaron completas en escritorio sobre `v3-sistema` (RUN18, 8 aprobadas, P17 y P20 con
desviaciones de producto declaradas). La carpeta del frontend no cambió entre v3 y v4, por eso esas capturas respaldan la parte de interfaz de
R01–R04, R06, R07 y R09. Esa parte es heredada de v3, no se cuenta como ejecución de v4. Los porcentajes no equivalen a una probabilidad de éxito en producción.

## 6. Matriz de trazabilidad

| Req. | Flujo | Pantalla | Rol | Servicio | CA | Pruebas | Ejecuciones | Evidencia | Conclusión |
|---|---|---|---|---|---|---|---|---|---|
| R01 | F01 | Catálogo | Visitante | frontend, gateway, inventory | CA01 | P01, P14 | RUN30, RUN31; RUN18 | `v4/RUN30_P01-P11_*`; `v3/ui/RUN18/E-UI-RUN18-P14.png` | Demostrada |
| R02 | F02 | Login | Cliente, admin | frontend, gateway, auth | CA02 | P02, P16, P22 | RUN30, RUN31, RUN35, RUN36; RUN18 | `v4/RUN35_*`; captura P16 | Demostrada con doble de prueba |
| R03 | F03, F06 | Carrito, modal de sesión | Visitante, cliente | gateway, auth | CA03 | P03, P04, P15, P21 | RUN30, RUN31; RUN18 | `v4/RUN30_*`; `v3/ui/RUN18_P21*_logs.txt` | Demostrada con expiración simulada |
| R04 | F03 | Carrito, modal, Mis Pedidos | Cliente | gateway, orders, inventory, payments, postgres | CA04 | P06, P17, P25, P27 | RUN30, RUN31, RUN37, RUN38; RUN18, RUN39 | `v4/RUN37_P25_*`, `RUN37_P27_*`; `v4/RUN30_P01-P11_persistencia.txt` | Demostrada |
| R05 | F03 | (API) | Cliente | gateway, orders, payments | CA05 | P07, P13, P28 | RUN30, RUN31, RUN33, RUN34, RUN37, RUN38 | `v4/RUN37_P28_*` | Demostrada, incluido el 409 por clave reutilizada |
| R06 | F03 | Carrito | Cliente | gateway, inventory, orders | CA06 | P08, P19, P26 | RUN30, RUN31, RUN37, RUN38; RUN18 | `v4/RUN37_P26_*`; captura P19 | Demostrada; INC-04 corregida |
| R07 | F03, F05 | Carrito, Mis Pedidos | Cliente | gateway, orders, payments, Vault, GraphQL | CA07 | P12, P13, P20, P24 | RUN32–RUN36; RUN18 | `v4/RUN32_*`, `RUN33_*`, `RUN35_*` | Demostrada para orders, payments y Vault |
| R08 | F04 | (sin pantalla) | Sistema | inventory, Vault, gateway, payments | CA08 | P05, P24, P29 | RUN30, RUN31, RUN35–RUN38 | `v4/RUN37_P29_*` | **Parcial**: bloqueo directo probado solo en inventory; payments valida la orden (P29) |
| R09 | F05 | Mis Pedidos | Cliente, admin | GraphQL, clients, orders | CA09 | P09–P12, P18, P23 | RUN30–RUN32, RUN35, RUN36; RUN18 | `v4/RUN30_*`, `RUN35_*` | Demostrada con un solo agregado |
| R10 | F01–F05 | Todas | Todos | frontend | CA10 | P14–P21 | RUN18 (escritorio); RUN19 no ejecutada | `v3/ui/` | **Parcial**: solo escritorio |

## 7. Conclusiones por requisito

| Req. | Afirmación | Resultado | Límite de validez | Riesgo y próxima acción |
|---|---|---|---|---|
| R01 | La pantalla muestra el stock real de la API. | Demostrada | 3 productos ficticios; sin catálogo vacío ni inventory caído | Probar inventory caído |
| R02 | Se rechazan credenciales inválidas y las válidas obtienen sesión. | Demostrada | Auth es un doble de prueba con tokens fijos | Declarado; no hay proveedor real |
| R03 | Sin sesión vigente no se puede comprar. | Demostrada | Expiración simulada con `token-expirado` | Expiración real no probada |
| R04 | La compra persiste, usa el precio del servidor y sobrevive a un reinicio. | Demostrada | Sin concurrencia; pago sandbox; `docker compose down` borra datos | Agregar volumen de Postgres |
| R05 | Un reintento no duplica; una clave de pago reutilizada con datos distintos da 409. | Demostrada | El 409 se prueba llamando a payments directo, no por el gateway | Prueba del 409 vía gateway |
| R06 | No se vende sobre existencias ni con cantidades inválidas. | Demostrada | Sin concurrencia | Stock de órdenes `PENDIENTE` abandonadas no se libera |
| R07 | Con orders, payments o Vault caídos hay respuesta controlada y recuperación. | Demostrada | Caídas simuladas con `stop` y `pause`; sin lentitud ni caídas parciales | Probar caída de inventory, clients y auth; 502/503 de payments sin prueba |
| R08 | El acceso directo sin secreto se rechaza y payments valida la orden. | **Parcial** | Directo probado solo en inventory; secreto interno compartido; Vault en modo DEV | Credenciales por servicio |
| R09 | GraphQL agrega clients y orders con permisos y límite. | Demostrada | Un solo agregado | Declarado |
| R10 | La interfaz se comporta igual en escritorio y móvil. | **Parcial** | Solo escritorio; el móvil emulado (375×667) no se ejecutó | Ejecutar RUN19 |

**Conclusión global.** En el entorno local evaluado (un equipo, datos ficticios, auth como doble de prueba, pago sandbox),
`v4-sistema` cumple los criterios de R01–R07 y R09 con evidencia repetida en dos ejecuciones, y deja R08 y R10 como parcialmente
demostrados. No se concluye sobre concurrencia, rendimiento (no se midió), dispositivos físicos ni seguridad general.

**RUN39 (interfaz sobre v4).** Se ejecutaron P17, P19 y P20 en escritorio. En P20, tras el reintento quedó la orden #9 en `PENDIENTE` y
se creó la #10 en `PAGADO`. La causa no está confirmada: no se verificó si el reintento usó la misma `X-Idempotency-Key`. Este resultado
no respalda la reanudación desde la interfaz sobre v4. La reanudación está respaldada por P13 (RUN33 y RUN34) y por RUN18 (P20, orden #8 reanudada).

## 8. Incidencias

| ID | Síntoma e impacto | Causa | Corrección | Revalidación y estado |
|---|---|---|---|---|
| INC-01 | Primera ejecución de la línea base con 0/11 aprobadas | Docker apagado (`evidencias/v0_linea_base/NOTA.txt`) | Se levantó el entorno y se repitió | Conservada como línea base. Cerrada |
| INC-02 | Error de código en payments por un `raise` mal ubicado | Código de payments | Corregido en v2 | No conserva una ejecución de origen; verificada por P13. Cerrada |
| INC-03 | Error de sintaxis en `script.js` | Código del frontend | Corregido antes de v3 | No conserva una ejecución de origen; verificada por RUN18. Cerrada |
| INC-04 | Tras un rechazo (400, 404 o 409), el ítem seguía en el carrito con la misma clave y bloqueaba la compra | Confirmada en `procesarCompra` del frontend | Commit `8fa1949` (`v3-sistema`) | RUN18 P19. Capturas antes y después en `evidencias/v3/ui/INC04_*`. Cerrada |
| INC-05 | RUN08 dio 7/7 sin que el reset se ejecutara (falso positivo); RUN09 dio 5/7 | `psql` rechazaba el SQL con BOM | `reset_db.ps1` envía UTF-8 sin BOM | RUN10 7/7. Cerrada |
| INC-06 | RUN20: P27B y P27C fallaron | Defecto de la prueba (`$x = if...` desenrolla un arreglo en PowerShell 5.1) | Commit `3001569` | RUN21 11/11; RUN20 se conserva. Cerrada |
| INC-07 | El código Python de P29 llegaba alterado al contenedor | PowerShell 5.1 pierde las comillas dobles al llamar a un programa externo | Código enviado en Base64 (commit `b8118df`) | RUN37 y RUN38, 13/13. Cerrada |

Observación O-01: durante la revalidación de INC-04 el navegador sirvió un `script.js` en caché; no es una incidencia de código.
Hallazgos abiertos de interfaz: texto duplicado en el modal de sesión expirada, ícono de X roja en el modal de pedido parcial y cabecera apretada en móvil a 375 px.
No hay incidencias de código abiertas que impidan usar el sistema en el entorno evaluado.

## 9. Amenazas a la validez

- Datos pequeños y sintéticos: 3 productos, 3 clientes y pocas órdenes.
- Auth es un doble de prueba y el pago es un sandbox local: las conclusiones valen para el contrato simulado.
- Entorno local de un solo equipo, sin concurrencia ni latencia de red; Vault en modo DEV.
- Las pruebas las escribió y ejecutó el mismo equipo que implementó el sistema.
- Los fallos se simulan con `stop` y `pause`; no se probaron respuestas lentas ni caídas parciales.
- Móvil no ejecutado; la interfaz de v4 se apoya en RUN18 de v3 con frontend sin cambios.
- No se probó la caída de inventory, clients ni auth, ni un catálogo vacío. Los 502 y 503 de payments por fallo de orders no tienen prueba.
- No se midió rendimiento; no se concluye sobre tiempos ni carga.

## 10. Índice de evidencias

| Contenido | Ubicación |
|---|---|
| Línea base (v0) y suites de v1/v2 (RUN01–RUN05, E01–E09c) | `evidencias/v0_linea_base/`, `evidencias/v1_anterior/`, `evidencias/E0*.txt` |
| Verificación de integridad de v3 (E10) | `evidencias/E10_verificacion_integridad_v3.txt` |
| v3 automatizadas RUN11–RUN17, RUN20, RUN21 (salida, logs, persistencia, `ENTORNO_*`, `resumen_corridas_*.csv`) | `evidencias/v3/` |
| v3 interfaz RUN18 (capturas y logs por CID) | `evidencias/v3/ui/RUN18/`, `evidencias/v3/ui/RUN18_P*_logs.txt` |
| Intento inválido de P21 y capturas de INC-04 | `evidencias/v3/ui/RUN18_intento_invalido_P21/`, `INC04_antes_del_fix/`, `INC04_despues_del_fix/` |
| **v4 automatizadas RUN30–RUN38** (salida, logs por CID, persistencia, `ENTORNO_RUN30-RUN38.txt`, `resumen_corridas_RUN30-RUN38.csv`, `cids_RUN30-RUN38.csv`) | `evidencias/v4/` |
| v4 interfaz RUN39 (capturas) | `evidencias/v4/ui/` |
| Protocolo manual de interfaz con resultados de RUN18 | `evidencias/protocolo_ui_manual.md` |
| Scripts de captura y restauración | `scripts/`, `tests/` |

Los tokens y secretos se enmascaran antes de guardar. Los resultados originales, incluidos los fallos (RUN08, RUN09, RUN20), no se editan.
Los logs de Docker están en UTC; la hora de Chile es UTC−3.

## 11. Aportes por integrante

| Integrante | Aportes |
|---|---|
| Matías Castillo | Ejecutor de RUN18 (interfaz en escritorio). Repositorio y commits de su cuenta. [completar] |
| Freddy Jeldres | [completar] |
