# ------------------------------------------------------------------------------
# Red: VPC por defecto y una subred pública por defecto (una sola AZ)
# ------------------------------------------------------------------------------
# Sin VPC propia, NAT ni EIP: la EC2 recibe una IP pública automática (cambia
# en cada stop/start; el acceso se hace por public_dns, que también cambia).
data "aws_vpc" "default" {
  default = true
}

# Con subnet_id = null se elige la subred default-for-az de availability_zone
# en la VPC por defecto; con subnet_id se usa esa subred (debe ser de la VPC
# por defecto y no estar en us-east-1e, lo comprueban las postcondiciones).
# En el lab todas las subredes de la VPC por defecto son default-for-az con
# MapPublicIpOnLaunch=true; associate_public_ip_address lo fija de todos modos.
data "aws_subnet" "app" {
  id                = var.subnet_id
  vpc_id            = var.subnet_id == null ? data.aws_vpc.default.id : null
  availability_zone = var.subnet_id == null ? var.availability_zone : null
  default_for_az    = var.subnet_id == null ? true : null

  lifecycle {
    postcondition {
      condition     = self.vpc_id == data.aws_vpc.default.id
      error_message = "La subred debe pertenecer a la VPC por defecto."
    }
    postcondition {
      condition     = self.availability_zone != "us-east-1e"
      error_message = "La subred no puede estar en us-east-1e: no ofrece los tipos t3/t3a permitidos."
    }
  }
}

# ------------------------------------------------------------------------------
# Security Group de la EC2 única
# ------------------------------------------------------------------------------
# Entrada: solo HTTP (80, nginx) desde app_ingress_cidrs. Sin 22 (acceso por
# SSM Session Manager), sin 8000 (ChromaDB) ni 11434 (Ollama): esos servicios
# solo se ven dentro de la red de Docker Compose.
# Salida abierta: pull de ECR y Docker Hub, dnf, GitHub (plugin compose),
# SSM, S3 y la API del LLM.
resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "PLAYAS economica: HTTP 80 de entrada, salida abierta"
  vpc_id      = data.aws_subnet.app.vpc_id

  ingress {
    description = "HTTP de la aplicacion (nginx)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.app_ingress_cidrs
  }

  egress {
    description = "Salida sin restricciones"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.name}-app-sg"
  }
}
