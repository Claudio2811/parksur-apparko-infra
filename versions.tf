# ==========================================================================
# Apparko · la infraestructura de la consola en AWS
#
#   terraform init
#   terraform plan -out=plan
#   terraform apply plan
#
# Que se levanta aca:
#   - La instancia de Lightsail con la consola (Docker dentro).
#   - La base de datos gestionada MySQL 8.4 (la que pide la propuesta).
#   - Los buckets de S3 (la version estatica y los respaldos) con versionado.
#   - CloudFront con WAF delante, y Route 53 si hay dominio.
#   - KMS para cifrar el .env de la instancia, IAM de menor privilegio y el
#     grupo de logs de CloudWatch.
#
# Que NO se levanta, y por que: la cuenta tiene una politica de la
# organizacion (SCP) que deniega EC2/VPC, RDS, ECS, ECR, Lambda, API Gateway,
# Cognito, CloudFormation, Secrets Manager, SQS, SES, CodeDeploy, GuardDuty,
# Backup y Macie. Lo que se puede usar esta aqui; el mapa completo esta en
# README.md.
# ==========================================================================

terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # El estado se guarda en S3. El bloqueo con DynamoDB esta denegado en esta
  # cuenta, asi que se usa el lockfile nativo de S3 (Terraform >= 1.10).
  # Para encenderlo: primero `terraform apply` con el estado local, y despues
  # descomentar este bloque y correr `terraform init -migrate-state`.
  #
  # backend "s3" {
  #   bucket       = "apparko-terraform-estado"
  #   key          = "apparko/consola/terraform.tfstate"
  #   region       = "us-east-1"
  #   use_lockfile = true
  #   encrypt      = true
  # }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Proyecto   = "Apparko"
      Componente = "consola-m02"
      Entorno    = var.entorno
      Gestionado = "terraform"
    }
  }
}

# CloudFront con WAF y los certificados son recursos globales: se piden en
# us-east-1 aunque la plataforma corra en otra region.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Proyecto   = "Apparko"
      Componente = "consola-m02"
      Entorno    = var.entorno
      Gestionado = "terraform"
    }
  }
}

locals {
  nombre = "${var.proyecto}-${var.entorno}"

  # Con dominio, las direcciones son propias (consola.tudominio.cl). Sin
  # dominio, se usan las que da CloudFront (dxxxx.cloudfront.net).
  hay_dominio = var.dominio != ""

  dominio_consola  = local.hay_dominio ? "${var.subdominio_consola}.${var.dominio}" : ""
  dominio_estatico = local.hay_dominio ? "${var.subdominio_estatico}.${var.dominio}" : ""
  dominio_origen   = local.hay_dominio ? "${var.subdominio_origen}.${var.dominio}" : ""

  # El origen de CloudFront para la consola. CloudFront no acepta una IP:
  # sin dominio propio se usa un nombre sslip.io, que resuelve a la IP de la
  # instancia. Es una solucion de desarrollo: en produccion va el dominio.
  origen_consola = local.hay_dominio ? local.dominio_origen : (
    var.origen_dns != "" ? var.origen_dns : "${replace(aws_lightsail_static_ip.consola.ip_address, ".", "-")}.sslip.io"
  )
}
