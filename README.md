# ATLAS: orientación normativa y jurisprudencial sobre playas

[![CI](https://github.com/PaulaCS09/Playas/actions/workflows/ci.yml/badge.svg?branch=infrastructure/platform-integration)](https://github.com/PaulaCS09/Playas/actions/workflows/ci.yml?query=branch%3Ainfrastructure%2Fplatform-integration)
![Terraform 1.17.1](https://img.shields.io/badge/Terraform-1.17.1-844FBA?logo=terraform&logoColor=white)

ATLAS orienta sobre la normativa y la jurisprudencia de playas en Colombia.
Se despliega en AWS (Learner Lab) con un solo comando: `economica/scripts/deploy.sh`.

## Contenido

1. [Arquitectura](#arquitectura)
2. [Dos variantes de despliegue](#dos-variantes-de-despliegue)
3. [Instalación paso a paso (variante económica)](#instalación-paso-a-paso-variante-económica)
4. [Seguridad](#seguridad)
5. [Documentación](#documentación)
6. [Organización del repositorio y desarrollo local](#organización-del-repositorio-y-desarrollo-local)

## Arquitectura

![Arquitectura de la variante económica: el navegador llega por HTTP al puerto 80 de una EC2 t3.medium que ejecuta nginx, frontend, backend, postgres, chromadb y ollama con Docker Compose; el operador despliega con deploy.sh mediante ECR, SSM y Parameter Store, y el State de Terraform está en un bucket S3 por cuenta.](docs/infrastructure/img/arquitectura-economica.png)

[Versión vectorial (SVG)](docs/infrastructure/img/arquitectura-economica.svg) ·
[Diagrama de la variante escalable (PNG)](docs/infrastructure/img/arquitectura-escalable.png) ·
[Escalable en SVG](docs/infrastructure/img/arquitectura-escalable.svg)

## Dos variantes de despliegue

| | Económica (recomendada) | Escalable |
|---|---|---|
| Qué es | Una EC2 `t3.medium` con Docker Compose y dos discos EBS ([ADR-006](docs/infrastructure/adr/006-variante-economica.md)) | ALB, ECS Fargate, EFS, 2 EC2 vectoriales y S3, en tres stacks ([ARCHITECTURE.md](docs/infrastructure/ARCHITECTURE.md)) |
| Coste encendida | ≈ 0,051 USD/h (medido el 2026-11-30 con precios de referencia; no es la factura) | ~0,29 USD/h (**estimado, no medido**) |
| Coste apagada | ≈ 3,23 USD/mes (hasta ~3,28 con 3 imágenes por repositorio ECR) | ALB, IP públicas, EFS y EBS siguen cobrando (sin medir) |
| Tiempo de despliegue | 16 min 24 s el primero (medido) | Sin medir |
| Cuándo usarla | Demos y uso del equipo; sin alta disponibilidad | Si hace falta alta disponibilidad parcial (una tarea por servicio tras el ALB) y se acepta el coste fijo |
| Guía | Esta página | [DEPLOYMENT.md](docs/infrastructure/DEPLOYMENT.md#variante-escalable) |

Fuente de las cifras medidas: [evidencia del 2026-11-30](docs/infrastructure/evidencias/2026-11-30-economica.md).
Fuente de las estimadas: [ARCHITECTURE.md](docs/infrastructure/ARCHITECTURE.md#variante-actual-escalable-frente-a-económica)
y [AWS_ACADEMY.md](docs/infrastructure/AWS_ACADEMY.md#costes).

## Instalación paso a paso (variante económica)

Todos los comandos se ejecutan en WSL/Ubuntu desde la raíz del repositorio, salvo que se indique otra cosa.
`scripts/playas.sh` todavía no integra esta variante: usa `economica/scripts/deploy.sh` y la AWS CLI.

### Paso 0. Requisitos

| Herramienta | Instalación (Ubuntu) |
|---|---|
| Git | `sudo apt update && sudo apt install -y git curl unzip openssl wget gpg lsb-release` |
| Docker (con `buildx`) | `curl -fsSL https://get.docker.com -o /tmp/get-docker.sh`, revisar `/tmp/get-docker.sh` y ejecutar `sudo sh /tmp/get-docker.sh` (alternativa: el [repositorio APT de Docker](https://docs.docker.com/engine/install/ubuntu/)); luego `sudo usermod -aG docker "$USER"` y cerrar y abrir la sesión de WSL. Estar en el grupo `docker` equivale a tener privilegios de root en esa máquina |
| AWS CLI v2 | `curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip && (cd /tmp && unzip -q awscliv2.zip && sudo ./aws/install)`. Verificar la firma antes de instalar: [guía oficial de AWS](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) |
| Terraform 1.17.1 | Añadir el repositorio de HashiCorp (ver abajo) y `sudo apt install terraform=1.17.1-1 && sudo apt-mark hold terraform` |
| session-manager-plugin | `curl -fsSL "https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb" -o /tmp/ssm-plugin.deb && sudo dpkg -i /tmp/ssm-plugin.deb`. Verificar la firma: [guía oficial de AWS](https://docs.aws.amazon.com/systems-manager/latest/userguide/install-plugin-linux-overview.html) |
| `openssl` | Incluido en la primera fila |

Repositorio de HashiCorp para `apt`:

```bash
wget -O - https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(grep -oP '(?<=UBUNTU_CODENAME=).*' /etc/os-release || lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update && sudo apt install terraform=1.17.1-1
sudo apt-mark hold terraform
```

`apt-mark hold` evita que `apt upgrade` pase a 1.17.2: `deploy.sh` exige exactamente 1.17.1.

`deploy.sh` exige exactamente Terraform 1.17.1, Docker en marcha con `buildx`, `session-manager-plugin` y `curl`.
Arquitectura `aarch64`: cambiar `x86_64` por `aarch64` en la URL de la AWS CLI y `ubuntu_64bit` por `ubuntu_arm64` en la del plugin.

Comprobación:

```bash
terraform version | head -1
```

Resultado esperado: `Terraform v1.17.1`. La comprobación completa con `scripts/playas.sh doctor` se hace en el paso 3, cuando ya existen las credenciales y `backend.hcl`.

### Paso 1. Clonar el repositorio

```bash
git clone https://github.com/PaulaCS09/Playas.git
cd Playas
git switch infrastructure/platform-integration
```

Resultado esperado: `git branch --show-current` imprime `infrastructure/platform-integration`.
La instancia clona este mismo repositorio público y el commit de `HEAD` debe estar publicado en él: `deploy.sh` se detiene si no lo está o si hay cambios sin commit en `rag/`, `data/`, `economica/` o `scripts/lib/`.

### Paso 2. Credenciales del Learner Lab

En AWS Academy abrir el laboratorio y copiar *AWS Details → AWS CLI*. Guardarlo en `~/.aws/credentials` (el bloque `[default]` con `aws_access_key_id`, `aws_secret_access_key` y `aws_session_token`):

```bash
mkdir -p ~/.aws && chmod 700 ~/.aws
(umask 077; touch ~/.aws/credentials) && chmod 600 ~/.aws/credentials
nano ~/.aws/credentials   # pegar el bloque de AWS Details → AWS CLI y guardar
```

No pegues las claves en la línea de comandos ni en el historial. Si el archivo ya tiene otros perfiles, añade o sustituye solo el bloque `[default]`. Después:

```bash
export AWS_REGION=us-east-1
export RAG_EXPECTED_AWS_ACCOUNT_ID=<cuenta>   # los 12 dígitos de tu cuenta del lab
```

Resultado esperado: `aws sts get-caller-identity --query Account --output text` imprime tu cuenta. La región debe ser `us-east-1`: `deploy.sh` se detiene con otra.

Las credenciales caducan al terminar la sesión del lab. Si un comando falla con `ExpiredToken`, reiniciar el lab, pegar de nuevo el bloque y repetir el comando. Si caducan en mitad de un apply, ver [problemas frecuentes](#paso-8-problemas-frecuentes).

### Paso 3. Bucket del State y `backend.hcl`

```bash
scripts/playas.sh bootstrap
cp backend.hcl.example backend.hcl
# editar backend.hcl: sustituir <ACCOUNT_ID> por tu cuenta (el script muestra el nombre exacto del bucket)
scripts/playas.sh bootstrap --verify-only
scripts/playas.sh doctor
```

- Con `RAG_EXPECTED_AWS_ACCOUNT_ID` exportada, `bootstrap` solo pide escribir `si`. Sin ella, antes pide escribir el ID de la cuenta detectada.
- Si el bucket ya existe en tu cuenta, `bootstrap` completa su configuración y no borra nada.

Resultado esperado: `bootstrap` crea (o confirma) el bucket `rag-playas-tfstate-<cuenta>` y `doctor` termina con `doctor: sin errores`. Puede dar avisos sobre `vector` y `rag/infrastructure/terraform.tfvars`: no aplican a la variante económica.

### Paso 4. `rag/.env`

El despliegue copia `rag/.env` a Parameter Store (SecureString, nivel Standard), que admite 4096 bytes como máximo. Por eso se copian solo las variables, sin comentarios ni líneas vacías:

```bash
[ -e rag/.env ] || (umask 077; grep -vE '^\s*(#|$)' rag/.env.example > rag/.env)
chmod 600 rag/.env
```

No sobrescribas un `rag/.env` existente: su `POSTGRES_PASSWORD` ya puede estar fijada en la base de datos.

Editar `rag/.env` (con `nano rag/.env`) y dejar rellenas, sin comillas de más:

| Variable | Valor |
|---|---|
| `JWT_SECRET_KEY` | `openssl rand -hex 32` |
| `POSTGRES_PASSWORD` | `openssl rand -hex 32` |
| Una de `OPENAI_API_KEY`, `OPENROUTER_API_KEY` o `GOOGLE_API_KEY` | tu clave del proveedor de LLM |

`deploy.sh` rechaza valores vacíos, `dev-secret-change-me-in-production` y cualquiera que empiece por `cambia-`. Genera cada secreto en la terminal (`openssl rand -hex 32`) y pégalo; no lo escribas en ningún documento ni en el chat.

Guardar una copia fuera del repositorio:

```bash
install -m 600 rag/.env ~/playas-env.backup
```

Avisos:

- `POSTGRES_PASSWORD` queda fijada en el primer arranque de PostgreSQL (initdb). Cambiarla después en `rag/.env` no cambia la contraseña de la base de datos ya creada; usa la misma copia de seguridad en todo redespliegue.
- Parameter Store conserva las versiones anteriores del `.env`.
- `rag/.env` está ignorado por Git: no se versiona.

Resultado esperado: `wc -c rag/.env` muestra menos de 4096 y `stat -c %a rag/.env` muestra `600`. `deploy.sh` lo valida sin mostrar valores (`rag/.env tiene las claves mínimas (valores no mostrados)`).

### Paso 5. Desplegar

Terminal interactiva, desde la raíz del repositorio:

```bash
ALLOW_EMPTY_STATE=1 economica/scripts/deploy.sh
```

`ALLOW_EMPTY_STATE=1` solo se pone como prefijo, en este primer despliegue: el State remoto de tu cuenta está vacío. El script pide dos confirmaciones escritas:

1. **Guardia de State vacío.** Tras comprobar que la key `economica/terraform.tfstate` nunca tuvo versiones y que no hay recursos del stack, pide `Escribe economica para continuar:`. Escribir `economica`.
2. **Apply.** Muestra el plan y pide `¿Aplicar este plan en economica? Escribe si para continuar:`. Escribir `si`.

El plan esperado en un primer despliegue es `Plan: 8 to add, 0 to change, 0 to destroy.` Si el plan destruye, reemplaza, importa u olvida recursos, el script no aplica nada. Antes del apply guarda una copia del State en `~/tfstate-backups/economica/` (permisos 600); con State vacío no hay nada que copiar.

Después construye y sube las imágenes a ECR, espera a SSM, descarga el repositorio en la instancia, entrega `rag/.env`, importa el corpus y los usuarios semilla y comprueba la salud. Tiempo de referencia: unos 16 minutos (medido: 16 min 24 s).

Resultado esperado: termina con `Despliegue económico completado`, con la `URL: http://<dns-público>/`, el commit y el tiempo total.

### Paso 6. Verificar

```bash
curl -fsS "http://<dns-público>/api/health"
```

Resultado esperado: `{"status":"ok"}`. Abrir `http://<dns-público>/` en el navegador: carga la aplicación. La conexión es HTTP, sin TLS (riesgo aceptado en [ADR-001](docs/infrastructure/adr/001-despliegue-por-cuenta.md) y [ADR-006](docs/infrastructure/adr/006-variante-economica.md)).

**Crear el primer usuario.** El registro público está cerrado por defecto (`REGISTER_ENABLED` vale `false` si no se define).

> **Aviso.** Mientras `REGISTER_ENABLED=true`, cualquiera con la URL puede crear una cuenta, y la contraseña viaja en claro por HTTP (sin TLS). Mantén la ventana lo más corta posible (cada `--skip-apply` tarda minutos), usa una contraseña que no uses en ningún otro sitio y no termines la sesión sin el paso de cierre. Cada `--skip-apply` con un `.env` distinto recrea el backend: si aparece un 502, ver [la fila de TROUBLESHOOTING](docs/infrastructure/TROUBLESHOOTING.md#variante-económica).

Para abrirlo un momento:

1. En `rag/.env`, añadir o cambiar la línea `REGISTER_ENABLED=true`.
2. Redesplegar solo la app: `economica/scripts/deploy.sh --skip-apply`.
3. En el navegador, abrir la pantalla de acceso y elegir **Crear cuenta** con un correo nuevo.
4. Volver a cerrarlo: poner `REGISTER_ENABLED=false` en `rag/.env` y repetir `economica/scripts/deploy.sh --skip-apply`.

Resultado esperado: tras el paso 4, intentar registrar de nuevo tu propio correo (ya registrado) responde `El registro público está deshabilitado.` (403). Parameter Store conserva la versión intermedia del `.env` con `REGISTER_ENABLED=true`.

**Consulta de ejemplo.** Iniciar sesión y preguntar, por ejemplo: `¿Qué dice la normativa colombiana sobre el acceso público a las playas?`. Resultado esperado: una respuesta con fundamentos normativos o jurisprudenciales. Es una comprobación manual, no una validación jurídica.

### Paso 7. Operación diaria

**Apagar y encender.** Con la AWS CLI (la variante no está integrada en `playas.sh`). El ID de la instancia aparece en la línea `Instancia:` que imprime `deploy.sh` al terminar; úsalo como primera opción. Alternativa: `terraform -chdir=economica init -backend-config=../backend.hcl` (con el `backend.hcl` que verificó `doctor`) y leer el output.

```bash
INSTANCE_ID=<id de la línea "Instancia:">   # o: $(terraform -chdir=economica output -raw instance_id)
aws ec2 stop-instances  --region us-east-1 --instance-ids "$INSTANCE_ID"
aws ec2 start-instances --region us-east-1 --instance-ids "$INSTANCE_ID"
aws ec2 wait instance-running --region us-east-1 --instance-ids "$INSTANCE_ID"
DNS=$(aws ec2 describe-instances --region us-east-1 --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].PublicDnsName' --output text)
curl -fsS "http://$DNS/api/health"
```

Resultado esperado: tras `start-instances` el DNS público **cambia** (el nuevo se lee con `describe-instances`) y `/api/health` responde `{"status":"ok"}`. Los contenedores tienen `restart: unless-stopped` y deberían volver solos; **no está verificado tras un stop/start real**. Si la app no vuelve, repetir `economica/scripts/deploy.sh --skip-apply`.

**Redesplegar solo la app** (sin plan ni apply; requiere el stack ya creado y el commit publicado):

```bash
economica/scripts/deploy.sh --skip-apply
```

**Respaldo del State.** Cada `deploy.sh` con apply guarda `terraform state pull` en `~/tfstate-backups/economica/<fecha>/remote.tfstate` (600) antes de aplicar. `--skip-apply` no lo hace. El bucket tiene versionado: la recuperación de una versión anterior está en [Terraform State remoto](#terraform-state-remoto). Limitación: `scripts/playas.sh backup-state` (copia cifrada con GPG) **no admite `economica`**; hoy no hay respaldo cifrado soportado del State de esta variante.

**Coste.** Encendida ≈ 0,051 USD/h; apagada ≈ 3,23 USD/mes (discos EBS y ECR). Los discos siguen cobrando aunque se pare la instancia, y el disco de datos sobrevive incluso a un `terminate`: es un volumen independiente con `DeleteOnTermination=false` (`prevent_destroy` solo bloquea el `destroy` de Terraform). No es la factura: ver la [tabla de costes](economica/README.md#costes-medidos-el-2026-11-30).

Resultado esperado: con la instancia parada, `aws ec2 describe-instances` muestra el estado `stopped` y el coste baja a los discos y ECR.

### Paso 8. Problemas frecuentes

Detalle en [TROUBLESHOOTING.md](docs/infrastructure/TROUBLESHOOTING.md):

- [Credenciales caducadas](docs/infrastructure/TROUBLESHOOTING.md#variante-económica)
- [Confirmación mal escrita](docs/infrastructure/TROUBLESHOOTING.md#variante-económica)
- [502 de nginx tras recrear el backend](docs/infrastructure/TROUBLESHOOTING.md#variante-económica)
- [Registro deshabilitado](docs/infrastructure/TROUBLESHOOTING.md#variante-económica)
- [L1: bucket de datos en AWS Academy](docs/infrastructure/AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura) (afecta a la variante escalable, no a la económica)

## Seguridad

| Control | Cómo se aplica | Dónde verlo |
|---|---|---|
| Sin `destroy`, `-auto-approve`, `import` ni `state push` en los scripts | Comprobación estática de todos los `*.sh` | [O1](docs/infrastructure/CONTROLS.md#operación-y-despliegue) |
| El apply exige terminal y confirmación humana escrita | `deploy.sh` | [O2](docs/infrastructure/CONTROLS.md#operación-y-despliegue) |
| State remoto cifrado, versionado y con bloqueo | Bucket por cuenta, `use_lockfile` | [S1-S4](docs/infrastructure/CONTROLS.md#terraform-state) y [ADR-002](docs/infrastructure/adr/002-state-remoto-s3.md) |
| Un State vacío no se sobrescribe sin confirmación | Guardia de `ALLOW_EMPTY_STATE=1` | [S7](docs/infrastructure/CONTROLS.md#terraform-state) |
| Copia del State antes de cada apply | `backup_state` | [S8](docs/infrastructure/CONTROLS.md#terraform-state) |
| Un script no imprime secretos; `rag/.env` va a Parameter Store (SecureString) | Validación sin mostrar valores | [K1](docs/infrastructure/CONTROLS.md#secretos) y [ADR-006](docs/infrastructure/adr/006-variante-economica.md) |
| Cada integrante opera en su propia cuenta | `RAG_EXPECTED_AWS_ACCOUNT_ID` | [ADR-001](docs/infrastructure/adr/001-despliegue-por-cuenta.md) |
| Datos persistentes protegidos | `prevent_destroy` | [D1](docs/infrastructure/CONTROLS.md#red-y-datos-persistentes) y [ADR-006](docs/infrastructure/adr/006-variante-economica.md) |
| Servicios de datos sin exponer (solo el puerto 80 público; sin SSH, administración por SSM) | Grupo de seguridad y Compose | [ADR-006](docs/infrastructure/adr/006-variante-economica.md) y [ADR-005](docs/infrastructure/adr/005-red-privada-vector.md) (variante escalable) |
| Riesgo aceptado: HTTP sin TLS | Documentado | [ADR-001](docs/infrastructure/adr/001-despliegue-por-cuenta.md) |

## Documentación

| Documento | Contenido |
|---|---|
| [ARCHITECTURE.md](docs/infrastructure/ARCHITECTURE.md) | Stacks, dependencias y contratos |
| [DEPLOYMENT.md](docs/infrastructure/DEPLOYMENT.md) | `scripts/playas.sh`, variante económica y guía de la variante escalable |
| [AWS_ACADEMY.md](docs/infrastructure/AWS_ACADEMY.md) | Permisos, límites del Learner Lab y costes |
| [TROUBLESHOOTING.md](docs/infrastructure/TROUBLESHOOTING.md) | Errores frecuentes |
| [CONTROLS.md](docs/infrastructure/CONTROLS.md) | Control, implementación y prueba |
| [ADR 001](docs/infrastructure/adr/001-despliegue-por-cuenta.md), [002](docs/infrastructure/adr/002-state-remoto-s3.md), [003](docs/infrastructure/adr/003-contratos-por-tfvars.md), [004](docs/infrastructure/adr/004-cli-orquestadora.md), [005](docs/infrastructure/adr/005-red-privada-vector.md), [006](docs/infrastructure/adr/006-variante-economica.md), [007](docs/infrastructure/adr/007-bucket-datos-learner-lab.md) | Decisiones de arquitectura |
| [Evidencias](docs/infrastructure/evidencias/README.md) | Mediciones enmascaradas de despliegues |
| [economica/README.md](economica/README.md) | Detalle de la variante económica |

## Organización del repositorio y desarrollo local

| Directorio | Responsabilidad | Documentación |
|---|---|---|
| `rag/` | API, agente, frontend y evaluación | [RAG](rag/README.md) |
| `ingesta/` | Conversión, seccionado y enriquecimiento de documentos | [Ingesta](ingesta/README.md) |
| `vector-infraestructura/` | EC2 de ChromaDB y Ollama | [Infraestructura vectorial](vector-infraestructura/README.md) |
| `rag/infrastructure/` | ECS, ALB, ECR y EFS de la aplicación | [Infraestructura RAG](rag/infrastructure/README.md) |
| `ingesta/infrastructure/` | Bucket S3 de las capas del pipeline | [Scripts de ingesta](ingesta/docs/SCRIPTS.md#infraestructura-responsabilidades) |
| `data/` | Corpus versionado, respaldo de ChromaDB y datos semilla | [Datos](data/README.md) |
| `scripts/` | CLI de operación (`playas.sh`), bootstrap del state y bastion | [Infraestructura](docs/infrastructure/README.md) |

`rag/` e `ingesta/` son proyectos Python independientes, con sus propios
entornos y locks. El frontend utiliza Bun dentro del workspace de `rag/`.
No se necesita mover carpetas ni compartir un entorno para trabajar en ellos.
Para desarrollo local, empezar por el README del componente. Ver
[CONTRIBUTING.md](CONTRIBUTING.md) para ramas, alcance y controles de cambios.

### Terraform State remoto

Los tres stacks (`ingesta/infrastructure`, `vector-infraestructura`,
`rag/infrastructure`) declaran `backend "s3"` con `use_lockfile = true` y una
key fija por stack: `ingesta/terraform.tfstate` (`ingesta/infrastructure`),
`vector-infraestructura/terraform.tfstate` y `rag-infrastructure/terraform.tfstate`
(`rag/infrastructure`). Cada integrante usa **un
bucket en su propia cuenta de Learner Lab**, `rag-playas-tfstate-<account_id>`
(us-east-1), cuyo nombre va en `backend.hcl` en la raíz del repositorio (no
versionado; ver `backend.hcl.example`). Terraform: `~> 1.17.1` en los stacks,
1.17.1 en la CI y en el bastion.

#### 1. Crear el bucket (una vez por cuenta)

```bash
RAG_EXPECTED_AWS_ACCOUNT_ID=<12 dígitos> ./scripts/bootstrap_tfstate_bucket.sh
cp backend.hcl.example backend.hcl   # poner el bucket que muestra el script
RAG_EXPECTED_AWS_ACCOUNT_ID=<12 dígitos> ./scripts/bootstrap_tfstate_bucket.sh --verify-only
```

El script comprueba que las credenciales son de esa cuenta, pide confirmación
y deja el bucket con BucketOwnerEnforced, Block Public Access completo,
versionado, SSE-S3 y una política que deniega peticiones sin TLS. No borra
nada ni configura expiración de versiones. `--verify-only` solo lee.

#### 2. Migrar el state local existente (manual, una sola persona por stack)

Los scripts **nunca** migran: si el stack usa backend S3 y queda un
`terraform.tfstate` local, `deploy.sh` se detiene. La migración la hace una
persona, desde la copia autoritativa del state (normalmente el bastion), un
stack cada vez y en este orden: `ingesta/infrastructure`,
`vector-infraestructura`, `rag/infrastructure`. Cada paso requiere aprobación.

0. Comprobar `backend.hcl` y el bucket: los `init` manuales no pasan por la
   validación de los scripts, y una `key` en `backend.hcl` dejaría el state en
   la key equivocada.

   ```bash
   grep -vE '^[[:space:]]*(#.*)?$' backend.hcl
   # debe imprimir exactamente: bucket = "rag-playas-tfstate-<tu cuenta>"
   RAG_EXPECTED_AWS_ACCOUNT_ID=<12 dígitos> ./scripts/bootstrap_tfstate_bucket.sh --verify-only
   ```

1. Congelar los applies de ese stack y respaldar el state local fuera del clon
   (y una copia cifrada fuera de AWS). Anotar `lineage`, `serial` y
   `terraform state list`.
2. Desde una terminal interactiva (en el bastion, por `ssh -t`):
   `terraform -chdir=<stack> init -migrate-state -backend-config=<raíz>/backend.hcl`
   y responder `yes` a la copia. Nunca `-force-copy`.
3. Comprobar: mismo `lineage`, `serial` igual (o +1), mismo `state list`,
   `terraform plan` sin cambios y el objeto de la key del stack en S3.
4. Mover (no borrar) el `terraform.tfstate*` local que quede a
   `~/tfstate-backups/<stack>/pre-s3-<fecha>/` con permisos 600.

Los demás clones de ese stack se inicializan una vez, tras repetir el paso 0,
con `terraform -chdir=<stack> init -reconfigure -backend-config=<raíz>/backend.hcl`
(no copia nada). Si uno de esos clones conserva un `terraform.tfstate` antiguo,
**no migrarlo** (sobrescribiría el state de S3): moverlo antes fuera del clon,
a `~/tfstate-backups/<stack>/pre-s3-<fecha>/` con permisos 600. Si un
`deploy.sh` informa de un state local o de que `init` falló porque el clon
estaba inicializado con otro backend, es este paso.

#### 3. Comportamiento de los scripts con backend S3

- `deploy.sh` exige `backend.hcl` y ejecuta `init -input=false -backend-config=<raíz>/backend.hcl`.
- Antes del `init` se detiene si está definida cualquier variable
  `AWS_ENDPOINT_URL*` (la global o las de cada servicio), `AWS_S3_ENDPOINT`,
  `AWS_STS_ENDPOINT` o `TF_WORKSPACE`: redirigirían el backend, la
  verificación de la cuenta o las consultas, o cambiarían la key del state.
- Comprueba que `backend.hcl` contiene **solo** la línea `bucket` (además de
  comentarios): una `key` en ese archivo sustituiría la de los tres stacks, que
  acabarían compartiendo el mismo state. Comprueba también con
  `aws sts get-caller-identity` que el bucket es
  `rag-playas-tfstate-<cuenta actual>` (y, si está definida, que la cuenta es
  `RAG_EXPECTED_AWS_ACCOUNT_ID`), y con
  `aws s3api head-bucket --expected-bucket-owner <cuenta>` (us-east-1) que el
  bucket existe y pertenece a esa cuenta. Si algo no coincide, se detiene sin
  llamar a Terraform. `deploy_bastion_ec2.sh` hace esta misma validación en
  local antes de crear el security group o la EC2.
- Antes de cada apply, `terraform state pull` se guarda en
  `~/tfstate-backups/<stack>/<fecha>/remote.tfstate` (600). Si el pull falla
  (backend o credenciales) el despliegue se detiene; si el state está vacío
  también, salvo `ALLOW_EMPTY_STATE=1` para un stack nuevo. Terraform no
  devuelve una salida vacía cuando la key no existe, sino un state vacío
  (`"serial": 0`, `"lineage": ""`); los scripts tratan ambos casos igual.
- Tras el `init`, `deploy.sh` exige el workspace `default`.
- Con el state remoto vacío y `ALLOW_EMPTY_STATE=1`, antes del apply
  (`tf_guard_empty_remote_state`), en este orden y solo con lecturas:
  1. Exige una terminal interactiva y que el `terraform.tf` del stack declare
     la key `<stack>/terraform.tfstate`.
  2. Lista las versiones de la key exacta del stack en el bucket del state
     (`list-object-versions`). Si hay versiones o marcas de borrado, el state
     existió y se perdió o se borró: se detiene y la recuperación es manual (ver
     [Recuperar una versión anterior del state](#recuperar-una-versión-anterior-del-state)).
     Por eso, si se destruye un stack y se borra su state a propósito, esas
     versiones bloquean un nuevo despliegue con state vacío hasta una decisión
     manual: restaurar la versión o, con aprobación, eliminar esas versiones.
  3. Exige los valores por defecto de las variables con las que se calculan
     los nombres de los recursos (en rag, `project`, `environment` y
     `aws_region`; en vector, `project`): sin `TF_VAR_*`, sin esas líneas
     en `terraform.tfvars` ni en `*.auto.tfvars` y sin `*.tfvars.json`.
  4. Busca recursos del stack ya existentes: en vector, EC2, security groups y
     Elastic IP; en rag, security groups, repositorios ECR, log groups, ALB,
     target groups, EFS y el clúster ECS. Si encuentra alguno, los lista y se
     detiene sin desplegar ni sugerir `import` (state local sin migrar, key
     equivocada o state borrado).
  5. Pide escribir el nombre del stack (`vector-infraestructura` o
     `rag-infrastructure`) para confirmar.

  Si falla cualquiera de esas consultas, el despliegue se detiene. Requieren
  lectura en EC2, ECR, CloudWatch Logs, ELBv2, EFS y ECS, y
  `s3:ListBucketVersions` sobre el bucket del state; no está verificado que el
  rol de Learner Lab los conceda. El permiso sobre el bucket se comprueba sin
  modificar nada (imprime el número de versiones de la key; `0` en un stack
  nuevo):

  ```bash
  aws s3api list-object-versions --bucket rag-playas-tfstate-<cuenta> \
    --prefix vector-infraestructura/terraform.tfstate \
    --expected-bucket-owner <cuenta> --region us-east-1 \
    --query "length(Versions[?Key=='vector-infraestructura/terraform.tfstate'] || \`[]\`)" \
    --output text
  ```

  Con un state vacío, revisar igualmente en el plan que no se proponga crear
  recursos que ya existen.

  Ingesta se despliega con `ingesta/infrastructure/scripts/deploy.sh` (o
  `scripts/playas.sh deploy ingesta`), con las mismas comprobaciones: con el
  state vacío se detiene si el bucket `rag-playas-data-<cuenta>` ya existe
  (en us-east-1, crear un bucket que ya es de la cuenta podría no dar error y
  dejarlo bajo un state nuevo; no verificado).
- `check_sg_drift` (rag) se ejecuta después y lee `terraform state list` una
  vez: si falla, se detiene sin sugerir `import`. Con el state vacío no lo
  sugiere nunca (ese caso ya lo detiene la comprobación anterior).
- Los respaldos automáticos de los `deploy.sh` quedan en texto plano (600)
  en `TFSTATE_BACKUP_DIR`. Para una copia cifrada fuera de AWS:
  `scripts/playas.sh backup-state all` desde el equipo del integrante (ver
  [docs/infrastructure/DEPLOYMENT.md](docs/infrastructure/DEPLOYMENT.md#respaldo-cifrado-del-state)).
- Solo se ejecutan a mano, nunca desde scripts: `-migrate-state`,
  `-reconfigure`, `-force-copy`, `terraform state push` y
  `terraform force-unlock`. Un test estático lo comprueba.
- La CI valida con `init -backend=false`: no usa el bucket ni credenciales.

#### 4. Rollback de un stack migrado

- Sin applies después de migrar: quitar el bloque `backend` en un cambio
  revisado y `terraform init -migrate-state` hacia local; comprobar `lineage`
  y `serial` contra S3.
- Con applies después de migrar: igual, siempre con `-migrate-state` desde S3
  (restaurar la copia previa dejaría recursos fuera del state).
- Después, retirar el objeto de S3 (y cualquier `.tflock`) para no tener dos
  fuentes de verdad.
- Un lock huérfano (credenciales caducadas a mitad de un apply) se libera con
  `terraform force-unlock <ID>` solo tras confirmar que no hay otro proceso.

##### Recuperar una versión anterior del state

El bucket tiene versionado: cada escritura del state conserva la anterior.
Listar y descargar una versión solo lee:

```bash
BUCKET=rag-playas-tfstate-<cuenta>; KEY=<key del stack>   # p. ej. vector-infraestructura/terraform.tfstate
aws s3api list-object-versions --bucket "$BUCKET" --prefix "$KEY" \
  --expected-bucket-owner <cuenta> --region us-east-1 \
  --query "Versions[?Key=='$KEY'].[VersionId,LastModified,Size]" --output table
(umask 077; mkdir -p ~/tfstate-backups/<stack>; aws s3api get-object --bucket "$BUCKET" --key "$KEY" \
  --version-id <VersionId> --expected-bucket-owner <cuenta> --region us-east-1 \
  ~/tfstate-backups/<stack>/version-<VersionId>.tfstate)
```

El `--query` excluye el objeto `<key>.tflock`, que comparte el prefijo. El
archivo descargado queda fuera del clon y con permisos 600. Restaurarlo (con
`terraform state push` o copiando esa versión sobre la actual) es una
operación manual que requiere aprobación, la hace una sola persona y solo con
el lock libre (sin objeto `<key>.tflock`). `state push` rechaza un `serial`
menor que el actual; no usar `-force` sin aprobación. Después, revisar
`terraform plan`: los recursos creados tras esa versión quedarían fuera del state.
