variable "project" {
  description = "Nombre del proyecto, usado en la etiqueta Project (el mismo que en los demás stacks)"
  type        = string
  default     = "rag-playas"
}

# ── Red ───────────────────────────────────────────────────────────────────────

variable "availability_zone" {
  description = "AZ de la subred por defecto (default-for-az) de la VPC por defecto. Solo se usa si subnet_id es null."
  type        = string
  default     = "us-east-1a"

  # us-east-1e no ofrece t3.medium, t3.large ni t3a.medium (verificado en el
  # lab). Los nombres de AZ se asignan por cuenta: comprobado en la cuenta del
  # orquestador.
  validation {
    condition     = contains(["us-east-1a", "us-east-1b", "us-east-1c", "us-east-1d", "us-east-1f"], var.availability_zone)
    error_message = "availability_zone debe ser us-east-1a, 1b, 1c, 1d o 1f (us-east-1e no ofrece los tipos t3/t3a permitidos)."
  }
}

variable "subnet_id" {
  description = "Subred pública de la VPC por defecto donde lanzar la EC2. null: la subred default-for-az de availability_zone."
  type        = string
  default     = null

  validation {
    condition     = var.subnet_id == null || can(regex("^subnet-[0-9a-f]{8,17}$", var.subnet_id))
    error_message = "subnet_id debe ser null o un ID de subred (subnet-...)."
  }
}

variable "app_ingress_cidrs" {
  description = "CIDR IPv4 que pueden llegar a la aplicación por HTTP (puerto 80). Por defecto, Internet: es la app pública (mismo riesgo aceptado que el ALB en ADR-001)."
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition = length(var.app_ingress_cidrs) > 0 && alltrue([
      for c in var.app_ingress_cidrs :
      can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$", c)) && can(cidrhost(c, 0))
    ])
    error_message = "app_ingress_cidrs debe contener al menos un CIDR IPv4 válido (p. ej. 203.0.113.10/32 o 0.0.0.0/0)."
  }
}

# ── EC2 ───────────────────────────────────────────────────────────────────────

variable "instance_type" {
  description = "Tipo de la EC2 única. t3.medium (4 GiB) por defecto; t3.large si los contenedores no caben en memoria."
  type        = string
  default     = "t3.medium"

  validation {
    condition     = contains(["t3.medium", "t3.large", "t3a.medium"], var.instance_type)
    error_message = "instance_type debe ser t3.medium, t3.large o t3a.medium."
  }
}

variable "root_volume_size" {
  description = "Tamaño en GiB del disco raíz (desechable: SO, Docker e imágenes)"
  type        = number
  default     = 30

  # Mínimo 30: la imagen de Ollama ocupa unos 3,4 GB comprimida y las
  # imágenes etiquetadas por SHA se acumulan; con 20 GB el disco se queda corto.
  validation {
    condition     = var.root_volume_size >= 30 && var.root_volume_size <= 100 && floor(var.root_volume_size) == var.root_volume_size
    error_message = "root_volume_size debe ser un entero entre 30 y 100 GiB."
  }
}

variable "instance_profile_name" {
  description = "Perfil de instancia IAM existente (el Learner Lab no permite crear IAM). LabInstanceProfile da SSM Session Manager y pull de ECR."
  type        = string
  default     = "LabInstanceProfile"

  validation {
    condition     = length(trimspace(var.instance_profile_name)) > 0
    error_message = "instance_profile_name no puede estar vacío."
  }
}
