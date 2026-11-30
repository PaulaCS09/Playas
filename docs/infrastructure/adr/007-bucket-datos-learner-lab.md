# ADR-007 — Gestión del bucket de datos en Learner Lab

- **Estado:** Propuesto. La decisión queda pendiente para después de la demo y
  requiere autorización de Paula.
- **Ámbito:** stack `ingesta/infrastructure`. Origen: limitación L1 de
  [AWS_ACADEMY.md](../AWS_ACADEMY.md).

## Contexto

- Una SCP de Learner Lab deniega explícitamente
  `s3:GetBucketObjectLockConfiguration` (`aws s3api get-object-lock-configuration`
  devuelve AccessDenied "with an explicit deny in a service control policy";
  observado el 2026-11-26 en la cuenta real de un integrante).
- El provider `hashicorp/aws` 5.100.0 crea `aws_s3_bucket.data`
  (`ingesta/infrastructure/s3.tf`) pero no puede leerlo después, porque
  consulta su Object Lock: el apply de ingesta falla.
- El bucket `rag-playas-data-<cuenta>` existe y se le aplicaron a mano Block
  Public Access, SSE-S3 y versionado.
- El State de ingesta podría tener el recurso como `tainted`. No se toca.
- Mientras tanto: no relanzar `deploy ingesta` y escribir
  `s3_bucket_name = "rag-playas-data-<cuenta>"` a mano en
  `rag/infrastructure/terraform.tfvars`, sin usar el output de ingesta.

## Decisión

Pendiente. Opciones a evaluar (ninguna se ha implementado ni probado):

1. **Crear el bucket por CLI, como el del State, y que Terraform gestione solo
   su configuración** (patrón de `scripts/bootstrap_tfstate_bucket.sh`).
   - Ventaja: sigue el mismo patrón que el bucket del State.
   - Riesgo: hay que sacar `aws_s3_bucket.data` del State o dejar de
     gestionarlo, y la configuración gestionada debe poder leerse bajo la SCP
     (sin verificar).
   - Altera el State de ingesta: requiere autorización.
2. **Un bloque `removed`** para dejar de gestionar el recurso sin destruirlo.
   - Ventaja: el cambio queda declarado en código y no destruye el bucket.
   - Riesgo: hay que comprobar que el plan no destruye el bucket y qué pasa
     con la configuración aplicada a mano (sin verificar).
   - Altera el State de ingesta: requiere autorización.

Ambas alteran el State y requieren autorización explícita. Ninguna se ejecuta
como validación incidental.

## Consecuencias

- Hasta decidir, L1 sigue abierto y el bucket se referencia a mano.
- La variante económica ([ADR-006](006-variante-economica.md)) no crea ningún
  `aws_s3_bucket`, precisamente por L1.

## Verificación

- Pendiente: no hay implementación. Al decidir, el plan de ingesta no debe
  destruir el bucket y debe revisarse antes de aplicar.
