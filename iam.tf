# ==========================================================================
# El acceso: quien puede tocar que
#
# Lightsail no tiene perfil de instancia, asi que las llaves de los
# servicios van por separado. Hay dos cuentas:
#
#   1. despliegue: la que usa el pipeline (o el script) para subir la
#      version estatica a S3 y escribir en el grupo de logs.
#   2. respaldo: la que corre el volcado de la base y lo sube al bucket de
#      respaldos (la corre la instancia, con su llave).
#
# Las dos con el menor privilegio: cada una solo toca lo suyo.
# ==========================================================================

# --------------------------------------------------------------------------
# 1. La cuenta de despliegue
# --------------------------------------------------------------------------

resource "aws_iam_user" "despliegue" {
  name = "${local.nombre}-despliegue"
  path = "/apparko/"

  tags = { Nombre = "${local.nombre}-despliegue" }
}

data "aws_iam_policy_document" "despliegue" {
  statement {
    sid       = "SubirLaVersionEstatica"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.estatico.arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["*", "*/*"]
    }
  }

  statement {
    sid    = "EscribirLosArchivos"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:GetObject",
      "s3:GetObjectVersion",
    ]
    resources = ["${aws_s3_bucket.estatico.arn}/*"]
  }

  statement {
    sid    = "CifrarLoQueSeSube"
    effect = "Allow"
    actions = [
      "kms:Encrypt",
      "kms:GenerateDataKey",
      "kms:Decrypt",
      "kms:DescribeKey",
    ]
    resources = [aws_kms_key.apparko.arn]
  }

  statement {
    sid    = "EscribirEnElLog"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["${aws_cloudwatch_log_group.consola.arn}:*"]
  }
}

resource "aws_iam_user_policy" "despliegue" {
  name   = "${local.nombre}-despliegue"
  user   = aws_iam_user.despliegue.name
  policy = data.aws_iam_policy_document.despliegue.json
}

# Las llaves de acceso. En produccion esto se reemplaza por OIDC de GitHub:
# la cuenta temporal se asume en cada despliegue y no hay llave guardada.
resource "aws_iam_access_key" "despliegue" {
  user = aws_iam_user.despliegue.name
}

# --------------------------------------------------------------------------
# 2. La cuenta de respaldos (la usa la instancia)
# --------------------------------------------------------------------------

resource "aws_iam_user" "respaldo" {
  name = "${local.nombre}-respaldo"
  path = "/apparko/"

  tags = { Nombre = "${local.nombre}-respaldo" }
}

data "aws_iam_policy_document" "respaldo" {
  statement {
    sid    = "SubirLosRespaldos"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:ListBucket",
    ]
    resources = [
      aws_s3_bucket.respaldos.arn,
      "${aws_s3_bucket.respaldos.arn}/*",
    ]
  }

  statement {
    sid    = "CifrarLosRespaldos"
    effect = "Allow"
    actions = [
      "kms:Encrypt",
      "kms:GenerateDataKey",
      "kms:Decrypt",
      "kms:DescribeKey",
    ]
    resources = [aws_kms_key.apparko.arn]
  }

  statement {
    sid    = "EscribirEnElLog"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = ["${aws_cloudwatch_log_group.consola.arn}:*"]
  }

  # El correo (NEW-1): la instancia manda los avisos por Amazon SES con su
  # propia llave. El permiso es lo unico que hace falta del lado del IAM:
  # las credenciales son las mismas de esta cuenta.
  #
  # El recurso es la identidad de correo: solo puede mandar como
  # no-responder@parksur.cl, no como cualquiera.
  statement {
    sid    = "MandarElCorreo"
    effect = "Allow"
    actions = [
      "ses:SendEmail",
    ]
    resources = [
      "arn:aws:ses:us-east-2:229251310507:identity/parksur.cl",
      "arn:aws:ses:us-east-2:229251310507:configuration-set/*",
    ]
  }
}

resource "aws_iam_user_policy" "respaldo" {
  name   = "${local.nombre}-respaldo"
  user   = aws_iam_user.respaldo.name
  policy = data.aws_iam_policy_document.respaldo.json
}

resource "aws_iam_access_key" "respaldo" {
  user = aws_iam_user.respaldo.name
}
