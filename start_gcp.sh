#!/usr/bin/env bash
# start_gcp.sh - Enciende recursos (Cloud SQL ON, VM START, Cloud Run listo)
set -euo pipefail

TF_DIR="${TF_DIR:-$(pwd)}"
PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
VM_NAME="${VM_NAME:-fastapi-photo-blog}"
CR_SERVICE="${CR_SERVICE:-fastapi-photo-blog}"
# Si quieres mantener 1 warm instance (costo bajo pero no 0), cambia a 1
CR_MIN_INSTANCES="${CR_MIN_INSTANCES:-0}"

echo "🔎 Leyendo outputs de Terraform desde: $TF_DIR"
SQL_CONN_NAME="$(terraform -chdir="$TF_DIR" output -raw sql_connection_name 2>/dev/null || true)"  # prj:region:instance
SQL_PUBLIC_IP="$(terraform -chdir="$TF_DIR" output -raw sql_public_ip 2>/dev/null || true)"
SQL_USER="$(terraform -chdir="$TF_DIR" output -raw sql_user 2>/dev/null || true)"
SQL_DB_NAME="$(terraform -chdir="$TF_DIR" output -raw sql_db_name 2>/dev/null || true)"

if [[ -z "${SQL_CONN_NAME:-}" ]]; then
  echo "⚠️  No pude leer 'sql_connection_name' de outputs. Usaré defaults."
  REGION="${REGION:-us-east1}"
  SQL_INSTANCE="${SQL_INSTANCE:-photodb-instance}"
else
  IFS=':' read -r _PRJ REGION SQL_INSTANCE <<<"$SQL_CONN_NAME"
fi

# Descubrir zona de la VM si no la pasaste
if [[ -z "${ZONE:-}" ]]; then
  ZONE="$(gcloud compute instances list --project "$PROJECT_ID" \
          --filter="name=($VM_NAME)" --format="value(zone.basename())" | head -n1 || true)"
fi

echo "📦 Contexto:"
echo "  Project:   ${PROJECT_ID}"
echo "  Region:    ${REGION:-?}"
echo "  Zone:      ${ZONE:-?}"
echo "  VM:        ${VM_NAME}"
echo "  SQL Inst.: ${SQL_INSTANCE:-?}  (IP: ${SQL_PUBLIC_IP:-n/d})"
echo "  Cloud Run: ${CR_SERVICE}  (min-instances: ${CR_MIN_INSTANCES})"
echo

read -r -p "▶️  Encender Cloud SQL + VM (y dejar Cloud Run listo). ¿Continuar? (y/N): " ans
[[ "${ans:-N}" =~ ^[Yy]$ ]] || { echo "Cancelado."; exit 0; }

# 1) Cloud SQL -> iniciar (activation-policy=ALWAYS)
echo "🟢 Cloud SQL: iniciando instancia '${SQL_INSTANCE}' (activation-policy=ALWAYS)..."
gcloud sql instances patch "$SQL_INSTANCE" \
  --activation-policy=ALWAYS >/dev/null

# Esperar a que responda el puerto 5432 (si tenemos IP pública)
if [[ -n "${SQL_PUBLIC_IP:-}" ]]; then
  echo "⏳ Esperando a que ${SQL_PUBLIC_IP}:5432 acepte conexiones (timeout ~5min)..."
  for i in {1..150}; do
    if nc -z -w 2 "$SQL_PUBLIC_IP" 5432 2>/dev/null; then
      echo "✅ Cloud SQL responde en 5432."
      break
    fi
    sleep 2
  done
else
  echo "ℹ️  No tengo 'sql_public_ip'; omito chequeo TCP."
fi

# 2) Compute Engine -> start VM
if [[ -n "${ZONE:-}" ]]; then
  echo "🖥️  VM: iniciando '${VM_NAME}' en zona ${ZONE}..."
  if gcloud compute instances describe "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" >/dev/null 2>&1; then
    gcloud compute instances start "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" --quiet
    echo "✅ VM iniciada."
  else
    echo "⚠️  VM '${VM_NAME}' no existe."
  fi
else
  echo "ℹ️  Zona de la VM desconocida; no inicié la VM."
fi

# 3) Cloud Run -> mantener min-instances como definas (0 por defecto = sin costo en reposo)
echo "☁️  Cloud Run: estableciendo min-instances=${CR_MIN_INSTANCES} en región ${REGION}..."
if gcloud run services describe "$CR_SERVICE" --region "$REGION" --platform managed >/dev/null 2>&1; then
  gcloud run services update "$CR_SERVICE" \
    --region "$REGION" --platform managed \
    --min-instances "${CR_MIN_INSTANCES}" >/dev/null
  echo "✅ Cloud Run actualizado."
else
  echo "ℹ️  Servicio Cloud Run '${CR_SERVICE}' no existe (omito)."
fi

echo
echo "🎉 Listo. Stack encendido:"
echo "  • Cloud SQL: ON (ALWAYS)."
echo "  • VM: STARTED."
echo "  • Cloud Run: min-instances=${CR_MIN_INSTANCES}."
