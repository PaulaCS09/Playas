locals {
  region = "us-east-1"

  # Prefijo de nombres de los recursos de la variante económica (SG, EC2,
  # disco de datos y repositorios ECR).
  name = "playas-economica"

  ecr_repositories = {
    backend  = "${local.name}/backend"
    frontend = "${local.name}/frontend"
  }

  # Punto de montaje del disco de datos (postgres, chroma y modelos de ollama).
  # Lo usan el user-data y el override de compose.
  data_mount_point = "/opt/playas-data"

  common_tags = {
    Project     = var.project
    Environment = "economica"
    ManagedBy   = "Terraform"
  }
}
