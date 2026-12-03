#!/usr/bin/env bash
# ==========================================================================
# Apparko - publica las tres demos en web (S3 + CloudFront)
#
#   bash aws/scripts/publicar-demos.sh <carpeta-build>
#
# Que hace:
#   1. Sube las tres demos al prefijo demo/ del bucket estatico:
#      demo/conductor/, demo/pago/ y demo/fiscal/.
#   2. Invalida la cache de CloudFront para /demo/*.
#   3. Comprueba que las tres paginas responden.
#
# La carpeta de build sale de los tres `flutter build web`: cada app se
# compila con su --base-href (por ejemplo /demo/conductor/) y con
# --no-web-resources-cdn, que es lo que necesita el CSP de la distribucion.
#
# Los parametros salen de las variables de entorno, o de `terraform output`:
#   AWS_PROFILE      el perfil de AWS
#   BUCKET_ESTATICO  el bucket (terraform output -raw bucket_estatico)
#   DISTRIBUCION     la distribucion (terraform output -raw url_estatica)
#   AWS_REGION       la region (us-east-2 por defecto)
#
# Ojo: el bucket tiene Object Lock GOVERNANCE y versionado. Un --delete deja
# delete markers y las versiones viejas siguen ocupando espacio. Por eso este
# script sube sin borrar.
# ==========================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$SCRIPT_DIR/../.." && pwd)"

BUILD="${1:-}"
AWS_PROFILE="${AWS_PROFILE:-aws-proyecto}"
AWS_REGION="${AWS_REGION:-us-east-2}"
BUCKET_ESTATICO="${BUCKET_ESTATICO:-apparko-dev-estatico}"
DISTRIBUCION_ESTATICA="${DISTRIBUCION_ESTATICA:-}"

si_terraform() {
    if [ -z "${2:-}" ] && command -d terraform >/dev/null 2>&1 && [ -d "$RAIZ/aws/.terraform" ]; then
        (cd "$RAIZ/aws" && terraform output -raw "$1" 2>/dev/null) || true
    fi
}

BUCKET_ESTATICO="${BUCKET_ESTATICO:-$(si_terraform bucket_estatico)}"
DISTRIBUCION_ESTATICA="${DISTRIBUCION_ESTATICA:-$(si_terraform url_estatica)}"

# El estado de terraform lo da como URL y el script lo necesita como
# dominio: se deja el dominio pelado.
DISTRIBUCION_ESTATICA="${DISTRIBUCION_ESTATICA#https://}"
DISTRIBUCION_ESTATICA="${DISTRIBUCION_ESTATICA#http://}"
DISTRIBUCION_ESTATICA="${DISTRIBUCION_ESTATICA%/}"

if [ -z "$BUILD" ] || [ ! -d "$BUILD" ]; then
    echo "Falta la carpeta de build. Uso: bash aws/scripts/publicar-demos.sh <carpeta-build>"
    echo "La carpeta debe traer conductor/, pago/ y fiscal/ con su index.html."
    exit 1
fi

# Las tres demos y la carpeta de cada una.
DEMOS=("conductor" "pago" "fiscal")

for demo in "${DEMOS[@]}"; do
    if [ ! -f "$BUILD/$demo/index.html" ]; then
        echo "La demo '$demo' no esta en '$BUILD': falta index.html."
        exit 1
    fi
done

# --------------------------------------------------------------------------
# 1. La sesion de AWS
# --------------------------------------------------------------------------
if ! aws sts get-caller-identity --profile "$AWS_PROFILE" >/dev/null 2>&1; then
    echo "La sesion de AWS caduco. Corre 'aws login' y vuelve a intentarlo."
    exit 1
fi

echo "==> las tres demos - bucket s3://${BUCKET_ESTATICO}/demo/"

# --------------------------------------------------------------------------
# 2. Subir cada demo
# --------------------------------------------------------------------------
for demo in "${DEMOS[@]}"; do
    echo "    subiendo demo/${demo}/"
    aws s3 sync "$BUILD/$demo" "s3://${BUCKET_ESTATICO}/demo/${demo}/" \
        --profile "$AWS_PROFILE" \
        --region "$AWS_REGION" \
        --exclude '.DS_Store' \
        --cache-control 'public,max-age=300' \
        --exclude '*.map'
done

# --------------------------------------------------------------------------
# 3. Invalidar la cache de CloudFront
# --------------------------------------------------------------------------
if [ -n "$DISTRIBUCION_ESTATICA" ]; then
    DISTRIBUCION_ID="$(aws cloudfront list-distributions \
        --profile "$AWS_PROFILE" \
        --query "DistributionList.Items[?DomainName=='${DISTRIBUCION_ESTATICA}'].Id | [0]" \
        --output text 2>/dev/null || echo "")"

    if [ -n "$DISTRIBUCION_ID" ] && [ "$DISTRIBUCION_ID" != "None" ]; then
        echo "==> invalidando /demo/* en CloudFront"
        aws cloudfront create-invalidation \
            --profile "$AWS_PROFILE" \
            --distribution-id "$DISTRIBUCION_ID" \
            --paths '/demo/*' \
            --query 'Invalidation.Id' \
            --output text
    else
        echo "    aviso: no se encontro la distribucion para ${DISTRIBUCION_ESTATICA}."
    fi
fi

# --------------------------------------------------------------------------
# 4. Comprobar que las tres responden
# --------------------------------------------------------------------------
if [ -n "$DISTRIBUCION_ESTATICA" ]; then
    for demo in "${DEMOS[@]}"; do
        URL="https://${DISTRIBUCION_ESTATICA}/demo/${demo}/"
        CODIGO="$(curl -s -o /dev/null -w '%{http_code}' "$URL" || echo 000)"
        echo "    ${URL} -> ${CODIGO}"
    done
fi

echo "==> las tres demos quedaron publicadas."
