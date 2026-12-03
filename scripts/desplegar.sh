#!/usr/bin/env bash
# ==========================================================================
# Apparko · sube la consola a la instancia de AWS y la levanta
#
#   bash aws/scripts/desplegar.sh              el despliegue normal
#   bash aws/scripts/desplegar.sh --rollback   vuelve a la version anterior
#
# Que hace:
#   1. Lleva el codigo a la instancia (por tar sobre ssh: no hace falta rsync).
#   2. Arma la imagen con Docker, dentro de la instancia.
#   3. Levanta la consola y espera a que responda /up.
#   4. Si no responde, vuelve a la imagen anterior (rollback automatico).
#
# Los parametros salen de las variables de entorno, o de `terraform output`:
#   AWS_IP           la IP de la instancia (o: terraform output -raw ip_fija)
#   SSH_USER         ubuntu por defecto
#   SSH_KEY          la llave privada SSH
#   APPARKO_DIR      /opt/apparko por defecto
# ==========================================================================

set -euo pipefail

# --------------------------------------------------------------------------
# 0. Los parametros
# --------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$SCRIPT_DIR/../.." && pwd)"
PROYECTO="$RAIZ/laravel/apparko-consola"

SSH_USER="${SSH_USER:-ubuntu}"
SSH_KEY="${SSH_KEY:-}"
APPARKO_DIR="${APPARKO_DIR:-/opt/apparko}"
PUERTO_SALUD="${PUERTO_SALUD:-80}"

si_terraform() {
    # Los datos de la infraestructura salen del estado de Terraform. No
    # dependen de la IP: con AWS_IP puesto (una instancia que no es la del
    # estado) tambien los necesita, asi que no se condiciona a eso.
    if command -v terraform >/dev/null 2>&1 && [ -d "$RAIZ/aws/.terraform" ]; then
        (cd "$RAIZ/aws" && terraform output -raw "$1" 2>/dev/null) || true
    fi
}

AWS_IP="${AWS_IP:-$(si_terraform ip_fija)}"

if [ -z "${AWS_IP:-}" ]; then
    echo "Falta la IP de la instancia. Exporta AWS_IP o corre esto desde la carpeta aws/ con terraform ya aplicado."
    exit 1
fi

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
if [ -n "$SSH_KEY" ]; then
    SSH_OPTS+=(-i "$SSH_KEY")
fi

SSHD="ssh ${SSH_OPTS[*]} ${SSH_USER}@${AWS_IP}"
ROLLBACK="${1:-}"

echo "==> consola de Apparko · despliegue en ${SSH_USER}@${AWS_IP}"

# --------------------------------------------------------------------------
# 1. El codigo, a la instancia. tar por ssh: no depende de rsync.
# --------------------------------------------------------------------------

echo "==> llevando el codigo"
(cd "$PROYECTO" && tar \
    --exclude=vendor \
    --exclude=node_modules \
    --exclude=.git \
    --exclude=storage \
    --exclude=public/estatico \
    --exclude=database/database.sqlite \
    --exclude='.env*' \
    -czf - .) | $SSHD "mkdir -p ${APPARKO_DIR} && tar -xzf - -C ${APPARKO_DIR}"

# --------------------------------------------------------------------------
# 1b. El .env de produccion. No viaja en el tar: se arma aqui, con los datos
#     que salen de la infraestructura (o de las variables de entorno).
# --------------------------------------------------------------------------

if [ "${ESCRIBIR_ENV:-1}" = "1" ]; then
    echo "==> escribiendo el .env de la instancia"

    DB_HOST_EFECTIVO="${DB_HOST:-$(si_terraform base_endpoint)}"
    DB_PUERTO_EFECTIVO="${DB_PORT:-$(si_terraform base_puerto)}"
    DB_USUARIO_EFECTIVO="${DB_USERNAME:-$(si_terraform base_usuario)}"
    DB_CLAVE_EFECTIVA="${DB_PASSWORD:-$(si_terraform base_clave)}"
    URL_EFECTIVA="${APP_URL:-$(si_terraform url_consola)}"
    RESPALDO_ID="${AWS_ACCESS_KEY_ID:-$(si_terraform respaldo_access_key)}"
    RESPALDO_SECRET="${AWS_SECRET_ACCESS_KEY:-$(si_terraform respaldo_secret_key)}"

    # El correo: por defecto queda en el log (no sale nada). Cuando haya un
    # proveedor, se exportan estas variables y se vuelve a desplegar: asi la
    # clave del correo nunca queda escrita en el repo.
    #
    #   MAIL_MAILER=smtp APPARKO_CORREO_PROVEEDOR=smtp \
    #   MAIL_HOST=email-smtp.us-east-2.amazonaws.com MAIL_PORT=587 \
    #   MAIL_USERNAME=... MAIL_PASSWORD=... bash aws/scripts/desplegar.sh
    #
    # El proveedor de correo tambien se puede leer de la sesion de AWS: con
    # MAIL_MAILER=sesv2 (o ses) el correo sale por la API de SES con las
    # credenciales de la instancia y no hace falta usuario ni clave SMTP.
    MAIL_MAILER_EFECTIVO="${MAIL_MAILER:-log}"
    CORREO_PROVEEDOR_EFECTIVO="${APPARKO_CORREO_PROVEEDOR:-log}"
    MAIL_REMITENTE_EFECTIVO="${MAIL_FROM_ADDRESS:-no-responder@parksur.cl}"

    # ------------------------------------------------------------------------
    # La clave de la API.
    #
    # Sin ella, la API rechaza el ingreso por clave: no entra con una clave
    # que ya conoce todo el mundo. Y no puede cambiar sola, porque un
    # despliegue que la rote deja sin entrada a las apps ya instaladas.
    #
    #   1. si viene en el ambiente, manda esa;
    #   2. si no, se conserva la que ya esta en la instancia;
    #   3. si tampoco hay ninguna, se genera una al azar y se muestra.
    # ------------------------------------------------------------------------
    CLAVE_API_EFECTIVA="${APPARKO_API_CLAVE_DEV:-}"
    CLAVE_API_LEGADA_EFECTIVA="${APPARKO_API_CLAVE_DEV_LEGADO:-}"
    CLAVE_API_LEGADA_HASTA_EFECTIVA="${APPARKO_API_CLAVE_DEV_LEGADO_HASTA:-}"

    # Las pasarelas de prueba: apagadas salvo que se pidan.
    PAGOS_SANDBOX_EFECTIVA="${APPARKO_PAGOS_SANDBOX:-0}"

    if [ -z "$CLAVE_API_EFECTIVA" ]; then
        CLAVE_API_PREVIA="$($SSHD "grep -E '^APPARKO_API_CLAVE_DEV=' ${APPARKO_DIR}/.env 2>/dev/null | head -1 | cut -d= -f2-" 2>/dev/null || true)"
        CLAVE_API_EFECTIVA="$(printf '%s' "$CLAVE_API_PREVIA" | tr -d '\r\n')"
    fi

    if [ -z "$CLAVE_API_EFECTIVA" ]; then
        # Rotar la clave de la API sin querer deja a las apps instaladas sin
        # entrada: el ingreso falla y no se recupera sin rebuild. Por eso NO
        # se rota sola. Si de verdad se quiere, se pide a mano y con nombre.
        if [ "${ROTAR_CLAVE_API:-0}" != "1" ]; then
            echo "!! No hay clave de API en la instancia y no se va a generar una sola."
            echo "!! Generarla deja a las apps ya instaladas sin entrada al ingreso."
            echo "!! Para rotar a proposito:"
            echo "!!     ROTAR_CLAVE_API=1 bash aws/scripts/desplegar.sh"
            echo "!! O exporta APPARKO_API_CLAVE_DEV con la clave que ya conocen las apps."
            exit 1
        fi

        CLAVE_API_EFECTIVA="$(openssl rand -hex 32 2>/dev/null || (head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'))"
        echo "!! Se genero una clave de API nueva: queda en ${APPARKO_DIR}/.env."
        echo "!! Huella para compararla con las apps (no es el valor): $(printf '%s' "$CLAVE_API_EFECTIVA" | openssl dgst -sha256 | awk '{print $NF}' | cut -c1-12)"
        echo "!! El valor no se muestra. Copiala a las apps antes de que la usen."
    fi

    # Las lineas del correo que solo existen si hay algo que configurar.
    LINEAS_CORREO=""
    agregar_correo() {
        if [ -n "${2:-}" ]; then
            LINEAS_CORREO="${LINEAS_CORREO}${1}=${2}"$'\n'
        fi
    }
    agregar_correo MAIL_SCHEME "${MAIL_SCHEME:-}"
    agregar_correo MAIL_HOST "${MAIL_HOST:-}"
    agregar_correo MAIL_PORT "${MAIL_PORT:-}"
    agregar_correo MAIL_USERNAME "${MAIL_USERNAME:-}"
    agregar_correo MAIL_PASSWORD "${MAIL_PASSWORD:-}"

    # El contenido se arma aqui, con las variables ya resueltas, y viaja por
    # Los proxies de confianza: las IP por las que CloudFront le habla a la
    # instancia. Con "*" cualquiera puede mandar X-Forwarded-For y el
    # limitador por IP se evade (el balde se reinicia en cada intento); con la
    # lista real, Laravel ve la IP del visitante. La lista la refresca
    # scripts/actualizar-ip-cloudfront.py.
    PROXIES_CLOUDFRONT=""
    if [ -f "${RAIZ}/aws/cloudfront-ips.json" ]; then
        PROXIES_CLOUDFRONT="$(python3 -c "
import json, sys
with open(sys.argv[1], encoding='utf-8') as f:
    print(','.join(json.load(f)['ipv4']))
" "${RAIZ}/aws/cloudfront-ips.json" 2>/dev/null || true)"
    fi

    if [ -z "$PROXIES_CLOUDFRONT" ]; then
        echo "!! No se pudo leer la lista de IP de CloudFront: TRUSTED_PROXIES queda en '*'."
        echo "!! Con '*' el limitador por IP se evade mandando X-Forwarded-For."
        PROXIES_CLOUDFRONT="*"
    fi

    # el pipe: asi ningun caracter raro de la clave se rompe por el camino.
    CONTENIDO_ENV="$(cat <<FIN_DEL_ENV
APP_NAME=ParksurPlus
APP_ENV=production
APP_DEBUG=false
APP_URL=${URL_EFECTIVA}
APP_KEY=
APPARKO_DEMO=false
APP_LOCALE=es_CL
APP_TIMEZONE=America/Santiago
DB_CONNECTION=mysql
DB_HOST=${DB_HOST_EFECTIVO}
DB_PORT=${DB_PUERTO_EFECTIVO}
DB_DATABASE=apparko
DB_USERNAME=${DB_USUARIO_EFECTIVO}
DB_PASSWORD=${DB_CLAVE_EFECTIVA}
DB_TIMEZONE=America/Santiago
SESSION_DRIVER=database
SESSION_LIFETIME=120
SESSION_SECURE_COOKIE=true
SESSION_SAME_SITE=lax
CACHE_STORE=database
QUEUE_CONNECTION=database
MAIL_MAILER=${MAIL_MAILER_EFECTIVO}
MAIL_FROM_ADDRESS=${MAIL_REMITENTE_EFECTIVO}
APPARKO_CORREO_PROVEEDOR=${CORREO_PROVEEDOR_EFECTIVO}
APPARKO_API_CLAVE_DEV=${CLAVE_API_EFECTIVA}
APPARKO_API_CLAVE_DEV_LEGADO=${CLAVE_API_LEGADA_EFECTIVA}
APPARKO_API_CLAVE_DEV_LEGADO_HASTA=${CLAVE_API_LEGADA_HASTA_EFECTIVA}
# Las pasarelas de prueba. Apagadas por defecto: una pasarela que confirma
# sola es imprimir plata. En el ambiente de demostracion se prenden (1) para
# que el pago web de la demo quede confirmado en la base.
APPARKO_PAGOS_SANDBOX=${PAGOS_SANDBOX_EFECTIVA}
APPARKO_DEVOLUCIONES_RESTRICCION_DIAS=${APPARKO_DEVOLUCIONES_RESTRICCION_DIAS:-60}
${LINEAS_CORREO}TRUSTED_PROXIES=${PROXIES_CLOUDFRONT}
AWS_ACCESS_KEY_ID=${RESPALDO_ID}
AWS_SECRET_ACCESS_KEY=${RESPALDO_SECRET}
AWS_DEFAULT_REGION=${AWS_REGION:-us-east-2}
MIGRAR=${MIGRAR:-1}
SEMBRAR=0
CACHEAR=1
LOG_CHANNEL=stderr
LOG_LEVEL=info
FIN_DEL_ENV
)"

    printf '%s\n' "$CONTENIDO_ENV" | $SSHD "cat > ${APPARKO_DIR}/.env && chmod 600 ${APPARKO_DIR}/.env"
fi

# --------------------------------------------------------------------------
# 2. La imagen nueva
# --------------------------------------------------------------------------

if [ "$ROLLBACK" = "--rollback" ]; then
    echo "==> volviendo a la version anterior"
    $SSHD "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml up -d app"
else
    echo "==> armando la imagen (esto tarda la primera vez)"
    $SSHD "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml build app"

    # La imagen que estaba, guardada por si hay que volver.
    $SSHD "docker tag apparko-consola:app apparko-consola:anterior 2>/dev/null || true"

    echo "==> levantando la consola"
    # El rollback de un despliegue anterior puede quedar ocupando el puerto 80.
    $SSHD "docker rm -f apparko-rollback 2>/dev/null || true"
    $SSHD "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml up -d app"
fi

# --------------------------------------------------------------------------
# 3. La salud. Si la consola no responde, se vuelve atras.
# --------------------------------------------------------------------------

echo "==> esperando a que la consola responda"
saludable=no
for i in $(seq 1 30); do
    if $SSHD "curl -fsS http://localhost:${PUERTO_SALUD}/up >/dev/null 2>&1"; then
        saludable=si
        break
    fi
    sleep 2
done

if [ "$saludable" = "no" ]; then
    if [ "$ROLLBACK" = "--rollback" ]; then
        echo "!! ni siquiera la version anterior responde. Mira los logs:"
        echo "   ${SSHD} 'cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml logs --tail=50 app'"
        exit 1
    fi

    echo "!! la consola no responde. Volviendo a la version anterior..."
    $SSHD "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml down --remove-orphans || true"
    $SSHD "docker run -d --name apparko-rollback --restart unless-stopped -p 80:80 apparko-consola:anterior" || true
    exit 1
fi

echo "==> la consola responde en http://${AWS_IP}/up"

# --------------------------------------------------------------------------
# 3b. El catalogo de roles. La base guarda una copia del catalogo del
#     config: si esa copia se queda atrasada, la consola queda mas
#     restringida que la maqueta. Se pasa el catalogo a la tabla roles.
# --------------------------------------------------------------------------

echo "==> sincronizando el catalogo de roles"
$SSHD "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml exec -T app php artisan apparko:roles:sincronizar"

# Los parametros del motor de mantenimiento, con su vigencia. En produccion
# no se siembran los datos de prueba, asi que se cargan aqui.
echo "==> cargando los parametros del motor de mantenimiento"
$SSHD "cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml exec -T app php artisan apparko:mantencion:parametros"

echo "==> para ver los logs:"
echo "   ${SSHD} 'cd ${APPARKO_DIR} && docker compose -f docker-compose.prod.yml logs -f app'"
