# ==========================================================================
# Apparko · las maquetas web de la demo
#
# Esta rama (`maquetas-demo`) tiene SOLO el proyecto de las maquetas web de
# la demo: el hub y las dos maquetas. No tiene Terraform ni scripts de
# infraestructura: eso vive en la rama `main` de este mismo repositorio.
#
# Las tres ramas no comparten historial: esta es una rama independiente, con
# un solo commit, para que el proyecto de las maquetas se pueda leer, clonar
# y publicar por separado.
#
# ==========================================================================
#
# 1. QUE HAY ACA
#
#   index.html                    El hub: la portada con las puertas de la
#                                 demo (conductor, pago, comercio, verificador
#                                 y consola).
#   conductor/                    La maqueta del conductor
#     index.html                    la pagina
#     app.js                        la logica
#     estilos.css                   los estilos
#     config.ejemplo.js             la plantilla del config.js
#   verificador/                  La maqueta del verificador / fiscalizador
#     index.html                    la pagina
#     app.js                        la logica
#     estilos.css                   los estilos
#     config.ejemplo.js             la plantilla del config.js
#     apk/index.html                la pagina de descarga del APK
#     parksur-verificador-demo.apk  el APK de la demo (10 MB)
#
# Las maquetas son HTML, CSS y JavaScript planos: no hay build ni dependencias.
# Se abren en el navegador tal cual, sin compilar nada.
#
# --------------------------------------------------------------------------
#
# 2. COMO SE PUBLICA
#
# La publicacion la hacen los scripts de la rama `main`, que sacan las
# maquetas de aqui con `git archive`:
#
#   bash scripts/publicar-conductor.sh      -> demo/conductor-maqueta/
#   bash scripts/publicar-verificador.sh    -> demo/verificador/
#   bash scripts/publicar-hub-demo.sh       -> la raiz del bucket (el hub)
#
# Cada uno sube a S3, invalida la cache de CloudFront y comprueba que la
# pagina responde. La rama se puede cambiar con la variable de entorno
# `RAMA_MAQUETAS` (por defecto `maquetas-demo`).
#
# Para probar una maqueta en local, copiala como config.js:
#
#   cp conductor/config.ejemplo.js conductor/config.js
#
# --------------------------------------------------------------------------
#
# 3. POR QUE `config.js` NO ESTA EN EL REPOSITORIO
#
# El `config.js` lleva las claves con las que entra la demo, y se arma en el
# momento de publicar con lo que hay en el `.env` de la instancia:
#
#   aws/scripts/publicar-conductor.sh
#   aws/scripts/publicar-verificador.sh
#
# El archivo se escribe en una carpeta temporal, se sube con la maqueta y se
# borra. Nunca se versiona, nunca se imprime y nunca sale por pantalla. Por
# eso esta en el `.gitignore` de esta rama y lo que se versiona es
# `config.ejemplo.js`, que es la plantilla con valores de ejemplo.
#
# --------------------------------------------------------------------------
#
# 4. EL APK
#
# `verificador/parksur-verificador-demo.apk` es el APK de la demo del
# verificador, para que se pueda instalar en un telefono Android. Va en el
# repositorio (10 MB) porque `publicar-verificador.sh` lo sube a S3: si no
# estuviera aqui, un clon no podria republicar la demo completa.
#
# Cada version nueva del APK suma otros 10 MB al historial de git.
#
# --------------------------------------------------------------------------
#
# 5. EL REPOSITORIO
#
#   https://github.com/Claudio2811/parksur-apparko-infra
#
#   main           la infraestructura (Terraform, scripts, herramientas)
#   maquetas-demo  las maquetas web de la demo (esta rama)
#
# ==========================================================================
