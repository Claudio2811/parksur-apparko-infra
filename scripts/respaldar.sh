#!/usr/bin/env bash
# ==========================================================================
# Apparko · respaldo de la base de datos
#
#   bash aws/scripts/respaldar.sh
#
# El volcado se hace dentro del contenedor de la consola (que es el unico
# que puede ver la base: esta en la red privada de Lightsail) y se sube al
# bucket de respaldos, cifrado con KMS.
#
#   BUCKET          el bucket de respaldos (o terraform output -raw bucket_respaldos)
#   AWS_IP          la instancia
#   RETENER_DIAS    cuantos dias se guardan los volcados (30 por defecto)
# ==========================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$SCRIPT_DIR/../.." && pwd)"

SSH_USER="${SSH_USER:-ubuntu}"
SSH_KEY="${SSH_KEY:-}"
APPARKO_DIR="${APPARKO_DIR:-/opt/apparko}"
RETENER_DIAS="${RETENER_DIAS:-30}"

si_terraform() {
    if [ -d "$RAIZ/aws/.terraform" ]; then
        (cd "$RAIZ/aws" && terraform output -raw "$1" 2>/dev/null) || true
    fi
}

AWS_IP="${AWS_IP:-$(si_terraform ip_fija)}"
BUCKET="${BUCKET:-$(si_terraform bucket_respaldos)}"

if [ -z "${AWS_IP:-}" ] || [ -z "${BUCKET:-}" ]; then
    echo "Faltan parametros. Exporta AWS_IP y BUCKET, o corre esto con terraform aplicado."
    exit 1
fi

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
if [ -n "$SSH_KEY" ]; then
    SSH_OPTS+=(-i "$SSH_KEY")
fi

FECHA="$(date +%Y-%m-%d_%H%M)"
ARCHIVO="apparko_${FECHA}.sql.gz"

echo "==> respaldo de la base · ${FECHA}"

# 1. El volcado, dentro del contenedor.
#
# El volcado lo hace la consola (php artisan apparko:respaldo): el
# `mysqldump` del contenedor es el de MariaDB y la base de Lightsail
# (MySQL 8.4) pide TLS con un certificado que ese cliente no tiene.
ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" \
    "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml exec -T app \
     php artisan apparko:respaldo --archivo=${ARCHIVO} --destino=/var/www/html/storage/app/respaldo"

# 2. Subirlo al bucket, cifrado. El archivo no se queda en el equipo: el
#    volcado de la base son RUT, correos, telefonos y saldos, y esta carpeta
#    se sincroniza con OneDrive.
ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" \
    "docker compose -f docker-compose.prod.yml exec -T app cat /var/www/html/storage/app/respaldo/${ARCHIVO}" \
    | aws s3 cp - "s3://${BUCKET}/mysql/${ARCHIVO}" \
        --only-show-errors \
        --storage-class STANDARD_IA

# 3. Quitarlo de la instancia.
ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" \
    "rm -f /var/www/html/storage/app/respaldo/${ARCHIVO} /tmp/${ARCHIVO}"

echo "==> respaldo en s3://${BUCKET}/mysql/${ARCHIVO}"
