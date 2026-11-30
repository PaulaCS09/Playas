# Arquitectura de infraestructura

Describe lo declarado en el repositorio. Que los recursos existan en una
cuenta solo se sabe tras desplegarlos (`scripts/playas.sh status`).

![Arquitectura de la variante económica de PLAYAS: una EC2 con Docker Compose, ECR, SSM, Parameter Store y State remoto en S3](img/arquitectura-economica.png)

[Versión vectorial (SVG)](img/arquitectura-economica.svg) ·
[Variante escalable (PNG)](img/arquitectura-escalable.png) ·
[Escalable en SVG](img/arquitectura-escalable.svg)

El porqué de cada decisión está en los [ADR](adr/README.md); qué control
verifica cada prueba, en [CONTROLS.md](CONTROLS.md).

## Decisión de base ([ADR-001](adr/001-despliegue-por-cuenta.md), 2026-11-01)

- Cada integrante despliega en **su propia** cuenta de Learner Lab, como
  despliegue nuevo: no se recuperan ni importan recursos ni state de
  despliegues anteriores (sus cuentas no son accesibles).
- Se conservan los tres stacks existentes; no se mueven archivos Terraform ni
  states (`CLAUDE.md`).
- HTTP en el ALB es un riesgo aceptado.
- Consecuencia: el índice de ChromaDB se reconstruye desde `data/*.jsonl.gz`
  y los usuarios de `data/seed_users.sql` se siembran en cada despliegue.

## Stacks

| Stack | Directorio | Key del state | Recursos | Despliegue |
|---|---|---|---|---|
| ingesta | `ingesta/infrastructure/` | `ingesta/terraform.tfstate` | Bucket S3 `rag-playas-data-<cuenta>` (versionado, SSE) | `scripts/deploy.sh` |
| vector | `vector-infraestructura/` | `vector-infraestructura/terraform.tfstate` | EC2 ChromaDB y Ollama, EIP, SG (incluido `vector_clients`) | `scripts/deploy.sh` |
| rag | `rag/infrastructure/` | `rag-infrastructure/terraform.tfstate` | ECS Fargate (app + sidecar Postgres, frontend), ALB, ECR, EFS, logs | `scripts/deploy.sh` |

```mermaid
flowchart LR
  U[Navegador] -->|HTTP :80| ALB
  subgraph rag/infrastructure
    ALB -->|/api/*| APP[ECS app: FastAPI :8080 + Postgres sidecar]
    ALB -->|/*| FE[ECS frontend: Next.js :3000]
    APP --- EFS[(EFS: datos de Postgres)]
    ECR[(ECR backend/frontend)] -.imagen.-> APP & FE
  end
  subgraph vector-infraestructura
    CH[EC2 ChromaDB :8000 + EIP]
    OL[EC2 Ollama :11434 + EIP]
  end
  subgraph ingesta/infrastructure
    S3[(S3 rag-playas-data-CUENTA)]
  end
  APP -->|IP privada, SG vector_clients| CH
  APP -->|IP privada, embeddings| OL
  OP[Operador] -->|IP pública, operator_cidr_blocks| CH
  ING[Pipeline de ingesta] --> S3
```

## Orden de despliegue y contratos

`ingesta` y `vector` son independientes entre sí; `rag` consume a ambos.
`scripts/playas.sh deploy all` y `plan all` siguen siempre
**ingesta → vector → rag** y se detienen en el primer fallo.

| Productor (output) | Consumidor (`rag/infrastructure/terraform.tfvars`) | Quién lo escribe |
|---|---|---|
| vector `chromadb_private_ip` | `chroma_host` | `vector-infraestructura/scripts/deploy.sh` |
| vector `ollama_private_ip` | `ollama_base_url` (`http://<ip>:11434`) | idem |
| vector `vector_clients_security_group_id` | `vector_clients_security_group_id` | idem |
| ingesta `s3_bucket_name` | `s3_bucket_name` | manual; `deploy ingesta` muestra el valor (en Academy no se relanza por [L1](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura): se escribe a mano `rag-playas-data-<cuenta>`) |
| — | `postgres_password`, `jwt_secret_key` | generados por el deploy de vector si son placeholders |

`scripts/playas.sh doctor` comprueba que esos valores existen y que
`s3_bucket_name` es el bucket de ingesta de la cuenta actual. Los contratos se
pasan por tfvars (600, no versionado) y no por `terraform_remote_state`: así
cada stack se planifica sin leer el state de otro.

## Terraform State

- Backend S3 en los tres stacks (`terraform.tf`), región `us-east-1`,
  `encrypt = true` y bloqueo nativo `use_lockfile = true` (archivo
  `<key>.tflock`; requiere Terraform ≥ 1.10, el repo fija `~> 1.17.1`).
- Un bucket por cuenta, `rag-playas-tfstate-<cuenta>`, creado por
  `scripts/playas.sh bootstrap`: BucketOwnerEnforced, Block Public Access,
  versionado, SSE-S3 y política que deniega peticiones sin TLS.
- `backend.hcl` (no versionado) solo contiene `bucket`; la key es fija en
  cada `terraform.tf`, de modo que ningún stack puede escribir la de otro.
- Los scripts rechazan endpoints alternativos (`AWS_ENDPOINT_URL*`), workspaces
  distintos de `default` y states vacíos no confirmados (ver README raíz,
  "Comportamiento de los scripts con backend S3").
- Respaldos: copia en claro (600) en `~/tfstate-backups` antes de cada apply
  y copia cifrada con GPG fuera de AWS con `scripts/playas.sh backup-state`.

## Red y seguridad

- Todo en la VPC por defecto. ECS llega a ChromaDB/Ollama por IP privada
  desde el SG `vector_clients`; el acceso público a 8000/11434 queda limitado
  a `operator_cidr_blocks` (`legacy_public_service_access = false` tras la
  migración).
- Sin roles IAM propios: se usa `LabRole` (ECS) y `LabInstanceProfile` (bastion).
- Secretos solo en tfvars y `.env` locales (600); nunca en Git ni en la salida
  de los scripts.

## Limitaciones conocidas

- **Secretos en argumentos de `sed` (S7).** `postgres_password`, `jwt_secret_key` y, en el
  bastion, `OPENAI_API_KEY` se escriben en los tfvars con `sed -i`
  (función `update_tfvars` de `vector-infraestructura/scripts/deploy.sh` y el `sed -i` de `openai_api_key` en `scripts/deploy_bastion_ec2.sh`).
  Durante unos instantes son visibles en `/proc/<pid>/cmdline` en máquinas multiusuario.
  No se imprimen. Pendiente reescribirlo.
- **Prefijo de nombres fijo (A11).** `rag-playas-prod` está fijo en la CLI y los scripts
  (`TF_DEFAULT_PROJECT` y `TF_DEFAULT_ENVIRONMENT` en `scripts/lib/terraform_state.sh`). Cambiar `project`/`environment` en tfvars hace que
  `status`/`health`/`start`/`stop` busquen nombres que no existen: no cambiarlos.
- **Deriva en vector (H1).** Los recursos de vector (SG, EIP) que existan fuera del state solo
  se detectan con state vacío (`ALLOW_EMPTY_STATE`). Con state no vacío no hay una comprobación
  de deriva equivalente a `check_sg_drift` de rag
  (`check_sg_drift` en `rag/infrastructure/scripts/deploy.sh`). `status` (`status_vector_eips`,
  `scripts/playas.sh`) imprime `EIP asignadas: N`, avisa si N no es 2 y lista por
  `AllocationId` y `Name` las EIP sin `AssociationId`, sin imprimir IPs; si la consulta falla
  imprime `EIP asignadas: ?` y continúa. No detecta otros recursos de vector fuera del state.

- **`legacy_public_service_access` en `doctor` (R6).** `doctor` lo determina solo desde
  `vector-infraestructura/terraform.tfvars` e ignora `TF_VAR_legacy_public_service_access`,
  que sí aceptan `scripts/playas.sh` (comprobación de existencia del tfvars) y
  `vector-infraestructura/scripts/deploy.sh`. Si se define solo por variable de entorno y
  `vector_clients_security_group_id` está vacío, `doctor` avisa en lugar de fallar.
  Recomendación: definirlo en el tfvars.
- **Endurecimiento pendiente del bucket de datos (I1).** `aws_s3_bucket.data`
  (`ingesta/infrastructure/s3.tf`) tiene acceso público bloqueado, SSE-S3, versionado y
  `prevent_destroy`, pero no define una política que deniegue las peticiones sin TLS
  (`aws:SecureTransport`, que sí tiene el bucket del State en `scripts/bootstrap_tfstate_bucket.sh`),
  ni un `aws_s3_bucket_ownership_controls` con `BucketOwnerEnforced` (AWS lo aplica por defecto
  a los buckets nuevos, pero Terraform no lo fija), ni una regla de ciclo de vida para versiones no actuales:
  el versionado acumula versiones antiguas del corpus y su coste. Decisión del 26-nov-2026: se hará
  tras la demo como cambio aparte, que solo añadirá recursos sin reemplazar el bucket y pasará por plan y aprobación. Aplicarlo depende de resolver antes L1 ([ADR-007](adr/007-bucket-datos-learner-lab.md)), porque un apply de ingesta falla en Academy.

## Pendiente de validar en una cuenta real

| Elemento | Qué falta |
|---|---|
| `s3:ListBucketVersions` en LabRole/voclabs | Lo comprueba `doctor`; sin él, `ALLOW_EMPTY_STATE=1` se detiene |
| ECS Exec (`ssmmessages`) | Lo usan la siembra de usuarios y `export_postgres.sh` |
| EFS con autorización IAM | `ClientMount`/`ClientWrite` de LabRole |
| AWS Backup del EFS | Desactivado por defecto (`enable_efs_backup`) |
| Coste por sesión | No medido |
| `deploy ingesta` en Academy | No se valida: falla por L1 (AccessDenied observado en `s3:GetBucketObjectLockConfiguration`, 2026-11-26) |

## Variante económica

Alternativa de un solo nodo (`economica/`): una EC2 con Docker Compose en lugar
de ALB, Fargate, EFS y la segunda EC2, para reducir el coste en Learner Lab.
No sustituye a los tres stacks anteriores ni los modifica. **Desplegada el 2026-11-30; verificación de solo lectura (health, contenedores, memoria, disco, puertos, documentos y costes de referencia) y cierre del registro verificado por Paula; comportamiento bajo carga y recuperación tras stop/start sin verificar**
([evidencia](evidencias/2026-11-30-economica.md)).
Decisión, riesgos aceptados y alternativas en
[ADR-006](adr/006-variante-economica.md); arquitectura, variables, costes
medidos y limitaciones en [`economica/README.md`](../../economica/README.md).

### Variante actual (escalable) frente a económica

| | Variante actual (escalable) | Económica |
|---|---|---|
| Componentes | ALB, ECS Fargate, EFS, 2 EC2 (vector), bastion, S3, ECR | 1 EC2 t3.medium con Docker Compose, 2 discos EBS, ECR |
| Alta disponibilidad | Parcial: 1 tarea por servicio ECS tras el ALB (ECS la repone si cae), sin réplicas ni autoescalado | Ninguna: un nodo en una AZ |
| Coste encendida | ~0,29 USD/h: estimado, no medido (no se ha desplegado completa) | ≈ 0,051 USD/h (medido el 2026-11-30 con precios de referencia; no es la factura) |
| Coste apagada | ALB, IP públicas, EFS y EBS siguen cobrando (sin medir) | ≈ 3,23 USD/mes (EBS 40 GB y ECR; con 3 imágenes por repo, hasta ~0,075 USD/mes de ECR) |
| IP y DNS | EIP fijas y DNS del ALB | IP y DNS públicos cambian en cada stop/start |
| Tiempo de despliegue | Sin medir | 16 min 24 s el primero |
| Operación | `scripts/playas.sh` (deploy, start, stop, status) | `economica/scripts/deploy.sh`; start/stop con AWS CLI; acceso por SSM, sin SSH |
