# ==========================================================================
# Lo que sale de aqui: las direcciones y las credenciales para operar.
# ==========================================================================

output "url_consola" {
  description = "Donde entra el usuario a la consola."
  value       = local.hay_dominio ? "https://${local.dominio_consola}" : "https://${aws_cloudfront_distribution.consola.domain_name}"
}

output "url_estatica" {
  description = "La version estatica de la consola y los documentos."
  value       = local.hay_dominio ? "https://${local.dominio_estatico}" : "https://${aws_cloudfront_distribution.estatico.domain_name}"
}

output "dominio_cloudfront_consola" {
  description = "La direccion que da CloudFront (para probar antes de tener el dominio)."
  value       = aws_cloudfront_distribution.consola.domain_name
}

output "dominio_cloudfront_estatico" {
  description = "La direccion que da CloudFront para la version estatica."
  value       = aws_cloudfront_distribution.estatico.domain_name
}

output "ip_fija" {
  description = "La IP de la instancia: la llama CloudFront, y es la del registro origin."
  value       = aws_lightsail_static_ip.consola.ip_address
}

output "instancia" {
  description = "El nombre de la instancia de Lightsail."
  value       = aws_lightsail_instance.consola.name
}

output "ssh" {
  description = "Como entrar a la instancia."
  value       = "ssh -i tu-llave ubuntu@${aws_lightsail_static_ip.consola.ip_address}"
}

# --------------------------------------------------------------------------
# La base de datos
# --------------------------------------------------------------------------

output "base_endpoint" {
  description = "El punto de entrada de la base (va en DB_HOST del .env)."
  value       = var.crear_base ? aws_lightsail_database.consola[0].master_endpoint_address : "(no se levanto la base)"
}

output "base_puerto" {
  description = "El puerto de la base (va en DB_PORT del .env)."
  value       = var.crear_base ? aws_lightsail_database.consola[0].master_endpoint_port : 3306
}

output "base_usuario" {
  description = "El usuario maestro (va en DB_USERNAME del .env)."
  value       = var.crear_base ? var.usuario_base : ""
}

output "base_clave" {
  description = "La clave del usuario maestro (va en DB_PASSWORD del .env). Guardala en el gestor de secretos."
  value       = local.clave_base_efectiva
  sensitive   = true
}

# --------------------------------------------------------------------------
# El almacenamiento y el cifrado
# --------------------------------------------------------------------------

output "bucket_estatico" {
  description = "Aqui se sube la version estatica (php artisan apparko:estatico)."
  value       = aws_s3_bucket.estatico.bucket
}

output "bucket_respaldos" {
  description = "Aqui caen los respaldos de la base."
  value       = aws_s3_bucket.respaldos.bucket
}

output "llave_kms" {
  description = "La llave que cifra el .env, los buckets y los respaldos."
  value       = aws_kms_key.apparko.arn
}

# --------------------------------------------------------------------------
# Las llaves de los servicios (solo para el ambiente de desarrollo)
# --------------------------------------------------------------------------

output "despliegue_access_key" {
  description = "La llave de acceso de la cuenta de despliegue (para GitHub Actions o el script)."
  value       = aws_iam_access_key.despliegue.id
}

output "despliegue_secret_key" {
  description = "El secreto de la cuenta de despliegue. En produccion, reemplazar por OIDC de GitHub."
  value       = aws_iam_access_key.despliegue.secret
  sensitive   = true
}

output "respaldo_access_key" {
  description = "La llave de acceso de la cuenta de respaldos (la usa la instancia)."
  value       = aws_iam_access_key.respaldo.id
}

output "respaldo_secret_key" {
  description = "El secreto de la cuenta de respaldos."
  value       = aws_iam_access_key.respaldo.secret
  sensitive   = true
}

# --------------------------------------------------------------------------
# El DNS
# --------------------------------------------------------------------------

output "nameservers" {
  description = "Si la zona se creo aqui, estos son los NS que hay que apuntar en el registrador."
  value       = local.hay_dominio && var.crear_zona ? aws_route53_zone.apparko[0].name_servers : []
}

# --------------------------------------------------------------------------
# El paso siguiente
# --------------------------------------------------------------------------

output "siguiente_paso" {
  description = "Lo que hay que hacer despues de aplicar."
  value       = <<-EOT
    1. Copia la consola a la instancia:  bash aws/scripts/desplegar.sh
    2. Sube la version estatica:         bash aws/scripts/subir-estatico.sh
    3. Comprueba la salud:               curl -I ${local.hay_dominio ? "https://${local.dominio_consola}/up" : "https://${aws_cloudfront_distribution.consola.domain_name}/up"}
  EOT
}
