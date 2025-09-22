#!/usr/bin/env bash
# deploy.sh - Despliegue automatizado GCP: Terraform + (opcional) Jenkins/Docker/SQL/AR/Bucket/Cloud Run
# - Construye imagen automáticamente si falta (Cloud Build)
# - Despliega a Cloud Run y SIEMPRE muestra la URL al final
# - Crea tabla 'photos' en Postgres
# Requisitos: gcloud, terraform, gsutil

set -euo pipefail

# ---------- Funciones auxiliares ----------

log() { echo -e "[$(date +'%F %T')] $*"; }

# Espera y verifica que Jenkins esté funcionando
wait_for_jenkins() {
  local vm_name="$1" zone="$2" project_id="$3" timeout_sec="${4:-300}" # 5 min por defecto
  local start now
  start=$(date +%s)

  log "Verificando que Jenkins esté funcionando en VM '${vm_name}'..."
  while true; do
    set +e
    local port_check
    port_check=$(gcloud compute ssh "${vm_name}" --zone "${zone}" --project "${project_id}" \
      --command "ss -ltnp | grep ':8080' && echo 'OK' || echo 'FAIL'" 2>/dev/null || echo "FAIL")
    set -e

    if [[ "$port_check" == *"OK"* ]]; then
      log "Jenkins está funcionando en puerto 8080"
      return 0
    fi

    now=$(date +%s)
    if (( now - start > timeout_sec )); then
      log "Timeout esperando Jenkins"
      return 1
    fi
    log "Esperando Jenkins... ($((now - start))/${timeout_sec}s)"
    sleep 10
  done
}

# Espera a que la instancia Cloud SQL quede RUNNABLE
wait_for_sql() {
  local project_id="$1" instance="$2" timeout_sec="${3:-900}"
  local start now state
  start=$(date +%s)

  log "Esperando a que Cloud SQL '${instance}' esté RUNNABLE..."
  while true; do
    state="$(gcloud sql instances describe "$instance" --project "$project_id" --format='value(state)' 2>/dev/null || true)"
    if [[ "$state" == "RUNNABLE" ]]; then
      log "Cloud SQL está RUNNABLE."
      return 0
    fi
    now=$(date +%s)
    if (( now - start > timeout_sec )); then
      log "Timeout esperando Cloud SQL (estado: ${state:-desconocido})."
      return 1
    fi
    sleep 10
  done
}

# Crea la tabla 'photos' (si existe psql local, lo hace automático; si no, muestra el comando)
seed_sql_table() {
  local instance="$1" project_id="$2" db_user="$3" db_name="$4"

  if ! command -v psql >/dev/null 2>&1; then
    log "No hay psql local. Para crear la tabla manualmente:"
    echo "  gcloud sql connect ${instance} --project ${project_id} --user=${db_user} --quiet --database=${db_name}"
    echo "  CREATE TABLE IF NOT EXISTS photos (id SERIAL PRIMARY KEY, username VARCHAR(100), caption TEXT, url TEXT, created_at TIMESTAMP DEFAULT NOW());"
    return 0
  fi

  log "Creando tabla 'photos'..."
  cat <<'SQL' | gcloud sql connect "${instance}" --project "${project_id}" --user "${db_user}" --quiet --database "${db_name}"
CREATE TABLE IF NOT EXISTS photos (
  id SERIAL PRIMARY KEY,
  username VARCHAR(100),
  caption  TEXT,
  url      TEXT,
  created_at TIMESTAMP DEFAULT NOW()
);
SQL
}

# Encuentra el directorio del proyecto FastAPI para construir la imagen
find_app_dir() {
  # Si el usuario define APP_DIR, se respeta
  if [[ -n "${APP_DIR:-}" && -f "${APP_DIR}/Dockerfile" ]]; then
    echo "${APP_DIR}"
    return 0
  fi

  # Candidatos comunes (ajusta/añade si lo necesitas)
  local candidates=(
    "./fastapi-photo-blog"
    "../fastapi-photo-blog"
    "${HOME}/devops/fastapi-photo-blog"
    "$(pwd)/fastapi-photo-blog"
  )
  for d in "${candidates[@]}"; do
    if [[ -f "${d}/Dockerfile" && -f "${d}/requirements.txt" ]]; then
      echo "${d}"
      return 0
    fi
  done

  # Búsqueda rápida acotada
  local found
  found="$(find . -maxdepth 3 -type f -name Dockerfile -printf '%h\n' 2>/dev/null | head -n1 || true)"
  if [[ -n "${found}" && -f "${found}/requirements.txt" ]]; then
    echo "${found}"
    return 0
  fi

  # No encontrado
  echo ""
  return 1
}

# Si la imagen no existe en Artifact Registry, la construye con Cloud Build
ensure_image() {
  local image_uri="$1" region="$2" project_id="$3" repo="$4"

  log "Verificando si la imagen existe en Artifact Registry..."
  set +e
  gcloud artifacts docker images list "${region}-docker.pkg.dev/${project_id}/${repo}" \
    --format="value(IMAGE)" | grep -qE "^${image_uri%%:*}(:|$)"
  local img_exists=$?
  set -e

  if [[ "${img_exists}" -eq 0 ]]; then
    log "✅ Imagen encontrada: ${image_uri}"
    return 0
  fi

  log "ℹ️  Imagen no encontrada. Intentando construir automáticamente con Cloud Build..."
  local app_dir
  if ! app_dir="$(find_app_dir)"; then
    log "❌ No se encontró el directorio del proyecto para construir la imagen."
    echo "   Define APP_DIR o coloca el repo en ./fastapi-photo-blog y vuelve a ejecutar."
    return 1
  fi

  log "📦 Construyendo desde: ${app_dir}"
  ( cd "${app_dir}" && gcloud builds submit --tag "${image_uri}" )
}

# Desplegar aplicación a Cloud Run (construye imagen si falta e imprime la URL)
deploy_to_cloud_run() {
  local project_id="$1" region="$2" service="$3" repo="$4" bucket="$5"
  local sql_user="$6" sql_instance="$7" sql_db="$8"

  local image_uri="${region}-docker.pkg.dev/${project_id}/${repo}/${service}:latest"

  # Obtener password DB desde Terraform
  local db_pass
  db_pass=$(terraform output -raw sql_password 2>/dev/null || echo "")
  if [[ -z "${db_pass}" ]]; then
    log "❌ Error: No se pudo obtener password de la DB desde Terraform (sql_password)."
    return 1
  fi

  # Connection name Cloud SQL
  local connection_name="${project_id}:${region}:${sql_instance}"

  # Service Account por defecto para Cloud Run
  local project_number
  project_number=$(gcloud projects describe "$project_id" --format='value(projectNumber)')
  local cr_sa="${project_number}-compute@developer.gserviceaccount.com"

  log "🔐 Configurando permisos IAM (AR reader, SQL client, GCS)..."
  gcloud projects add-iam-policy-binding "$project_id" \
    --member="serviceAccount:${cr_sa}" \
    --role="roles/artifactregistry.reader" >/dev/null || true

  gcloud projects add-iam-policy-binding "$project_id" \
    --member="serviceAccount:${cr_sa}" \
    --role="roles/cloudsql.client" >/dev/null || true

  gsutil iam ch "serviceAccount:${cr_sa}:roles/storage.objectAdmin" "gs://${bucket}" || true

  # Asegurar imagen (si no existe, construir)
  if ! ensure_image "${image_uri}" "${region}" "${project_id}" "${repo}"; then
    log "❌ No se pudo construir/asegurar la imagen ${image_uri}."
    return 1
  fi

  log "🚀 Desplegando a Cloud Run..."
  gcloud run deploy "$service" \
    --image "$image_uri" \
    --platform managed \
    --region "$region" \
    --allow-unauthenticated \
    --port 8000 \
    --service-account "$cr_sa" \
    --add-cloudsql-instances "$connection_name" \
    --set-env-vars "BUCKET_NAME=${bucket},DB_CONN=postgresql://${sql_user}:${db_pass}@/${sql_db}?host=/cloudsql/${connection_name}"

  # URL del servicio
  local service_url
  service_url=$(gcloud run services describe "$service" --region "$region" --format='value(status.url)' || true)

  echo
  echo "=============================="
  echo " Cloud Run desplegado"
  echo " Servicio:   ${service}"
  echo " Región:     ${region}"
  echo " URL:        ${service_url}"
  echo " OpenAPI:    ${service_url}/docs"
  echo " Healthz:    ${service_url}/healthz"
  echo "=============================="
  echo

  # Healthcheck (best-effort)
  if curl -s "${service_url}/healthz" | grep -qi "ok"; then
    log "✅ Health check OK"
  else
    log "⚠️  Health check falló (revisa logs de Cloud Run si es necesario)."
  fi

  # Exporta para que quede visible al terminar el script
  export CLOUD_RUN_URL="${service_url}"

  return 0
}

# ---------- Variables por defecto ----------
VM_NAME="dev-vm"
MACHINE_TYPE="e2-small"
INSTALL_JENKINS=false
INSTALL_DB=false
DB_TYPE=""
INSTALL_ARTIFACT=false
INSTALL_DOCKER=false
CREATE_BUCKET=false
DEPLOY_CLOUD_RUN=false
CLOUD_RUN_SERVICE="fastapi-photo-blog"
AUTO_BUILD_IMAGE=true   # por defecto lo dejamos en true (puedes cambiarlo con -no-auto-build)

JENKINS_ADMIN_USER=""
JENKINS_ADMIN_PASSWORD=""

SQL_INSTANCE_NAME=""
SQL_DB_NAME=""
SQL_USER_NAME=""
SQL_USER_PASSWORD=""
SQL_TIER="db-f1-micro"
SQL_VERSION="POSTGRES_15"

ARTIFACT_REPO_NAME=""
ARTIFACT_FORMAT="docker"
ARTIFACT_LOCATION=""  # usamos la misma región para simplificar

BUCKET_NAME=""
BUCKET_LOCATION=""
BUCKET_STORAGE_CLASS="STANDARD"
BUCKET_VERSIONING=true
BUCKET_UNIFORM_ACCESS=true

# ---------- Ayuda ----------
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  cat <<'HELP'
Uso:
  ./deploy.sh [opciones]

Opciones principales:
  -name <vm-name>           Nombre de la VM
  -tipomaquina <tipo>       e2-micro | e2-small | e2-medium
  -jenkins                  Instala Jenkins
  -docker                   Instala Docker
  -db [postgres]            Crea Cloud SQL Postgres
  -artifact                 Crea repositorio Artifact Registry
  -bucket                   Crea bucket Cloud Storage
  -cloudrun                 Despliega automáticamente a Cloud Run
  -service <nombre>         Nombre del servicio Cloud Run (default: fastapi-photo-blog)
  -jenkins-user <user>      Usuario admin Jenkins
  -jenkins-pass <pass>      Password admin Jenkins
  -auto-build               Fuerza auto build de imagen si no existe (default: ON)
  -no-auto-build            Desactiva el auto build si prefieres construir tú

Variables útiles (opcionales):
  APP_DIR                   Ruta del proyecto FastAPI para construir la imagen (si no está en ubicaciones por defecto)

Ejemplo completo:
  ./deploy.sh -name fastapi-photo-blog -tipomaquina e2-medium \
    -jenkins -jenkins-user admin -jenkins-pass 'MiPass123!' \
    -docker -db postgres -artifact -bucket -cloudrun
HELP
  exit 0
fi

# ---------- Parsing de argumentos ----------
while (( "$#" )); do
  case "$1" in
    -tipomaquina) MACHINE_TYPE="$2"; shift 2 ;;
    -name)        VM_NAME="$2"; shift 2 ;;
    -service)     CLOUD_RUN_SERVICE="$2"; shift 2 ;;
    -jenkins-user) JENKINS_ADMIN_USER="$2"; shift 2 ;;
    -jenkins-pass) JENKINS_ADMIN_PASSWORD="$2"; shift 2 ;;
    -jenkins)    INSTALL_JENKINS=true; shift ;;
    -docker)     INSTALL_DOCKER=true; shift ;;
    -artifact)   INSTALL_ARTIFACT=true; shift ;;
    -bucket)     CREATE_BUCKET=true; shift ;;
    -cloudrun)   DEPLOY_CLOUD_RUN=true; shift ;;
    -auto-build) AUTO_BUILD_IMAGE=true; shift ;;
    -no-auto-build) AUTO_BUILD_IMAGE=false; shift ;;
    -db)
      INSTALL_DB=true
      if [[ "${2-}" != "" && "${2}" != "-"* ]]; then
        DB_TYPE="$2"; shift 2
      else
        DB_TYPE="postgres"; shift
      fi ;;
    *)
      echo "Opción desconocida: $1"; exit 1 ;;
  esac
done

# Auto-upsize para Jenkins
if [[ "$INSTALL_JENKINS" == true && "$MACHINE_TYPE" == "e2-micro" ]]; then
  log "Cambiando e2-micro a e2-medium para Jenkins"
  MACHINE_TYPE="e2-medium"
fi

# ---------- Banner ----------
echo "==============================================================="
echo "Deploy automatizado - GCP + Cloud Run"
echo "==============================================================="
echo "  VM:       ${VM_NAME} (${MACHINE_TYPE})"
echo "  Jenkins:  ${INSTALL_JENKINS}"
echo "  Docker:   ${INSTALL_DOCKER}"
echo "  DB:       ${INSTALL_DB} (${DB_TYPE:-})"
echo "  Artifact: ${INSTALL_ARTIFACT}"
echo "  Bucket:   ${CREATE_BUCKET}"
echo "  CloudRun: ${DEPLOY_CLOUD_RUN} (${CLOUD_RUN_SERVICE})"
echo "==============================================================="

# ---------- Prechecks ----------
command -v terraform >/dev/null || { echo "Terraform requerido"; exit 1; }
command -v gcloud >/dev/null || { echo "gcloud CLI requerido"; exit 1; }

# ---------- Configuración GCP ----------
echo
echo "Configuración GCP:"
read -p "Project ID [devops-learning-hub]: " PROJECT_ID_INPUT
PROJECT_ID="${PROJECT_ID_INPUT:-devops-learning-hub}"

read -p "Región [us-east1]: " REGION_INPUT
REGION="${REGION_INPUT:-us-east1}"

read -p "Zona [us-east1-b]: " ZONE_INPUT
ZONE="${ZONE_INPUT:-us-east1-b}"

gcloud config set project "${PROJECT_ID}" >/dev/null

export TF_VAR_project_id="${PROJECT_ID}"
export TF_VAR_region="${REGION}"
export TF_VAR_zone="${ZONE}"
export TF_VAR_vm_name="${VM_NAME}"
export TF_VAR_machine_type="${MACHINE_TYPE}"
export TF_VAR_install_jenkins="${INSTALL_JENKINS}"
export TF_VAR_install_docker="${INSTALL_DOCKER}"

if [[ -n "${JENKINS_ADMIN_USER}" ]]; then
  export TF_VAR_jenkins_admin_user="${JENKINS_ADMIN_USER}"
fi
if [[ -n "${JENKINS_ADMIN_PASSWORD}" ]]; then
  export TF_VAR_jenkins_admin_password="${JENKINS_ADMIN_PASSWORD}"
fi

# ---------- Habilitar APIs ----------
log "Habilitando APIs..."
gcloud services enable compute.googleapis.com run.googleapis.com cloudbuild.googleapis.com >/dev/null

# ---------- Cloud SQL ----------
if [[ "${INSTALL_DB}" == true ]]; then
  gcloud services enable sqladmin.googleapis.com >/dev/null
  echo
  echo "Configuración Cloud SQL:"
  read -p "Instancia SQL [photodb-instance]: " SQL_INSTANCE_NAME_INPUT
  SQL_INSTANCE_NAME="${SQL_INSTANCE_NAME_INPUT:-photodb-instance}"
  read -p "Base de datos [photodb]: " SQL_DB_NAME_INPUT
  SQL_DB_NAME="${SQL_DB_NAME_INPUT:-photodb}"
  read -p "Usuario [photouser]: " SQL_USER_NAME_INPUT
  SQL_USER_NAME="${SQL_USER_NAME_INPUT:-photouser}"
  read -s -p "Password (Enter para autogenerar): " SQL_USER_PASSWORD_INPUT
  echo
  SQL_USER_PASSWORD="${SQL_USER_PASSWORD_INPUT:-}"

  export TF_VAR_enable_sql=true
  export TF_VAR_sql_instance_name="${SQL_INSTANCE_NAME}"
  export TF_VAR_sql_database_name="${SQL_DB_NAME}"
  export TF_VAR_sql_user_name="${SQL_USER_NAME}"
  if [[ -z "${SQL_USER_PASSWORD}" ]]; then
    export TF_VAR_sql_user_password=null
  else
    export TF_VAR_sql_user_password="${SQL_USER_PASSWORD}"
  fi
  export TF_VAR_sql_tier="${SQL_TIER}"
  export TF_VAR_sql_version="${SQL_VERSION}"
else
  export TF_VAR_enable_sql=false
fi

# ---------- Artifact Registry ----------
if [[ "${INSTALL_ARTIFACT}" == true ]]; then
  gcloud services enable artifactregistry.googleapis.com >/dev/null
  echo
  echo "Configuración Artifact Registry:"
  read -p "Repositorio [apps]: " ARTIFACT_REPO_NAME_INPUT
  ARTIFACT_REPO_NAME="${ARTIFACT_REPO_NAME_INPUT:-apps}"

  export TF_VAR_enable_artifact=true
  export TF_VAR_artifact_repo_name="${ARTIFACT_REPO_NAME}"
  export TF_VAR_artifact_format="${ARTIFACT_FORMAT}"

  log "Configurando Docker para Artifact Registry..."
  gcloud auth configure-docker "${REGION}-docker.pkg.dev" -q
else
  export TF_VAR_enable_artifact=false
fi

# ---------- Cloud Storage ----------
if [[ "${CREATE_BUCKET}" == true ]]; then
  gcloud services enable storage.googleapis.com >/dev/null
  echo
  echo "Configuración Cloud Storage:"
  read -p "Bucket [devops-photo-drop-bucket]: " BUCKET_NAME_INPUT
  BUCKET_NAME="${BUCKET_NAME_INPUT:-devops-photo-drop-bucket}"

  export TF_VAR_enable_bucket=true
  if [[ -n "${BUCKET_NAME}" ]]; then
    export TF_VAR_bucket_name="${BUCKET_NAME}"
  else
    export TF_VAR_bucket_name=null
  fi
else
  export TF_VAR_enable_bucket=false
fi

# ---------- Terraform ----------
echo
log "Ejecutando Terraform..."
terraform init -input=false
terraform apply -auto-approve

# ---------- Post-deploy ----------

# Verificar Jenkins
if [[ "${INSTALL_JENKINS}" == true ]]; then
  echo
  if wait_for_jenkins "${VM_NAME}" "${ZONE}" "${PROJECT_ID}" 300; then
    JENKINS_URL=$(terraform output -raw jenkins_url || true)
    if [[ -n "${JENKINS_URL}" ]]; then
      log "Jenkins disponible: ${JENKINS_URL}"
    else
      log "Jenkins activo (no se pudo leer jenkins_url de Terraform, revisa la VM)."
    fi
  else
    log "Jenkins no respondió a tiempo"
  fi
fi

# Esperar Cloud SQL
if [[ "${INSTALL_DB}" == true ]]; then
  wait_for_sql "${PROJECT_ID}" "${SQL_INSTANCE_NAME}" 900
  seed_sql_table "${SQL_INSTANCE_NAME}" "${PROJECT_ID}" "${SQL_USER_NAME}" "${SQL_DB_NAME}"
fi

# -------- Despliegue a Cloud Run --------
if [[ "${DEPLOY_CLOUD_RUN}" == true && "${INSTALL_DB}" == true && "${INSTALL_ARTIFACT}" == true && "${CREATE_BUCKET}" == true ]]; then
  echo
  log "Iniciando despliegue a Cloud Run..."

  # Tomamos el bucket real desde Terraform (ya creado por TF)
  BUCKET_REAL="$(terraform output -raw bucket_name)"

  # Desplegar (construye imagen si falta e imprime URL)
  if deploy_to_cloud_run "${PROJECT_ID}" "${REGION}" "${CLOUD_RUN_SERVICE}" "${ARTIFACT_REPO_NAME}" "${BUCKET_REAL}" "${SQL_USER_NAME}" "${SQL_INSTANCE_NAME}" "${SQL_DB_NAME}"; then
    log "✅ Despliegue a Cloud Run completado."
  else
    log "❌ Error en despliegue de Cloud Run."
    exit 1
  fi

else
  if [[ "${DEPLOY_CLOUD_RUN}" == true ]]; then
    echo "⚠️ Para desplegar a Cloud Run necesitas activar también: -db -artifact -bucket"
  fi
fi

echo
echo "==============================================================="
log "Deploy terminado!"
if [[ -n "${CLOUD_RUN_URL:-}" ]]; then
  echo "URL Cloud Run: ${CLOUD_RUN_URL}"
  echo "OpenAPI:       ${CLOUD_RUN_URL}/docs"
  echo "Healthz:       ${CLOUD_RUN_URL}/healthz"
fi
echo "==============================================================="
