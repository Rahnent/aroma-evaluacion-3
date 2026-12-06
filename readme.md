# Aroma & Café — Sistema de microservicios

Sistema de compra de una cafetería, construido con microservicios FastAPI (Python 3.10), PostgreSQL 15,
HashiCorp Vault y Docker Compose, más un frontend estático servido con nginx. Este documento describe
solo lo que existe en el repositorio hoy; lo que falta se indica como pendiente o como limitación.

## 1. Arquitectura y puertos

Todos los servicios corren en la red por defecto que Docker Compose crea para el proyecto. El navegador
solo necesita el frontend (8080), el API Gateway (8000) y el GraphQL Gateway (8002). Los demás puertos
publicados existen **solo para pruebas y diagnóstico**.

| Servicio | Carpeta | Puerto en el host | Función |
|---|---|---|---|
| frontend | `Aroma y cafe/` | 8080 | Interfaz web (nginx). Llama al API Gateway y al GraphQL Gateway. |
| api-gateway | `api-gateway/` | 8000 | Punto de entrada REST. Valida la sesión con auth-service antes de enrutar, lee el secreto interno de Vault y orquesta la compra. |
| graphql-gateway | `graphql-gateway/` | 8002 | Consulta `perfilCliente`, que agrega datos de clients-service y orders-service. Limita tamaño (1000 bytes) y profundidad (`MAX_QUERY_DEPTH`, por defecto 4) de las consultas. |
| auth-service | `auth-service/` | 8001 (**solo pruebas**) | Login y validación de tokens. Es un doble de prueba (ver sección 5). |
| inventory-service | `backend-api/` | 9000 (**solo pruebas**) | Stock y movimientos. Publicado solo para la prueba P05: un acceso directo sin `X-Gateway-Secret` debe recibir 403. |
| orders-service | `orders-service/` | sin publicar (9001 interno) | Órdenes con estados `PENDIENTE`, `PAGADO` y `CANCELADO`. |
| payments-service | `payments-service/` | sin publicar (9001 interno) | Pagos en un sandbox local (`SANDBOX_LOCAL`); no hay pasarela real. |
| clients-service | `clients-service/` | sin publicar (9001 interno) | Perfiles de clientes ficticios. |
| vault | imagen `hashicorp/vault:1.15` | 8200 (**solo pruebas**) | Modo DEV: guarda los secretos en memoria. |
| vault-init | imagen `hashicorp/vault:1.15` | — | Contenedor de un solo uso: en cada arranque carga `INTERNAL_SECRET` en `secret/gateway` (clave `backend_shared_secret`). |
| postgres-db | imagen `postgres:15-alpine` | 5432 (**solo diagnóstico**) | Base `aroma_db`. Cada servicio crea sus tablas al arrancar (`CREATE TABLE IF NOT EXISTS`). |

Comunicación interna: el api-gateway obtiene el secreto desde Vault y lo envía en la cabecera
`X-Gateway-Secret` a inventory, orders y payments. El graphql-gateway lo recibe por variable de entorno.
Si el api-gateway no puede leer el secreto de Vault (no responde en 3 segundos, error o secreto ausente),
responde **503** y no llama a ningún servicio interno. No existe un valor de respaldo en el código.

Todas las peticiones llevan un Correlation ID (`X-Correlation-ID`) que los servicios escriben en sus logs
como `[CID]`. Así se puede seguir la cadena completa de cada operación.

## 2. Flujo de compra, idempotencia y recuperación

`POST /api/comprar` en el api-gateway, con `Authorization: Bearer <token>` y la cabecera obligatoria
`X-Idempotency-Key`. Pasos:

1. **Auth**: el gateway valida el token con auth-service y obtiene el `client_id`. Sin sesión válida responde 401.
2. **Validación**: sin `X-Idempotency-Key` o con cantidad ≤ 0 responde 400; un producto desconocido da 404.
   El total se calcula con los precios que guarda el gateway (latte 3500, espresso 2500, capuchino 3200).
3. **Secreto**: lectura en Vault. Si falla, el gateway responde 503 **antes** de crear la orden: no queda
   ningún pedido y el reintento lo crea con normalidad.
4. **Orden `PENDIENTE`** en orders-service.
5. **Descuento de stock** en inventory-service. Si no hay stock suficiente, la orden pasa a `CANCELADO`,
   no se cobra y el gateway responde 400.
6. **Pago** en payments-service. Si payments no responde (inalcanzable o sin respuesta en el tiempo de
   espera), el gateway responde 503; si payments responde con un error, el gateway responde 402. En ambos
   casos la orden queda `PENDIENTE` y el reintento con la misma `X-Idempotency-Key` la reanuda.
7. **Cierre**: la orden pasa a `PAGADO`.

**Idempotencia.** La misma `X-Idempotency-Key` se usa en orden, descuento y pago. Orders y payments
guardan esa clave con restricción `UNIQUE` e insertan con `ON CONFLICT DO NOTHING`. Por eso:

- Reintentar una compra ya `PAGADO` devuelve la orden existente (`duplicado: true`) sin cobrar ni descontar otra vez.
- Reintentar una compra que quedó `PENDIENTE` (por ejemplo, porque cayó el pago) **reanuda** el flujo
  desde donde quedó (`reanudado: true`), sin duplicar orden, cobro ni descuento. Una caída de Vault no deja
  órdenes `PENDIENTE`, porque el gateway corta con 503 antes de crear la orden (paso 3).
- Reintentar una orden `CANCELADO` responde 409: hay que hacer un pedido nuevo con otra clave.

Como `ON CONFLICT DO NOTHING` consume la secuencia de IDs aunque no inserte, pueden aparecer saltos en la
numeración de órdenes (por ejemplo, 1 y 3). Es normal.

## 3. Cómo levantar el sistema

Requisitos: Windows con PowerShell 5.1 y Docker Desktop. Todos los comandos se ejecutan en esta carpeta
(la que contiene `docker-compose.yml`).

```powershell
# 1. Crear el archivo de variables y cambiar TODOS los valores de ejemplo
Copy-Item .env.example .env
notepad .env

# 2. Construir y levantar
docker compose up --build -d

# 3. Dejar los datos en el estado inicial
.\scripts\reset_db.ps1
```

Variables de `.env`: `INTERNAL_SECRET`, `VAULT_TOKEN`, `DB_USER`, `DB_PASSWORD`, `AUTH_PASSWORD_PEPPER`,
`ALLOWED_ORIGINS` y `MAX_QUERY_DEPTH`. Si falta alguna variable obligatoria, `docker compose` se detiene con
un mensaje `define ... en .env`. `.env` no se versiona; `.env.example` sí.

`reset_db.ps1` vacía `orders`, `payments` e `inventory_movements`, y restaura el stock (latte=15,
espresso=20, capuchino=5) y los tres clientes ficticios. Envía el SQL en UTF-8 sin BOM, porque con BOM
`psql` rechazaba la primera sentencia y el reset no se hacía (incidente de RUN08–RUN09).

Para simular la caída de Vault, usa `docker compose pause vault` y `docker compose unpause vault`.
Con `stop`/`start`, Vault DEV pierde el secreto, porque lo guarda en memoria.

## 4. Pruebas y evidencias

Las pruebas automáticas son scripts de PowerShell en `tests/`. Se ejecutan desde esta carpeta con el
sistema levantado. El Correlation ID de cada prueba es `<RUNxx>-<Pxx>`.

| Script | Pruebas | Uso |
|---|---|---|
| `tests\test_integracion.ps1` | P01–P11 (API) | `.\tests\test_integracion.ps1 -RunId RUNxx` |
| `tests\test_fallo_recuperacion.ps1` | P12 (caída de orders-service) | `.\tests\test_fallo_recuperacion.ps1 -RunId RUNxx` |
| `tests\test_pago_caido_recuperacion.ps1` | P13 (caída de payments-service) | `.\tests\test_pago_caido_recuperacion.ps1 -RunId RUNxx` |
| `tests\test_v3_identidad_vault.ps1` | P22–P24 (login, roles, caída de Vault) | `.\tests\test_v3_identidad_vault.ps1 -RunId RUNxx` |
| `tests\test_precio_manipulado.ps1` | P25 (precio manipulado en el body: se ignora, cobra 3500) | `.\tests\test_precio_manipulado.ps1 -RunId RUNxx` |
| `tests\test_cantidad_invalida.ps1` | P26 (cantidad 0 y -1: 400 sin efectos) | `.\tests\test_cantidad_invalida.ps1 -RunId RUNxx` |
| `tests\test_reinicio_persistencia.ps1` | P27 (persistencia tras `docker compose restart`) | `.\tests\test_reinicio_persistencia.ps1 -RunId RUNxx` |
| `tests\test_pago_409.ps1` | P28 (payments directo: idempotencia y 409) | `.\tests\test_pago_409.ps1 -RunId RUNxx` |

P25–P28 se capturan juntas en un solo RunId con
`.\scripts\capturar_evidencias_p25_p28.ps1 -Tag v3-sistema -RunId RUNxx` (salidas y logs filtrados por
`<RUNxx>-<Pxx>` en `evidencias\v3\`, con `ENTORNO_<RUNxx>.txt` y `resumen_corridas_<RUNxx>.csv`).

Las pruebas P14–P21 (interfaz en escritorio y en móvil emulado a 375×667 en el navegador, no en un
dispositivo físico) son manuales y se registran en `evidencias/protocolo_ui_manual.md`. Estado:

- RUN18 (escritorio): ejecutada; logs en `evidencias/v3/ui/RUN18_*_logs.txt`.
- RUN19 (móvil emulado): **pendiente, no ejecutada**.

Las salidas se guardan en `evidencias/`, una por ejecución. Las evidencias anteriores (`v0_linea_base/`,
`v1_anterior/` y los archivos `E01`–`E09c`) no se borran ni se sobrescriben, y los IDs de RUN no se reutilizan.

Para capturar evidencias sobre una versión etiquetada se usa `scripts\capturar_evidencias_v3.ps1`. Hay que
ejecutarlo desde esta carpeta, con el sistema ya reconstruido desde ese tag:

```powershell
.\scripts\capturar_evidencias_v3.ps1 -Tag v3-sistema -FirstRun 11
```

Ejecuta siete corridas consecutivas desde `-FirstRun`: dos de P01–P11, una de P12, dos de P13 y dos de P22–P24.
Guarda en `evidencias\v3\` la salida, los logs filtrados por Correlation ID y la persistencia de cada corrida,
junto con un archivo `ENTORNO_*` y un `resumen_corridas_*.csv`. Antes de guardar, oculta los tokens y los
valores de `INTERNAL_SECRET`, `AUTH_PASSWORD_PEPPER`, `VAULT_TOKEN` y `DB_PASSWORD`. Si el tag no existe, el
sistema no responde o ya hay evidencias de ese rango de RUN, se detiene sin escribir nada. El script anterior,
`scripts\capturar_evidencias.ps1`, corresponde a v2 y no debe volver a usarse: escribe sobre `E01`–`E07`.

Estado de las ejecuciones registradas:

- RUN01–RUN05 (P01–P13): sobre `v2-sistema` (commit 49c6e2f).
- RUN08: 7/7, pero es un **falso positivo** (el reset no se ejecutó). RUN09: 5/7, por un fallo de entorno
  (datos de RUN08 sin borrar). RUN10: 7/7. Las tres corrieron sobre el código de autenticación nuevo
  **antes** de etiquetar `v3-sistema`; se conservan como registro del incidente, no como resultado de v3.
- RUN11–RUN17, RUN20 y RUN21: sobre `v3-sistema` (commit 8fa1949), en `evidencias\v3\` (RUN18–RUN19 son las
  pruebas manuales de interfaz):

  | RUN | Pruebas | Resultado |
  |---|---|---|
  | RUN11 | P01–P11 | 11/11 |
  | RUN12 | P01–P11 (repetición) | 11/11 |
  | RUN13 | P12 | 3/3 |
  | RUN14 | P13 | 2/2 |
  | RUN15 | P13 (repetición) | 2/2 |
  | RUN16 | P22–P24 | 7/7 |
  | RUN17 | P22–P24 (repetición) | 7/7 |
  | RUN20 | P25–P28 | 9/11: P25 2/2, P26 2/2, P27 1/3, P28 4/4 (P27B y P27C fallidas por INC-06, defecto de la prueba) |
  | RUN21 | P25–P28 (repetición tras corregir P27) | 11/11: P25 2/2, P26 2/2, P27 3/3, P28 4/4 |

  RUN20 se conserva tal cual, con el FAIL de P27B y P27C; ver INC-06.

- **INC-06: defecto de la prueba P27, no del sistema.**
  - *Síntoma (RUN20):* P27B y P27C fallaron con `pagos=` y `pedidos con id=1:` vacíos
    (`evidencias/v3/RUN20_P27_salida.txt`).
  - *Causa:* en Windows PowerShell 5.1, `$x = if (...) { @(...) } else { @() }` desenrolla un arreglo de un
    solo elemento y deja en `$x` un objeto suelto; `.Count` de un `PSCustomObject` sale vacío en 5.1, así que
    la comparación con 1 fallaba. El sistema respondió bien: `RUN20_P27_logs.txt` registra
    `SELECT payments order_id=1 -> 1 fila(s)` (CID RUN20-P27B) y `Agregación GraphQL exitosa para 'cliente_1'
    (1 pedidos)` (CID RUN20-P27C), y la BD era igual antes y después del reinicio.
  - *Corrección:* commit `3001569` ("tests: corrige conteo de arreglos en P27 (INC-06)"): `@()` envuelve el
    `if` completo (`$pagos = @(if (...) {...})`, igual para `$ped`). No se tocó código del sistema.
  - *Resultado:* RUN21 sobre `v3-sistema` (8fa1949): P27 3/3 (P27A, P27B y P27C aprobadas;
    `evidencias/v3/RUN21_P27_salida.txt`), y la suite P25–P28 11/11.

- Integridad: `evidencias/E10_verificacion_integridad_v3.txt` registra que el código de HEAD no difiere de
  `v3-sistema` (salida vacía de `git diff --stat` excluyendo evidencias, tests, scripts y `.md`). Las
  evidencias de v3 están en `evidencias/v3/` (interfaz manual en `evidencias/v3/ui/`).

## 5. Autenticación (doble de prueba)

`auth-service` **no es un proveedor de identidad real**; es un doble de prueba declarado:

- Tres cuentas ficticias: `camila@aroma.cl` (cliente_1), `diego@aroma.cl` (cliente_2) y `admin@aroma.cl`
  (admin_1, rol `admin`). Todas usan la contraseña de prueba `123456`.
- Las contraseñas no se guardan en claro. Se guarda su hash PBKDF2-HMAC-SHA256 (120 000 iteraciones) con
  una sal por cuenta y un pepper que llega por la variable `AUTH_PASSWORD_PEPPER`. El hash se compara en
  tiempo constante, y también se calcula para correos inexistentes.
- Un correo desconocido o una contraseña incorrecta reciben 401.
- Los tokens son **fijos** (no expiran ni se firman). El valor especial `token-expirado` simula una sesión
  vencida.
- Roles: la única diferencia entre `admin` y `cliente` es que admin puede consultar en GraphQL el perfil de
  otro cliente; un cliente solo puede ver el suyo. No existen otras operaciones exclusivas de admin.

## 6. Limitaciones conocidas

- La autenticación es un doble de prueba (cuentas ficticias, tokens fijos que no expiran ni se firman).
- Credenciales internas compartidas: todos los servicios usan un único `INTERNAL_SECRET`; no hay
  credenciales diferenciadas por servicio (observación del profesor en la Unidad 2).
- El 409 de payments (misma clave de idempotencia con datos distintos) solo se prueba con una llamada
  directa a payments (P28, RUN20 y RUN21); no hay prueba a través del gateway.
- El `docker-compose.yml` no define un volumen para Postgres: los datos sobreviven a `docker compose restart`,
  pero se pierden con `docker compose down` (el contenedor nuevo arranca con la base vacía).
- Interfaz: el modal de sesión expirada muestra duplicado el texto "Inicia sesión nuevamente"; el modal de
  pedido parcial muestra un ícono de X roja; la cabecera queda apretada en móvil a 375 px.
- El gateway concentra la orquestación de la compra y guarda el catálogo y los precios (observación del
  profesor). Ver ADR-1.
- El stock reservado por una orden `PENDIENTE` no se libera si el usuario abandona la compra.
- Payments no verifica que la orden exista ni que el monto coincida; orders confía en el `client_id` que
  le envía el gateway.
- Vault corre en modo DEV, en memoria (sin sellado real); `vault-init` vuelve a cargar el secreto en cada arranque.
- Las pruebas automáticas existen solo en PowerShell (Windows); la interfaz se prueba de forma manual.
- Puertos publicados solo para pruebas o diagnóstico: 5432, 8001, 8200 y 9000. En un despliegue real no
  deberían publicarse.
- No hay analítica ni gRPC. Ver ADR-2.
- Los saltos en la numeración de órdenes son normales (ver sección 2).

## 7. Decisiones de arquitectura (ADR)

### ADR-1: La orquestación de la compra vive en el API Gateway

> [PENDIENTE DE CONFIRMAR POR EL EQUIPO]

- **Contexto.** La compra toca tres servicios (orders, inventory, payments) y debe poder reintentarse sin
  efectos duplicados.
- **Decisión.** El api-gateway ejecuta los pasos en orden, con una sola clave de idempotencia compartida.
  Cada servicio es idempotente con esa clave.
- **Motivo.** Con un solo punto de control, la secuencia y la recuperación (reanudar una orden `PENDIENTE`)
  quedan en un único archivo y se pueden seguir en los logs con un Correlation ID. Así se evita agregar un
  bróker de mensajes o un servicio de sagas, que el alcance del proyecto no justificaba.
- **Consecuencias.** El gateway deja de ser un simple enrutador: conoce el negocio (pasos, catálogo y
  precios) y es un punto único de fallo. Si el proyecto creciera, la alternativa sería extraer un servicio
  de compras dedicado o una saga coreografiada con eventos.

### ADR-2: No se implementan analítica ni gRPC

> [PENDIENTE DE CONFIRMAR POR EL EQUIPO]

- **Contexto.** Se evaluó agregar un servicio de analítica y comunicación interna por gRPC.
- **Decisión.** No implementarlos en esta versión.
- **Motivo.** Ningún flujo actual los necesita. Las consultas agregadas que pide la interfaz (perfil y
  pedidos) ya las cubre GraphQL, y el volumen de llamadas internas es bajo, así que REST/JSON basta y se
  puede depurar con los mismos logs y scripts. Agregar gRPC exigiría contratos `.proto`, generación de código
  y nuevas pruebas sin un requisito que lo justifique; la analítica no tiene datos ni consumidores definidos.
- **Consecuencias.** No hay métricas de negocio ni comunicación binaria entre servicios. Si aparecen esos
  requisitos, se revisará esta decisión.
