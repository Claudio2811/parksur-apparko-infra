#!/usr/bin/env bash
# ==========================================================================
# Apparko - compila las tres demos en web y las publica
#
#   bash aws/scripts/compilar-y-publicar-demos.sh
#
# Que hace:
#   1. Compila las tres apps en web, cada una con su base-href:
#        demo/conductor/  demo/pago/  demo/fiscal/
#   2. Las sube al bucket estatico y invalida /demo/* en CloudFront.
#   3. Comprueba que las tres responden.
#
# Las tres apps se compilan en modo REAL (no demo): la demo habla con la
# API de verdad, que es lo que la hace util.
#
# Los parametros salen de las variables de entorno, o de `terraform output`:
#   AWS_PROFILE      el perfil de AWS
#   BUCKET_ESTATICO  el bucket
#   DISTRIBUCION     la distribucion
#   AWS_REGION       la region (us-east-2 por defecto)
#   FLUTTER          el ejecutable de flutter
#   CLAVE_API        la clave de la API para las apps que la piden
# ==========================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$SCRIPT_DIR/../.." && pwd)"
APPS="$RAIZ/apps"

FLUTTER="${FLUTTER:-flutter}"
CLAVE_API="${CLAVE_API:-apparko}"
BUILD="${BUILD:-$RAIZ/.build-demos}"

echo "==> las tres demos"
echo "    apps:   $APPS"
echo "    build:  $BUILD"

# --------------------------------------------------------------------------
# 1. Compilar cada app
# --------------------------------------------------------------------------
compilar() {
    local app="$1"
    local destino="$2"

    echo "==> compilando $app"

    rm -rf "$BUILD/$destino"

    (cd "$APPS/$app" && "$FLUTTER" build web \
        --release \
        --base-href="/demo/$destino/" \
        --no-web-resources-cdn \
        --dart-define="PARKSUR_CLAVE_API=$CLAVE_API")

    mkdir -p "$BUILD/$destino"
    cp -r "$APPS/$app/build/web/." "$BUILD/$destino/"
}

mkdir -p "$BUILD"
compilar "driver" "conductor"
compilar "pago_web" "pago"
compilar "fiscalizador" "fiscal"

# --------------------------------------------------------------------------
# 2. Publicar
# --------------------------------------------------------------------------
bash "$SCRIPT_DIR/publicar-demos.sh" "$BUILD"
