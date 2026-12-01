#!/usr/bin/env bash
# ==========================================================================
# Apparko · publica la app del conductor en web (la de S3 + CloudFront)
#
#   bash aws/scripts/publicar-web-conductor.sh <carpeta-web>
#
# Que hace:
#   1. Sube la carpeta web al prefijo driver/ del bucket estatico.
#   2. Invalida la cache de CloudFront para /driver/*.
#   3. Comprueba que la pagina responde.
#
# La carpeta web sale de la CI: el artefacto "app-conductor" trae
# apps/driver/build/web. La CI la compila con --base-href=/driver/ y
# --no-web-resources-cdn, que es lo que necesita el CSP de la distribucion.
#
# Los parametros salen de las variables de entorno, o de `terraform output`:
#   AWS_PROFILE      el perfil de AWS (aws-proyecto por defecto)
#   BUCKET_ESTATICO  el bucket (terraform output -raw bucket_estatico)
#   DISTRIBUCION     la distribucion (terraform output -raw url_estatica)
#   AWS_REGION       la region (us-east-2 por defecto)
#
# Ojo: el bucket tiene Object Lock GOVERNANCE y versionado. Un --delete deja
# delete markers y las versiones viejas siguen ocupando espacio. Por eso este
# script sube sin borrar: el prefijo driver/ se limpia aparte, a mano.
# ==========================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$SCRIPT_DIR/../.." && pwd)"

WEB="${1:-}"
AWS_PROFILE="${AWS_PROFILE:-aws-proyecto}"
AWS_REGION="${AWS_REGION:-us-east-2}"
BUCKET_ESTATICO="${BUCKET_ESTATICO:-apparko-dev-estatico}"

si_terraform() {
    if [ -z "${2:-}" ] && command -v terraform >/dev/null 2>&1 && [ -d "$RAIZ/aws/.terraform" ]; then
        (cd "$RAIZ/aws" && terraform output -raw "$1" 2>/dev/null) || true
    fi
}

BUCKET_ESTATICO="$(si_terraform bucket_estatico "$BUCKET_ESTATICO")"
DISTRIBUCION_ESTATICA="$(si_terraform url_estatica "")"

if [ -z "$WEB" ] || [ ! -d "$WEB" ]; then
    echo "Falta la carpeta web. Uso: bash aws/scripts/publicar-web-conductor.sh <carpeta-web>"
    echo "La carpeta sale de la CI (artefacto app-conductor, apps/driver/build/web)."
    exit 1
fi

if [ ! -f "$WEB/index.html" ]; then
    echo "La carpeta '$WEB' no tiene index.html: no parece el build de la app web."
    exit 1
fi

# --------------------------------------------------------------------------
# 1. La sesion de AWS
# --------------------------------------------------------------------------
if ! aws sts get-caller-identity --profile "$AWS_PROFILE" >/dev/null 2>&1; then
    echo "La sesion de AWS caduco. Corre 'aws login' y vuelve a intentarlo."
    exit 1
fi

echo "==> app del conductor en web · bucket s3://${BUCKET_ESTATICO}/driver/"

# --------------------------------------------------------------------------
# 2. Subir la web
# --------------------------------------------------------------------------
aws s3 sync "$WEB" "s3://${BUCKET_ESTATICO}/driver/" \
    --profile "$AWS_PROFILE" \
    --region "$AWS_REGION" \
    --exclude '.DS_Store' \
    --cache-control 'public,max-age=300' \
    --only-show-errors

echo "==> subida lista"

# --------------------------------------------------------------------------
# 3. Invalidar la cache de CloudFront
# --------------------------------------------------------------------------
if [ -n "${DISTRIBUCION_ESTATICA:-}" ]; then
    ID_DISTRIBUCION="$(aws cloudfront list-distributions \
        --profile "$AWS_PROFILE" \
        --query "DistributionList.Items[?DomainName=='${DISTRIBUCION_ESTATICA#https://}'].Id | [0]" \
        --output text)"

    if [ -n "$ID_DISTRIBUCION" ] && [ "$ID_DISTRIBUCION" != "None" ]; then
        echo "==> invalidando /driver/* en ${ID_DISTRIBUCION}"
        aws cloudfront create-invalidation \
            --profile "$AWS_PROFILE" \
            --distribution-id "$ID_DISTRIBUCION" \
            --paths '/driver/*' \
            --query 'Invalidation.Id' --output text
    else
        echo "Aviso: no se encontro la distribucion de ${DISTRIBUCION_ESTATICA}; el cambio se vera al expirar la cache."
    fi
fi

# --------------------------------------------------------------------------
# 4. Comprobar
# --------------------------------------------------------------------------
URL="https://${DISTRIBUCION_ESTATICA#https://}/driver/"
sleep 5
CODIGO="$(curl -s -o /dev/null -w '%{http_code}' "$URL" || echo 000)"

echo "==> ${URL} responde ${CODIGO}"
if [ "$CODIGO" != "200" ]; then
    echo "La pagina no responde 200 todavia: puede ser la invalidacion en curso. Espera un minuto y prueba de nuevo."
    exit 1
fi
