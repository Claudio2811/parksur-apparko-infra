#!/usr/bin/env bash
# ==========================================================================
# Apparko · sube la version estatica de la consola a S3
#
#   bash aws/scripts/subir-estatico.sh
#
# La version estatica es la que no necesita PHP: se genera con
# `php artisan apparko:estatico` y se sirve desde CloudFront, igual que hoy
# esta en el Worker de Cloudflare.
#
# Si en el equipo no hay PHP, el comando se corre dentro del contenedor de
# la instancia y el resultado se baja por ssh.
#
#   BUCKET          el bucket (o: terraform output -raw bucket_estatico)
#   AWS_IP          la instancia, si hay que generar ahi (opcional)
# ==========================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$SCRIPT_DIR/../.." && pwd)"
PROYECTO="$RAIZ/laravel/apparko-consola"
ESTATICO="$PROYECTO/public/estatico"

SSH_USER="${SSH_USER:-ubuntu}"
SSH_KEY="${SSH_KEY:-}"
APPARKO_DIR="${APPARKO_DIR:-/opt/apparko}"

if [ -z "${BUCKET:-}" ] && command -v terraform >/dev/null 2>&1 && [ -d "$RAIZ/aws/.terraform" ]; then
    BUCKET="$(cd "$RAIZ/aws" && terraform output -raw bucket_estatico 2>/dev/null || true)"
fi

if [ -z "${BUCKET:-}" ]; then
    echo "Falta el bucket. Exporta BUCKET o corre esto desde la carpeta aws/ con terraform ya aplicado."
    exit 1
fi

# --------------------------------------------------------------------------
# 1. Generar la version estatica
# --------------------------------------------------------------------------

if command -v php >/dev/null 2>&1; then
    echo "==> generando la version estatica (php local)"
    (cd "$PROYECTO" && php artisan apparko:estatico)
else
    if [ -z "${AWS_IP:-}" ]; then
        echo "No hay php en este equipo y no se dijo la instancia (AWS_IP)."
        exit 1
    fi

    echo "==> generando la version estatica (en la instancia)"
    SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
    if [ -n "$SSH_KEY" ]; then
        SSH_OPTS+=(-i "$SSH_KEY")
    fi

    ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" \
        "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml exec -T app php artisan apparko:estatico"

    echo "==> bajandola"
    rm -rf "$ESTATICO"
    mkdir -p "$ESTATICO"
    ssh "${SSH_OPTS[@]}" "${SSH_USER}@${AWS_IP}" \
        "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml exec -T app tar -cf - -C /var/www/html/public estatico" \
        | tar -xf - -C "$PROYECTO/public"
fi

if [ ! -d "$ESTATICO" ]; then
    echo "No se genero la version estatica."
    exit 1
fi

# --------------------------------------------------------------------------
# 2. Subirla
# --------------------------------------------------------------------------

echo "==> subiendo a s3://${BUCKET}"
aws s3 sync "$ESTATICO" "s3://${BUCKET}" \
    --delete \
    --only-show-errors \
    --cache-control "public, max-age=300"

# Los archivos del motor cambian con el ?v=: se pueden cachear un año.
aws s3 sync "$PROYECTO/public/js" "s3://${BUCKET}/js" \
    --only-show-errors \
    --cache-control "public, max-age=31536000, immutable" || true

echo "==> listo. La version estatica queda en la distribucion de CloudFront."
