# Evidencia: despliegue de la variante económica (2026-11-30)

- **Fecha:** 2026-11-30
- **Commit desplegado:** `34efb7ea7e66`
- **Stack:** `economica/` ([ADR-006](../adr/006-variante-economica.md),
  [README](../../../economica/README.md))
- **Quién ejecutó qué:** Paula ejecutó el despliegue en su terminal
  (`ALLOW_EMPTY_STATE=1 economica/scripts/deploy.sh`). La verificación
  posterior fue de **solo lectura**, con aws-operator.
- **Enmascarado:** `<dns-publico>`, `i-****784a`, `<ecr>`, `<id>`. No se
  incluyen IDs de cuenta, IP públicas ni secretos.
- Las mediciones son de un único momento (reposo, unos 36 min tras el
  arranque). No son una prueba de carga.

## Despliegue

```text
Comando:  ALLOW_EMPTY_STATE=1 economica/scripts/deploy.sh
Duración: 16 min 24 s de extremo a extremo (plan y apply, build y push,
          user-data, pull, modelo, importación del corpus y seed)
Plan:     8 to add, 0 to change, 0 to destroy
```

## Instancia

```text
i-****784a · t3.medium · running · us-east-1a · AL2023 · SSM Online
Volúmenes gp3 cifrados:
  raíz   30 GB  DeleteOnTermination=true
  datos  10 GB  DeleteOnTermination=false
SG: entrada solo tcp/80 desde 0.0.0.0/0
```

## Health

```text
GET http://<dns-publico>/api/health -> 200 x3 (0,35 s, 0,19 s, 0,29 s)
  cuerpo: {"status":"ok"}
GET http://<dns-publico>/           -> 200 en 0,29 s
```

## Contenedores

Seis contenedores: postgres, chromadb, ollama y backend `healthy`; frontend y
nginx `Up` (sin healthcheck). `RestartCount=0` y `OOMKilled=false` en los
seis. Solo nginx publica `0.0.0.0:80`.

`docker stats --no-stream` (uso / `mem_limit`):

| Contenedor | Uso | Límite | % |
|---|---|---|---|
| backend | 229 MiB | 1 GiB | 22,4 % |
| nginx | 4,8 MiB | 64 MiB | 7,5 % |
| frontend | 52,8 MiB | 256 MiB | 20,6 % |
| chromadb | 409,6 MiB | 640 MiB | 64,0 % |
| ollama | 952,1 MiB | 1,25 GiB | 74,4 % |
| postgres | 52,8 MiB | 256 MiB | 20,6 % |

Total: unos 1701 MiB de uso frente a 3520 MiB de límites.

## Memoria y disco del host

```text
free -m:  total 3835 · used 1816 · free 154 · buff/cache 1865 · available 1725
Swap:     2047 total, 46 MiB usados (/swapfile de 2 GiB)

df -h:    /               30G  11G usados  20G libres  (37 %)
          /opt/playas-data 10G 820M usados 9,2G libres (9 %)
```

## Puertos

```text
ss: 0.0.0.0:80 y [::]:80 -> docker-proxy
    :22 -> sshd (bloqueado por el SG: timeout desde fuera)
    containerd en 127.0.0.1

Desde fuera: :80 -> 200
             :8000, :11434, :5432, :3000, :8080 y :22 -> timeout
```

## ChromaDB

```text
Colección: rag_playas (la única) · 5888 documentos
Recuento con un contenedor efímero dentro de la red de compose.
```

## Registro

Verificado por Paula el 2026-11-30, en su terminal y su navegador.
`REGISTER_ENABLED=false` en `rag/.env` y en Parameter Store
(`/playas-economica/app-env`). Al intentar registrarse con un email ya
existente (su cuenta), la respuesta es "El registro público está
deshabilitado." (403).

- **Por qué la prueba es segura:** la comprobación de `REGISTER_ENABLED`
  (`rag/backend/rag/api/routes/auth.py`) se hace antes que la del email
  duplicado (409). Un email existente nunca crea usuario, y el 403 demuestra
  que el registro está cerrado.
- **Por qué no la hizo aws-operator:** su intento automatizado fue bloqueado
  por el control de permisos de Claude Code y no se envió.
- **Historial:** el registro se activó de forma temporal con `--skip-apply`
  para que Paula creara su cuenta y después se desactivó con otro
  `--skip-apply`. Parameter Store conserva la versión intermedia del `.env`
  en su historial (ver [ADR-006](../adr/006-variante-economica.md)).

## Créditos de CPU (modo standard)

Durante el despliegue el saldo bajó a unos 0,016 y la CPU quedó limitada al
20 % base; después se recuperó (7,88). Sin coste extra, pero con carga
sostenida las consultas irán lentas.

## ECR

```text
<ecr>/playas-economica/backend   1 imagen  174,6 MiB
<ecr>/playas-economica/frontend  1 imagen   65,1 MiB
Total: unos 0,251 GB comprimidos
```

## Costes

Medido el 2026-11-30: recursos y tamaños reales × precios públicos de
referencia de us-east-1 (la API de precios está denegada). **No es la
factura.**

`pricing:GetProducts` devuelve `AccessDeniedException` en el lab. Cost
Explorer es accesible, pero agrega toda la cuenta con unas 24 h de retraso y
el uso queda compensado con créditos (Usage 0,348 USD, Credit −0,348 USD
entre el 28 y el 30-nov), así que no permite atribuir coste por recurso.

| Recurso | Precio de referencia | Encendida (USD/h) | Apagada (USD/mes) |
|---|---|---|---|
| EC2 t3.medium On-Demand (créditos standard) | 0,0416 USD/h | 0,0416 | 0 |
| EBS gp3 40 GB (30+10) | 0,08 USD/GB-mes | 0,0044 | 3,20 |
| IPv4 pública automática (se libera al parar) | 0,005 USD/h | 0,0050 | 0 |
| ECR 0,251 GB | 0,10 USD/GB-mes | 0,00003 | 0,025 |
| **Total** | | **≈ 0,051 USD/h** | **≈ 3,23 USD/mes** |

El disco de datos tiene `DeleteOnTermination=false`: sobrevive a un
`terminate` de la instancia y se sigue pagando (contiene los datos de la
app; tiene `prevent_destroy`; retirarlo requiere decisión en ADR y
autorización). La política de ECR conserva hasta 3 imágenes por repo, así que
el coste de ECR puede llegar a ~0,075 USD/mes.

## No verificado

- Precios exactos por API (`pricing:GetProducts` denegado).
- Comportamiento bajo carga (consultas concurrentes, CPU sin créditos).
- Uso de swap por contenedor (solo el total del host: 46 MiB).
- Recuperación tras stop/start (cambio de IP y DNS, reinicio de los
  contenedores).
