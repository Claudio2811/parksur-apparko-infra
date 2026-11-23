# ==========================================================================
# El almacenamiento: los buckets de S3 y la llave de KMS
#
# Tres cosas viven aqui:
#   1. La version estatica de la consola y los documentos del proyecto (lo
#      que hoy se publica en el Worker de Cloudflare).
#   2. Los respaldos: el volcado de la base y las copias de seguridad.
#   3. La llave de KMS con la que se cifra el .env de la instancia.
#
# El Object Lock del bucket de documentos es el que exige la propuesta: un
# documento tributario emitido no se puede regenerar, y el bloqueo impide
# que alguien lo borre o lo modifique.
# ==========================================================================

# --------------------------------------------------------------------------
# 1. La version estatica y los documentos
# --------------------------------------------------------------------------

resource "aws_s3_bucket" "estatico" {
  bucket = "${local.nombre}-estatico"

  # El Object Lock necesita versionado desde el nacimiento.
  object_lock_enabled = true
}

resource "aws_s3_bucket_versioning" "estatico" {
  bucket = aws_s3_bucket.estatico.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "estatico" {
  bucket = aws_s3_bucket.estatico.id

  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = 30
    }
  }
}

resource "aws_s3_bucket_public_access_block" "estatico" {
  bucket = aws_s3_bucket.estatico.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "estatico" {
  bucket = aws_s3_bucket.estatico.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.apparko.arn
    }
    bucket_key_enabled = true
  }
}

# --------------------------------------------------------------------------
# 2. Los respaldos
# --------------------------------------------------------------------------

resource "aws_s3_bucket" "respaldos" {
  bucket = "${local.nombre}-respaldos"
}

resource "aws_s3_bucket_versioning" "respaldos" {
  bucket = aws_s3_bucket.respaldos.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "respaldos" {
  bucket = aws_s3_bucket.respaldos.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "respaldos" {
  bucket = aws_s3_bucket.respaldos.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.apparko.arn
    }
    bucket_key_enabled = true
  }
}

# Lo que pasa con lo viejo: despues de 90 dias baja a IA, y despues de un
# ano se borra. Sin esto, los respaldos crecen sin techo.
resource "aws_s3_bucket_lifecycle_configuration" "respaldos" {
  bucket = aws_s3_bucket.respaldos.id

  rule {
    id     = "bajar_a_infrecuente"
    status = "Enabled"

    filter {}

    transition {
      days          = 90
      storage_class = "STANDARD_IA"
    }

    expiration {
      days = 365
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

# --------------------------------------------------------------------------
# 3. La llave de KMS
# --------------------------------------------------------------------------

data "aws_caller_identity" "cuenta" {}

data "aws_iam_policy_document" "kms" {
  # La cuenta manda sobre su llave: es lo que permite rotar y borrar.
  statement {
    sid    = "LaCuentaAdministraSuLlave"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.cuenta.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # CloudWatch Logs cifra con esta llave los grupos de logs de la consola.
  statement {
    sid    = "LosLogsCifranConEstaLlave"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logs.${var.region}.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]

    resources = ["*"]

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${var.region}:${data.aws_caller_identity.cuenta.account_id}:log-group:/apparko/*"]
    }
  }

  # CloudFront descifra lo que sirve: el bucket estatico va cifrado con esta
  # llave, y sin este permiso la distribucion devuelve 403 aunque la politica
  # del bucket la deje leer. El ARN va con comodin para no crear un ciclo
  # entre la llave y la distribucion.
  statement {
    sid    = "CloudFrontDescifraLoQueSirve"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    actions = [
      "kms:Decrypt",
      "kms:DescribeKey",
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.cuenta.account_id]
    }
  }
}

resource "aws_kms_key" "apparko" {
  description             = "Apparko · la consola (${var.entorno}): cifra el .env de la instancia, los buckets y los respaldos"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms.json
}

resource "aws_kms_alias" "apparko" {
  name          = "alias/${local.nombre}"
  target_key_id = aws_kms_key.apparko.key_id
}
