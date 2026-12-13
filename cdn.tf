# ==========================================================================
# El borde: CloudFront, WAF, el certificado y el DNS
#
# Dos distribuciones:
#   - consola: la aplicacion (la instancia de Lightsail).
#   - estatico: la app del conductor en web (el bucket de S3).
#
# La copia estatica de la consola se retiro: la consola se sirve con su
# backend desde la primera distribucion, y la segunda queda para la app real.
#
# El WAF va delante de las dos: reglas administradas contra las amenazas de
# siempre y un techo de peticiones por IP, que es lo que frena el relleno
# de credenciales contra el login.
#
# Sin dominio (var.dominio = "") todo funciona igual con las direcciones
# dxxxx.cloudfront.net: se puede aplicar antes de tener el dominio comprado.
# ==========================================================================

# --------------------------------------------------------------------------
# El origen de la app del conductor en web
# --------------------------------------------------------------------------

resource "aws_cloudfront_origin_access_control" "estatico" {
  name                              = "${local.nombre}-estatico"
  description                       = "Apparko · la app del conductor en web sale solo por CloudFront"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# Las rutas con carpeta (/driver/) no resuelven su index.html solas en la API
# de S3: esta funcioncita las arregla sin abrir el bucket al mundo.
resource "aws_cloudfront_function" "index" {
  name    = "${local.nombre}-index"
  runtime = "cloudfront-js-2.0"
  comment = "Apparko · /driver/ sirve /driver/index.html"
  publish = true
  code    = <<-EOT
    function handler(event) {
      var request = event.request;
      var uri = request.uri;

      if (uri.endsWith('/')) {
        request.uri += 'index.html';
      } else if (!uri.includes('.')) {
        request.uri += '/index.html';
      }

      return request;
    }
  EOT
}

# --------------------------------------------------------------------------
# La app del conductor (Flutter web) tiene su propia politica
# --------------------------------------------------------------------------
#
# La app es WebAssembly (CanvasKit) y habla con la API, que vive en otra
# distribucion: son dos origenes distintos. Con la politica general del
# sitio, el navegador bloquea las dos cosas y la app no arranca.
#
# Lo que cambia respecto de la general:
#   - 'wasm-unsafe-eval' en los scripts: el navegador compila el modulo.
#   - la API (la distribucion de la consola) en connect-src: de donde salen
#     el token y las llamadas.
#   - las fuentes de Google, que el motor trae si no estan en la app.
#
# El resto de los sitios (la consola estatica y los documentos) siguen con
# la politica general, que es la de la consola: scripts con nonce.

resource "aws_cloudfront_response_headers_policy" "driver" {
  name    = "${local.nombre}-cabeceras-driver"
  comment = "Apparko · la app del conductor en web (Flutter + WebAssembly)"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      override                   = true
    }

    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "SAMEORIGIN"
      override     = true
    }

    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }

    content_security_policy {
      content_security_policy = join("; ", [
        "default-src 'self'",
        "base-uri 'self'",
        "object-src 'none'",
        "frame-ancestors 'self'",
        "form-action 'self'",
        "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'",
        "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
        "font-src 'self' https://fonts.gstatic.com data:",
        # Los tiles del mapa: los carga la app del conductor en la web. El
        # mapa es de Mapbox, asi que de ahi salen los tiles.
        "img-src 'self' data: blob: https://api.mapbox.com https://tile.openstreetmap.org",
        "connect-src 'self' https://${aws_cloudfront_distribution.consola.domain_name} https://www.gstatic.com https://fonts.gstatic.com https://api.mapbox.com https://tile.openstreetmap.org",
        "worker-src 'self' blob:",
      ])
      override = true
    }
  }
}

# --------------------------------------------------------------------------
# La distribucion de la version estatica
# --------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "estatico" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "Apparko · la app del conductor en web"
  default_root_object = "index.html"
  http_version        = "http2and3"
  price_class         = "PriceClass_100"

  # El WAF, dentro de la distribucion (ver la nota de la de la consola).
  web_acl_id = aws_wafv2_web_acl.apparko.arn

  origin {
    domain_name              = aws_s3_bucket.estatico.bucket_regional_domain_name
    origin_id                = "s3-estatico"
    origin_access_control_id = aws_cloudfront_origin_access_control.estatico.id
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "s3-estatico"
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    # El cache optimizado de AWS: los archivos estaticos cambian con el ?v=.
    cache_policy_id = "658327ea-f89d-4fab-a63d-7e88639e58f6"

    # Las cabeceras de seguridad las pone CloudFront: el sitio estatico sale
    # de S3, que no pone ninguna.
    response_headers_policy_id = aws_cloudfront_response_headers_policy.estatico.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.index.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # La app del conductor: su propio camino, su propia politica. El CanvasKit
  # es WebAssembly y la API esta en otra distribucion, asi que la politica
  # general del sitio no le sirve.
  ordered_cache_behavior {
    path_pattern           = "/driver/*"
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "s3-estatico"
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    cache_policy_id = "658327ea-f89d-4fab-a63d-7e88639e58f6"

    response_headers_policy_id = aws_cloudfront_response_headers_policy.driver.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.index.arn
    }
  }

  # El demo navegable: el hub (/demo/) con las tres apps compiladas a web
  # (conductor, pago web y fiscalizador). Van las tres bajo la misma
  # carpeta y la misma distribucion a proposito: el estado de la demo se
  # comparte por localStorage, que es por origen, y asi el pago hecho en
  # una pestana se ve en la del fiscalizador. Mismas cabeceras que la app
  # del conductor: es el mismo motor de Flutter.
  ordered_cache_behavior {
    path_pattern           = "/demo*"
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "s3-estatico"
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    cache_policy_id = "658327ea-f89d-4fab-a63d-7e88639e58f6"

    response_headers_policy_id = aws_cloudfront_response_headers_policy.driver.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.index.arn
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.hay_dominio
    acm_certificate_arn            = local.hay_dominio ? aws_acm_certificate.apparko[0].arn : null
    ssl_support_method             = local.hay_dominio ? "sni-only" : null

    # El minimo de TLS solo se puede subir con un certificado propio: con el
    # certificado de CloudFront (la direccion dxxx.cloudfront.net) la API lo
    # deja en TLSv1 y no lo acepta cambiado. Con el dominio-buyado y su
    # certificado de ACM, TLS 1.2 minimo queda fijo.
    minimum_protocol_version = local.hay_dominio ? "TLSv1.2_2021" : null
  }

  aliases = local.hay_dominio ? [local.dominio_estatico] : []

  tags = { Nombre = "${local.nombre}-estatico" }
}

# --------------------------------------------------------------------------
# Las cabeceras de seguridad de la app del conductor en web
# --------------------------------------------------------------------------
#
# La consola (Laravel) pone las suyas, con un nonce en la politica de
# contenido. Lo que sale de S3 no pone ninguna: sin esto, el navegador no
# tendria ni HSTS ni CSP, y la pagina se podria meter en un marco de otra
# pagina o bajar por HTTP.

resource "aws_cloudfront_response_headers_policy" "estatico" {
  name    = "${local.nombre}-cabeceras-estatico"
  comment = "Apparko · HSTS y las cabeceras de seguridad de la app en web"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      override                   = true
    }

    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "SAMEORIGIN"
      override     = true
    }

    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }

    # El sitio estatico se publica con scripts en linea (los de la
    # maqueta): por eso va 'unsafe-inline' en los scripts. La consola, que
    # es la que tiene el login, va con nonce.
    content_security_policy {
      content_security_policy = join("; ", [
        "default-src 'self'",
        "base-uri 'self'",
        "object-src 'none'",
        "frame-ancestors 'self'",
        "form-action 'self'",
        # El mapa de la consola es de Mapbox: la libreria (GL JS), sus hojas
        # de estilo y el worker que dibuja los tiles vectoriales.
        "script-src 'self' 'unsafe-inline' https://api.mapbox.com",
        "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://api.mapbox.com",
        "font-src 'self' https://fonts.gstatic.com data:",
        "img-src 'self' data: blob: https://maps.google.com https://maps.gstatic.com https://*.googleapis.com https://*.gstatic.com https://api.mapbox.com",
        "frame-src https://maps.google.com https://*.google.com",
        "worker-src 'self' blob:",
        "connect-src 'self' https://api.mapbox.com https://events.mapbox.com",
      ])
      override = true
    }
  }
}

# --------------------------------------------------------------------------
# Lo que el origen ve de la peticion
# --------------------------------------------------------------------------
#
# CloudFront solo deja pasar al origen las cabeceras que la politica nombra.
# Con una lista, la API se rompe sin avisar: el token (Authorization) y la
# clave de idempotencia (Idempotency-Key) no llegan, y las apps nunca
# pueden cobrar ni recargar. Por eso esta politica deja pasar TODAS las
# cabeceras que manda el visitante: asi la API funciona y, si manana hace
# falta otra cabecera, no hay que volver a tocar CloudFront.
#
# Lo que si hace falta a mano es el protocolo: CloudFront no reenvia
# X-Forwarded-Proto, asi que la funcion de mas abajo pone una cabecera
# propia (X-Apparko-Proto) que si llega, y el servidor la usa para poner
# el HSTS.

resource "aws_cloudfront_origin_request_policy" "consola" {
  name    = "${local.nombre}-origen-consola"
  comment = "Apparko · el origen ve el protocolo, la IP y todas las cabeceras que manda el visitante"

  headers_config {
    # Todas las del visitante: Authorization, Idempotency-Key, X-CSRF-TOKEN
    # y las que invente la API manana.
    header_behavior = "allViewer"
  }

  cookies_config {
    cookie_behavior = "all"
  }

  query_strings_config {
    query_string_behavior = "all"
  }
}

# --------------------------------------------------------------------------
# El protocolo del visitante, para la consola
# --------------------------------------------------------------------------
#
# CloudFront termina el TLS y solo deja pasar lo que ya venia por HTTPS (la
# distribucion redirige el HTTP), pero no lo dice al origen: no deja
# reenviar X-Forwarded-Proto y con la politica administrada tampoco pasa.
# Esta funcion pone una cabecera propia (X-Apparko-Proto) que si llega, y
# el servidor la usa para poner el HSTS: la cabecera que le dice al
# navegador que no vuelva nunca a HTTP.

resource "aws_cloudfront_function" "consola" {
  name    = "${local.nombre}-consola"
  runtime = "cloudfront-js-2.0"
  comment = "Apparko · le dice al origen que el visitante entro por HTTPS"
  publish = true
  code    = <<-EOT
    function handler(event) {
      var request = event.request;

      request.headers['x-apparko-proto'] = { value: 'https' };

      return request;
    }
  EOT
}

# --------------------------------------------------------------------------
# La distribucion de la consola
# --------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "consola" {
  enabled         = true
  is_ipv6_enabled = true
  comment         = "Apparko · la consola de administracion"
  http_version    = "http2and3"
  price_class     = "PriceClass_100"

  # El WAF va aqui, dentro de la distribucion: es el camino nativo de
  # CloudFront. La asociacion por aparte (AssociateWebACL) rechaza el ARN de
  # la distribucion en esta cuenta.
  web_acl_id = aws_wafv2_web_acl.apparko.arn

  origin {
    # Con dominio, el origen es origin.tudominio.cl (un registro A que apunta
    # a la IP fija). Sin dominio, un nombre sslip.io que resuelve a esa IP:
    # CloudFront no acepta una IP como origen.
    domain_name = local.origen_consola
    origin_id   = "instancia"

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    allowed_methods        = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "instancia"
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    # La consola es dinamica: no se cachea nada. Se pasa todo al origen,
    # incluido el Host, para que Laravel arme las direcciones correctas.
    cache_policy_id          = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
    origin_request_policy_id = aws_cloudfront_origin_request_policy.consola.id

    # La funcion que le dice al origen que el visitante venia por HTTPS.
    # No toca las rutas: solo agrega una cabecera.
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.consola.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.hay_dominio
    acm_certificate_arn            = local.hay_dominio ? aws_acm_certificate.apparko[0].arn : null
    ssl_support_method             = local.hay_dominio ? "sni-only" : null

    # El minimo de TLS solo se puede subir con un certificado propio (ver la
    # nota de la distribucion estatica).
    minimum_protocol_version = local.hay_dominio ? "TLSv1.2_2021" : null
  }

  aliases = local.hay_dominio ? [local.dominio_consola] : []

  tags = { Nombre = "${local.nombre}-consola" }
}

# --------------------------------------------------------------------------
# La politica del bucket: solo CloudFront puede leerlo
# --------------------------------------------------------------------------

data "aws_iam_policy_document" "estatico" {
  statement {
    sid     = "SoloCloudFront"
    effect  = "Allow"
    actions = ["s3:GetObject"]
    resources = [
      "${aws_s3_bucket.estatico.arn}/*",
    ]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
  }
}

resource "aws_s3_bucket_policy" "estatico" {
  bucket = aws_s3_bucket.estatico.id
  policy = data.aws_iam_policy_document.estatico.json

  depends_on = [aws_s3_bucket_public_access_block.estatico]
}

# --------------------------------------------------------------------------
# El WAF: las reglas delante de las dos distribuciones
# --------------------------------------------------------------------------

resource "aws_wafv2_ip_set" "permitidas" {
  count = length(var.waf_ips_permitidas) > 0 ? 1 : 0

  provider = aws.us_east_1

  name               = "${local.nombre}-permitidas"
  scope              = "CLOUDFRONT"
  ip_address_version = "IPV4"
  addresses          = var.waf_ips_permitidas
  description        = "Apparko · las IP de las municipalidades"
}

resource "aws_wafv2_web_acl" "apparko" {
  provider = aws.us_east_1

  name        = "${local.nombre}-waf"
  scope       = "CLOUDFRONT"
  description = "Apparko - la consola: reglas administradas y techo de peticiones"

  default_action {
    allow {}
  }

  # El cuerpo del 403 con el que el WAF corta el ingreso de la API.
  #
  # El sobre es el mismo que devuelve la API (`ok: false` y un `error` con
  # codigo y mensaje), para que las apps lo entiendan y muestren su mensaje en
  # vez de un error generico. El codigo es DEMASIADOS_INTENTOS, que las apps
  # ya conocen.
  custom_response_body {
    key          = "ingreso-bloqueado"
    content_type = "APPLICATION_JSON"
    content = jsonencode({
      ok = false
      error = {
        codigo  = "DEMASIADOS_INTENTOS"
        mensaje = "Demasiados intentos de ingreso desde esta red. Espera cinco minutos y vuelve a intentar."
      }
    })
  }

  # Las reglas administradas de AWS: las amenazas de siempre.
  rule {
    name     = "amenazas-comunes"
    priority = 1

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"

        # La foto de evidencia de una infraccion viaja en la misma llamada
        # que la nota: son unos 13 KB de cuerpo. Esta regla de AWS corta
        # todo lo que pese mas de 8 KB con un 403 sin cabeceras CORS, y la
        # app lo recibe como "sin comunicacion". Se la pasa a contar: el
        # resto de las reglas del grupo sigue bloqueando igual.
        rule_action_override {
          name = "SizeRestrictions_BODY"
          action_to_use {
            count {}
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.nombre}-comunes"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "entradas-invalidas"
    priority = 2

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.nombre}-entradas"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "sin-bots-conocidos"
    priority = 3

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesAmazonIpReputationList"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.nombre}-ips"
      sampled_requests_enabled   = true
    }
  }

  # El techo de peticiones por IP: lo que frena el relleno de credenciales.
  dynamic "rule" {
    for_each = length(var.waf_ips_permitidas) > 0 ? [1] : []

    content {
      name     = "solo-ip-permitidas"
      priority = 4

      action {
        block {}
      }

      statement {
        and_statement {
          # La lista acota SOLO la consola de administracion. Las apps
          # (/api/v1) y la app web del conductor (/driver) vienen de redes
          # moviles: si el corte por direccion las alcanzara, los Conductores
          # se quedan sin poder entrar desde el celular. Por eso esas dos
          # rutas quedan fuera del corte.
          statement {
            not_statement {
              statement {
                or_statement {
                  statement {
                    byte_match_statement {
                      search_string = "/api/"
                      field_to_match {
                        uri_path {}
                      }
                      positional_constraint = "STARTS_WITH"
                      text_transformation {
                        priority = 0
                        type     = "LOWERCASE"
                      }
                    }
                  }
                  statement {
                    byte_match_statement {
                      search_string = "/driver/"
                      field_to_match {
                        uri_path {}
                      }
                      positional_constraint = "STARTS_WITH"
                      text_transformation {
                        priority = 0
                        type     = "LOWERCASE"
                      }
                    }
                  }
                  statement {
                    byte_match_statement {
                      search_string = "/demo"
                      field_to_match {
                        uri_path {}
                      }
                      positional_constraint = "STARTS_WITH"
                      text_transformation {
                        priority = 0
                        type     = "LOWERCASE"
                      }
                    }
                  }
                }
              }
            }
          }

          # Y el corte es para el que no esta en la lista.
          statement {
            not_statement {
              statement {
                ip_set_reference_statement {
                  arn = aws_wafv2_ip_set.permitidas[0].arn
                }
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = "${local.nombre}-permitidas"
        sampled_requests_enabled   = true
      }
    }
  }

  rule {
    name     = "techo-de-peticiones"
    priority = 5

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.waf_peticiones_por_minuto
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.nombre}-techo"
      sampled_requests_enabled   = true
    }
  }

  # --------------------------------------------------------------------------
  # El ingreso de la API, con su propio techo
  # --------------------------------------------------------------------------
  #
  # El techo general es de todo el sitio: el relleno de credenciales contra
  # el login es lo que mas dano hace, asi que esa ruta lleva un techo mucho
  # mas bajo. Las apps vienen de redes moviles, asi que no se puede poner una
  # lista de IP permitidas: el corte es por peticiones, no por direccion.
  #
  # El conteo cuenta SOLO los POST. El navegador manda un OPTIONS (preflight)
  # antes de cada POST entre origenes distintos: si el OPTIONS contara, cada
  # intento de ingreso gastaria dos del techo y la demo se quedaria sin
  # ingreso con la mitad de intentos. El OPTIONS pasa siempre y lo contesta la
  # API con su CORS.
  rule {
    name     = "ingreso-de-la-api"
    priority = 6

    # El 403 sale con CORS y con un mensaje claro: sin las cabeceras, el
    # navegador lo reporta como error de CORS y la app solo dice "Algo salio
    # mal. Intentalo de nuevo.".
    action {
      block {
        custom_response {
          response_code            = 403
          custom_response_body_key = "ingreso-bloqueado"

          response_header {
            name  = "Access-Control-Allow-Origin"
            value = "*"
          }

          response_header {
            name  = "Access-Control-Allow-Headers"
            value = "Content-Type, Authorization, Accept, X-Requested-With, Idempotency-Key"
          }

          response_header {
            name  = "Access-Control-Allow-Methods"
            value = "POST, OPTIONS"
          }
        }
      }
    }

    # El conteo no se puede combinar con un AND: el rate_based_statement
    # solo existe a nivel de regla. Lo que lo acota es el
    # scope_down_statement, que es el mismo and pero dentro del conteo:
    # solo se cuentan los POST contra /api/v1/auth/.
    statement {
      rate_based_statement {
        limit              = var.waf_ingreso_api_por_minuto
        aggregate_key_type = "IP"

        scope_down_statement {
          and_statement {
            statement {
              byte_match_statement {
                search_string = "/api/v1/auth/"
                field_to_match {
                  uri_path {}
                }
                positional_constraint = "STARTS_WITH"
                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }

            statement {
              byte_match_statement {
                search_string = "POST"
                field_to_match {
                  method {}
                }
                positional_constraint = "EXACTLY"
                text_transformation {
                  priority = 0
                  type     = "NONE"
                }
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.nombre}-ingreso"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.nombre}-waf"
    sampled_requests_enabled   = true
  }

  tags = { Nombre = "${local.nombre}-waf" }
}

# Las asociaciones del WAF no van aqui: el WAF se fija dentro de la
# distribucion (web_acl_id), que es el camino nativo de CloudFront. La
# asociacion por aparte (AssociateWebACL) rechaza el ARN de la distribucion
# en esta cuenta con "The ARN isn't valid".

# --------------------------------------------------------------------------
# El dominio: el certificado y el DNS (solo si hay dominio)
# --------------------------------------------------------------------------

resource "aws_route53_zone" "apparko" {
  count = local.hay_dominio && var.crear_zona ? 1 : 0

  name = var.dominio
}

data "aws_route53_zone" "apparko" {
  count = local.hay_dominio && !var.crear_zona ? 1 : 0

  name         = var.dominio
  private_zone = false
}

locals {
  zona_id = local.hay_dominio ? (
    var.crear_zona ? aws_route53_zone.apparko[0].zone_id : data.aws_route53_zone.apparko[0].zone_id
  ) : ""
}

resource "aws_acm_certificate" "apparko" {
  provider = aws.us_east_1

  count = local.hay_dominio ? 1 : 0

  domain_name = local.dominio_consola
  subject_alternative_names = [
    local.dominio_estatico,
    local.dominio_origen,
  ]
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "validacion_certificado" {
  for_each = local.hay_dominio ? {
    for dvo in aws_acm_certificate.apparko[0].domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  } : {}

  zone_id = local.zona_id
  name    = each.value.name
  type    = each.value.type
  ttl     = 300
  records = [each.value.record]
}

resource "aws_acm_certificate_validation" "apparko" {
  provider = aws.us_east_1

  count = local.hay_dominio ? 1 : 0

  certificate_arn         = aws_acm_certificate.apparko[0].arn
  validation_record_fqdns = [for r in aws_route53_record.validacion_certificado : r.fqdn]
}

resource "aws_route53_record" "consola" {
  count = local.hay_dominio ? 1 : 0

  zone_id = local.zona_id
  name    = local.dominio_consola
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.consola.domain_name
    zone_id                = aws_cloudfront_distribution.consola.hosted_zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "estatico" {
  count = local.hay_dominio ? 1 : 0

  zone_id = local.zona_id
  name    = local.dominio_estatico
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.estatico.domain_name
    zone_id                = aws_cloudfront_distribution.estatico.hosted_zone_id
    evaluate_target_health = false
  }
}

# El origen de CloudFront: un nombre aparte, para que la distribucion no
# llame a si misma (consola.tudominio.cl -> CloudFront -> consola.tudominio.cl
# seria un bucle). origin.tudominio.cl apunta a la instancia, tal cual.
resource "aws_route53_record" "origen" {
  count = local.hay_dominio ? 1 : 0

  zone_id = local.zona_id
  name    = local.dominio_origen
  type    = "A"
  ttl     = 300
  records = [aws_lightsail_static_ip.consola.ip_address]
}
