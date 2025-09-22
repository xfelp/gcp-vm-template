#!/usr/bin/env bash
# Diagnóstico inmediato de Jenkins en la VM actual

set -euo pipefail

VM_NAME="fastapi-photo-blog"
ZONE="us-east1-b"
PROJECT_ID="devops-learning-hub"

echo "=== DIAGNÓSTICO JENKINS INMEDIATO ==="
echo "Conectando a VM: ${VM_NAME}"
echo

# Función para ejecutar comandos en la VM
vm_exec() {
  echo ">> $1"
  gcloud compute ssh "${VM_NAME}" --zone "${ZONE}" --project "${PROJECT_ID}" \
    --command "$1" 2>/dev/null || echo "ERROR ejecutando: $1"
  echo
}

echo "1. VERIFICAR ESTADO DEL SISTEMA:"
vm_exec "uptime && free -h && df -h /"

echo "2. ESTADO DE JENKINS:"
vm_exec "sudo systemctl status jenkins --no-pager -l"

echo "3. LOGS DE JENKINS (últimas 30 líneas):"
vm_exec "sudo journalctl -u jenkins --no-pager --lines=30"

echo "4. VERIFICAR JAVA:"
vm_exec "java -version 2>&1"

echo "5. VERIFICAR SI JENKINS ESTÁ INSTALADO:"
vm_exec "dpkg -l | grep jenkins"

echo "6. VERIFICAR CONFIGURACIÓN DE JENKINS:"
vm_exec "ls -la /etc/default/jenkins && echo '--- CONTENIDO ---' && sudo cat /etc/default/jenkins"

echo "7. VERIFICAR DIRECTORIO JENKINS:"
vm_exec "sudo ls -la /var/lib/jenkins/"

echo "8. PROCESOS JAVA ACTIVOS:"
vm_exec "ps aux | grep java"

echo "9. PUERTOS EN USO (8080):"
vm_exec "sudo netstat -tlnp | grep :8080 || echo 'Puerto 8080 no en uso'"

echo "10. LOGS DEL STARTUP SCRIPT (últimas 50 líneas):"
vm_exec "sudo tail -50 /var/log/startup-script.log"

echo "11. INTENTAR INICIAR JENKINS MANUALMENTE:"
vm_exec "sudo systemctl start jenkins && sleep 5 && sudo systemctl status jenkins --no-pager"

echo
echo "=== FIN DIAGNÓSTICO ==="
echo "Para conectar manualmente: gcloud compute ssh ${VM_NAME} --zone ${ZONE} --project ${PROJECT_ID}"
