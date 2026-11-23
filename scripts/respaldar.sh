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
ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" \
    "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml exec -T app sh -c \
     'mysqldump -h \"\$DB_HOST\" -P \"\$DB_PORT\" -u \"\$DB_USERNAME\" -p\"\$DB_PASSWORD\" \"\$DB_DATABASE\" --single-transaction --quick --routines --triggers | gzip' \
     > /tmp/${ARCHIVO}"

# 2. Bajarlo.
mkdir -p "$RAIZ/aws/respaldos"
ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" "cat /tmp/${ARCHIVO}" > "$RAIZ/aws/respaldos/${ARCHIVO}"

# 3. Subirlo al bucket, cifrado.
aws s3 cp "$RAIZ/aws/respaldos/${ARCHIVO}" "s3://${BUCKET}/mysql/${ARCHIVO}" \
    --only-show-errors \
    --storage-class STANDARD_IA

# 4. Quitarlo de la instancia.
ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" "rm -f /tmp/${ARCHIVO}"

# 5. Lo viejo se borra (el bucket tambien tiene su regla de retencion).
corte="$(date -d "-${RETENER_DIAS} days" +%Y-%m-%d 2>/dev/null || date -v-${RETENER_DIAS}d +%Y-%m-%d)"
for viejo in "$RAIZ"/aws/respaldos/apparko_*.sql.gz; do
    [ -e "$viejo" ] || continue
    if [[ "$(basename "$viejo")" < "apparko_${corte}" ]]; then
        rm -f "$viejo"
    fi
done

echo "==> respaldo en s3://${BUCKET}/mysql/${ARCHIVO}"
