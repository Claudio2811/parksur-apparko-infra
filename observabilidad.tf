# ==========================================================================
# La observabilidad: el grupo de logs y lo que se mira
#
# CloudWatch recibe el log de la aplicacion (storage/logs/laravel.log) por el
# agente que corre junto a la consola, y las metricas de la instancia. Las
# alarmas de Lightsail van aparte (Lightsail avisa por correo).
#
# Lo que NO esta aqui, y por que: X-Ray, GuardDuty, Security Hub, CloudTrail
# y Macie estan denegados por la politica de la organizacion. Queda anotado
# en README.md, con lo que los reemplaza mientras tanto.
# ==========================================================================

resource "aws_cloudwatch_log_group" "consola" {
  name              = "/apparko/${var.entorno}/consola"
  retention_in_days = 30

  kms_key_id = aws_kms_key.apparko.arn

  tags = { Nombre = "/apparko/${var.entorno}/consola" }
}

# El grupo donde cae lo del despliegue: quien subio que, y cuando.
resource "aws_cloudwatch_log_group" "despliegue" {
  name              = "/apparko/${var.entorno}/despliegue"
  retention_in_days = 90

  kms_key_id = aws_kms_key.apparko.arn

  tags = { Nombre = "/apparko/${var.entorno}/despliegue" }
}

# ---------------------------------------------------------------------------
# El tablero: la consola en una pantalla.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_dashboard" "consola" {
  dashboard_name = "${local.nombre}"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "text"
        x      = 0
        y      = 0
        width  = 24
        height = 2
        properties = {
          markdown = "# Apparko · la consola (${var.entorno})\nLa instancia, la base y el borde."
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 2
        width  = 12
        height = 6
        properties = {
          query  = "SOURCE '${aws_cloudwatch_log_group.consola.name}' | fields @timestamp, @message | sort @timestamp desc | limit 50"
          region = var.region
          title  = "Los ultimos errores de la aplicacion"
          view   = "table"
        }
      },
      {
        type   = "log"
        x      = 12
        y      = 2
        width  = 12
        height = 6
        properties = {
          query  = "SOURCE '${aws_cloudwatch_log_group.despliegue.name}' | fields @timestamp, @message | sort @timestamp desc | limit 20"
          region = var.region
          title  = "Los ultimos despliegues"
          view   = "table"
        }
      }
    ]
  })
}
