#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------
# check-sql.sh — Consulta últimos registros en la tabla photos
# Fuentes de valores (prioridad):
#  1) Flags: -p/-i/-d/-u
#  2) Variables de entorno: PROJECT, INSTANCE, DB_NAME, DB_USER, TF_DIR
#  3) Terraform outputs (en TF_DIR o cwd)
#  4) gcloud config (solo PROJECT)
#  5) Preguntas interactivas / defaults
# ---------------------------------------------------------

# --- parsing de flags simples ---
PROJECT="${PROJECT:-}"
INSTANCE="${INSTANCE:-}"
DB_NAME="${DB_NAME:-}"
DB_USER="${DB_USER:-}"
TF_DIR="${TF_DIR:-}"

while (( "$#" )); do
  case "$1" in
    -p|--project) PROJECT="$2"; shift 2;;
    -i|--instance) INSTANCE="$2"; shift 2;;
    -d|--db) DB_NAME="$2"; shift 2;;
    -u|--user) DB_USER="$2"; shift 2;;
    -t|--tfdir) TF_DIR="$2"; shift 2;;
    -h|--help)
      cat <<'HLP'
Uso:
  ./check-sql.sh [-p PROYECTO] [-i INSTANCIA] [-d DB] [-u USUARIO] [-t TF_DIR]

Ejemplos:
  TF_DIR=../gcp-vm-template ./check-sql.sh
  ./check-sql.sh -p devops-learning-hub -i photodb-instance -d photodb -u photouser
HLP
      exit 0;;
    *)
      echo "Flag desconocida: $1"; exit 1;;
  esac
done

# --- helper para terraform output ---
tf_out() {
  local key="$1"
  if [[ -n "${TF_DIR}" && -d "${TF_DIR}" ]]; then
    terraform -chdir="${TF_DIR}" output -raw "${key}" 2>/dev/null || true
  else
    terraform output -raw "${key}" 2>/dev/null || true
  fi
}

# --- PROJECT ---
if [[ -z "${PROJECT}" ]]; then
  PROJECT="$(tf_out project_id)"
fi
if [[ -z "${PROJECT}" ]]; then
  PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
fi
if [[ -z "${PROJECT}" ]]; then
  read -rp "Project ID (ej. devops-learning-hub): " PROJECT
fi

# --- INSTANCE (intenta desde sql_connection_name: project:region:instance) ---
if [[ -z "${INSTANCE}" ]]; then
  CONN_NAME="$(tf_out sql_connection_name)"
  if [[ -n "${CONN_NAME}" ]]; then
    INSTANCE="$(printf "%s" "${CONN_NAME}" | awk -F: '{print $3}')"
  fi
fi
if [[ -z "${INSTANCE}" ]]; then
  # fallback: si solo hay 1 instancia en el proyecto, la usamos
  ONLY_ONE="$(gcloud sql instances list --project "${PROJECT}" --format='value(name)' | wc -l | tr -d ' ')"
  if [[ "${ONLY_ONE}" == "1" ]]; then
    INSTANCE="$(gcloud sql instances list --project "${PROJECT}" --format='value(name)')"
  fi
fi
if [[ -z "${INSTANCE}" ]]; then
  read -rp "Nombre de instancia SQL (ej. photodb-instance): " INSTANCE
fi

# --- DB_NAME ---
if [[ -z "${DB_NAME}" ]]; then
  DB_NAME="$(tf_out sql_db_name)"
fi
DB_NAME="${DB_NAME:-photodb}"

# --- DB_USER ---
if [[ -z "${DB_USER}" ]]; then
  DB_USER="$(tf_out sql_user)"
fi
DB_USER="${DB_USER:-photouser}"

echo "🔎 Resolviendo conexión"
echo "  Project : ${PROJECT}"
echo "  Instance: ${INSTANCE}"
echo "  DB      : ${DB_NAME}"
echo "  User    : ${DB_USER}"
echo

# --- Ejecutar consulta ---
echo "⏳ Conectando a '${INSTANCE}/${DB_NAME}' como '${DB_USER}'..."
gcloud sql connect "${INSTANCE}" \
  --project "${PROJECT}" \
  --user="${DB_USER}" \
  --database="${DB_NAME}" \
  --quiet <<'SQL'
-- Últimos 10 registros
SELECT id, username, caption, url, created_at
FROM photos
ORDER BY created_at DESC
LIMIT 10;

-- Conteo total
SELECT COUNT(*) AS total FROM photos;
SQL
