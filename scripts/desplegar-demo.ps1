# ==========================================================================
# Apparko - despliega la demo de punta a punta
#
#   pwsh -File aws\scripts\desplegar-demo.ps1
#
# Que hace, en orden:
#   1. Revisa que esten las credenciales (sesion de AWS y llave SSH).
#   2. Sube el backend a la instancia y lo levanta (azul/verde: si la
#      version nueva no responde, vuelve a la anterior).
#   3. Compila las tres demos en web (si no estan compiladas) y las publica
#      en el bucket estatico.
#   4. Invalida la cache de CloudFront de /demo/*.
#   5. Comprueba que la API y las tres demos respondan.
#
# Los parametros salen de las variables de entorno (o de terraform):
#   AWS_IP          la IP de la instancia (18.223.85.33)
#   SSH_KEY         la llave privada SSH (id_ed25519)
#   SSH_USER        ubuntu por defecto
#   AWS_PROFILE     el perfil de AWS (aws-proyecto por defecto)
#   FLUTTER         el ejecutable de flutter
#   CLAVE_API       la clave de la API para las apps (apparko)
# ==========================================================================

param(
    [string]$AwsIp = $(if ($env:AWS_IP) { $env:AWS_IP } else { '18.223.85.33' }),
    [string]$SshKey = $(if ($env:SSH_KEY) { $env:SSH_KEY } else { "$env:USERPROFILE\.ssh\id_ed25519" }),
    [string]$SshUser = $(if ($env:SSH_USER) { $env:SSH_USER } else { 'ubuntu' }),
    [string]$AwsProfile = $(if ($env:AWS_PROFILE) { $env:AWS_PROFILE } else { 'aws-proyecto' }),
    [string]$ClaveApi = $(if ($env:CLAVE_API) { $env:CLAVE_API } else { 'apparko' }),
    [string]$Flutter = $(if ($env:FLUTTER) { $env:FLUTTER } else { 'C:\dev\flutter\bin\flutter.bat' })
)

$ErrorActionPreference = 'Stop'

$Raiz = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
$Apps = Join-Path $Raiz 'apps'
$Build = Join-Path $Raiz '.build-demos'

# El bash de Git: el de Windows es el de WSL y no ve las rutas de Windows.
$Bash = 'C:\Program Files\Git\bin\bash.exe'

function Escribir([string]$Texto, [string]$Color = 'Gris') {
    # La consola de Windows solo entiende los nombres en ingles.
    $colores = @{
        'Gris' = 'Gray'
        'Cian' = 'Cyan'
        'Verde' = 'Green'
        'Amarillo' = 'Yellow'
        'Rojo' = 'Red'
    }
    $real = if ($colores.ContainsKey($Color)) { $colores[$Color] } else { 'Gray' }
    Write-Host $Texto -ForegroundColor $real
}

Escribir '==> revisando las credenciales' 'Cian'

# 1. La sesion de AWS.
# El CLI escribe el error por stderr: sin esta pausa, PowerShell lo toma
# como error y corta el script antes de poder avisar.
$ErrorActionPreference = 'Continue'
aws sts get-caller-identity --profile $AwsProfile 2>$null | Out-Null
$sesionLista = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = 'Stop'

if (-not $sesionLista) {
    Escribir ''
    Escribir 'Falta la sesion de AWS. Corre esto en tu terminal:' 'Amarillo'
    Escribir '    aws login' 'Amarillo'
    Escribir ''
    Escribir 'Y despues vuelve a correr este comando.' 'Amarillo'
    exit 1
}

# 2. La llave SSH.
if (-not (Test-Path $SshKey)) {
    Escribir ''
    Escribir "No esta la llave SSH en $SshKey." 'Amarillo'
    Escribir 'Es el id_ed25519 que se genero para esta instancia (la privada nunca' 'Amarillo'
    Escribir 'va en el repositorio). Ponla en esa ruta o exporta SSH_KEY con la ruta.' 'Amarillo'
    exit 1
}

# 3. El bash de Git.
if (-not (Test-Path $Bash)) {
    Escribir "No esta el bash de Git en $Bash." 'Amarillo'
    exit 1
}

Escribir "    sesion de AWS: lista" 'Verde'
Escribir "    llave SSH:    $SshKey" 'Verde'

# --------------------------------------------------------------------------
# El backend
# --------------------------------------------------------------------------
Escribir ''
Escribir '==> el backend' 'Cian'

$env:AWS_IP = $AwsIp
$env:SSH_KEY = $SshKey
$env:SSH_USER = $SshUser
$env:AWS_PROFILE = $AwsProfile
$env:APPARKO_API_CLAVE_DEV = $ClaveApi

& $Bash -lc "cd '$(($Raiz -replace '\\','/'))' && bash aws/scripts/desplegar.sh"
if ($LASTEXITCODE -ne 0) {
    Escribir 'El backend no se pudo desplegar.' 'Rojo'
    exit 1
}

# --------------------------------------------------------------------------
# Las tres demos
# --------------------------------------------------------------------------
Escribir ''
Escribir '==> las demos' 'Cian'

# Se compilan si no estan: el build tarda, pero asi no hay que acordarse.
$hayBuild = (Test-Path (Join-Path $Build 'conductor\index.html')) -and
    (Test-Path (Join-Path $Build 'pago\index.html')) -and
    (Test-Path (Join-Path $Build 'fiscal\index.html'))

if (-not $hayBuild) {
    Escribir '    compilando las tres demos (tarda unos minutos)...' 'Amarillo'
    $env:FLUTTER = $Flutter
    & $Bash -lc "cd '$(($Raiz -replace '\\','/'))' && bash aws/scripts/compilar-y-publicar-demos.sh"
} else {
    & $Bash -lc "cd '$(($Raiz -replace '\\','/'))' && bash aws/scripts/publicar-demos.sh '$($Build -replace '\\','/')'"
}

if ($LASTEXITCODE -ne 0) {
    Escribir 'Las demos no se pudieron publicar.' 'Rojo'
    exit 1
}

# --------------------------------------------------------------------------
# La comprobacion
# --------------------------------------------------------------------------
Escribir ''
Escribir '==> comprobando' 'Cian'

$Api = 'https://d2nz0zd8k4ega4.cloudfront.net/api/v1'
$Hub = 'https://ddu95off1hkg6.cloudfront.net/demo'

try {
    $cuerpo = @{ tipo = 'conductor'; cuenta = 'C-001'; clave = $ClaveApi } | ConvertTo-Json
    $ingreso = Invoke-RestMethod -Uri "$Api/auth/login" -Method Post -Body $cuerpo -ContentType 'application/json' -TimeoutSec 30
    $token = $ingreso.data.access_token
    $cabeceras = @{ Authorization = "Bearer $token" }

    # La ruta nueva: si existe, el backend desplegado es el nuevo.
    try {
        Invoke-RestMethod -Uri "$Api/patentes" -Method Post -Body (@{ patente = 'ZZ-PROBA-99' } | ConvertTo-Json) -ContentType 'application/json' -Headers $cabeceras -TimeoutSec 30 *> $null
        Escribir '    la API tiene las rutas nuevas' 'Verde'
    } catch {
        Escribir '    la API responde, pero sin las rutas nuevas' 'Amarillo'
    }

    $deudas = Invoke-RestMethod -Uri "$Api/deudas" -Headers $cabeceras -TimeoutSec 30
    Escribir "    la API responde ($($deudas.data.deudas.Count) deudas del conductor)" 'Verde'
} catch {
    Escribir "    la API no responde: $($_.Exception.Message)" 'Rojo'
}

foreach ($demo in @('conductor', 'pago', 'fiscal')) {
    $url = "$Hub/$demo/"
    try {
        $codigo = (Invoke-WebRequest -Uri $url -TimeoutSec 30 -UseBasicParsing).StatusCode
        Escribir "    $url -> $codigo" 'Verde'
    } catch {
        Escribir "    $url -> error" 'Rojo'
    }
}

Escribir ''
Escribir '==> la demo quedo publicada.' 'Verde'
