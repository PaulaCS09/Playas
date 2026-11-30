# Despliegue con `scripts/playas.sh`

La CLI no sustituye a los scripts existentes: los ejecuta en orden y añade
comprobaciones de solo lectura. Ningún comando ejecuta `destroy`,
`-auto-approve`, `-migrate-state`, `import`, `state rm/push` ni `force-unlock`. Esto lo verifica una comprobación estática por texto de los `*.sh` versionados
(`terraform … import|destroy|-destroy|state rm|mv|push`, `-migrate-state`, `force-unlock`; con
`-chdir`, continuaciones, pipes y `$(…)`/backticks; ignora mensajes echo/log) que no detecta
invocaciones construidas indirectamente (subcomando en variable o `eval`). `-auto-approve` se
comprueba solo en los `deploy.sh` de los tres stacks, el bastion y `scripts/playas.sh`. Ver O1 en
[CONTROLS.md](CONTROLS.md).

| Comando | Cambia AWS | Notas |
|---|---|---|
| `doctor` | no | Herramientas, Terraform 1.17.1, región, credenciales, cuenta, `backend.hcl`, bucket del state, states locales, permisos de tfvars, contratos (rechaza placeholders; avisa si `legacy_public_service_access=true`) |
| `bootstrap [--verify-only]` | sí (solo el bucket del state) | `scripts/bootstrap_tfstate_bucket.sh`; pide confirmación |
| `plan <stack\|all>` | no (toma y libera el lock) | `init` con backend S3 + `plan -input=false`; no guarda planes |
| `deploy <stack\|all>` | sí | `<stack>/scripts/deploy.sh`; apply interactivo |
| `status` | no | State por stack, locks, EC2, EIP (cuenta y avisa si no son 2 o si alguna no está asociada; no imprime IPs), ECS, ALB, EFS, costes fijos |
| `health` | no | ChromaDB heartbeat, Ollama `/api/tags`, `/api/health`, `/api/ready`, `/` y targets del ALB |
| `backup-state <stack\|all>` | no | `state pull` → GPG, fuera del clon |
| `start` / `stop` | sí | `rag/infrastructure/scripts/{start,stop}.sh`; exige terminal interactiva y escribir literalmente `start` o `stop` (`cmd_compute` en `scripts/playas.sh`) |
| `test [static\|unit\|all]` | no | Las mismas validaciones que la CI, sin credenciales |

## Requisitos

Terraform 1.17.1, AWS CLI v2, curl, openssl, git; además docker (imágenes de
rag), session-manager-plugin (ECS Exec), uv (importación a ChromaDB y tests) y
gpg (respaldos). `doctor` indica cuáles faltan.

Credenciales del Learner Lab en el entorno (*AWS Details → AWS CLI*):

```bash
export AWS_ACCESS_KEY_ID=… AWS_SECRET_ACCESS_KEY=… AWS_SESSION_TOKEN=…
export AWS_REGION=us-east-1
export RAG_EXPECTED_AWS_ACCOUNT_ID=<12 dígitos>   # recomendado: evita operar en otra cuenta
```

## Primer despliegue en una cuenta nueva

```bash
scripts/playas.sh doctor                       # 1. corregir los errores que indique
scripts/playas.sh bootstrap                    # 2. bucket del state (escribir 'si'; ver nota)
cp backend.hcl.example backend.hcl             #    y sustituir <ACCOUNT_ID>
cp vector-infraestructura/terraform.tfvars.example vector-infraestructura/terraform.tfvars
chmod 600 vector-infraestructura/terraform.tfvars   # 3. ajustar operator_cidr_blocks, etc.
scripts/playas.sh plan ingesta                 # 4. revisar
# En AWS Academy NO ejecutar: ver nota L1 tras este bloque
ALLOW_EMPTY_STATE=1 scripts/playas.sh deploy ingesta
#    copiar el s3_bucket_name mostrado a rag/infrastructure/terraform.tfvars
ALLOW_EMPTY_STATE=1 scripts/playas.sh deploy vector
#    añadir al menos una API key de LLM a rag/infrastructure/terraform.tfvars
scripts/playas.sh doctor                       # 5. contratos de rag completos
ALLOW_EMPTY_STATE=1 scripts/playas.sh deploy rag
scripts/playas.sh health                       # 6. comprobar
scripts/playas.sh backup-state all             # 7. copia cifrada fuera de AWS
```

> **AWS Academy (L1).** No relances `deploy ingesta`: una SCP del Learner Lab deniega
> `s3:GetBucketObjectLockConfiguration` y el apply falla. Escribe a mano
> `s3_bucket_name = "rag-playas-data-<cuenta>"` en `rag/infrastructure/terraform.tfvars`.
> En una cuenta nueva donde el bucket de datos aún no existe, su creación inicial en Academy
> también está pendiente de [ADR-007](adr/007-bucket-datos-learner-lab.md): escribir el nombre a mano hace pasar `doctor`, pero no crea el bucket.
> Detalle y estado en [L1](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura).

Antes de escribir `si`, si `RAG_EXPECTED_AWS_ACCOUNT_ID` no está exportada,
`bootstrap` pide escribir el ID de la cuenta detectada (`cmd_bootstrap` en `scripts/playas.sh`);
conviene exportarla para evitar operar en otra cuenta.

`ALLOW_EMPTY_STATE=1` se pone solo como prefijo de esa ejecución. Aun con ella,
el deploy se detiene si la key del stack tuvo versiones en el bucket, si ya
existen recursos del stack o si no se escribe el nombre del stack.

`plan rag` antes de `deploy vector` falla por falta de variables: es el
orden de dependencias, no un error.

## Actualizaciones

```bash
scripts/playas.sh doctor
scripts/playas.sh plan <stack>        # revisar el plan
scripts/playas.sh deploy <stack>      # Terraform muestra el plan otra vez y pide 'yes'
```

Si el plan que muestra `deploy` difiere del revisado con `plan`, responder
`no` y revisar. Cualquier `destroy` o reemplazo del EFS, las EC2 vectoriales o el
bucket de datos está bloqueado por `prevent_destroy`; no desactivarlo sin una decisión
explícita.

## Alternativa: despliegue desde un bastion

El despliegue oficial es desde WSL con `scripts/playas.sh`. `scripts/deploy_bastion_ec2.sh`
(EC2 temporal con las herramientas instaladas) es una alternativa; su detalle está en la
sección [Alternativa: desplegar desde una EC2 bastion](#alternativa-desplegar-desde-una-ec2-bastion)
de la variante escalable (más abajo). Límites que conviene
conocer (todos verificables en el script):

- **No despliega ingesta.** Solo ejecuta `vector-infraestructura/scripts/deploy.sh` y
  `rag/infrastructure/scripts/deploy.sh` (pasos "Desplegando infraestructura vectorial" y "Desplegando aplicación RAG"). `s3_bucket_name` debe
  venir de un despliegue previo de ingesta (`scripts/playas.sh deploy ingesta`); en AWS Academy,
  mientras siga [L1](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura), se escribe a mano con el patrón `rag-playas-data-<cuenta>`.
- **Clona `https://github.com/jpospinalo/playas.git`** (`REPO_URL`) y, si
  `~/playas` ya existe, se detiene si la rama no es `main` (variable `BRANCH`).
- **No copia `vector-infraestructura/terraform.tfvars`** (copia `backend.hcl`, la clave de
  OpenAI por stdin y, por `scp`, el último export `data/*.jsonl.gz` y `data/seed_users.sql`
  si existen). Paso manual en el bastion, antes de repetir o continuar el despliegue de
  vector (`vector-infraestructura/scripts/deploy.sh` se detiene si falta
  `legacy_public_service_access`):

  ```bash
  ssh -i /ruta/a/vockey.pem ubuntu@<IP-del-bastion>
  cd ~/playas/vector-infraestructura
  umask 077
  cp terraform.tfvars.example terraform.tfvars   # queda con permisos 600
  # editar: legacy_public_service_access (true/false) y
  # operator_cidr_blocks = ["<IP pública del bastion>/32"]
  ```

## Respaldo cifrado del state

```bash
# Con clave pública (recomendado; sin interacción):
PLAYAS_BACKUP_GPG_RECIPIENT=<id o correo de la clave> scripts/playas.sh backup-state all
# Sin clave: gpg pide una frase de paso (AES256), requiere terminal.
scripts/playas.sh backup-state all
```

- El state se lee con `terraform state pull` a memoria y se cifra
  directamente: nunca se escribe en claro en disco.
- Destino: `PLAYAS_STATE_BACKUP_DIR` (default `~/playas-state-backups`, 700),
  archivos `<stack>-<UTC>.tfstate.gpg` (600) con su `.sha256`. Se rechaza un
  destino dentro del clon.
- Debe ejecutarse desde el equipo del integrante (fuera de AWS); en una EC2
  la CLI avisa. Copiar después los `.gpg` a un almacenamiento personal.
- Restaurar es manual: `gpg --decrypt` y seguir "Recuperar una versión
  anterior del state" en el README raíz. Antes, preferir las versiones del
  propio bucket (versionado activado).

## Validación local y CI

```bash
scripts/playas.sh test static   # fmt, validate, terraform test (mock), shellcheck
scripts/playas.sh test unit     # tests de scripts con aws/terraform falsos
```

El job `infra-static` de `.github/workflows/ci.yml` ejecuta
`scripts/playas.sh test static`; `rag-test` ejecuta todos los tests unitarios.
Ninguno usa credenciales ni backend.

## Variante económica

El stack `economica/` se despliega con su propio script, no con
`scripts/playas.sh` (la integración de `deploy`, `start` y `stop` está
pendiente; solo `test static` lo cubre). Requiere `backend.hcl`, `rag/.env` y
haber hecho push del commit; la primera vez se ejecuta
`ALLOW_EMPTY_STATE=1 economica/scripts/deploy.sh` y, para redesplegar solo la
app, `economica/scripts/deploy.sh --skip-apply`. Pasos, start/stop y
recuperación en [`economica/README.md`](../../economica/README.md); guía de
instalación paso a paso en el [README raíz](../../README.md#instalación-paso-a-paso-variante-económica);
decisión en [ADR-006](adr/006-variante-economica.md).

## Variante escalable

Guía del despliegue en tres stacks (ingesta, vector y rag) con ALB, ECS Fargate,
EFS y dos EC2. Antes estaba en el README raíz. La operación del Terraform State
(migración, rollback y recuperación de versiones) sigue en
[Terraform State remoto](../../README.md#terraform-state-remoto).

La guía siguiente describe el despliegue AWS con HTTP. Provisionar o importar
datos no es lo mismo que encender una aplicación ya desplegada: para uso diario
consultar [encendido y apagado](#apagarencender-el-cómputo-ahorro-de-costos).

### Requisitos previos

| Herramienta | Versión mínima |
|---|---|
| Terraform | 1.17.1 (`~> 1.17.1`) |
| AWS CLI | 2.x |
| Session Manager Plugin (AWS) | cualquiera |
| Docker | 24.x |
| Python + uv | cualquiera |

**Credenciales AWS** con permisos para EC2, ECS, ECR, ALB, EFS y IAM (rol `LabRole` en AWS Academy):

> No es necesario configurar credenciales si se usa una máquina Cloud9, pero esta debe tener al menos 100 GB en disco.

```bash
export AWS_ACCESS_KEY_ID=...
export AWS_SECRET_ACCESS_KEY=...
export AWS_SESSION_TOKEN=...      # solo AWS Academy
```

- **Instalar Terraform (Ubuntu):**

```bash
wget -O - https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(grep -oP '(?<=UBUNTU_CODENAME=).*' /etc/os-release || lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update && sudo apt install terraform
```

- **Instalar uv:**

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
```

- **Instalar Session Manager Plugin (Ubuntu):** requerido por `deploy.sh` para el paso de ECS Exec (`aws ecs execute-command`) que importa los usuarios semilla a PostgreSQL.

```bash
# x86_64 (usar ubuntu_arm64 en la URL si `uname -m` devuelve aarch64)
curl "https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb" -o session-manager-plugin.deb
sudo dpkg -i session-manager-plugin.deb
session-manager-plugin   # debe responder "was installed successfully"
```

### Despliegue automático

`scripts/playas.sh` es el punto de entrada de operación: reutiliza los scripts
de esta sección y añade comprobaciones de solo lectura.

```bash
scripts/playas.sh doctor              # herramientas, credenciales, cuenta, backend y contratos
scripts/playas.sh bootstrap           # bucket del Terraform State (una vez por cuenta)
scripts/playas.sh plan all            # init + plan de ingesta → vector → rag, sin aplicar
scripts/playas.sh deploy <stack|all>  # deploy.sh de cada stack, apply interactivo
scripts/playas.sh status | health     # estado, costes fijos y health checks
scripts/playas.sh backup-state all    # copia cifrada (GPG) del state fuera de AWS
scripts/playas.sh test                # validaciones locales (las mismas que la CI)
```

Arquitectura, orden de despliegue, AWS Academy y resolución de problemas:
[docs/infrastructure/](README.md).

> **Primer despliegue en una cuenta de Learner Lab nueva** (sin state en S3):
>
> 1. Crear el bucket del state y `backend.hcl` (ver
>    [Terraform State remoto](../../README.md#terraform-state-remoto), paso 1).
> 2. Ejecutar los `deploy.sh` (o el bastion) con `ALLOW_EMPTY_STATE=1`
>    **solo en esa ejecución**, como prefijo del comando, sin exportarla:
>
>    ```bash
>    ALLOW_EMPTY_STATE=1 ./ingesta/infrastructure/scripts/deploy.sh
>    ALLOW_EMPTY_STATE=1 ./vector-infraestructura/scripts/deploy.sh
>    ALLOW_EMPTY_STATE=1 ./rag/infrastructure/scripts/deploy.sh
>    # o, desde el bastion:
>    ALLOW_EMPTY_STATE=1 BASTION_SSH_CIDR=<ip>/32 KEY_FILE=… ./scripts/deploy_bastion_ec2.sh
>    ```
>
> Sin la variable, un state remoto vacío detiene el despliegue: en una cuenta
> que ya tiene recursos indica un bucket o una key equivocados. Con ella, el
> script se detiene igualmente si la key tuvo versiones o si ya existen
> recursos del stack, y pide escribir el nombre del stack para confirmar (ver
> [Comportamiento de los scripts con backend S3](../../README.md#3-comportamiento-de-los-scripts-con-backend-s3)).
> No usarla si existe un state local: ese caso es una migración o, fuera de la
> copia autoritativa, un state antiguo que hay que apartar (ver
> [Terraform State remoto](../../README.md#terraform-state-remoto), paso 2).

#### 1. Infraestructura vectorial (ChromaDB + Ollama en EC2)

El script crea las EC2 con IP estática, actualiza las variables de entorno del proyecto con las IPs resultantes e importa los datos en ChromaDB:

```bash
./vector-infraestructura/scripts/deploy.sh
```

Los scripts de despliegue requieren una terminal interactiva: `terraform apply`
muestra el plan y espera confirmación humana (`--auto-approve` no está
permitido, y el script se detiene si `TF_CLI_ARGS*` o `TF_INPUT` están
definidas). Antes de cada apply respaldan el state en `~/tfstate-backups/`
(configurable con `TFSTATE_BACKUP_DIR`), fuera del clon y con permisos `600`:
el archivo local o, con backend S3, `terraform state pull` (ver
[Terraform State remoto](../../README.md#terraform-state-remoto)).

Al finalizar, `rag/.env` y `rag/infrastructure/terraform.tfvars` quedan actualizados con `CHROMA_HOST` y `OLLAMA_BASE_URL`.

#### 2. Aplicación RAG en ECS Fargate

El paso anterior generó `rag/infrastructure/terraform.tfvars` con `postgres_password` y `jwt_secret_key` ya completados. Solo falta agregar al menos una API key de LLM:

```hcl
# Al menos una de las siguientes
openai_api_key     = "..."   # OpenAI (prioridad 1)
openrouter_api_key = "..."   # OpenRouter (prioridad 2)
google_api_key     = "..."   # Gemini (prioridad 3)
```

Despliega la infraestructura ECS, construye las imágenes y las sube a ECR:

```bash
./rag/infrastructure/scripts/deploy.sh
```

Si un security group existe en AWS con un ID distinto al del state, el script
se detiene sin modificar el state e indica los comandos `state rm`/`import`
para que una persona los revise y ejecute manualmente.

#### 3. Verificar

```bash
# URL pública
terraform -chdir=rag/infrastructure output -raw alb_url

# Logs en tiempo real
aws logs tail /ecs/rag-playas-prod-app      --region us-east-1 --follow
aws logs tail /ecs/rag-playas-prod-frontend --region us-east-1 --follow
```

La salida `alb_url` ya incluye `http://`; no agregar otro prefijo:

- `/` → Frontend Next.js
- `/api/` → Backend FastAPI
- `/api/health` → Healthcheck

#### 4. Exportar la base de datos PostgreSQL

Fargate no permite `docker cp` ni montar el volumen EFS directamente, así que
el script sube el dump a un bucket S3 puente (vía URL prefirmada) y luego lo
descarga localmente en `data/backups/`:

```bash
./rag/infrastructure/scripts/export_postgres.sh --bucket <nombre-bucket-s3>
```

Por defecto conserva la copia en el bucket S3; usar `--delete-remote` para
borrarla tras la descarga. Requiere el Session Manager Plugin (mismo requisito
que `deploy.sh`, usa `aws ecs execute-command`).

El dump contiene datos personales: la copia local queda con permisos `600` y la
URL prefirmada de subida caduca a los 10 minutos. Como se firma antes de
`pg_dump`, una base muy grande puede hacer que la subida falle con HTTP 403; en
ese caso el script se detiene sin dejar un dump local incompleto.

#### Alternativa: desplegar desde una EC2 bastion

Si no quieres instalar Terraform, Docker, AWS CLI, etc. localmente, `scripts/deploy_bastion_ec2.sh`
crea una EC2 temporal que hace todo el trabajo por ti: instala las dependencias, clona el
repositorio y ejecuta los pasos 1 y 2 del despliegue automático descritos arriba.

Requisitos:

- Key pair `vockey` ya creado en EC2 (estándar en AWS Academy) y su `.pem` descargado localmente
- `rag/.env` con `OPENAI_API_KEY` configurada (se transfiere a la EC2 por stdin, nunca queda
  expuesta en logs ni en el script)
- `backend.hcl` en la raíz del repositorio (bucket del state de tu cuenta; ver
  [Terraform State remoto](../../README.md#terraform-state-remoto)). Antes de crear el security group o la
  EC2, el script valida en local `backend.hcl` y el bucket igual que los `deploy.sh`
  (paso 3 de esa sección) y después lo copia al bastion.
- `BASTION_SSH_CIDR` con la IP pública autorizada para SSH, con máscara `/32`. El script
  rechaza `0.0.0.0/0`. Si reutiliza el security group del bastion, se detiene cuando alguna
  regla que alcance el puerto 22/tcp (IPv4 o IPv6, protocolo `-1` o un rango de puertos)
  admite un origen distinto de `BASTION_SSH_CIDR`, y muestra el comando `revoke` para que una
  persona lo ejecute. Si falta la regla `/32`, muestra el security group, la IP y la regla
  `tcp/22` que va a crear, y la añade.
- Una terminal interactiva: cada `terraform apply` se ejecuta por `ssh -t` y pide confirmación.
  Para que un corte de red no interrumpa un apply, conviene trabajar dentro de `tmux` en la
  máquina local.

```bash
BASTION_SSH_CIDR=203.0.113.10/32 KEY_FILE=/ruta/a/vockey.pem ./scripts/deploy_bastion_ec2.sh
```

La EC2 (`m4.large`, Ubuntu 24.04, 50GB, instance profile `LabInstanceProfile`) queda como bastion
tras el despliegue — puedes conectarte por SSH para depurar o repetir pasos manualmente. El script
imprime cada paso que ejecuta, tanto localmente como dentro de la instancia.

> **Límites del bastion** (detalle en
> [DEPLOYMENT.md](#alternativa-despliegue-desde-un-bastion)):
> el despliegue oficial es desde WSL con `scripts/playas.sh`; el bastion no despliega
> ingesta (`s3_bucket_name` debe venir de un despliegue previo), clona
> `jpospinalo/playas` y exige la rama `main`, y no copia
> `vector-infraestructura/terraform.tfvars`: créalo en el bastion con `umask 077` a partir de
> `terraform.tfvars.example`, con `legacy_public_service_access` y la IP pública del bastion
> `/32` en `operator_cidr_blocks`.

Usa `BOOTSTRAP_ONLY=1` para solo aprovisionar la EC2 e instalar dependencias (git, Docker,
Terraform, AWS CLI, uv, Session Manager Plugin) sin ejecutar los despliegues de Terraform:

```bash
BOOTSTRAP_ONLY=1 BASTION_SSH_CIDR=203.0.113.10/32 KEY_FILE=/ruta/a/vockey.pem ./scripts/deploy_bastion_ec2.sh
```

Si ya existe una instancia bastion (`rag-playas-bastion`) corriendo, el script la reutiliza en
vez de crear una nueva.

> Si el bastion ya tiene `~/playas`, el script no lo borra: copia los
> `terraform.tfstate*` a `~/tfstate-backups/pre-pull-<fecha>/` y actualiza el
> clon con `git pull --ff-only` (los states y tfvars están ignorados por Git).
> Esas copias siguen dentro de la cuenta del Learner Lab: el responsable de
> infraestructura debe resguardar los states fuera de AWS antes de repetir el
> despliegue. No usar este script para encendido/apagado diario.
>
> El script se detiene sin actualizar el clon si `~/playas` no está en `main` o
> tiene cambios en archivos versionados (por ejemplo, un `.terraform.lock.hcl`
> reescrito por un `init -upgrade` antiguo o un `data/seed_users.sql` copiado
> distinto del versionado). Revisarlos con `git -C ~/playas status` y
> `git -C ~/playas diff`, y descartarlos o guardarlos manualmente antes de repetir.
>
> Si la ejecución termina antes de configurar la API key (por ejemplo, porque se
> rechazó el primer apply), el script borra `~/.openai_api_key` del bastion; si no
> lo consigue, lo indica para borrarlo manualmente.


### Despliegue manual

#### 1. Infraestructura vectorial (ChromaDB + Ollama en EC2)

```bash
cd vector-infraestructura
terraform init -backend-config=../backend.hcl   # ver "Terraform State remoto"
terraform apply

# Ver las IPs asignadas
terraform output
```

Actualiza manualmente `rag/.env` y `rag/infrastructure/terraform.tfvars` con los valores obtenidos:

```bash
# rag/.env
CHROMA_HOST=<chromadb_public_ip>
OLLAMA_BASE_URL=http://<ollama_public_ip>:11434

# rag/infrastructure/terraform.tfvars
chroma_host     = "<chromadb_public_ip>"
ollama_base_url = "http://<ollama_public_ip>:11434"
```

Importa los datos en ChromaDB una vez que la instancia esté disponible:

```bash
cd rag
uv run python3 ../data/import_to_chromadb.py \
  ../data/<archivo>.jsonl.gz \
  --host <chromadb_public_ip> \
  --port 8000
```

#### 2. Aplicación RAG en ECS Fargate

Configura las variables de entorno:

```bash
cp rag/infrastructure/terraform.tfvars.example rag/infrastructure/terraform.tfvars
# Editar terraform.tfvars con todos los valores requeridos
```

Inicializa Terraform, aplica la infraestructura, construye las imágenes y fuerza el redespliegue:

```bash
cd rag/infrastructure
terraform init -backend-config=../../backend.hcl
terraform apply

./scripts/push_images.sh

aws ecs update-service --cluster rag-playas-prod --service rag-playas-prod-app \
  --force-new-deployment --region us-east-1

aws ecs update-service --cluster rag-playas-prod --service rag-playas-prod-frontend \
  --force-new-deployment --region us-east-1
```

### Arquitectura desplegada

```
Internet
   └── ALB (puerto 80)
        ├── /api/*  → ECS Service: backend (FastAPI :8080) + postgres sidecar (:5432)
        └── /*      → ECS Service: frontend (Next.js :3000)

EFS         ←→ postgres  (persistencia)
ChromaDB EC2 ←→ backend  (índice vectorial)
Ollama EC2   ←→ backend  (embeddings)
```

| Servicio | Tipo | Puerto |
|---|---|---|
| Backend (FastAPI) | ECS Fargate 1024 CPU / 2048 MB | 8080 |
| Frontend (Next.js) | ECS Fargate 256 CPU / 512 MB | 3000 |
| ChromaDB | EC2 `t3.large` 30 GB | 8000 |
| Ollama | EC2 `t3.large` 20 GB | 11434 |


### Apagar/encender el cómputo (ahorro de costos)

`stop.sh` apaga primero ambos servicios ECS (`app` y `frontend`) y confirma
que quedaron en cero; después detiene las EC2 de ChromaDB y Ollama. No elimina
EFS, EBS, índices ni conversaciones:

```bash
./rag/infrastructure/scripts/stop.sh
```

`start.sh` verifica primero las EC2 y sus servicios HTTP, enciende ECS y solo
declara éxito cuando el backend (`/api/ready`) y el frontend responden a través
del ALB:

```bash
./rag/infrastructure/scripts/start.sh
```

> Apagar no deja el costo en cero: ALB, EFS, EBS, CloudWatch y Elastic IP siguen
> existiendo. No ejecutar ambos scripts simultáneamente ni apagar mientras
> ingesta, evaluación o mantenimiento estén usando ChromaDB/Ollama. Requieren
> credenciales AWS vigentes; iniciar primero el lab si se utiliza AWS Academy.
> Ver [requisitos y comprobaciones](../../rag/infrastructure/README.md#encendido-y-apagado-seguro-startsh--stopsh).


### Destruir la infraestructura

```bash
# ECS Fargate — revisar el plan y exportar PostgreSQL antes de destruir
terraform -chdir=rag/infrastructure destroy

# EC2 vectorial
terraform -chdir=vector-infraestructura destroy
```

> El EFS de PostgreSQL y las EC2 de ChromaDB/Ollama tienen `prevent_destroy`,
> así que estos `destroy` fallan hasta que se retire esa protección en un cambio
> revisado. Antes, exportar PostgreSQL y conservar un respaldo de ChromaDB:
> destruir o reemplazar las EC2 elimina sus discos e índice. Ver los
> procedimientos en [rag/infrastructure/README.md](../../rag/infrastructure/README.md)
> y [vector-infraestructura/README.md](../../vector-infraestructura/README.md). Para
> ahorrar cómputo sin destruir datos, usar `stop.sh`.
