# ==========================================================================
# La consola: la instancia de Lightsail y su base de datos
#
# Lightsail es lo unico que la politica de la organizacion deja usar como
# computo en esta cuenta. No es una concesion menor: trae la instancia, el
# disco, la IP fija y la transferencia en un solo precio, y la base
# gestionada MySQL 8.4 que pide la propuesta.
#
# Cuando la SCP se relaje, esta carpeta se reemplaza por ECS Fargate + RDS
# sin tocar una linea de la aplicacion.
# ==========================================================================

# --------------------------------------------------------------------------
# La llave SSH: la puerta de entrada a la instancia
# --------------------------------------------------------------------------

resource "aws_lightsail_key_pair" "despliegue" {
  count = var.llave_ssh_publica != "" ? 1 : 0

  name       = "${local.nombre}-despliegue"
  public_key = var.llave_ssh_publica
  tags       = { Nombre = "${local.nombre}-despliegue" }
}

# --------------------------------------------------------------------------
# La instancia: la consola corre aqui, en Docker
# --------------------------------------------------------------------------

resource "aws_lightsail_instance" "consola" {
  name              = "${local.nombre}-consola"
  availability_zone = var.zona_disponibilidad
  blueprint_id      = "ubuntu_24_04"
  bundle_id         = var.tamano_instancia
  key_pair_name     = try(aws_lightsail_key_pair.despliegue[0].name, null)
  ip_address_type   = "ipv4"

  # Lo minimo para que la instancia salga lista: Docker instalado y el
  # usuario ubuntu metido en el grupo docker. El resto lo hace el script de
  # despliegue, que es el que trae el codigo.
  user_data = <<-EOT
    #!/bin/bash
    set -eux
    export DEBIAN_FRONTEND=noninteractive

    if ! command -v docker >/dev/null 2>&1; then
      install -m 0755 -d /etc/apt/keyrings
      curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
      chmod a+r /etc/apt/keyrings/docker.asc
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
      apt-get update
      apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    fi

    usermod -aG docker ubuntu

    # El reloj y la zona horaria de la operacion.
    timedatectl set-timezone America/Santiago

    # Donde se levanta la consola.
    mkdir -p /opt/apparko
    chown ubuntu:ubuntu /opt/apparko
  EOT

  # El user_data solo se ejecuta al arrancar la primera vez: cambiarlo no
  # sirve para nada despues, y ademas Lightsail no lo devuelve tal cual, lo
  # que forzaria reemplazar la instancia cada vez que se aplica.
  lifecycle {
    ignore_changes = [user_data]
  }

  tags = { Nombre = "${local.nombre}-consola" }
}

# --------------------------------------------------------------------------
# La IP fija: la que CloudFront llama, y la que no cambia al reiniciar
# --------------------------------------------------------------------------

resource "aws_lightsail_static_ip" "consola" {
  name = "${local.nombre}-ip"
}

resource "aws_lightsail_static_ip_attachment" "consola" {
  static_ip_name = aws_lightsail_static_ip.consola.name
  instance_name  = aws_lightsail_instance.consola.name
}

# --------------------------------------------------------------------------
# El firewall de la instancia: solo lo que tiene que entrar
# --------------------------------------------------------------------------

locals {
  # Las IP por las que CloudFront le habla a la instancia.
  #
  # Lightsail no entiende de prefix lists gestionados de AWS: el firewall
  # pide las IP de una por una. La lista de CloudFront cambia, asi que vive
  # en un archivo aparte (cloudfront-ips.json) que refresca
  # scripts/actualizar-ip-cloudfront.py.
  #
  # Sin esto, el puerto 80 queda abierto al mundo y el WAF no protege nada:
  # se esquiva con una linea, poniendo la IP de la instancia en la barra.
  ip_cloudfront = jsondecode(file("${path.module}/cloudfront-ips.json")).ipv4
}

resource "aws_lightsail_instance_public_ports" "consola" {
  instance_name = aws_lightsail_instance.consola.name

  lifecycle {
    # Una lista vacia cerraria el puerto 80 y dejaria la consola sin
    # convertir: mejor que el plan falle a que se caiga la pagina.
    precondition {
      condition     = length(local.ip_cloudfront) > 0
      error_message = "La lista de IP de CloudFront esta vacia: corre scripts/actualizar-ip-cloudfront.py antes de aplicar."
    }
  }

  # HTTP: es por donde llega CloudFront, y solo CloudFront. CloudFront habla
  # con el origen en http (el TLS lo termina el borde), asi que el 443 de la
  # instancia no lo usa nadie y se deja cerrado.
  port_info {
    protocol  = "tcp"
    from_port = 80
    to_port   = 80
    cidrs     = local.ip_cloudfront
  }

  # SSH: solo desde donde se administra.
  port_info {
    protocol  = "tcp"
    from_port = 22
    to_port   = 22
    cidrs     = var.cidr_ssh
  }
}

# --------------------------------------------------------------------------
# La base de datos: MySQL 8.4 gestionado
# --------------------------------------------------------------------------

resource "random_password" "clave_base" {
  count = var.crear_base && var.clave_base == "" ? 1 : 0

  length  = 32
  special = false
}

locals {
  clave_base_efectiva = var.crear_base ? (
    var.clave_base != "" ? var.clave_base : try(random_password.clave_base[0].result, "")
  ) : ""
}

resource "aws_lightsail_database" "consola" {
  count = var.crear_base ? 1 : 0

  relational_database_name = "${local.nombre}-db"
  availability_zone        = var.zona_disponibilidad
  blueprint_id             = "mysql_8_4"
  bundle_id                = var.tamano_base

  master_database_name = var.nombre_base
  master_username      = var.usuario_base
  master_password      = local.clave_base_efectiva

  # Solo la instancia de la consola la toca: no sale a internet.
  publicly_accessible = false

  # El respaldo automatico de Lightsail: 7 dias de recuperacion a un punto
  # en el tiempo, sin costo extra.
  backup_retention_enabled = true
  skip_final_snapshot      = false
  final_snapshot_name      = "${local.nombre}-db-cierre"

  tags = { Nombre = "${local.nombre}-db" }
}

# --------------------------------------------------------------------------
# La alarma de CPU. El provider de Terraform no trae el recurso de alarmas de
# Lightsail: se configura desde la consola (Instancia > Alarmas > CPU > 80 %,
# con notificacion al correo de la cuenta). El paso queda en README.md.
# --------------------------------------------------------------------------
