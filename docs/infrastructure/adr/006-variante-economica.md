# ADR-006 — Variante económica de un solo nodo

- **Estado:** Aceptado (2026-11-30, Paula Caballero)
- **Ámbito:** stack nuevo `economica/`. No modifica los tres stacks existentes.

## Contexto

El Learner Lab tiene presupuesto limitado. La variante actual (ingesta, vector
y rag) ronda 0,29 USD/h encendida (cifra del encargo, **estimada, no medida**: no se
ha desplegado completa) y, apagada, siguen cobrando el ALB, las IP públicas
y EFS. Hace falta una forma de tener la aplicación disponible con el mínimo
gasto, sin cambiar el código ni la configuración funcional de la app.

## Decisión

Un stack Terraform independiente, `economica/` (State key
`economica/terraform.tfstate`, mismo bucket por cuenta que ADR-002):

- **Una EC2 `t3.medium`** (variable `instance_type`: `t3.medium`, `t3.large` o
  `t3a.medium`) con Docker Compose: nginx, frontend, backend, postgres,
  chromadb y ollama. La app es la misma: `rag/docker-compose.yml` sin
  cambios más un override, `economica/compose/docker-compose.economica.yml`.
- **Una sola AZ**, en la subred por defecto de la VPC por defecto. Sin EIP.
- **Acceso por SSM Session Manager, sin SSH**: la instancia no tiene
  `key_name` y el Security Group no abre el 22. Usa `LabInstanceProfile`.
- **ECR** (`playas-economica/backend` y `playas-economica/frontend`, etiquetas
  inmutables, scan on push, 3 imágenes conservadas). Las imágenes se
  construyen en la máquina del operador con los Dockerfiles de `rag/docker/`.
- **Disco de datos** EBS gp3 de 10 GB, cifrado, con `prevent_destroy`, montado
  en `/opt/playas-data` (postgres, chroma y modelos de ollama). El disco raíz
  (30 GB por defecto) también está cifrado y es desechable.
- **`.env` por Parameter Store `SecureString`**: `deploy.sh` sube `rag/.env`
  al parámetro `/playas-economica/app-env` y la instancia lo descarga con su
  rol. El archivo no pasa por user-data, Git, argumentos ni salida.
- `credit_specification { cpu_credits = "standard" }`: sin cargos por CPU
  sostenida.

## Alternativas descartadas

- **Fargate + ALB:** mantiene el ALB y las tareas con IP pública; es lo que
  hace cara la variante actual.
- **Serverless (Lambda, etc.):** exigiría cambiar la arquitectura de la app
  (LangGraph, Postgres, ChromaDB y Ollama son procesos persistentes).
- **Spot:** el Learner Lab no garantiza su disponibilidad; no se ha probado.

## Consecuencias

- **Sin alta disponibilidad ni autoescalado:** un único nodo en una AZ. Si la
  instancia o la AZ fallan, la app no responde hasta recrearla.
- **IP y DNS cambian en cada stop/start** (sin EIP). El `public_dns` del State
  puede estar desactualizado; `deploy.sh` lo lee de EC2.
- **Puerto 80 abierto a `0.0.0.0/0` por HTTP** (`app_ingress_cidrs` por
  defecto). Es el mismo riesgo aceptado que el ALB en
  [ADR-001](001-despliegue-por-cuenta.md): es HTTP sin cifrar, así que el
  login (credenciales) y el JWT viajan en claro. La mejora futura es poner
  HTTPS delante, por ejemplo CloudFront con un certificado de ACM; **no se
  implementa ahora**. Lo señaló la revisión de seguridad. Se puede
  restringir con `app_ingress_cidrs`.
- **IMDS con hop limit 1** (IMDSv2 obligatorio): los contenedores no obtienen
  credenciales de `LabInstanceProfile`; solo las usa el propio host.
- **El código llega por `git clone`** del repositorio público (`PLAYAS_REPO_URL`)
  en el SHA desplegado: hay que hacer **push antes del deploy**.
  `deploy.sh` comprueba que el commit existe en el remoto.
- **Parameter Store conserva las versiones anteriores** del `.env`
  (secretos antiguos incluidos); borrarlas es manual.
- **`POSTGRES_PASSWORD` solo se fija en el primer initdb**: cambiarla después
  en el `.env` no cambia la contraseña de la base ya inicializada.
- **Imágenes fijadas por etiqueta, no por digest** (`chromadb/chroma:1.3.5`,
  `ollama/ollama:0.40.19` y el SHA corto de Git en ECR).
- **El token de login de ECR queda ~12 h en la instancia** (en la
  configuración de Docker, tras `docker login`).
- El disco de datos nunca se reformatea: el user-data solo crea el sistema de
  archivos si `blkid` no detecta firma.
- Costes: ver la tabla medida en [`economica/README.md`](../../../economica/README.md#costes-medidos-el-2026-11-30).

## Verificación

- `cd economica && terraform init -backend=false && terraform test`
  (`tests/security.tftest.hcl`: `discos_cifrados`, `sg_solo_http_80`,
  `instancia`, `user_data`, `ecr`; `tests/lifecycle.tftest.hcl`).
- `test_economica_data_volume_keeps_prevent_destroy`,
  `test_economica_root_and_data_volumes_are_encrypted`,
  `test_economica_instance_has_no_key_name`,
  `test_economica_instance_ignores_ami_and_user_data`,
  `test_economica_creates_no_eip_iam_s3_or_ssm_parameter`
  (`rag/tests/unit/test_infra_data_protection.py`).
- `test_economica_empty_state_with_existing_resources_stops` y relacionadas
  (`rag/tests/unit/test_deploy_scripts_safety.py`): guardia de State vacío de
  `deploy.sh`.
- `economica/scripts/deploy.sh` comprueba antes de actuar: TTY, árbol Git
  limpio, commit publicado en el remoto, `rag/.env` con `JWT_SECRET_KEY`,
  `POSTGRES_PASSWORD` y una clave de LLM, plan sin destrucciones ni
  reemplazos, y `/api/health` al final.

## Validación (2026-11-30)

Primer despliegue real (commit `34efb7ea7e66`), ejecutado por Paula; la
verificación fue de solo lectura. Detalle enmascarado en
[evidencias/2026-11-30-economica.md](../evidencias/2026-11-30-economica.md).

- **Tiempo:** 16 min 24 s de extremo a extremo; plan de 8 add, 0 change,
  0 destroy. `/api/health` responde 200 en 0,19-0,35 s.
- **Memoria:** cabe en `t3.medium` con margen **en reposo** (unos 36 min tras
  el arranque): 1725 MiB disponibles de 3835, 46 MiB de swap usados, los seis
  contenedores con `RestartCount=0` y `OOMKilled=false`; los contenedores usan
  unos 1701 MiB de 3520 MiB de límites. `t3.large` no hace falta por ahora.
  No es una prueba de carga.
- **Costes medidos** (recursos reales × precios públicos de referencia, API
  de precios denegada; no es la factura): ≈ 0,051 USD/h encendida y
  ≈ 3,23 USD/mes apagada (EBS de 40 GB y ECR; con 3 imágenes por repo, hasta ~0,075 USD/mes de ECR). La cifra de la variante actual
  (~0,29 USD/h) sigue siendo una estimación.
- **Créditos de CPU (`standard`):** durante el despliegue el saldo bajó a unos
  0,016 y la CPU quedó limitada al 20 % base; después se recuperó. Sin coste
  extra, pero con carga sostenida las consultas irán lentas.
- **No verificado:** comportamiento bajo carga, swap por contenedor,
  recuperación tras stop/start y precios exactos por API. El cierre del
  registro (`REGISTER_ENABLED=false`) sí lo verificó Paula.
