# ==========================================================================
# Apparko · la consola en AWS
#
# Esta carpeta es la infraestructura de la consola de administracion (M02),
# descrita en codigo. Se aplica con Terraform:
#
#   cd aws
#   cp terraform.tfvars.example terraform.tfvars   # y completalo
#   terraform init
#   terraform plan
#   terraform apply
#
# ==========================================================================
#
# 1. QUE SE LEVANTA
#
#   Internet
#     │
#   Route 53 (si hay dominio) ── consola.tudominio.cl ─┐
#                                                      │
#   CloudFront + WAF v2 ───────────────────────────────┤
#     │                                                │
#     ├── docs.tudominio.cl ──▶ S3 (la app del conductor  │
#     │                          en web)                 │
#     │                                                │
#     └── consola.tudominio.cl ──▶ origin.tudominio.cl │
#                                     │                │
#                              Lightsail Ubuntu 24.04 ◀┘
#                              (Docker: nginx + php-fpm + la app Laravel)
#                                     │
#                              Lightsail Managed Database
#                              MySQL 8.4 (respaldos de 7 dias)
#
#   Servicios de plataforma:
#     KMS (cifra el .env, los buckets y los respaldos)
#     CloudWatch (logs de la aplicacion y de los despliegues + tablero)
#     IAM (dos cuentas de menor privilegio: despliegue y respaldos)
#     S3 (bucket de respaldos con retencion de 365 dias)
#
# --------------------------------------------------------------------------
#
# 2. POR QUE ESTA ARQUITECTURA, Y NO LA DE LA PROPUESTA
#
# La propuesta (Parksur_Presupuesto_AWS.html, seccion "Sobre que corre")
# describe: VPC con 3 zonas, subnets publicas y privadas, NAT Gateway, ALB,
# ECS Fargate (API y workers), Lambda, SQS, RDS PostgreSQL + PostGIS,
# ElastiCache Redis, API Gateway, Cognito, Secrets Manager, ECR, CodeDeploy
# blue-green, GuardDuty, Security Hub, CloudTrail, Macie y AWS Backup.
#
# Esa arquitectura NO se puede desplegar en esta cuenta hoy. La cuenta
# 229251310507 pertenece a una organizacion de AWS con una politica de
# control de servicios (SCP) que deniega explicitamente esos servicios.
#
#   DENEGADO por SCP          LO QUE SE USA EN SU LUGAR
#   ------------------------  ---------------------------------------------
#   EC2 / VPC / subnets       Lightsail instance (Ubuntu 24.04, IP fija)
#   RDS                       Lightsail Managed Database (MySQL 8.4)
#   ECS / Fargate / ECR       Docker en la instancia (nginx + php-fpm)
#   Lambda                    El entrypoint y los comandos artisan
#   API Gateway               La app misma (rutas /consola/*)
#   Cognito                   La autenticacion de Laravel + doble factor
#   SQS / EventBridge         Laravel queues sobre la base de datos
#   Secrets Manager / SSM     El .env cifrado con KMS
#   CloudFormation            Terraform (la API de Lightsail y de S3)
#   CodeDeploy / CodeBuild    GitHub Actions + docker compose + rollback
#   GuardDuty / Security Hub  WAF v2 + IAM de menor privilegio + alarmas
#   CloudTrail / Config       Los logs de la aplicacion y del despliegue
#   Macie                     La politica del bucket + Object Lock
#   AWS Backup                Los respaldos de Lightsail + dumps a S3
#   SES                       MAIL_MAILER=log (cuando SES se habilite, SMTP)
#   X-Ray                     CloudWatch logs + el tablero de la consola
#   ElastiCache Redis         La cache de Laravel sobre la base de datos
#
# Lo que SI se puede usar, y se usa tal cual esta en la propuesta:
#   Route 53, CloudFront, AWS WAF v2, S3 (con versionado y Object Lock),
#   KMS, IAM, CloudWatch y ACM.
#
# Cuando la politica se relaje (o se use otra cuenta), esta carpeta se
# reemplaza por la arquitectura completa sin tocar la aplicacion: la app ya
# es 12-factor (configuracion por entorno, contenedor, migraciones aparte).
#
# --------------------------------------------------------------------------
#
# 3. QUE CUESTA
#
#   Lightsail small_3_0 (2 GB / 60 GB / 3 TB)        USD  12,00
#   Lightsail Managed DB micro_2_0 (MySQL 8.4)       USD  15,00
#   WAF v2 (1 ACL + 3 reglas + peticiones)           USD   6,00
#   Route 53 (zona)                                  USD   0,50
#   S3, CloudFront (free tier), ACM, KMS, CloudWatch USD   0-4
#                                                   -----------
#   Total del ambiente de desarrollo                 USD ~34 al mes
#
# El escenario "arranque" de la propuesta (0 a 10.000 usuarios, con la
# arquitectura completa) esta cotizado en USD 973 de infraestructura. Este
# ambiente es para desarrollar: es el 3,5 % de eso.
#
# --------------------------------------------------------------------------
#
# 4. LOS ARCHIVOS
#
#   versions.tf        Las versiones de Terraform y los proveedores
#   variables.tf       Los parametros (region, dominio, tamanos, secretos)
#   almacenamiento.tf  Los buckets de S3 y la llave de KMS
#   lightsail.tf       La instancia, la IP fija, el firewall y la base
#   cdn.tf             CloudFront, WAF v2, ACM y Route 53
#   iam.tf             Las cuentas de despliegue y de respaldos
#   observabilidad.tf  Los grupos de logs y el tablero
#   outputs.tf         Las direcciones y las credenciales que salen
#
#   scripts/desplegar.sh        Sube el codigo a la instancia y lo levanta
#   scripts/respaldar.sh        Vuelca la base y la sube al bucket
#   scripts/verificar.py        Comprueba que la consola responde como debe
#
# --------------------------------------------------------------------------
#
# 5. EL ORDEN DE UN DESPLIEGUE
#
#   0. Las credenciales de AWS. En este equipo esta el perfil aws-proyecto
#      (el de la cuenta 229251310507). Como usa `aws login` y Terraform no
#      sabe leer ese tipo de sesion, se pasan por variables de entorno:
#
#        aws configure export-credentials --profile aws-proyecto --format env
#        # y se exportan esas variables antes de correr terraform
#
#      En PowerShell:
#
#        $c = aws configure export-credentials --profile aws-proyecto --format env
#        foreach ($l in $c) { if ($l -match 'export (AWS_[A-Z_]+)=(.*)') { Set-Item "env:$($Matches[1])" $Matches[2] } }
#        terraform plan
#
#      (La sesion dura unas horas. Si vence, se vuelve a correr `aws login`.)
#
#   1. terraform apply                    (la infraestructura)
#   2. bash scripts/desplegar.sh          (el codigo, en la instancia)
#   3. python scripts/verificar.py URL    (que todo responde)
#
# La copia estatica de la consola se retiro: no hay nada que subir a S3. La
# consola se sirve con su backend, desde la distribucion de la consola.
#
# El despliegue de la aplicacion es azul/verde: se levanta la version nueva,
# se comprueba que responde /up, y si no, se vuelve a la imagen anterior en
# segundos (scripts/desplegar.sh --rollback).
#
# El despliegue tambien pasa el catalogo de roles del config a la base
# (php artisan apparko:roles:sincronizar): la consola no puede quedar mas
# restringida que la maqueta.
#
# --------------------------------------------------------------------------
#
# 5b. EL PUERTO 22 Y LA IP DEL EQUIPO
#
# El firewall de la instancia deja entrar por SSH solo desde las IP de
# `cidr_ssh` (en terraform.tfvars). La IP publica del equipo cambia cuando
# el ISP la rota: si el SSH deja de responder, la consola sigue viva (el
# puerto 80 va abierto al mundo) pero no se puede desplegar.
#
# Se revisa la IP actual y se agrega al listado:
#
#   curl -s https://api.ipify.org
#   # editar terraform.tfvars:  cidr_ssh = ["179.238.35.0/24", "148.227.115.77/32", "201.222.158.0/24"]
#   terraform plan -target=aws_lightsail_instance_public_ports.consola -out=tfplan
#   terraform apply tfplan
#
# El ISP rota la IP: el 21-nov-2026 cambio dos veces (.226 y .52) y el
# 23-nov-2026 cambio de bloque entero (179.238.35.x -> 201.222.158.x). Por
# eso esta abierto el /24 completo de cada bloque y no una IP suelta. Con la
# IP exacta, un despliegue se queda afuera a mitad de trabajo. Con varias IP
# se puede dejar la anterior: la regla del firewall acepta una lista. Con
# "0.0.0.0/0" el puerto 22 queda abierto al mundo (la llave SSH es lo unico
# que abre la puerta).
#
# El `-target` es a proposito: la regla de los puertos se reemplaza entera
# (los `port_info` son un conjunto), asi que un apply sin target tambien
# moveria la base y las distribuciones. Con el target solo cambia el
# firewall, y la consola no se cae.
#
# --------------------------------------------------------------------------
#
# 5c. LA LLAVE SSH ESTA EN WSL, NO EN WINDOWS
#
# En este equipo la llave no esta en C:\Users\claud\.ssh, sino en el WSL:
#
#   /root/.ssh/apparko_ed25519
#
# (es la misma llave publica que esta en var.llave_ssh_publica_v3, en
# lightsail.tf). Desde PowerShell el SSH de Windows no la encuentra, asi que
# el despliegue se corre desde WSL:
#
#   wsl.exe -u root -e bash -lc 'bash /mnt/c/ruta/al/deploy.sh'
#
# La llave se le pasa al script con SSH_KEY, y las variables que salen de
# Terraform (la IP, la base, las llaves del bucket de respaldos) se le pasan
# por el entorno.
#
# --------------------------------------------------------------------------
#
# 5d. EL PRIMER DESPLIEGUE CON DATOS (23-nov-2026)
#
# La consola con base de datos quedo desplegada y funcionando:
#
#   https://d2nz0zd8k4ega4.cloudfront.net
#
# Antes de subir el codigo se saco un volcado de la base y se subio al bucket
# de respaldos. El despliegue no toco los datos: solo corrio las migraciones
# pendientes (la del correo del comercio) y sincronizo el catalogo de roles.
#
# Al terminar quedo verificado:
#
#   /up y /login               200
#   verificador del proyecto   13 de 13
#   el motor en la nube        identico byte a byte al de aqui
#   el saldo que ve la consola el del libro mayor
#
# Si algo quedara a medias, scripts/desplegar.sh --rollback deja la imagen
# anterior en pie (la instancia guarda la etiqueta apparko-consola:anterior).
#
# --------------------------------------------------------------------------
#
#
# 6. LO QUE FALTA, Y POR QUE
#
#   - Los correos no se envian: SES esta denegado. La app los deja en log.
#   - No hay deteccion de amenazas (GuardDuty) ni inventario de cambios
#     (Config): la cuenta no los permite. El WAF y el IAM cubren parte.
#   - La alarma de CPU de la instancia se configura en la consola de
#     Lightsail (Instancia > Alarmas > CPU > 80 %): el proveedor de
#     Terraform no trae ese recurso.
#   - Los respaldos son los de Lightsail (7 dias) mas el volcado a S3. Para
#     la propuesta hay que sumar AWS Backup con retencion declarativa.
#   - La residencia de datos: us-east-2 (Ohio). La politica de la
#     organizacion (AdvancedModeRegionRestrictionSecurityControlPolicy) solo
#     deja esta region: us-east-1 y sa-east-1 responden con un deny de SCP.
#     La region de Santiago de AWS esta anunciada pero no operativa; cuando
#     exista y la SCP la permita, el cambio es la variable `region` y mover
#     la base (ver el plan de traslacion de la propuesta).
#
# --------------------------------------------------------------------------
#
# 7. DOS DETALLES QUE COSTARON ENCONTRAR (y quedan aqui para no repetirlos)
#
#   - CloudFront no acepta una IP como origen: sin dominio propio se usa un
#     nombre sslip.io que resuelve a la IP de la instancia (variable
#     `origen_dns`). Con dominio, es origin.tudominio.cl.
#   - Con OAC y el bucket cifrado con KMS, la politica de la llave NO puede
#     usar AWS:SourceArn (la cadena S3 -> KMS no lo cumple y devuelve 403).
#     Lo que funciona es condicionar por kms:ViaService = s3.<region>.amazonaws.com
#     y aws:SourceAccount = la cuenta. Ademas, un bucket con Object Lock
#     exige Content-MD5 (o x-amz-checksum-*) en cada PUT.
#
# --------------------------------------------------------------------------
#
# 7. EL HTTPS
#
#   Las dos direcciones de prueba ya sirven por HTTPS y con el redirect del
#   HTTP (301) al HTTPS:
#
#     consola:  https://d2nz0zd8k4ega4.cloudfront.net
#     estatica: https://ddu95off1hkg6.cloudfront.net   (la app del conductor)
#
#   Que es "HTTPS seguro" aqui:
#
#     - HSTS (Strict-Transport-Security: max-age=31536000; includeSubDomains):
#       el navegador se queda en HTTPS por un ano. Lo pone el servidor (la
#       consola) y CloudFront (la app del conductor).
#     - Content-Security-Policy: la consola va con un nonce (los scripts en
#       linea los pone el servidor y solo valen los de esa pagina); la app del
#       conductor va con 'unsafe-inline' porque son scripts de la maqueta.
#     - X-Content-Type-Options, X-Frame-Options, Referrer-Policy y
#       Permissions-Policy.
#     - Las cookies de sesion son "secure" y "httponly".
#
#   Lo que NO se puede subir sin dominio propio: el minimo de TLS. Con el
#   certificado de CloudFront (las direcciones dxxx.cloudfront.net) la API
#   deja el minimo en TLSv1 y no lo acepta cambiado; con dominio y su
#   certificado de ACM, el terraform lo deja en TLSv1.2_2021.
#
#   Un detalle que costo encontrar: CloudFront no deja reenviar
#   X-Forwarded-Proto al origen (ni por la politica administrada ni en una
#   propia: la API lo rechaza). Por eso hay una funcion de CloudFront que
#   pone la cabecera X-Apparko-Proto, y el servidor la entiende (ademas de
#   marcar la peticion como segura, para que las direcciones que arma con
#   route() salgan por https y no como contenido mixto).
#
#   Otro detalle, mas caro: CloudFront solo deja pasar al origen las
#   cabeceras que nombra la politica de origen. Con una lista (que es lo que
#   se hizo al principio), la API se rompia en silencio: `Authorization` y
#   `Idempotency-Key` no llegaban, y las apps no podian entrar ni cobrar. La
#   consola no lo delata, porque ella usa sesion. Por eso la politica ahora
#   deja pasar TODAS las cabeceras del visitante (`allViewer`), y el
#   verificador comprueba que el token y la clave de idempotencia llegan.
#
# --------------------------------------------------------------------------
#
# 8. LAS APIS (Fases A+B+C)
#
#   La API va dentro del mismo contenedor Laravel, en /api/v1. No hay API
#   Gateway ni Cognito: la SCP de la organizacion los deniega.
#
#   Base publica: https://d2nz0zd8k4ega4.cloudfront.net/api/v1
#   Contrato:     laravel/apparko-consola/docs/openapi.json
#
#   Autenticacion: Authorization: Bearer <token>
#   Emitir un token en la instancia:
#     docker compose -f docker-compose.prod.yml exec -T app \
#       php artisan apparko:api:token --tipo=conductor --sujeto=C-001
#
#   Que alimenta:
#     P01  /auth/registro, /auth/login, /auth/me, /auth/refresh,
#          /auth/mfa/verificar, /auth/equipo
#     P02  /monedero, /monedero/movimientos, /saldo-disponible,
#          /recargas, /devoluciones
#     P03  /zonas, /zonas/{id}, /zonas/{id}/ocupacion,
#          /estadias, /estadias/activa, /estadias/{id}/extender, /cerrar
#     P04  /recintos/qr-entrada, /qr-salida, /freeflow/consentimiento,
#          /recintos/membresias
#     P05  /deudas, /deudas/pagar
#     P11  /comercios/movimientos, /comercios/cobrar, /comercios/recargar
#
#   Reglas criticas:
#     - El saldo se lee del libro mayor (movimientos), nunca de un campo.
#       La consola tambien mueve la plata por el libro: el campo `saldo` es
#       solo el espejo que ve la pantalla. Para dejar el libro de acuerdo
#       con el saldo de cada cuenta (por ejemplo, despues de una operacion
#       anterior al arreglo):
#         docker compose -f docker-compose.prod.yml exec -T app \
#           php artisan apparko:ledger:reconciliar
#     - Las operaciones de dinero exigen Idempotency-Key: al reintentar se
#       devuelve la respuesta original sin mover la plata dos veces.
#     - Un uuid_local evita duplicar estadias hechas sin conexion.
#     - Los avisos (10/60/120/180 min) y el DTE salen por evento_outboxes;
#       se drenan con `php artisan apparko:outbox` (el scheduler lo llama).
#     - Las pasarelas y BALINO son adaptadores sandbox: se cambia la clase
#       en App\Integraciones\Fabrica cuando haya credenciales reales.
#
#   Los datos que escribe la API aparecen en la consola: comparte las tablas
#   recargas, ventas, beneficios, zonas y auditorias de la maqueta.
#
#   Pruebas: 157 tests, 646 asserts (la consola y la API).
