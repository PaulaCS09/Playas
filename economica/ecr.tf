# ------------------------------------------------------------------------------
# ECR: imágenes de backend y frontend
# ------------------------------------------------------------------------------
# Se construyen en la máquina del operador con los Dockerfiles del equipo, se
# etiquetan con el SHA de Git (por eso IMMUTABLE) y la EC2 las descarga con
# LabInstanceProfile. force_delete = false: un destroy no borra imágenes.
resource "aws_ecr_repository" "app" {
  for_each = local.ecr_repositories

  name                 = each.value
  image_tag_mutability = "IMMUTABLE"
  force_delete         = false

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = each.value
  }
}

# Conserva las 3 imágenes más recientes (cualquier etiqueta) de cada repo.
resource "aws_ecr_lifecycle_policy" "app" {
  for_each = aws_ecr_repository.app

  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Conservar las 3 imagenes mas recientes"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 3
      }
      action = { type = "expire" }
    }]
  })
}
