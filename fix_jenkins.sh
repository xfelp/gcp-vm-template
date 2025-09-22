#!/usr/bin/env bash
# Script corregido para arreglar Jenkins con GPG keys apropiadas (ruta /etc/apt/keyrings)
# y repo firmado con signed-by apuntando a esa key.

set -euo pipefail

VM_NAME="fastapi-photo-blog"
ZONE="us-east1-b"
PROJECT_ID="devops-learning-hub"

echo "=== ARREGLANDO JENKINS (CORREGIDO) ==="
echo

# 1) Generamos el script remoto corregido
cat > /tmp/fix_jenkins_corrected.sh << 'FIXSCRIPT'
#!/bin/bash
set -euo pipefail

echo "Iniciando fix corregido de Jenkins..."
export DEBIAN_FRONTEND=noninteractive

# Helper para limpiar/esperar locks de apt/dpkg
wait_apt() {
  systemctl stop apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
  systemctl kill --kill-who=all apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
  for p in apt apt-get apt-cache unattended dpkg; do pkill -f "$p" 2>/dev/null || true; done
  sleep 2
  for p in dpkg apt; do pkill -9 -f "$p" 2>/dev/null || true; done
  rm -f /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/cache/apt/archives/lock || true
  dpkg --configure -a || true
  apt-get -f install -y || true
}

echo "1) Verificando Java..."
if ! command -v java >/dev/null 2>&1; then
  wait_apt
  apt-get update -y
  apt-get install -y fontconfig openjdk-17-jdk ca-certificates curl wget gnupg
fi

echo "2) Limpiando configuración Jenkins previa (si la hay)..."
rm -f /etc/apt/sources.list.d/jenkins.list || true
rm -f /etc/apt/keyrings/jenkins-keyring.asc || true
rm -f /usr/share/keyrings/jenkins-keyring.asc || true

echo "3) Instalando key oficial en /etc/apt/keyrings según Jenkins..."
install -m 0755 -d /etc/apt/keyrings
# Key 2023 oficial (fingerprint termina en EF59 75CA)
wget -O /etc/apt/keyrings/jenkins-keyring.asc https://pkg.jenkins.io/debian-stable/jenkins.io-2023.key
chmod 0644 /etc/apt/keyrings/jenkins-keyring.asc

echo "4) Creando /etc/apt/sources.list.d/jenkins.list con signed-by correcto..."
cat > /etc/apt/sources.list.d/jenkins.list <<'EOS'
deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/
EOS

echo "5) apt update + instalar Jenkins (o reinstalar si estaba roto)..."
wait_apt
apt-get update -y
# Si no está instalado, instalar; si está a medias, forzar reinstalación
if ! dpkg -l | grep -q '^ii\s\+jenkins\s'; then
  apt-get install -y jenkins
else
  apt-get install -y --reinstall jenkins || true
fi

echo "6) Forzar bind en 0.0.0.0:8080..."
# Ajuste de /etc/default/jenkins para escuchar en todas las interfaces
if ! grep -q '^HTTP_PORT=' /etc/default/jenkins; then
  echo 'HTTP_PORT=8080' >> /etc/default/jenkins
else
  sed -i 's/^HTTP_PORT=.*/HTTP_PORT=8080/' /etc/default/jenkins
fi

if grep -q '^JENKINS_ARGS=' /etc/default/jenkins; then
  sed -i 's|^JENKINS_ARGS=.*|JENKINS_ARGS="--httpPort=8080 --httpListenAddress=0.0.0.0"|' /etc/default/jenkins
else
  echo 'JENKINS_ARGS="--httpPort=8080 --httpListenAddress=0.0.0.0"' >> /etc/default/jenkins
fi

# (Opcional) si tienes Docker y quieres que Jenkins lo use
if command -v docker >/dev/null 2>&1; then
  usermod -aG docker jenkins || true
fi

echo "7) Iniciar Jenkins y esperar puerto 8080..."
systemctl daemon-reload
systemctl enable jenkins
systemctl restart jenkins || systemctl start jenkins || true

ok=0
for i in $(seq 1 60); do
  if ss -ltnp | grep -q ':8080'; then ok=1; break; fi
  sleep 2
done

systemctl status jenkins --no-pager -l || true
if [ "$ok" -eq 1 ]; then
  echo "✅ Jenkins escuchando en 0.0.0.0:8080"
else
  echo "❌ Jenkins no escucha aún en :8080 — mostrando últimos logs"
  journalctl -u jenkins -n 80 --no-pager || true
  exit 1
fi

# Mostrar initialAdminPassword si existe (cuando corre el setup wizard)
if [ -f /var/lib/jenkins/secrets/initialAdminPassword ]; then
  echo "== initialAdminPassword =="
  cat /var/lib/jenkins/secrets/initialAdminPassword
else
  echo "(No hay initialAdminPassword; o bien ya existe admin o se desactivó el wizard)"
fi

echo "Fix completado!"
FIXSCRIPT

# 2) Subimos y ejecutamos en la VM
echo "Subiendo script de fix corregido a la VM..."
gcloud compute scp /tmp/fix_jenkins_corrected.sh "${VM_NAME}:/tmp/fix_jenkins_corrected.sh" --zone="${ZONE}" --project="${PROJECT_ID}"

echo "Ejecutando fix corregido en la VM..."
gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --command="sudo bash /tmp/fix_jenkins_corrected.sh"

echo
echo "=== FIX CORREGIDO COMPLETADO ==="
echo "Verificando Jenkins (status)..."
gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --command="sudo systemctl status jenkins --no-pager -l | sed -n '1,30p'"

echo
echo "Verificando puerto 8080 desde la VM:"
gcloud compute ssh "${VM_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" --command="ss -ltnp | grep :8080 || true"

# 3) Mostrar URL pública calculada
VM_IP=$(gcloud compute instances describe "${VM_NAME}" --zone "${ZONE}" --project "${PROJECT_ID}" --format='get(networkInterfaces[0].accessConfigs[0].natIP)')
echo
echo "Jenkins debería estar disponible en: http://${VM_IP}:8080"
echo "Si sigue fallando, revisa los logs con:"
echo "gcloud compute ssh ${VM_NAME} --zone ${ZONE} --project ${PROJECT_ID} --command 'sudo journalctl -u jenkins -f'"
