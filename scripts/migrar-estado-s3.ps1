# Mueve el estado de Terraform a S3, cifrado y con lockfile.
#
# Por que: hoy el estado es local, en aws/terraform.tfstate, dentro de
# OneDrive. Ese archivo guarda la clave de la base, las llaves de AWS del
# despliegue y las del respaldo, en claro, y se sincroniza a la nube. El
# terraform.tfvars (con clave_base) y el terraform.tfstate.backup son dos
# copias mas de lo mismo.
#
# Que hace:
#   1. revisa que haya sesion de AWS;
#   2. crea el bucket del estado (SSE, sin acceso publico, con versiones);
#   3. habilita el bloque backend "s3" de versions.tf (hoy commented);
#   4. corre terraform init -migrate-state;
#   5. comprueba que el estado remoto serve los mismos recursos.
#
# Como se corre (en Windows, que es donde esta terraform):
#
#   pwsh -File aws\scripts\migrar-estado-s3.ps1
#
# Que NO hace: borrar las copias locales. Al final se dicen los comandos
# exactos, pero borrar el estado y el tfvars es decision de quien lo pide.

$ErrorActionPreference = 'Stop'

$raiz = Split-Path -Parent $PSScriptRoot
Set-Location $raiz

$bucket = 'apparko-terraform-estado'
$key    = 'apparko/consola/terraform.tfstate'
$region = 'us-east-1'

Write-Host '==> 1. credenciales de AWS'
aws sts get-caller-identity | Out-Null
Write-Host '    sesion valida'

Write-Host "==> 2. bucket del estado ($bucket en $region)"
$existe = $true
try { aws s3api head-bucket --bucket $bucket 2>$null | Out-Null } catch { $existe = $false }
if ($existe) {
    Write-Host '    ya existe'
} else {
    aws s3api create-bucket --bucket $bucket --region $region | Out-Null
    Write-Host '    creado'
}

# El bucket guarda secretos: sin acceso publico, con versiones para poder
# volver atras, y cifrado con la llave que administra AWS (SSE-S3).
aws s3api put-public-access-block --bucket $bucket --public-access-block-configuration `
    'BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true' | Out-Null
aws s3api put-bucket-versioning --bucket $bucket --versioning-configuration 'Status=Enabled' | Out-Null
aws s3api put-bucket-encryption --bucket $bucket --server-side-encryption-configuration `
    'Rules=[{ApplyServerSideEncryptionByDefault={SSEAlgorithm=AES256}}]' | Out-Null
Write-Host '    acceso publico bloqueado, versiones y cifrado activados'

Write-Host '==> 3. backend en versions.tf'
$respaldo = "versions.tf.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
Copy-Item versions.tf $respaldo

$lineas = Get-Content versions.tf
$nuevas = @()
$dentro = $false
foreach ($l in $lineas) {
    if ($l -match '^\s*#\s*backend\s+"s3"\s*\{') {
        $dentro = $true
        $nuevas += '  backend "s3" {'
        continue
    }
    if ($dentro -and $l -match '^\s*#\s*\}') {
        $dentro = $false
        $nuevas += '  }'
        continue
    }
    if ($dentro -and $l -match '^\s*#\s*(bucket|key|region|use_lockfile|encrypt)\s*=') {
        $nuevas += '  ' + ($l -replace '^\s*#\s*', '')
        continue
    }
    $nuevas += $l
}
Set-Content versions.tf -Value $nuevas -Encoding utf8
Write-Host "    backend habilitado (respaldo del archivo: $respaldo)"

Write-Host '==> 4. migracion del estado a S3'
terraform init -migrate-state -input=false

Write-Host '==> 5. verificacion'
$recursos = (terraform state list | Measure-Object).Count
Write-Host "    recursos en el estado: $recursos"
if ($recursos -lt 10) {
    throw "El estado remoto trae solo $recursos recursos: no se sigue."
}
aws s3api head-object --bucket $bucket --key $key | Out-Null
Write-Host "    el estado esta en S3: s3://$bucket/$key"

Write-Host ''
Write-Host '==> 6. quedan las copias locales con los secretos'
Write-Host "    $raiz\terraform.tfstate"
Write-Host "    $raiz\terraform.tfstate.backup"
Write-Host "    $raiz\terraform.tfvars        (trae clave_base)"
Write-Host ''
Write-Host '    Cuando confirmes que un plan se ve igual que antes, borralas:'
Write-Host "        Remove-Item `"$raiz\terraform.tfstate`",`"$raiz\terraform.tfstate.backup`""
Write-Host '    Y de las variables: saca clave_base del tfvars y pásala por'
Write-Host '    variable de ambiente, para que no quede escrita en ningún archivo:'
Write-Host '        $env:TF_VAR_clave_base = (la clave de la base)'
Write-Host ''
Write-Host '    Mientras el estado local siga ahí, sigue siendo la copia que'
Write-Host '    OneDrive sincroniza. El despliegue lee el estado: si ya lo'
Write-Host '    moviste, el envoltorio lo baja de S3 solo.'
