#!/usr/bin/env bash
# stop_gcp.sh - Apaga recursos para minimizar costos (Cloud SQL OFF, VM STOP, Cloud Run a 0)
# Requiere: gcloud instalado y autenticado. Terraform outputs ya aplicados.
set -euo pipefail

# ==== Config por defecto (puedes override con variables de entorno) ====
TF_DIR="${TF_DIR:-$(pwd)}"                # Directorio con tu Terraform (outputs)
PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
VM_NAME="${VM_NAME:-fastapi-photo-blog}"  # Nombre de la VM (Jenkins)
CR_SERVICE="${CR_SERVICE:-fastapi-photo-blog}"  # Nombre del servicio Cloud Run

# 1) Obtener datos desde Terraform outputs (si existen)
echo "🔎 Leyendo outputs de Terraform desde: $TF_DIR"
SQL_CONN_NAME="$(terraform -chdir="$TF_DIR" output -raw sql_connection_name 2>/dev/null || true)"  # ej: devops-learning-hub:us-east1:photodb-instance
SQL_PUBLIC_IP="$(terraform -chdir="$TF_DIR" output -raw sql_public_ip 2>/dev/null || true)"
BUCKET_NAME="$(terraform -chdir="$TF_DIR" output -raw bucket_name 2>/dev/null || true)"

if [[ -z "${SQL_CONN_NAME:-}" ]]; then
  echo "⚠️  No pude leer 'sql_connection_name' de outputs. Usaré defaults."
  REGION="${REGION:-us-east1}"
  SQL_INSTANCE="${SQL_INSTANCE:-photodb-instance}"
else
  # Parse: PROJECT:REGION:INSTANCE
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
echo "  SQL Inst.: ${SQL_INSTANCE:-?}"
echo "  Cloud Run: ${CR_SERVICE}"
echo "  Bucket:    ${BUCKET_NAME:-(n/d)}"
echo

read -r -p "⚠️  Esto detendrá VM y base de datos, y pondrá Cloud Run en min=0. ¿Continuar? (y/N): " ans
[[ "${ans:-N}" =~ ^[Yy]$ ]] || { echo "Cancelado."; exit 0; }

# 2) Cloud Run -> min-instances 0 (sin costo en reposo)
echo "⛺ Cloud Run: estableciendo min-instances=0 en región ${REGION}..."
if gcloud run services describe "$CR_SERVICE" --region "$REGION" --platform managed >/dev/null 2>&1; then
  gcloud run services update "$CR_SERVICE" \
    --region "$REGION" --platform managed \
    --min-instances "0" >/dev/null
  echo "✅ Cloud Run actualizado a min-instances=0."
else
  echo "ℹ️  Servicio Cloud Run '${CR_SERVICE}' no existe (omito)."
fi

# 3) Cloud SQL -> detener (activation-policy=NEVER)
echo "🛑 Cloud SQL: deteniendo instancia '${SQL_INSTANCE}' (activation-policy=NEVER)..."
gcloud sql instances patch "$SQL_INSTANCE" \
  --activation-policy=NEVER >/dev/null
# Espera a que quede en NEVER (esto es rápido, igual esperamos unos segundos)
for i in {1..30}; do
  pol="$(gcloud sql instances describe "$SQL_INSTANCE" --format="value(settings.activationPolicy)")" || true
  if [[ "$pol" == "NEVER" ]]; then
    echo "✅ Cloud SQL en NEVER (detenida)."
    break
  fi
  sleep 2
done

# 4) Compute Engine -> stop VM
if [[ -n "${ZONE:-}" ]]; then
  echo "🖥️  VM: deteniendo '${VM_NAME}' en zona ${ZONE}..."
  if gcloud compute instances describe "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" >/dev/null 2>&1; then
    gcloud compute instances stop "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" --quiet
    echo "✅ VM detenida."
  else
    echo "ℹ️  VM '${VM_NAME}' no encontrada (omito)."
  fi
else
  echo "ℹ️  Zona de la VM desconocida; no detuve la VM."
fi

# 5) Recordatorios de costo
echo
echo "💰 Recordatorios:"
echo "  • Cloud SQL detenido: no cobra vCPU/RAM, pero sí almacenamiento e IP. (Doc: stop suspende instance charges)."
echo "  • VM detenida: no cobra vCPU/RAM, pero sí discos e IPs reservadas."
echo "  • Cloud Run min=0: sin costo en reposo; solo cobra si recibe requests."
echo "  • Artifact Registry y GCS: cobran por GB almacenado."
echo
echo "🟢 Listo. Todo 'apagado' para minimizar costos."
