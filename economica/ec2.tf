# ------------------------------------------------------------------------------
# AMI: Amazon Linux 2023, x86_64, kernel por defecto
# ------------------------------------------------------------------------------
# Parámetro público de AWS (lectura, no crea nada en la cuenta ni en el State
# salvo el ID de la AMI). Más fiable que describe-images con most_recent:
# varias AMI de AL2023 comparten CreationDate. ignore_changes = [ami] evita
# que una AMI nueva reemplace la instancia.
data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"

  lifecycle {
    postcondition {
      condition     = startswith(self.insecure_value, "ami-")
      error_message = "El parámetro SSM de AL2023 no devolvió un ID de AMI."
    }
  }
}

# ------------------------------------------------------------------------------
# Plugin Docker Compose v2 (versión y sha256 fijados)
# ------------------------------------------------------------------------------
# Binario docker-compose-linux-x86_64 de
# https://github.com/docker/compose/releases/tag/v2.40.3 (última de la línea
# v2). El sha256 es el de checksums.txt de esa release, que coincide con el
# digest del asset en la API de GitHub. Cambiar versión implica cambiar hash.
locals {
  compose_version = "2.40.3"
  compose_sha256  = "dba9d98e1ba5bfe11d88c99b9bd32fc4a0624a30fafe68eea34d61a3e42fd372"
}

# ------------------------------------------------------------------------------
# EC2 única: nginx, frontend, backend, postgres, chromadb y ollama en Compose
# ------------------------------------------------------------------------------
resource "aws_instance" "app" {
  ami                         = data.aws_ssm_parameter.al2023_ami.insecure_value
  instance_type               = var.instance_type
  subnet_id                   = data.aws_subnet.app.id
  vpc_security_group_ids      = [aws_security_group.app.id]
  associate_public_ip_address = true
  # Perfil existente del lab (no se crea IAM). Sin key_name: acceso por SSM.
  iam_instance_profile = var.instance_profile_name

  # Créditos estándar: sin cargos por CPU sostenida por encima de la base
  # (en "unlimited" se cobran). Si se agotan, la CPU baja a la línea base.
  credit_specification {
    cpu_credits = "standard"
  }

  # IMDSv2 obligatorio. hop limit 1: solo el propio host (agente SSM, AWS CLI
  # del login y pull de ECR) obtiene las credenciales de LabInstanceProfile.
  # Los contenedores de la red bridge de Docker añaden un salto y no llegan a
  # IMDS, así que un SSRF en la app no puede robar las credenciales de LabRole.
  # La API no usa AWS en ejecución: build_or_load_vectorstore (lectura de S3)
  # solo se invoca desde el __main__ de rag/backend/rag/core/vectorstore.py.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  # Disco raíz desechable: SO, Docker e imágenes. Los datos viven en
  # aws_ebs_volume.data.
  root_block_device {
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    encrypted             = true # clave gestionada por AWS (aws/ebs)
    delete_on_termination = true
  }

  # Sin secretos: el .env de la app no pasa por aquí. Depende del ID del
  # volumen de datos (para localizarlo como NVMe); el volumen solo depende de
  # la AZ de la subred, así que no hay ciclo.
  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    data_volume_serial = replace(aws_ebs_volume.data.id, "-", "")
    data_mount_point   = local.data_mount_point
    compose_version    = local.compose_version
    compose_sha256     = local.compose_sha256
  })

  tags = {
    Name = "${local.name}-app"
  }

  # Una AMI nueva o un cambio del script no reemplazan la instancia.
  # user_data solo se ejecuta en el primer arranque (es idempotente: puede
  # relanzarse por SSM).
  lifecycle {
    ignore_changes = [ami, user_data]
  }
}

# ------------------------------------------------------------------------------
# Disco de datos: postgres, chroma y modelos de ollama (/opt/playas-data)
# ------------------------------------------------------------------------------
resource "aws_ebs_volume" "data" {
  availability_zone = data.aws_subnet.app.availability_zone
  size              = 10
  type              = "gp3"
  encrypted         = true # clave gestionada por AWS (aws/ebs)

  tags = {
    Name = "${local.name}-data"
  }

  # Contiene los datos de la aplicación: ningún plan puede destruirlo ni
  # reemplazarlo (p. ej. cambiar la AZ). Retirarlo exige una decisión en ADR.
  lifecycle {
    prevent_destroy = true
  }
}

# El user-data espera a que aparezca el dispositivo NVMe del volumen; /dev/sdf
# es el nombre lógico (en Nitro se ve como /dev/nvme1n1 o similar).
resource "aws_volume_attachment" "data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.app.id
}
