# Proyecto Aroma & Cafe (Evaluacion 3 - Desarrollo Web y Movil)

Sistema de microservicios con API Gateway, Vault y PostgreSQL. La evaluacion pondera 80 % PROCESO
(criterios y pruebas definidos antes, evidencias trazables, repeticiones, incidencias, indicadores,
reproducibilidad) y 20 % funcionalidad. El codigo debe ser lo bastante solido para producir buenas
evidencias; NUNCA se debe afirmar algo que no se haya ejecutado.

Idioma de trabajo: espanol. Plataforma del usuario: Windows, PowerShell 5.1, Docker Desktop.

## Ubicacion
- Raiz del repo git y del `docker-compose.yml`: `aroma- backend\Aroma`. Todos los comandos `docker compose`
  y `git` se ejecutan AHI (ejecutarlos en la carpeta padre da "no configuration file provided").
- `Aroma y cafe/` = frontend entregable (nginx, puerto 8080).
- `Aroma- frontend/fronted_v2/` = linea base historica de la Unidad 2. No tocar ni entregar como actual.

## Arquitectura
| Servicio | Carpeta | Puerto host | Notas |
|---|---|---|---|
| api-gateway | api-gateway | 8000 | Auth antes de enrutar; orquesta la compra; lee el secreto interno de Vault (sin fallback: 503) |
| auth-service | auth-service | 8001 | DOBLE DE PRUEBA declarado: cuentas ficticias, tokens fijos, contrasenas con pbkdf2 + AUTH_PASSWORD_PEPPER |
| inventory-service | backend-api | 9000 | Publicado SOLO para la prueba P05 (acceso directo sin secreto -> 403) |
| orders-service | orders-service | interno 9001 | Estados PENDIENTE -> PAGADO / CANCELADO, idempotencia con ON CONFLICT |
| payments-service | payments-service | interno 9001 | Sandbox local (SANDBOX_LOCAL), idempotente |
| clients-service | clients-service | interno 9001 | Datos ficticios |
| graphql-gateway | graphql-gateway | 8002 | Agrega Clients + Orders; admin puede ver perfiles ajenos; limite de tamano y profundidad |
| vault | - | 8200 | Imagen hashicorp/vault:1.15 en modo DEV (memoria). `vault-init` carga el secreto en cada arranque |
| postgres-db | - | 5432 | postgres:15-alpine; publicado solo para diagnostico |

Flujo de compra (`POST /api/comprar`, exige X-Idempotency-Key): auth -> orden PENDIENTE -> descuento de stock
-> pago -> orden PAGADO. Cada paso es idempotente con la misma clave, asi un reintento completa lo pendiente
sin duplicar orden, cobro ni descuento. Stock insuficiente -> orden CANCELADO, sin cobro.

Variables (`.env`, NO se versiona; `.env.example` si): INTERNAL_SECRET, VAULT_TOKEN, DB_USER, DB_PASSWORD,
AUTH_PASSWORD_PEPPER, ALLOWED_ORIGINS, MAX_QUERY_DEPTH. Ningun servicio tiene secreto por defecto en codigo.

## Reglas de commits
- No agregues lineas Co-Authored-By ni de atribucion en los commits. No hagas push.

## Reglas de version y evidencia (criticas)
1. Las evidencias deben corresponder a una version declarada. `v2-sistema` = commit 49c6e2f (ya evaluado).
   `v3-sistema` = commit 8fa1949 (auth verificada). Version vigente: `v4-sistema` = commit 41b77c2 (payments valida la orden).
2. Cambiar codigo de un servicio, del compose, del frontend o de `.env.example` DESPUES de etiquetar una
   version crea una version nueva y obliga a repetir las pruebas afectadas. Antes de editar codigo del sistema,
   avisa al usuario y espera confirmacion. Tests, scripts y evidencias si pueden cambiar.
3. Dos commits por version: primero el codigo (y se etiqueta), luego pruebas/scripts/evidencias. Despues,
   guardar una verificacion `git diff --stat <tag> HEAD` excluyendo evidencias, tests y scripts (debe quedar vacia).
4. NUNCA borrar ni sobrescribir evidencias previas: `evidencias/v0_linea_base`, `evidencias/v1_anterior`,
   RUN08 y RUN09 (falsos positivos / fallos de entorno, conservados a proposito). No reutilizar IDs de RUN.
5. IDs: pruebas P01-P11 (API), P12-P13 (recuperacion), P14-P21 (interfaz manual), P22-P24 (identidad y Vault),
   P25-P28 (agregadas en v3: precio manipulado, cantidad invalida, persistencia, pago 409), P29 (agregada en v4: integridad de pagos).
   Siguiente RUN libre = RUN39. Siguiente INC libre = INC-08.
   Correlation ID = `<RUNxx>-<Pxx>`. Continuar la numeracion de RUN y de E (no repetir prefijos de E).
6. Si una prueba falla, guardar la salida tal cual, abrir incidencia con causa confirmada por logs y repetir
   tras corregir. No ajustar una prueba para que pase. Un fallo de entorno no es un defecto del sistema.
7. Resultados no ejecutados se declaran "no ejecutados"; nunca "aprobados". Las pruebas de movil son emulacion
   del navegador (375x667), no dispositivo fisico.
8. Antes de entregar evidencias, buscar secretos (valores reales de `.env`, tokens, Root Token y Unseal Key de
   Vault) en todo `evidencias/` incluidas las subcarpetas. No incluir `.env`, `.vscode/` ni archivos `.bak` en la entrega.

## Convenciones tecnicas
- Scripts `.ps1`: ASCII puro (sin acentos), compatibles con PowerShell 5.1 (sin `-SkipHttpErrorCheck`).
  Los scripts que fijan `$OutputEncoding = UTF8` pueden anadir BOM al enviar a `psql` (incidente de RUN08-RUN09):
  `reset_db.ps1` debe enviar UTF-8 sin BOM.
- Reset de datos: `.\scripts\reset_db.ps1` (restaura latte=15, espresso=20, capuchino=5; vacia orders, payments y
  movimientos). Una prueba que dependa del reset debe verificar su precondicion.
- Caida de Vault: usar `docker compose pause vault` / `unpause vault` (con `stop`/`start` Vault dev pierde el secreto).
- Evidencias en `evidencias/`; capturar con `.\scripts\capturar_evidencias_v4.ps1` y sanitizar secretos.
  NO volver a usar `capturar_evidencias.ps1` (v2): sobrescribe E01-E07.
- Logs con `[CID]`; el gateway, inventory, orders y payments registran la cadena de cada operacion.

## Limitaciones conocidas (declararlas, no ocultarlas)
- Auth es un doble de prueba (cuentas ficticias, tokens fijos). Todos los servicios comparten el mismo INTERNAL_SECRET:
  NO hay credenciales diferenciadas por servicio (observacion del profesor de la Unidad 2).
- El gateway concentra la orquestacion de la compra y guarda catalogo y precios (observacion del profesor).
- El stock reservado con una orden PENDIENTE no se libera si el usuario abandona.
- Desde v4 payments valida la orden contra orders-service (existencia, cliente, monto y estado PENDIENTE); orders confia en el client_id que envia el gateway.
- Pruebas automaticas solo en PowerShell (Windows); la interfaz se prueba manualmente (`evidencias/protocolo_ui_manual.md`).
- Puertos publicados para pruebas: 5432, 8001, 8200 y 9000. El readme de la Unidad 2 los contradice: reescribirlo.
- Analitica y gRPC: sin implementar; falta la decision escrita (ADR) que justifique por que no aplican.
- Una orden "perdida" en la numeracion (ej. IDs 1 y 3) es normal: ON CONFLICT DO NOTHING consume la secuencia.

## Pendiente (actualizar al avanzar)
- Interfaz sobre `v4-sistema`: P17, P19 y P20 (no ejecutadas).
- RUN19, interfaz en movil emulado (no ejecutada).
- Confirmacion de ADR-1 y ADR-2 por el equipo (en `readme.md`).
- Carpeta `informe/`.
- Video.
