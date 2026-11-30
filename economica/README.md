# Variante económica (un solo nodo)

Stack Terraform independiente que ejecuta toda la plataforma en **una EC2**
con Docker Compose. Decisión y alternativas:
[ADR-006](../docs/infrastructure/adr/006-variante-economica.md) (estado:
Aceptado). **No se ha desplegado todavía**: nada de lo que sigue se ha
observado en una cuenta real.

## Arquitectura

```
Internet ──HTTP :80──► EC2 (t3.medium por defecto, subred pública por defecto, 1 AZ)
                       IP pública automática (sin EIP) · SG: solo :80 de entrada
                       Perfil: LabInstanceProfile (SSM + pull de ECR) · IMDSv2, hop 1
                       Docker Compose (rag/docker-compose.yml + override):
                         nginx :80 ─► frontend :3000
                                  └─► backend :8080 ─► postgres :5432
                                                   ├─► chromadb :8000  (sin puerto publicado)
                                                   └─► ollama   :11434 (sin puerto publicado)
                       EBS raíz gp3 cifrado, 30 GB (desechable)
                       EBS datos gp3 cifrado, 10 GB, prevent_destroy → /opt/playas-data
                         (postgres/, chroma/, ollama/)
Operador ──docker push──► ECR (backend, frontend) ◄──pull── EC2
Operador ──SSM (sin SSH)──► EC2
Operador ──put-parameter──► Parameter Store SecureString ──► EC2 (rag/.env)
State: bucket por cuenta (ADR-002), key economica/terraform.tfstate
```

Frente a la variante escalable no hay ALB, Fargate, EFS, segunda EC2, EIP ni
S3 propio. Los tres stacks existentes no cambian.

Archivos: `ec2.tf` (instancia, disco de datos), `network.tf` (subred y SG),
`ecr.tf`, `variables.tf`, `outputs.tf`, `user_data.sh.tftpl`,
`compose/docker-compose.economica.yml`, `scripts/deploy.sh`, `tests/`.

## Requisitos

- Terraform 1.17.1, AWS CLI v2, Docker (con `buildx`/plataforma
  `linux/amd64`), git, curl y `session-manager-plugin` para abrir sesiones.
- Credenciales del Learner Lab en el entorno (ver
  [DEPLOYMENT.md](../docs/infrastructure/DEPLOYMENT.md#requisitos)) y,
  recomendado, `RAG_EXPECTED_AWS_ACCOUNT_ID`.
- `backend.hcl` en la raíz del repositorio con el bucket del State (ver
  `backend.hcl.example`; lo crea `scripts/bootstrap_tfstate_bucket.sh`).
- `rag/.env` (copia de `rag/.env.example`), máximo 4096 bytes. `deploy.sh`
  exige, sin mostrar valores:
  - `JWT_SECRET_KEY` y `POSTGRES_PASSWORD`, no vacías ni con el valor de
    ejemplo (`dev-secret-change-me-in-production` o `cambia-*`);
  - al menos una de `OPENAI_API_KEY`, `OPENROUTER_API_KEY` o `GOOGLE_API_KEY`.
- **Push previo:** la instancia clona `PLAYAS_REPO_URL` y hace checkout del SHA
  de `HEAD`. El árbol Git debe estar limpio y el commit publicado en el
  remoto; si no, `deploy.sh` se detiene.

## Variables opcionales

Todas tienen valor por defecto; ver `terraform.tfvars.example` (copiar a
`terraform.tfvars`, no versionado).

| Variable (tfvars) | Por defecto | Notas |
|---|---|---|
| `instance_type` | `t3.medium` | `t3.medium`, `t3.large` o `t3a.medium` |
| `root_volume_size` | `30` | GiB, entero entre 30 y 100 |
| `availability_zone` | `us-east-1a` | `us-east-1e` rechazada (sin t3/t3a); solo si `subnet_id` es null |
| `subnet_id` | `null` | subred pública de la VPC por defecto |
| `app_ingress_cidrs` | `["0.0.0.0/0"]` | orígenes del puerto 80 |
| `instance_profile_name` | `LabInstanceProfile` | perfil existente del lab |
| `project` | `rag-playas` | etiqueta `Project` |

Variables de entorno de `scripts/deploy.sh`:

| Variable | Efecto |
|---|---|
| `PLAYAS_REPO_URL` | repositorio público que clona la instancia (por defecto el del equipo en GitHub) |
| `ALLOW_EMPTY_STATE=1` | acepta un State remoto vacío (primer despliegue) |
| `AWS_REGION` / `AWS_DEFAULT_REGION` | región (por defecto `us-east-1`) |
| `TF_BACKEND_CONFIG` | ruta alternativa a `backend.hcl` |
| `TFSTATE_BACKUP_DIR` | destino del respaldo del State |
| `RAG_EXPECTED_AWS_ACCOUNT_ID` | cuenta esperada |

`deploy.sh` rechaza `TF_CLI_ARGS*` y `TF_INPUT`, y no admite `--auto-approve`.

## Despliegue paso a paso

1. Comprobar requisitos, hacer commit y **push** de la rama.
2. Primera vez, desde la raíz del repositorio y en una terminal interactiva:

   ```bash
   ALLOW_EMPTY_STATE=1 economica/scripts/deploy.sh
   ```

3. Flujo de alto nivel del script:
   1. comprobaciones locales (TTY, herramientas, `backend.hcl`, árbol limpio,
      commit en el remoto, `rag/.env`);
   2. `terraform init`, respaldo y guardia del State, `plan` y `apply`
      del plan guardado tras escribir `si`; se aborta si el plan destruye,
      reemplaza, importa u olvida recursos;
   3. build `linux/amd64` y push a ECR (frontend con
      `NEXT_PUBLIC_API_URL=""`), etiqueta = SHA de 12 caracteres; si ya
      existe, se omite;
   4. espera a que la EC2 esté Online en SSM y a que termine el user-data;
   5. la instancia clona el repositorio y hace checkout del SHA en
      `/opt/playas/app`;
   6. `rag/.env` pasa a Parameter Store (`/playas-economica/app-env`) y la
      instancia lo descarga a `rag/.env` con permisos 600;
   7. pull de imágenes y arranque de postgres, chromadb y ollama;
   8. modelo de embeddings (`ollama pull`, si falta), importación del corpus
      (si la colección tiene menos documentos que ids únicos del export; upsert, sin `--recreate`) y `data/seed_users.sql`
      (idempotente), todo dentro de la red de Compose;
   9. arranque del resto, `/api/health` con reintentos y resumen.
4. Redesplegar solo la app (sin plan ni apply; requiere stack ya creado):

   ```bash
   economica/scripts/deploy.sh --skip-apply
   ```

5. Las operaciones remotas quedan en el historial de SSM Run Command (sin
   secretos). Sesión interactiva:
   `aws ssm start-session --target <instance_id> --region us-east-1`.

## Start/stop y cambio de DNS

La integración de `start`/`stop`/`status`/`health` de esta variante en
`scripts/playas.sh` está **pendiente**: hoy `playas.sh` solo incluye
`economica` en `test static`. Mientras tanto, con AWS CLI (la acción sobre AWS
la decide y ejecuta Paula):

```bash
INSTANCE_ID=$(terraform -chdir=economica output -raw instance_id)
aws ec2 stop-instances  --region us-east-1 --instance-ids "$INSTANCE_ID"
aws ec2 start-instances --region us-east-1 --instance-ids "$INSTANCE_ID"
aws ec2 wait instance-running --region us-east-1 --instance-ids "$INSTANCE_ID"
DNS=$(aws ec2 describe-instances --region us-east-1 --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].PublicDnsName' --output text)
curl -fsS "http://$DNS/api/health"
```

Al parar y arrancar cambian la IP y el DNS públicos; el output `public_dns`
del State queda desactualizado hasta el siguiente `apply` o refresh, por eso
se consulta EC2. Todos los servicios de Compose tienen `restart:
unless-stopped` (`rag/docker-compose.yml` y el override), así que deberían
volver solos con Docker; **no verificado tras un stop/start real**. Si la app
no vuelve, repetir `deploy.sh --skip-apply`, que además renueva el login de
ECR (el token dura ~12 h).

## Recuperación

- El **disco de datos persiste** (`prevent_destroy`) y no se reformatea: el
  user-data solo crea el sistema de archivos si el disco no tiene firma.
- La **instancia es desechable**: AMI y user-data están en `ignore_changes`.
  `deploy.sh` rechaza cualquier plan con reemplazo: reemplazar la instancia
  exige una decisión y una ejecución humana fuera del script. El disco de
  datos se conserva por `prevent_destroy` (solo se recrea el
  `aws_volume_attachment`) y se vuelve a montar por UUID.
- Si el disco no se monta, Docker no arranca (`RequiresMountsFor`), para no
  escribir datos en el disco raíz.
- Los datos de chroma y postgres sobreviven a un redespliegue; no hay
  copias de seguridad del disco de datos (ver limitaciones).

## Costes estimados, pendientes de medir en el despliegue

Precios públicos de On-Demand en us-east-1, tomados de las páginas de precios
de AWS (EC2, EBS, VPC y ECR). **No se han verificado contra la factura ni
consultado en línea durante la redacción**; revisarlos antes de citarlos.

| Concepto | Precio unitario (fuente) | Cantidad | Estimado |
|---|---|---|---|
| EC2 `t3.medium`, encendida | 0,0416 USD/h (precios EC2 On-Demand, Linux) | 1 | 0,0416 USD/h |
| IPv4 pública | 0,005 USD/h (precios de VPC, IPv4 pública) | 1, solo encendida | 0,005 USD/h |
| EBS gp3 raíz | 0,08 USD/GB-mes (precios de EBS) | 30 GB | 2,40 USD/mes |
| EBS gp3 datos | 0,08 USD/GB-mes (precios de EBS) | 10 GB | 0,80 USD/mes |
| ECR | 0,10 USD/GB-mes (precios de ECR) | 3 imágenes por repo, tamaño sin medir | sin estimar |

- **Encendida:** ~0,047 USD/h de cómputo e IPv4, más ~3,20 USD/mes de EBS
  (~0,004 USD/h) = **~0,05 USD/h**.
- **Apagada:** el EBS (40 GB, ~3,20 USD/mes) y el almacenamiento de ECR; la
  IPv4 automática se libera al parar.
- La cifra de la variante actual (~0,29 USD/h) es la del encargo y tampoco
  está medida.
- Con `t3.large` el cómputo sube (precio sin incluir aquí). Con créditos
  `standard` no hay cargo por CPU por encima de la base.
- Tráfico de salida, solicitudes de LLM y SSM Parameter Store estándar no
  están incluidos.

## Limitaciones

- Sin alta disponibilidad ni autoescalado; una sola AZ.
- HTTP en el puerto 80 abierto a Internet por defecto (riesgo aceptado como en
  ADR-001); IP y DNS cambian en cada stop/start.
- Memoria: los `mem_limit` del override suman ~3,4 GiB para 4 GiB de RAM más
  2 GB de swap; son una estimación. Medir con `docker stats` y, si no cabe,
  usar `t3.large`.
- Parameter Store guarda las versiones anteriores del `.env`;
  `POSTGRES_PASSWORD` solo se fija en el primer initdb.
- Imágenes por etiqueta, no por digest. El plugin Compose se verifica por
  sha256.
- Sin copias de seguridad del disco de datos ni cifrado de transporte.
- No hay `aws_s3_bucket` ni IAM propio en este stack (L1 y restricciones del
  lab).
- `deploy.sh` solo se ha probado con herramientas simuladas; el despliegue
  real, los tiempos y la memoria están sin medir.
