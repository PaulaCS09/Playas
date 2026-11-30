# Resolución de problemas

Empezar siempre por `scripts/playas.sh doctor`. Los scripts fallan de forma
cerrada: un error de credenciales o del backend detiene el despliegue, nunca
se interpreta como "no hay state".

| Síntoma | Causa probable | Qué hacer |
|---|---|---|
| `No hay credenciales AWS válidas` / `ExpiredToken` | Sesión del lab caducada | Reiniciar el lab, volver a exportar las tres variables |
| `Falta backend.hcl` | Bootstrap no hecho en este clon | `scripts/playas.sh bootstrap`, copiar `backend.hcl.example` |
| `backend.hcl, línea N (key)` | Atributos distintos de `bucket` | Dejar solo `bucket = "rag-playas-tfstate-<cuenta>"` |
| `El bucket del state … no es de la cuenta actual` | Credenciales de otra cuenta o `backend.hcl` copiado de otra persona | Corregir credenciales o el ID de cuenta en `backend.hcl` |
| `AWS_ENDPOINT_URL_… está definida` / `TF_WORKSPACE` | Variable que desvía el backend o la key | `unset` de la variable indicada |
| `El workspace … no es 'default'` | `terraform workspace select` previo | `terraform -chdir=<stack> workspace select default` |
| `El state remoto de <stack> está vacío` | Stack nuevo, o bucket/key equivocados | Si es nuevo: `ALLOW_EMPTY_STATE=1` solo en esa ejecución. Si no, revisar `backend.hcl` |
| `… tiene versiones anteriores en el bucket` | El state existió y se borró o sobrescribió | No recrear: recuperar la versión (README raíz) o restaurar desde `backup-state` |
| `ya existen en AWS recursos del stack` | State local sin migrar, otra key o state borrado | Revisar; nunca importar en un state vacío sin entender el origen |
| `hay terraform.tfstate local` | State anterior a la migración a S3 | Migración manual (README raíz, paso 2); no borrarlo |
| `existe <key>.tflock` en `status` | Apply en curso o interrumpido | Confirmar que nadie más opera; luego `force-unlock` manual |
| `plan rag` pide `chroma_host` u otras variables | Falta `deploy vector` | Desplegar en orden: ingesta → vector → rag |
| `s3_bucket_name … no es el bucket de ingesta` | tfvars de rag con el bucket de otra cuenta | Usar `rag-playas-data-<cuenta>` de la cuenta actual (fuera de Academy, el valor que muestra `deploy ingesta`; en Academy se escribe a mano, ver [L1](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura)) |
| `health`: ChromaDB/Ollama sin respuesta | EC2 parada, user-data aún instalando, o tu IP fuera de `operator_cidr_blocks` | `status`; esperar hasta 15 min; añadir tu IP /32 |
| `health`: `/api/ready` falla y `/api/health` responde | Grafo sin compilar o índice vacío | Revisar logs: `aws logs tail /ecs/rag-playas-prod-app --follow` |
| Siembra de usuarios falla por ECS Exec | Agente SSM aún no listo o falta session-manager-plugin | Reintentar; instalar el plugin |
| `Terraform X: los stacks exigen ~> 1.17.1` | Versión local distinta | Instalar Terraform 1.17.1 |
| `deploy ingesta` falla con AccessDenied en `s3:GetBucketObjectLockConfiguration` ("explicit deny in a service control policy") | L1: la SCP del Learner Lab lo deniega y el provider lo lee tras crear el bucket | No reintentar ni tocar el state; ver [L1](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura) |
| `Sin s3:ListBucketVersions` | Permiso no concedido en el lab | La protección de state vacío no puede usarse; desplegar un stack nuevo exige revisión manual |

## Variante económica

Comandos de `economica/scripts/deploy.sh`. Sin `scripts/playas.sh` para esta variante.

| Síntoma | Causa probable | Qué hacer |
|---|---|---|
| `ExpiredToken` o `No hay credenciales AWS válidas` durante `deploy.sh` | La sesión del lab caducó (también puede ocurrir a mitad de un apply) | Reiniciar el lab, pegar las tres credenciales de nuevo en `~/.aws/credentials` y repetir. Si quedó un `economica/terraform.tfstate.tflock` huérfano en el bucket, confirmar que nadie más opera y liberarlo a mano (ver [AWS_ACADEMY.md](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura)) |
| `Confirmación no recibida para economica. No se despliega.` | En la guardia de State vacío no se escribió exactamente `economica` | Repetir y escribir `economica` (minúsculas, sin espacios) |
| `Confirmación no recibida. No se aplica.` | En el apply no se escribió exactamente `si` (sin tilde, sin mayúsculas) | Repetir y escribir `si`; el plan guardado no se aplica |
| `Cancelado: no se ha hecho ningún cambio.` en `bootstrap` | No se escribió `si`, o no se escribió el ID de cuenta detectado | Repetir `scripts/playas.sh bootstrap` |
| `El plan contiene recursos que "will be destroyed"` (o `replaced`, `forgotten`, `imported`) | El plan no es un alta limpia | No se aplica nada. Revisar el plan a mano; reemplazar la instancia exige una decisión humana fuera del script |
| `Hay cambios sin commit` o `El commit … no está en ninguna rama` | La instancia clona el repositorio público en el SHA de `HEAD` | Hacer commit y `git push` de la rama (y `git fetch`) y repetir |
| `rag/.env … falta JWT_SECRET_KEY o está vacía o con un valor de ejemplo` / `ocupa N bytes` | Falta una clave obligatoria o `rag/.env` pasa de 4096 bytes | Rellenar `JWT_SECRET_KEY`, `POSTGRES_PASSWORD` y una API key de LLM; quitar comentarios (`grep -vE '^\s*(#\|$)'`) |
| `El state remoto de economica está vacío` | Primer despliegue en esta cuenta | Prefijar `ALLOW_EMPTY_STATE=1` solo en esa ejecución |
| El registro responde `El registro público está deshabilitado.` (403) | `REGISTER_ENABLED` no es `true` en la instancia (valor por defecto `false`) | Poner `REGISTER_ENABLED=true` en `rag/.env`, ejecutar `economica/scripts/deploy.sh --skip-apply`, crear el usuario y volver a `false` con otro `--skip-apply` |
| 502 de nginx en `/` o `/api/` tras recrear el backend | **Posible, no observado:** `rag/docker/nginx.conf` apunta a `backend:8080` sin `resolver`, y nginx resuelve el nombre al arrancar; si el backend se recrea con otra IP, nginx puede seguir con la antigua | Reiniciar nginx en la instancia: el comando `aws ssm start-session --target <id> --region us-east-1` que imprime `deploy.sh` en la línea `Instancia:` al terminar (alternativa para el ID: `terraform -chdir=economica output -raw instance_id`) y, dentro, `sudo bash -c '. /opt/playas/deploy.env && cd /opt/playas/app/rag && docker compose -f docker-compose.yml -f ../economica/compose/docker-compose.economica.yml restart nginx'` (`deploy.env` define con `export` las imágenes que exige el override y solo existe tras un despliegue completo; `deploy.sh:734-735`). Comando no verificado en una ejecución real |
| `/api/health` no responde tras `start-instances` | El DNS público cambió (y/o los contenedores aún arrancan) | Leer el DNS nuevo con `aws ec2 describe-instances` ([README raíz](../../README.md#paso-7-operación-diaria)); si no vuelve, `economica/scripts/deploy.sh --skip-apply` (renueva también el login de ECR, que dura ~12 h) |
| L1: `AccessDenied` en `s3:GetBucketObjectLockConfiguration` | SCP del Learner Lab | Solo afecta a `deploy ingesta` (variante escalable); la económica no crea buckets. Ver [L1](AWS_ACADEMY.md#restricciones-que-condicionan-la-infraestructura) |
