#!/usr/bin/env bash
# Despliega la variante económica de PLAYAS: una EC2 (t3.medium) con la app
# en Docker Compose (rag/docker-compose.yml + economica/compose/
# docker-compose.economica.yml), operada por SSM y sin SSH.
#
# Uso:
#   economica/scripts/deploy.sh                 # plan + apply + app
#   economica/scripts/deploy.sh --skip-apply    # solo build/push + app
#   ALLOW_EMPTY_STATE=1 economica/scripts/deploy.sh   # primer despliegue
#
# Flujo:
#   1. Comprobaciones locales: TTY, herramientas, región, backend.hcl, árbol
#      git limpio, commit publicado en PLAYAS_REPO_URL y rag/.env válido.
#   2. terraform init + respaldo y guardia del State + plan -out + "si"
#      escrito por una persona + apply del plan guardado. Se aborta si el
#      plan destruye, reemplaza, importa u olvida recursos.
#   3. Build (linux/amd64) y push a ECR de backend y frontend con etiqueta
#      <sha de 12>; si la etiqueta ya existe (repos IMMUTABLE), se omite.
#   4. Espera a la EC2 en SSM (Online) y al fin del user-data.
#   5. La instancia clona/actualiza el repositorio público y hace checkout
#      --detach del commit desplegado en /opt/playas/app.
#   6. deliver_env: rag/.env -> Parameter Store (SecureString) -> instancia.
#   7. Pull de imágenes y arranque de postgres, chromadb y ollama.
#   8. Datos idempotentes: modelo de embeddings, importación del corpus si la
#      colección tiene menos documentos que ids únicos del export (upsert,
#      sin --recreate), y usuarios semilla.
#   9. Arranque del resto de servicios, /api/health con reintentos y resumen.
#
# Nunca ejecuta destroy, -auto-approve, -migrate-state, import, state
# rm/mv/push ni force-unlock. Los comandos remotos (send-command) no llevan
# secretos: quedan en el historial de SSM.
#
# Variables opcionales:
#   PLAYAS_REPO_URL     repositorio público que clona la instancia
#                       (default: https://github.com/PaulaCS09/Playas.git)
#   ALLOW_EMPTY_STATE=1 acepta un State remoto vacío (stack nuevo)
#   TFSTATE_BACKUP_DIR, TF_BACKEND_CONFIG, RAG_EXPECTED_AWS_ACCOUNT_ID:
#                       ver scripts/lib/terraform_state.sh
#
# Se puede cargar con `source` (pruebas) sin ejecutar nada: solo define
# constantes y funciones. Todo efecto (set, umask, traps, AWS, Terraform)
# ocurre en main, que solo se llama al ejecutar el archivo.

# BASH_SOURCE y no $0: con `source`, $0 es el shell que carga el archivo.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${STACK_DIR}/.." && pwd)"
# Sin set -e en este punto (no se altera el shell que hace source): un fallo
# al cargar la biblioteca detiene la carga o la ejecución explícitamente.
# shellcheck source=../../scripts/lib/terraform_state.sh
if ! source "${REPO_ROOT}/scripts/lib/terraform_state.sh"; then
  echo "✗ No se pudo cargar scripts/lib/terraform_state.sh." >&2
  # return si se cargó con source; exit si se ejecutó.
  return 1 2>/dev/null || exit 1
fi

STACK="economica"
RAG_DIR="${REPO_ROOT}/rag"
APP_ENV_FILE="${RAG_DIR}/.env"
EXPECTED_TF_VERSION="1.17.1"
# Misma precedencia que la AWS CLI y los demás scripts: AWS_REGION primero.
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"
PLAYAS_REPO_URL="${PLAYAS_REPO_URL:-https://github.com/PaulaCS09/Playas.git}"
SSM_ENV_PARAM="/playas-economica/app-env"
# Parameter Store, nivel Standard: valor máximo de 4 KB.
SSM_ENV_MAX_BYTES=4096

# Rutas en la instancia (contrato con el user-data de economica/).
REMOTE_APP_DIR="/opt/playas/app"
REMOTE_DATA_DIR="/opt/playas-data"
REMOTE_BOOTSTRAP_MARK="/var/lib/playas/bootstrap-done"
# !reset en el override exige Compose >= 2.24.0.
REMOTE_MIN_COMPOSE="2.24.0"

# Tiempos máximos (segundos).
SSM_ONLINE_WAIT=900
HEALTH_WAIT=300

# Los fijan parse_args, check_git_tree, setup_tmp, read_outputs y check_health.
SKIP_APPLY=0
FULL_SHA=""
TAG=""
TMP_DIR=""

# ── Salida ───────────────────────────────────────────────────────────────────
bold='\033[1m'
green='\033[0;32m'
yellow='\033[1;33m'
reset='\033[0m'

log()  { echo -e "${bold}▶ $*${reset}"; }
ok()   { echo -e "${green}✓ $*${reset}"; }
warn() { echo -e "${yellow}⚠ $*${reset}"; }

# usage: cabecera de comentarios del archivo, sin el shebang.
usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

# ── Argumentos ───────────────────────────────────────────────────────────────
# parse_args [args...]: fija SKIP_APPLY. --help imprime la ayuda y sale con 0;
# cualquier otro argumento (p. ej. --auto-approve) sale con 1.
parse_args() {
  SKIP_APPLY=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --skip-apply) SKIP_APPLY=1 ;;
      -h|--help) usage; exit 0 ;;
      *)
        tf_fail "Argumento no admitido: $1. terraform apply requiere confirmación humana; --auto-approve no está permitido."
        ;;
    esac
    shift
  done
}

# require_tty: el apply y la guardia de State vacío piden confirmación escrita.
require_tty() {
  [[ -t 0 ]] || tf_fail "Se requiere una terminal interactiva (confirmación del apply). En SSH, usar ssh -t."
}

# ── Temporales (fuera del clon) ──────────────────────────────────────────────
# setup_tmp: crea TMP_DIR (plan guardado, stderr de SSM) y su limpieza.
setup_tmp() {
  TMP_DIR="$(mktemp -d)"
  tf_require_outside_repo "${TMP_DIR}"
  trap 'rm -rf "${TMP_DIR}"' EXIT
  # Una interrupción también ejecuta el trap EXIT (limpia el plan guardado).
  trap 'exit 130' INT TERM
}

# ── 1. Comprobaciones previas ────────────────────────────────────────────────
# preflight: entorno de Terraform, herramientas, región, backend.hcl y URL.
preflight() {
  local tool tf_var version

  # Estas variables pueden inyectar -auto-approve, -upgrade o desactivar el prompt.
  for tf_var in TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_apply TF_INPUT; do
    if [[ -n "${!tf_var:-}" ]]; then
      tf_fail "${tf_var} está definida; puede omitir la confirmación de terraform apply. Ejecuta: unset ${tf_var}"
    fi
  done

  for tool in terraform aws docker git session-manager-plugin curl base64; do
    command -v "${tool}" >/dev/null 2>&1 || tf_fail "Falta la herramienta ${tool} en el PATH."
  done

  if ! version=$(terraform version -json | sed -nE 's/.*"terraform_version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p'); then
    tf_fail "No se pudo obtener la versión de Terraform."
  fi
  [[ "${version}" == "${EXPECTED_TF_VERSION}" ]] \
    || tf_fail "Se requiere Terraform ${EXPECTED_TF_VERSION} (instalada: ${version:-desconocida})."

  docker info >/dev/null || tf_fail "El daemon de Docker no responde."
  docker buildx version >/dev/null || tf_fail "Se necesita docker buildx para construir linux/amd64."

  [[ "${REGION}" == "${TF_GUARD_REGION}" ]] \
    || tf_fail "La región configurada es ${REGION}; el stack ${STACK} se despliega en ${TF_GUARD_REGION}."

  [[ -f "${STACK_DIR}/terraform.tf" ]] || tf_fail "Falta ${STACK_DIR}/terraform.tf."
  [[ -f "${TF_BACKEND_CONFIG:-${REPO_ROOT}/backend.hcl}" ]] \
    || tf_fail "Falta ${TF_BACKEND_CONFIG:-${REPO_ROOT}/backend.hcl} (bucket del State). Ver backend.hcl.example."

  # Solo https y sin credenciales en la URL: el repositorio es público.
  [[ "${PLAYAS_REPO_URL}" =~ ^https://[A-Za-z0-9._~/-]+$ ]] \
    || tf_fail "PLAYAS_REPO_URL debe ser una URL https pública sin credenciales."
}

# Lo que llega a la instancia (git) y a las imágenes (contexto rag/) debe ser
# exactamente el commit desplegado.
check_git_tree() {
  local dirty ignored file bad=()
  if ! FULL_SHA=$(git -C "${REPO_ROOT}" rev-parse --verify HEAD); then
    tf_fail "No se pudo leer el commit actual."
  fi
  TAG="${FULL_SHA:0:12}"

  if ! dirty=$(git -C "${REPO_ROOT}" status --porcelain --untracked-files=all -- \
    rag data economica scripts/lib); then
    tf_fail "git status falló."
  fi
  if [[ -n "${dirty}" ]]; then
    printf '%s\n' "${dirty}" >&2
    tf_fail "Hay cambios sin commit en rag/, data/, economica/ o scripts/lib/. Haz commit y push primero."
  fi

  # .dockerignore excluye .env y .env.* solo en la raíz del contexto (rag/):
  # un .env ignorado dentro de backend/ o frontend/ entraría en la imagen.
  if ! ignored=$(git -C "${REPO_ROOT}" ls-files --others --ignored --exclude-standard -- \
    rag/backend rag/frontend); then
    tf_fail "git ls-files falló."
  fi
  while IFS= read -r file; do
    case "/${file}" in
      */node_modules/*|*/.next/*) continue ;;
      */.env|*/.env.*) bad+=("${file}") ;;
    esac
  done <<< "${ignored}"
  if [[ "${#bad[@]}" -gt 0 ]]; then
    printf '  %s\n' "${bad[@]}" >&2
    tf_fail "Hay archivos .env dentro del contexto de build que .dockerignore no excluye. Muévelos fuera de rag/backend y rag/frontend."
  fi
}

# El commit debe ser alcanzable desde una rama de PLAYAS_REPO_URL: la
# instancia lo descarga de ahí. Solo lecturas (ls-remote y objetos locales).
verify_sha_on_remote() {
  local heads sha _ref rc
  if ! heads=$(GIT_TERMINAL_PROMPT=0 git ls-remote --heads "${PLAYAS_REPO_URL}"); then
    tf_fail "No se pudo consultar ${PLAYAS_REPO_URL} (red o repositorio no público)."
  fi
  while read -r sha _ref; do
    [[ -n "${sha}" ]] || continue
    [[ "${sha}" == "${FULL_SHA}" ]] && return 0
    # La cabeza remota puede no existir en este clon: entonces no sirve para
    # comprobar ascendencia (stderr silenciado solo para ese caso esperado).
    if git -C "${REPO_ROOT}" cat-file -e "${sha}^{commit}" 2>/dev/null; then
      if git -C "${REPO_ROOT}" merge-base --is-ancestor "${FULL_SHA}" "${sha}"; then
        return 0
      else
        rc=$?
        [[ "${rc}" -eq 1 ]] || tf_fail "git merge-base falló (código ${rc})."
      fi
    fi
  done <<< "${heads}"
  tf_fail "El commit ${TAG} no está en ninguna rama de ${PLAYAS_REPO_URL}: haz push primero (y git fetch si ya lo hiciste)."
}

# Comprueba, sin mostrar ningún valor, que el .env tiene las claves mínimas.
validate_app_env() {
  local file="$1" line key val size llm=0
  local -A has=()
  [[ -f "${file}" ]] || tf_fail "Falta ${file} (copiar rag/.env.example y completar)."
  size=$(wc -c < "${file}")
  [[ "${size}" -le "${SSM_ENV_MAX_BYTES}" ]] \
    || tf_fail "${file} ocupa ${size} bytes; Parameter Store (Standard) admite ${SSM_ENV_MAX_BYTES}."
  if [[ "$(stat -c %a "${file}")" != "600" ]]; then
    warn "${file} no tiene permisos 600 (recomendado: chmod 600 ${file})."
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    key="${BASH_REMATCH[2]}"
    val="${BASH_REMATCH[3]}"
    val="${val%"${val##*[![:space:]]}"}"
    if [[ "${val}" =~ ^\"(.*)\"$ || "${val}" =~ ^\'(.*)\'$ ]]; then
      val="${BASH_REMATCH[1]}"
    fi
    has["${key}"]=0
    # Mismo valor rechazado por rag/backend/rag/api/auth.py; "cambia-*" es el
    # marcador de los ejemplos del repositorio.
    if [[ -n "${val}" && "${val}" != "dev-secret-change-me-in-production" && "${val}" != cambia-* ]]; then
      has["${key}"]=1
    fi
  done < "${file}"
  for key in JWT_SECRET_KEY POSTGRES_PASSWORD; do
    [[ "${has[${key}]:-0}" == "1" ]] || tf_fail "${file}: falta ${key} o está vacía o con un valor de ejemplo."
  done
  # Mismas claves y prioridad que rag/backend/rag/core/llm_factory.py.
  for key in OPENAI_API_KEY OPENROUTER_API_KEY GOOGLE_API_KEY; do
    [[ "${has[${key}]:-0}" == "1" ]] && llm=1
  done
  [[ "${llm}" -eq 1 ]] \
    || tf_fail "${file}: se necesita al menos una de OPENAI_API_KEY, OPENROUTER_API_KEY o GOOGLE_API_KEY."
  ok "rag/.env tiene las claves mínimas (valores no mostrados)"
}

# ── 2. Terraform ─────────────────────────────────────────────────────────────
# check_plan <ruta_del_plan>: obtiene el texto con
# `terraform -chdir=STACK_DIR show -no-color <plan>` y lo evalúa con
# check_plan_text. Mismos códigos de retorno.
check_plan() {
  local plan="$1" text
  if ! text=$(terraform -chdir="${STACK_DIR}" show -no-color "${plan}"); then
    tf_fail "terraform show del plan falló."
  fi
  check_plan_text "${text}"
}

# check_plan_text <texto de terraform show -no-color>:
#   0 hay cambios de recursos aplicables (solo add/change);
#   2 no hay nada que aplicar: "No changes." o solo "Changes to Outputs:"
#     (tras cada stop/start cambian public_dns y public_ip);
#   sale con 1 (tf_fail) si el plan destruye, reemplaza, importa u olvida
#   recursos o si no se reconoce su formato.
check_plan_text() {
  local text="$1" line summary="" kw n
  for kw in "must be replaced" "will be destroyed" "will be replaced" "will be forgotten" "will be imported"; do
    if [[ "${text}" == *"${kw}"* ]]; then
      tf_fail "El plan contiene recursos que \"${kw}\". No se aplica: revisar el plan a mano."
    fi
  done
  if [[ "${text}" == *"No changes."* ]]; then
    return 2
  fi
  # Solo outputs: Terraform no imprime línea "Plan:". No se aplica (el State
  # conserva los outputs anteriores; deploy.sh lee el DNS de EC2).
  if [[ "${text}" != *$'\nPlan: '* && "${text}" == *"Changes to Outputs:"* ]]; then
    return 2
  fi
  while IFS= read -r line; do
    [[ "${line}" =~ ^Plan:\  ]] && summary="${line}"
  done <<< "${text}"
  [[ -n "${summary}" ]] || tf_fail "No se encontró el resumen del plan; no se aplica."
  for kw in destroy import forget; do
    n=0
    if [[ "${summary}" =~ ([0-9]+)\ to\ ${kw} ]]; then
      n="${BASH_REMATCH[1]}"
    elif [[ "${kw}" == "destroy" ]]; then
      tf_fail "Resumen del plan con formato inesperado: ${summary}"
    fi
    [[ "${n}" -eq 0 ]] || tf_fail "El plan incluye ${n} recursos \"to ${kw}\". No se aplica."
  done
  return 0
}

terraform_apply() {
  local plan="${TMP_DIR}/${STACK}.tfplan" rc answer

  backup_state "${STACK_DIR}" "${STACK}"
  # Con el State remoto vacío (ALLOW_EMPTY_STATE=1) se comprueba, solo con
  # lecturas, que la key nunca tuvo State y que no existen ya recursos del
  # stack, y se pide escribir el nombre del stack.
  tf_guard_empty_remote_state "${STACK_DIR}" "${STACK}"

  log "terraform plan en ${STACK}..."
  terraform -chdir="${STACK_DIR}" plan -input=false -out="${plan}"

  if check_plan "${plan}"; then
    rc=0
  else
    rc=$?
  fi
  if [[ "${rc}" -eq 2 ]]; then
    ok "Sin cambios de recursos (ninguno o solo outputs); no se aplica nada."
    return 0
  fi
  [[ "${rc}" -eq 0 ]] || tf_fail "Comprobación del plan fallida (código ${rc})."

  echo ""
  if ! IFS= read -r -p "¿Aplicar este plan en ${STACK}? Escribe si para continuar: " answer \
    || [[ "${answer}" != "si" ]]; then
    tf_fail "Confirmación no recibida. No se aplica."
  fi
  # Se aplica exactamente el plan revisado; Terraform rechaza un plan
  # desactualizado si el State cambió entretanto.
  terraform -chdir="${STACK_DIR}" apply -input=false "${plan}"
  restrict_state "${STACK_DIR}"
}

# tf_out <nombre>: valor no vacío de un output del stack.
tf_out() {
  local value
  if ! value=$(terraform -chdir="${STACK_DIR}" output -raw "$1"); then
    tf_fail "No se pudo leer el output $1 de ${STACK} (¿stack sin desplegar? Ejecutar sin --skip-apply)."
  fi
  [[ -n "${value}" ]] || tf_fail "El output $1 de ${STACK} está vacío."
  printf '%s' "${value}"
}

read_outputs() {
  local ecr_re
  INSTANCE_ID="$(tf_out instance_id)"
  TF_REGION="$(tf_out region)"
  ECR_REGISTRY="$(tf_out ecr_registry)"
  ECR_BACKEND_URL="$(tf_out ecr_backend_repository_url)"
  ECR_FRONTEND_URL="$(tf_out ecr_frontend_repository_url)"
  HEALTH_URL_TF="$(tf_out health_url)"

  [[ "${INSTANCE_ID}" =~ ^i-[0-9a-f]{8,17}$ ]] || tf_fail "instance_id con formato inesperado."
  [[ "${TF_REGION}" == "${REGION}" ]] || tf_fail "El stack está en ${TF_REGION}, no en ${REGION}."
  [[ "${ECR_REGISTRY}" == "${TF_AWS_ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com" ]] \
    || tf_fail "ecr_registry no corresponde a la cuenta ${TF_AWS_ACCOUNT_ID} y la región ${REGION}."
  ecr_re="^${ECR_REGISTRY//./\\.}/[a-z0-9][a-z0-9._/-]*$"
  [[ "${ECR_BACKEND_URL}" =~ ${ecr_re} ]] || tf_fail "ecr_backend_repository_url no pertenece a ${ECR_REGISTRY}."
  [[ "${ECR_FRONTEND_URL}" =~ ${ecr_re} ]] || tf_fail "ecr_frontend_repository_url no pertenece a ${ECR_REGISTRY}."
  [[ "${HEALTH_URL_TF}" =~ ^http://[^/]+(/.*)$ ]] || tf_fail "health_url con formato inesperado."
  HEALTH_PATH="${BASH_REMATCH[1]}"

  ECR_BACKEND_IMAGE="${ECR_BACKEND_URL}:${TAG}"
  ECR_FRONTEND_IMAGE="${ECR_FRONTEND_URL}:${TAG}"
}

# ── 3. Imágenes ──────────────────────────────────────────────────────────────
# ecr_image_exists <repositorio> <etiqueta>: 0 si existe, 1 si no. Cualquier
# otro error (credenciales, permisos, repositorio inexistente) detiene.
ecr_image_exists() {
  local err
  if err=$(aws ecr describe-images --region "${REGION}" --repository-name "$1" \
    --image-ids "imageTag=$2" --query 'imageDetails[0].imageDigest' --output text 2>&1 >/dev/null); then
    return 0
  fi
  case "${err}" in
    *ImageNotFoundException*) return 1 ;;
  esac
  [[ -n "${err}" ]] && printf '%s\n' "${err}" >&2
  tf_fail "No se pudo consultar la imagen $1:$2 en ECR."
}

# build_and_push <nombre> <Dockerfile> <repo_url> [args de docker build...]
build_and_push() {
  local name="$1" dockerfile="$2" repo_url="$3" image
  shift 3
  image="${repo_url}:${TAG}"
  if ecr_image_exists "${repo_url#*/}" "${TAG}"; then
    ok "${name}: ${image} ya existe en ECR; se omite build y push"
    return 0
  fi
  log "${name}: build ${image} (linux/amd64)"
  # Dockerfiles y contexto rag/ sin cambios, igual que rag/docker-compose.yml.
  docker build --platform linux/amd64 \
    -f "${RAG_DIR}/docker/${dockerfile}" \
    --label "org.opencontainers.image.revision=${FULL_SHA}" \
    -t "${image}" "$@" "${RAG_DIR}"
  log "${name}: push ${image}"
  docker push "${image}"
}

publish_images() {
  log "Login en ECR (${ECR_REGISTRY})..."
  aws ecr get-login-password --region "${REGION}" \
    | docker login --username AWS --password-stdin "${ECR_REGISTRY}"
  build_and_push backend Dockerfile.backend "${ECR_BACKEND_URL}"
  # NEXT_PUBLIC_API_URL vacía: el navegador usa rutas relativas /api/ (nginx).
  build_and_push frontend Dockerfile.frontend "${ECR_FRONTEND_URL}" --build-arg "NEXT_PUBLIC_API_URL="
}

# ── 4. SSM ───────────────────────────────────────────────────────────────────
wait_instance_running() {
  local state
  if ! state=$(aws ec2 describe-instances --region "${REGION}" --instance-ids "${INSTANCE_ID}" \
    --query 'Reservations[0].Instances[0].State.Name' --output text); then
    tf_fail "No se pudo consultar el estado de ${INSTANCE_ID}."
  fi
  case "${state}" in
    running) ;;
    pending)
      log "Esperando a que ${INSTANCE_ID} esté running..."
      aws ec2 wait instance-running --region "${REGION}" --instance-ids "${INSTANCE_ID}" \
        || tf_fail "${INSTANCE_ID} no llegó a running."
      ;;
    *)
      tf_fail "${INSTANCE_ID} está en estado ${state}. Arrancarla antes de desplegar."
      ;;
  esac
}

wait_ssm_online() {
  local ping deadline=$((SECONDS + SSM_ONLINE_WAIT))
  log "Esperando a que ${INSTANCE_ID} esté registrada en SSM..."
  while :; do
    if ! ping=$(aws ssm describe-instance-information --region "${REGION}" \
      --filters "Key=InstanceIds,Values=${INSTANCE_ID}" \
      --query 'InstanceInformationList[0].PingStatus' --output text); then
      tf_fail "No se pudo consultar SSM (credenciales o permisos)."
    fi
    if [[ "${ping}" == "Online" ]]; then
      ok "SSM Online"
      return 0
    fi
    [[ "${SECONDS}" -lt "${deadline}" ]] \
      || tf_fail "${INSTANCE_ID} no está Online en SSM tras ${SSM_ONLINE_WAIT}s (estado: ${ping})."
    sleep 10
  done
}

# Cabecera común de los scripts remotos. Los valores se citan con %q; no
# contiene ningún secreto (queda en el historial de SSM).
remote_prelude() {
  printf '%s\n' "set -euo pipefail" "umask 022" "export AWS_PAGER=''" "export GIT_TERMINAL_PROMPT=0"
  printf 'REGION=%q\n' "${REGION}"
  printf 'ECR_REGISTRY=%q\n' "${ECR_REGISTRY}"
  printf 'export ECR_BACKEND_IMAGE=%q\n' "${ECR_BACKEND_IMAGE}"
  printf 'export ECR_FRONTEND_IMAGE=%q\n' "${ECR_FRONTEND_IMAGE}"
  printf 'APP_DIR=%q\n' "${REMOTE_APP_DIR}"
  printf 'DATA_DIR=%q\n' "${REMOTE_DATA_DIR}"
  printf 'BOOTSTRAP_MARK=%q\n' "${REMOTE_BOOTSTRAP_MARK}"
  printf 'MIN_COMPOSE=%q\n' "${REMOTE_MIN_COMPOSE}"
  printf 'REPO_URL=%q\n' "${PLAYAS_REPO_URL}"
  printf 'FULL_SHA=%q\n' "${FULL_SHA}"
  printf 'SSM_ENV_PARAM=%q\n' "${SSM_ENV_PARAM}"
  cat <<'EOF'
fail() { echo "✗ $*" >&2; exit 1; }
# Proyecto anclado en rag/ (env_file .env y ./docker/nginx.conf).
dc() {
  (cd "${APP_DIR}/rag" && docker compose -f docker-compose.yml \
    -f ../economica/compose/docker-compose.economica.yml "$@")
}
# Nunca arrancar PostgreSQL/Chroma/Ollama sobre el disco raíz desechable.
require_data_mount() {
  local d
  mountpoint -q "${DATA_DIR}" || fail "${DATA_DIR} no es un punto de montaje (disco de datos sin montar)."
  for d in postgres chroma ollama; do
    [[ -d "${DATA_DIR}/${d}" ]] || fail "Falta ${DATA_DIR}/${d}."
  done
}
EOF
}

# run_remote <id> <descripción> <timeout_s> <cuerpo>: ejecuta el script
# (prelude + cuerpo) con AWS-RunShellScript, espera el resultado, muestra
# stdout/stderr y se detiene si el estado no es Success. El script viaja en
# base64 solo para evitar problemas de comillas: no contiene secretos.
run_remote() {
  local id="$1" desc="$2" timeout="$3" body="$4"
  local b64 params cmd_id status="" errf="${TMP_DIR}/ssm.err" start deadline out err
  b64=$(printf '%s\n%s\n' "$(remote_prelude)" "${body}" | base64 -w0)
  # El alfabeto base64 no contiene comillas ni barras invertidas: JSON válido.
  # shellcheck disable=SC2016  # $f y $rc se expanden en la instancia
  params=$(printf '{"commands":["f=$(mktemp) && echo %s | base64 -d > $f && bash $f; rc=$?; rm -f $f; exit $rc"],"executionTimeout":["%s"]}' \
    "${b64}" "${timeout}")

  log "${desc} (SSM, hasta ${timeout}s)..."
  if ! cmd_id=$(aws ssm send-command --region "${REGION}" \
    --instance-ids "${INSTANCE_ID}" --document-name AWS-RunShellScript \
    --comment "playas-economica ${id} ${TAG}" --timeout-seconds 600 \
    --parameters "${params}" --query Command.CommandId --output text); then
    tf_fail "send-command falló (${id})."
  fi

  start=${SECONDS}
  # El remoto se corta en executionTimeout; margen para la entrega y el estado.
  deadline=$((SECONDS + timeout + 120))
  while :; do
    sleep 5
    if status=$(aws ssm get-command-invocation --region "${REGION}" \
      --command-id "${cmd_id}" --instance-id "${INSTANCE_ID}" \
      --query Status --output text 2>"${errf}"); then
      case "${status}" in
        Pending|InProgress|Delayed|Cancelling) ;;
        *) break ;;
      esac
    elif grep -q InvocationDoesNotExist "${errf}" && [[ $((SECONDS - start)) -lt 60 ]]; then
      # La invocación tarda unos segundos en ser consultable tras send-command.
      :
    else
      cat "${errf}" >&2
      tf_fail "get-command-invocation falló (${id}, comando ${cmd_id})."
    fi
    [[ "${SECONDS}" -lt "${deadline}" ]] \
      || tf_fail "Tiempo agotado esperando ${id} (comando ${cmd_id}, estado ${status:-desconocido})."
  done

  out=$(aws ssm get-command-invocation --region "${REGION}" --command-id "${cmd_id}" \
    --instance-id "${INSTANCE_ID}" --query StandardOutputContent --output text) \
    || tf_fail "No se pudo leer la salida de ${id}."
  err=$(aws ssm get-command-invocation --region "${REGION}" --command-id "${cmd_id}" \
    --instance-id "${INSTANCE_ID}" --query StandardErrorContent --output text) \
    || tf_fail "No se pudo leer stderr de ${id}."
  [[ -n "${out}" ]] && printf '%s\n' "${out}" | sed 's/^/  │ /'
  [[ -n "${err}" ]] && printf '%s\n' "${err}" | sed 's/^/  │ (stderr) /' >&2
  [[ "${status}" == "Success" ]] || tf_fail "${desc}: estado ${status} (comando ${cmd_id})."
  ok "${desc}"
}

# ── Pasos remotos ────────────────────────────────────────────────────────────
remote_bootstrap() {
  cat <<'EOF'
deadline=$((SECONDS + 840))
until [[ -f "${BOOTSTRAP_MARK}" ]]; do
  (( SECONDS < deadline )) || fail "El user-data no terminó (${BOOTSTRAP_MARK}). Ver /var/log/cloud-init-output.log."
  sleep 10
done
require_data_mount
for t in docker git aws mountpoint; do
  command -v "${t}" >/dev/null || fail "Falta ${t} en la instancia."
done
systemctl is-active --quiet docker || fail "docker no está activo."
v=$(docker compose version --short) || fail "Falta el plugin docker compose."
v="${v#v}"
[[ "$(printf '%s\n' "${MIN_COMPOSE}" "${v}" | sort -V | head -n 1)" == "${MIN_COMPOSE}" ]] \
  || fail "docker compose ${v} < ${MIN_COMPOSE} (el override usa !reset)."
echo "bootstrap listo; docker compose ${v}; datos en ${DATA_DIR}"
EOF
}

remote_code() {
  cat <<'EOF'
install -d -m 755 "$(dirname "${APP_DIR}")"
if [[ -d "${APP_DIR}/.git" ]]; then
  current=$(git -C "${APP_DIR}" remote get-url origin)
  [[ "${current}" == "${REPO_URL}" ]] \
    || fail "${APP_DIR} apunta a otro remoto (${current}). Revisar a mano."
  git -C "${APP_DIR}" fetch --quiet --prune origin
elif [[ -e "${APP_DIR}" ]]; then
  fail "${APP_DIR} existe y no es un clon de git. Revisar a mano."
else
  git clone --quiet --no-checkout "${REPO_URL}" "${APP_DIR}"
fi
git -C "${APP_DIR}" cat-file -e "${FULL_SHA}^{commit}" \
  || fail "El commit ${FULL_SHA} no está en ${REPO_URL}."
# Clon desechable: se descartan cambios locales; los archivos ignorados
# (rag/.env) no se tocan.
git -C "${APP_DIR}" checkout --quiet --force --detach "${FULL_SHA}"
[[ "$(git -C "${APP_DIR}" rev-parse HEAD)" == "${FULL_SHA}" ]] || fail "checkout incompleto."
for f in rag/docker-compose.yml rag/docker/nginx.conf \
  economica/compose/docker-compose.economica.yml \
  data/import_to_chromadb.py data/seed_users.sql; do
  [[ -f "${APP_DIR}/${f}" ]] || fail "Falta ${f} en el commit ${FULL_SHA}."
done
echo "código en ${APP_DIR} @ ${FULL_SHA}"
EOF
}

# El valor no pasa por stdout ni por el comando: va de Parameter Store a un
# temporal 600 en el mismo directorio y se renombra.
remote_env() {
  cat <<'EOF'
umask 077
[[ -d "${APP_DIR}/rag" ]] || fail "Falta ${APP_DIR}/rag."
tmp=$(mktemp "${APP_DIR}/rag/.env.tmp.XXXXXX")
trap 'rm -f "${tmp}"' EXIT
aws ssm get-parameter --region "${REGION}" --name "${SSM_ENV_PARAM}" --with-decryption \
  --query Parameter.Value --output text > "${tmp}" \
  || fail "No se pudo leer ${SSM_ENV_PARAM} (permisos del rol de la instancia o KMS)."
[[ -s "${tmp}" ]] || fail "${SSM_ENV_PARAM} está vacío."
chmod 600 "${tmp}"
mv -f "${tmp}" "${APP_DIR}/rag/.env"
trap - EXIT
echo "rag/.env escrito (600, $(wc -c < "${APP_DIR}/rag/.env") bytes)"
EOF
}

remote_infra() {
  cat <<'EOF'
require_data_mount
[[ -s "${APP_DIR}/rag/.env" ]] || fail "Falta ${APP_DIR}/rag/.env."
aws ecr get-login-password --region "${REGION}" \
  | docker login --username AWS --password-stdin "${ECR_REGISTRY}"
dc config --quiet
dc pull --quiet
dc up -d --no-build --wait --wait-timeout 600 postgres chromadb ollama
dc ps
EOF
}

remote_data() {
  cat <<'EOF'
require_data_mount
# Modelo y colección desde rag.config (misma resolución que el backend).
cfg=$(dc run --rm --no-deps -T backend python -c \
  'from rag.config import OLLAMA_EMBEDDING_MODEL as m, CHROMA_COLLECTION as c; print(m); print(c)')
model=$(printf '%s\n' "${cfg}" | tail -n 2 | head -n 1)
collection=$(printf '%s\n' "${cfg}" | tail -n 1)
[[ "${model}" =~ ^[A-Za-z0-9._:/-]+$ ]] || fail "Modelo de embeddings con formato inesperado."
[[ "${collection}" =~ ^[A-Za-z0-9._-]+$ ]] || fail "Nombre de colección con formato inesperado."

if dc exec -T ollama ollama show "${model}" >/dev/null 2>&1; then
  echo "modelo ${model}: ya presente"
else
  echo "modelo ${model}: descargando"
  dc exec -T ollama ollama pull "${model}" 2>&1 | tail -n 3
fi

count_py='import chromadb
from rag.config import CHROMA_HOST, CHROMA_PORT, CHROMA_COLLECTION
client = chromadb.HttpClient(host=CHROMA_HOST, port=CHROMA_PORT)
client.heartbeat()
names = [col.name for col in client.list_collections()]
print(client.get_collection(CHROMA_COLLECTION).count() if CHROMA_COLLECTION in names else 0)'
collection_count() {
  local n
  n=$(dc run --rm --no-deps -T backend python -c "${count_py}" | tail -n 1)
  [[ "${n}" =~ ^[0-9]+$ ]] || fail "Respuesta inesperada al contar la colección."
  printf '%s' "${n}"
}

shopt -s nullglob
corpus=("${APP_DIR}"/data/*.jsonl.gz)
shopt -u nullglob
[[ "${#corpus[@]}" -eq 1 ]] \
  || fail "Se esperaba exactamente un .jsonl.gz en data/ (hay ${#corpus[@]})."
corpus_name=$(basename "${corpus[0]}")

# Documentos esperados: ids únicos del export (import_to_chromadb.py hace
# upsert por id). Si el manifiesto trae "count", debe coincidir.
expected_py='import gzip, json, sys
ids = set()
manifest = None
with gzip.open(sys.argv[1], "rt", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line:
            continue
        obj = json.loads(line)
        if "__manifest__" in obj:
            manifest = obj["__manifest__"]
            continue
        ids.add(obj["id"])
if not ids:
    sys.exit("el export no tiene registros")
if manifest is not None and "count" in manifest and int(manifest["count"]) != len(ids):
    sys.exit("el manifiesto declara %s registros y el export tiene %d ids" % (manifest["count"], len(ids)))
print(len(ids))'
expected=$(dc run --rm --no-deps -T -v "${APP_DIR}/data:/import:ro" backend \
  python -c "${expected_py}" "/import/${corpus_name}" | tail -n 1)
[[ "${expected}" =~ ^[0-9]+$ ]] || fail "Respuesta inesperada al contar el export."

count=$(collection_count)
if [[ "${count}" -ge "${expected}" ]]; then
  echo "colección ${collection}: ${count} documentos (export: ${expected}); no se importa"
else
  # El backend construye el índice BM25 al arrancar: se detiene para que lo
  # reconstruya con el corpus importado.
  running=$(dc ps -q backend frontend nginx)
  if [[ -n "${running}" ]]; then
    dc stop backend frontend nginx
  fi
  # Sin --recreate: upsert por id, idempotente; completa una importación parcial.
  echo "colección ${collection}: ${count} de ${expected} documentos; importando ${corpus_name}"
  dc run --rm --no-deps -T -v "${APP_DIR}/data:/import:ro" backend \
    python /import/import_to_chromadb.py "/import/${corpus_name}" \
    --host chromadb --port 8000 --collection "${collection}"
  count=$(collection_count)
  [[ "${count}" -ge "${expected}" ]] \
    || fail "La colección tiene ${count} documentos tras importar; se esperaban ${expected}."
  echo "colección ${collection}: ${count} documentos"
fi
EOF
}

remote_app() {
  cat <<'EOF'
require_data_mount
dc up -d --no-build --wait --wait-timeout 900
seed="${APP_DIR}/data/seed_users.sql"
# Solo se ejecuta si sigue siendo idempotente.
grep -q 'ON CONFLICT DO NOTHING' "${seed}" \
  || fail "seed_users.sql ya no usa ON CONFLICT DO NOTHING; no se ejecuta."
users=$(dc exec -T postgres psql -U atlas -d atlas -tAc "SELECT to_regclass('public.users')")
[[ "${users}" == "users" ]] || fail "La tabla users no existe (¿arrancó el backend?)."
dc exec -T postgres psql -U atlas -d atlas -v ON_ERROR_STOP=1 -q < "${seed}"
echo "usuarios semilla aplicados (ON CONFLICT DO NOTHING)"
# Referencia para operaciones manuales posteriores (sin secretos).
printf 'export ECR_BACKEND_IMAGE=%q\nexport ECR_FRONTEND_IMAGE=%q\nDEPLOYED_SHA=%q\n' \
  "${ECR_BACKEND_IMAGE}" "${ECR_FRONTEND_IMAGE}" "${FULL_SHA}" > /opt/playas/deploy.env
dc ps
EOF
}

# ── 6. Entrega del .env ──────────────────────────────────────────────────────
# Único punto de entrega del secreto: sustituir solo esta función si cambia
# el mecanismo. El contenido nunca va por argv, user-data, parámetros de
# send-command, Git ni la salida: put-parameter lo lee con file:// (AWS CLI
# v2 carga el archivo; verificado con 2.39.3) y la instancia lo descarga
# con su rol directamente a rag/.env.
deliver_env() {
  local version
  validate_app_env "${APP_ENV_FILE}"
  log "Subiendo rag/.env a Parameter Store (${SSM_ENV_PARAM}, SecureString)..."
  if ! version=$(aws ssm put-parameter --region "${REGION}" --name "${SSM_ENV_PARAM}" \
    --type SecureString --tier Standard --overwrite \
    --description "PLAYAS economica: rag/.env de la app" \
    --value "file://${APP_ENV_FILE}" --query Version --output text); then
    tf_fail "put-parameter falló para ${SSM_ENV_PARAM}."
  fi
  ok "Parámetro actualizado (versión ${version})"
  run_remote env "Escribir rag/.env en la instancia" 300 "$(remote_env)"
}

# ── 9. Health ────────────────────────────────────────────────────────────────
# La IP y el DNS públicos cambian en cada stop/start: se leen siempre de EC2.
check_health() {
  local dns deadline=$((SECONDS + HEALTH_WAIT))
  if ! dns=$(aws ec2 describe-instances --region "${REGION}" --instance-ids "${INSTANCE_ID}" \
    --query 'Reservations[0].Instances[0].PublicDnsName' --output text); then
    tf_fail "No se pudo leer el DNS público de ${INSTANCE_ID}."
  fi
  [[ -n "${dns}" && "${dns}" != "None" ]] || tf_fail "${INSTANCE_ID} no tiene DNS público."
  APP_URL="http://${dns}/"
  HEALTH_URL="http://${dns}${HEALTH_PATH}"
  if [[ "${HEALTH_URL}" != "${HEALTH_URL_TF}" ]]; then
    warn "health_url del State (${HEALTH_URL_TF}) está desactualizado; se usa ${HEALTH_URL}."
  fi
  log "Comprobando ${HEALTH_URL}..."
  until curl -fsS --max-time 10 -o /dev/null "${HEALTH_URL}"; do
    [[ "${SECONDS}" -lt "${deadline}" ]] || tf_fail "${HEALTH_URL} no respondió en ${HEALTH_WAIT}s."
    sleep 10
  done
  ok "Health OK"
}

# ── Principal ────────────────────────────────────────────────────────────────
main() {
  set -euo pipefail
  # Ningún secreto en la salida, aunque el entorno herede xtrace (SHELLOPTS).
  set +x
  # Plan, respaldos y temporales nacen legibles solo por el dueño.
  umask 077
  # Sin paginador interactivo de la AWS CLI (hay TTY).
  export AWS_PAGER=""
  SECONDS=0

  parse_args "$@"
  require_tty
  setup_tmp
  preflight
  check_git_tree
  verify_sha_on_remote
  validate_app_env "${APP_ENV_FILE}"
  ok "Commit ${TAG} publicado en ${PLAYAS_REPO_URL}"

  log "Inicializando Terraform en ${STACK}..."
  tf_init "${STACK_DIR}" "${REPO_ROOT}"
  [[ -n "${TF_AWS_ACCOUNT_ID}" ]] || tf_fail "${STACK} debe usar el backend S3 (no se verificó la cuenta)."

  if [[ "${SKIP_APPLY}" -eq 1 ]]; then
    warn "--skip-apply: no se ejecuta plan ni apply."
  else
    terraform_apply
  fi

  read_outputs
  publish_images
  wait_instance_running
  wait_ssm_online
  run_remote bootstrap "Esperar user-data y disco de datos" 900 "$(remote_bootstrap)"
  run_remote code "Checkout de ${TAG} en la instancia" 600 "$(remote_code)"
  deliver_env
  run_remote infra "Pull de imágenes y arranque de postgres, chromadb y ollama" 2400 "$(remote_infra)"
  run_remote data "Modelo de embeddings y corpus" 3600 "$(remote_data)"
  run_remote app "Arranque de la app y usuarios semilla" 1200 "$(remote_app)"
  check_health

  echo ""
  echo -e "${bold}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${reset}"
  echo -e "${bold}Despliegue económico completado${reset}"
  echo ""
  echo -e "  URL:      ${APP_URL}"
  echo -e "  Commit:   ${TAG}"
  echo -e "  Instancia: ${INSTANCE_ID} (aws ssm start-session --target ${INSTANCE_ID} --region ${REGION})"
  echo -e "  Tiempo total: $((SECONDS / 60)) min $((SECONDS % 60)) s"
  echo -e "${bold}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${reset}"
}

# Solo al ejecutar el archivo; con `source` únicamente se definen funciones.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
