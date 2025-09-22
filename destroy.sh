#!/usr/bin/env bash
# destroy.sh - Destruye todos los recursos creados por Terraform en este directorio.

set -euo pipefail

echo "⚠️  Esto destruirá TODOS los recursos administrados por Terraform en este directorio."
read -r -p "¿Continuar? (y/N): " ans
if [[ "${ans:-N}" != "y" && "${ans:-N}" != "Y" ]]; then
  echo "Operación cancelada."
  exit 0
fi

# Recomendado: asegurar que el working dir esté inicializado/actualizado
terraform init -input=false -upgrade || true

# Destruir sin pedir confirmación adicional
terraform destroy -auto-approve
