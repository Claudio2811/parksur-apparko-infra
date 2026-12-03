# ==========================================================================
# Los parametros de la infraestructura. Lo que cambia entre el ambiente de
# desarrollo y el de produccion se cambia aqui (o en terraform.tfvars).
# ==========================================================================

variable "proyecto" {
  description = "El nombre con el que se bautiza todo lo que se crea."
  type        = string
  default     = "apparko"
}

variable "entorno" {
  description = "dev, staging o prod. Va en las etiquetas y en los nombres."
  type        = string
  default     = "dev"
}

variable "region" {
  description = "La region donde corre la plataforma. La politica de la organizacion solo deja us-east-2: us-east-1 y sa-east-1 responden con un deny de SCP. Los recursos globales (CloudFront, WAF, ACM) se piden igual en us-east-1."
  type        = string
  default     = "us-east-2"
}

variable "zona_disponibilidad" {
  description = "La zona donde nace la instancia. Lightsail solo trabaja con una zona por recurso."
  type        = string
  default     = "us-east-2a"
}

# ---------------------------------------------------------------------------
# El dominio
# ---------------------------------------------------------------------------

variable "dominio" {
  description = "El dominio propio, sin el subdominio (ej: tudominio.cl). En blanco: se usan las direcciones de CloudFront y no se toca Route 53."
  type        = string
  default     = ""
}

variable "crear_zona" {
  description = "Si el dominio se administra en Route 53, se crea la zona aqui. Si esta en otro registrador, dejalo en false y apunta los NS a mano."
  type        = bool
  default     = true
}

variable "subdominio_consola" {
  description = "Donde vive la consola con base de datos."
  type        = string
  default     = "consola"
}

variable "subdominio_estatico" {
  description = "Donde vive la version estatica y los documentos."
  type        = string
  default     = "docs"
}

variable "subdominio_origen" {
  description = "El nombre interno del origen de CloudFront (la instancia de Lightsail)."
  type        = string
  default     = "origin"
}

# ---------------------------------------------------------------------------
# La consola (Lightsail)
# ---------------------------------------------------------------------------

variable "tamano_instancia" {
  description = "El plan de la instancia. small_3_0 = 2 GB / 60 GB / 3 TB de transferencia, USD 12 al mes."
  type        = string
  default     = "small_3_0"
}

variable "llave_ssh_publica_v3" {
  description = "La llave publica SSH con la que se entra a la instancia (el contenido de id_ed25519.pub). En blanco: no se instala llave y se entra por la terminal de la consola de Lightsail."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cidr_ssh" {
  description = "Desde donde se puede entrar por SSH. 0.0.0.0/0 lo abre al mundo: cambialo por la IP de tu equipo o de tu oficina. Admite varias: [\"1.2.3.4/32\", \"5.6.7.8/32\"]."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

# ---------------------------------------------------------------------------
# La base de datos (Lightsail Managed Database, MySQL 8.4)
# ---------------------------------------------------------------------------

variable "crear_base" {
  description = "Si se levanta la base gestionada. En false, la consola corre con SQLite en la instancia (solo para probar)."
  type        = bool
  default     = true
}

variable "tamano_base" {
  description = "El plan de la base. micro_2_0 = 1 GB / 40 GB / 100 GB de transferencia, USD 15 al mes."
  type        = string
  default     = "micro_2_0"
}

variable "nombre_base" {
  description = "El nombre de la base de datos de la consola."
  type        = string
  default     = "apparko"
}

variable "usuario_base" {
  description = "El usuario maestro de la base."
  type        = string
  default     = "apparko"
}

variable "clave_base" {
  description = "La clave del usuario maestro. Deja que Terraform la genere si no quieres escribirla (ver outputs)."
  type        = string
  default     = ""
  sensitive   = true
}

# ---------------------------------------------------------------------------
# El borde (CloudFront + WAF)
# ---------------------------------------------------------------------------

variable "waf_ips_permitidas" {
  description = "Las IP o rangos que pueden entrar a la consola (las de las municipalidades). En blanco, entra cualquiera."
  type        = list(string)
  default     = []
}

variable "waf_peticiones_por_minuto" {
  description = "El techo de peticiones por IP cada 5 minutos. Es la red de seguridad contra el relleno de credenciales."
  type        = number
  default     = 1200
}

variable "waf_ingreso_api_por_minuto" {
  description = "El techo de peticiones por IP contra el ingreso de la API (el login de las apps). Es mucho mas bajo que el general: las apps vienen de redes moviles, asi que el corte es por peticiones, no por direccion."
  type        = number
  default     = 30
}

# ---------------------------------------------------------------------------
# El origen de CloudFront. CloudFront no acepta una IP como origen: necesita
# un nombre que resuelva el DNS. Con dominio propio se usa origin.tudominio.cl.
# Sin dominio, se usa un nombre publico que resuelve a la IP de la instancia
# (sslip.io). Para produccion, pon aqui el nombre real del origen.
# ---------------------------------------------------------------------------
variable "origen_dns" {
  description = "El nombre DNS del origen de CloudFront para la consola. En blanco: se arma con la IP de la instancia y sslip.io (solo para desarrollo)."
  type        = string
  default     = ""
}
