# Pruebas de plan sin AWS: `terraform test` usa un provider simulado.
# Ejecutar desde economica/: terraform init -backend=false && terraform test
#
# Limitaciones (las cubre el análisis estático de qa-engineer, no estas pruebas):
# - "No hay ningún recurso aws_eip / aws_s3_bucket / aws_iam_* / aws_ssm_parameter"
#   (el único aws_ssm_parameter es el data source público de la AMI):
#   terraform test no puede enumerar recursos por tipo; una referencia a un
#   recurso inexistente es un error de configuración, no una aserción.
# - key_name ausente: es Optional+Computed y el mock le inventa un valor.
# - prevent_destroy: es un meta-argumento de lifecycle, no un atributo del
#   plan (ver lifecycle.tftest.hcl para lo que sí se comprueba).

mock_provider "aws" {
  override_during = plan

  mock_data "aws_vpc" {
    defaults = { id = "vpc-0000000000000mock" }
  }
  mock_data "aws_subnet" {
    defaults = {
      id                = "subnet-0000000000000mock"
      vpc_id            = "vpc-0000000000000mock"
      availability_zone = "us-east-1a"
    }
  }
  mock_data "aws_ssm_parameter" {
    defaults = {
      insecure_value = "ami-0000000000000aaaa"
      type           = "String"
    }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-0000000000000mock" }
  }
  mock_resource "aws_ebs_volume" {
    defaults = { id = "vol-0123456789abcdef0" }
  }
  mock_resource "aws_instance" {
    defaults = {
      id         = "i-0000000000000mock"
      public_dns = "ec2-198-51-100-10.compute-1.amazonaws.com"
      public_ip  = "198.51.100.10"
    }
  }
  mock_resource "aws_ecr_repository" {
    defaults = {
      repository_url = "123456789012.dkr.ecr.us-east-1.amazonaws.com/playas-economica/backend"
    }
  }
}

run "discos_cifrados" {
  command = plan

  assert {
    condition     = length(aws_instance.app.root_block_device) == 1 && alltrue([for d in aws_instance.app.root_block_device : d.encrypted == true])
    error_message = "El disco raíz debe estar cifrado"
  }
  assert {
    condition = alltrue([
      for d in aws_instance.app.root_block_device :
      d.volume_type == "gp3" && d.delete_on_termination == true
    ])
    error_message = "El disco raíz debe ser gp3 y desechable"
  }
  assert {
    condition     = aws_ebs_volume.data.encrypted == true
    error_message = "El disco de datos debe estar cifrado"
  }
  assert {
    condition     = aws_ebs_volume.data.size == 10 && aws_ebs_volume.data.type == "gp3"
    error_message = "El disco de datos debe ser de 10 GB gp3"
  }
  assert {
    condition     = aws_ebs_volume.data.availability_zone == "us-east-1a"
    error_message = "El disco de datos debe estar en la AZ de la subred de la instancia"
  }
  assert {
    condition     = aws_ebs_volume.data.tags["Name"] == "playas-economica-data"
    error_message = "El disco de datos debe llevar la etiqueta Name"
  }
  assert {
    condition = (
      aws_volume_attachment.data.device_name == "/dev/sdf" &&
      aws_volume_attachment.data.volume_id == aws_ebs_volume.data.id &&
      aws_volume_attachment.data.instance_id == aws_instance.app.id
    )
    error_message = "El disco de datos debe adjuntarse a la instancia como /dev/sdf"
  }
}

run "sg_solo_http_80" {
  command = plan

  assert {
    condition     = length(aws_security_group.app.ingress) == 1
    error_message = "El SG debe tener una única regla de entrada"
  }
  assert {
    condition = alltrue([
      for r in aws_security_group.app.ingress :
      r.from_port == 80 && r.to_port == 80 && r.protocol == "tcp"
    ])
    error_message = "La única entrada permitida es tcp 80"
  }
  assert {
    condition = alltrue([
      for r in aws_security_group.app.ingress : alltrue([
        for p in [22, 8000, 11434] : !(r.from_port <= p && p <= r.to_port)
      ])
    ])
    error_message = "Los puertos 22, 8000 y 11434 no pueden estar abiertos"
  }
  assert {
    condition = alltrue([
      for r in aws_security_group.app.ingress :
      r.cidr_blocks == tolist(["0.0.0.0/0"]) && length(coalesce(r.ipv6_cidr_blocks, [])) == 0 && length(coalesce(r.security_groups, [])) == 0
    ])
    error_message = "Por defecto el 80 se abre solo a app_ingress_cidrs (0.0.0.0/0)"
  }
  assert {
    condition = length(aws_security_group.app.egress) == 1 && alltrue([
      for r in aws_security_group.app.egress : r.protocol == "-1" && r.cidr_blocks == tolist(["0.0.0.0/0"])
    ])
    error_message = "La salida debe estar abierta"
  }
  assert {
    condition     = aws_security_group.app.vpc_id == "vpc-0000000000000mock"
    error_message = "El SG debe crearse en la VPC por defecto"
  }
}

run "sg_cidrs_restringidos" {
  command = plan
  variables {
    app_ingress_cidrs = ["203.0.113.10/32", "198.51.100.0/24"]
  }

  assert {
    condition = alltrue([
      for r in aws_security_group.app.ingress :
      r.from_port == 80 && r.to_port == 80 && r.cidr_blocks == tolist(["203.0.113.10/32", "198.51.100.0/24"])
    ])
    error_message = "El 80 debe abrirse solo a los CIDR indicados"
  }
}

run "instancia" {
  command = plan

  assert {
    condition     = aws_instance.app.instance_type == "t3.medium"
    error_message = "El tipo por defecto es t3.medium"
  }
  assert {
    condition     = length(aws_instance.app.credit_specification) == 1 && alltrue([for c in aws_instance.app.credit_specification : c.cpu_credits == "standard"])
    error_message = "cpu_credits debe ser standard"
  }
  assert {
    condition = length(aws_instance.app.metadata_options) == 1 && alltrue([
      for m in aws_instance.app.metadata_options :
      m.http_tokens == "required" && m.http_endpoint == "enabled" && m.http_put_response_hop_limit == 1
    ])
    error_message = "IMDSv2 obligatorio (http_tokens = required), endpoint activo y hop limit 1 (los contenedores no llegan a IMDS)"
  }
  assert {
    condition     = aws_instance.app.associate_public_ip_address == true
    error_message = "La instancia debe recibir IP pública automática (sin EIP)"
  }
  assert {
    condition     = aws_instance.app.iam_instance_profile == "LabInstanceProfile"
    error_message = "Debe usar el perfil existente LabInstanceProfile"
  }
  assert {
    condition     = aws_instance.app.subnet_id == "subnet-0000000000000mock" && aws_instance.app.ami == "ami-0000000000000aaaa"
    error_message = "La instancia debe usar la subred y la AMI de los data sources"
  }
  assert {
    condition     = aws_instance.app.vpc_security_group_ids == toset([aws_security_group.app.id])
    error_message = "La instancia solo debe llevar el SG de la app"
  }
}

run "user_data" {
  command = plan

  assert {
    condition     = strcontains(aws_instance.app.user_data, "nvme-Amazon_Elastic_Block_Store_vol0123456789abcdef0")
    error_message = "El user-data debe localizar el disco de datos por su ID de volumen"
  }
  assert {
    condition     = startswith(aws_instance.app.user_data, "#!/bin/bash") && strcontains(aws_instance.app.user_data, "set -euo pipefail")
    error_message = "El user-data debe ser bash estricto"
  }
  assert {
    condition = alltrue([for s in [
      "/var/lib/playas/bootstrap-done",
      "DATA_MOUNT_POINT=\"/opt/playas-data\"",
      "COMPOSE_VERSION=\"2.40.3\"",
      "sha256sum -c",
      "mkfs.xfs -L",
      "nofail",
    ] : strcontains(aws_instance.app.user_data, s)])
    error_message = "Faltan pasos del user-data (marcador, montaje, compose verificado, formateo con etiqueta)"
  }
  assert {
    condition     = !strcontains(aws_instance.app.user_data, "mkfs.xfs -f") && !strcontains(aws_instance.app.user_data, "mkfs.ext4 -F")
    error_message = "El user-data nunca debe forzar el formateo"
  }
}

run "ecr" {
  command = plan

  assert {
    condition     = toset([for r in aws_ecr_repository.app : r.name]) == toset(["playas-economica/backend", "playas-economica/frontend"])
    error_message = "Debe haber repos backend y frontend"
  }
  assert {
    condition = alltrue([
      for r in aws_ecr_repository.app :
      r.image_tag_mutability == "IMMUTABLE" && r.force_delete == false && alltrue([for s in r.image_scanning_configuration : s.scan_on_push])
    ])
    error_message = "Repos ECR inmutables, sin force_delete y con scan on push"
  }
  assert {
    condition = alltrue([
      for p in aws_ecr_lifecycle_policy.app :
      jsondecode(p.policy).rules[0].selection.countNumber == 3 && jsondecode(p.policy).rules[0].selection.countType == "imageCountMoreThan"
    ])
    error_message = "La política de ciclo de vida debe conservar 3 imágenes"
  }
  assert {
    condition     = length(aws_ecr_lifecycle_policy.app) == 2
    error_message = "Cada repo debe tener su política de ciclo de vida"
  }
}

run "outputs" {
  command = plan

  assert {
    condition     = output.app_url == "http://ec2-198-51-100-10.compute-1.amazonaws.com"
    error_message = "app_url debe ser http://<public_dns>"
  }
  assert {
    condition     = output.health_url == "http://ec2-198-51-100-10.compute-1.amazonaws.com/api/health"
    error_message = "health_url debe ser http://<public_dns>/api/health"
  }
  assert {
    condition     = output.ecr_registry == "123456789012.dkr.ecr.us-east-1.amazonaws.com"
    error_message = "ecr_registry debe ser el host del registro"
  }
  assert {
    condition     = output.region == "us-east-1" && output.availability_zone == "us-east-1a"
    error_message = "region y availability_zone incorrectas"
  }
  assert {
    condition     = output.data_volume_id == "vol-0123456789abcdef0" && output.instance_id == "i-0000000000000mock"
    error_message = "data_volume_id e instance_id incorrectos"
  }
}

run "tipo_no_permitido_rechazado" {
  command = plan
  variables { instance_type = "m5.large" }
  expect_failures = [var.instance_type]
}

run "t3_large_permitido" {
  command = plan
  variables { instance_type = "t3.large" }

  assert {
    condition     = aws_instance.app.instance_type == "t3.large"
    error_message = "t3.large debe aceptarse"
  }
}

run "cidr_ipv6_rechazado" {
  command = plan
  variables { app_ingress_cidrs = ["::/0"] }
  expect_failures = [var.app_ingress_cidrs]
}

run "cidr_invalido_rechazado" {
  command = plan
  variables { app_ingress_cidrs = ["203.0.113.300/32"] }
  expect_failures = [var.app_ingress_cidrs]
}

run "cidrs_vacios_rechazados" {
  command = plan
  variables { app_ingress_cidrs = [] }
  expect_failures = [var.app_ingress_cidrs]
}

run "subred_fuera_de_la_vpc_por_defecto_rechazada" {
  command = plan
  variables { subnet_id = "subnet-0aaaaaaaaaaaaaaaa" }

  override_data {
    target = data.aws_subnet.app
    values = {
      id                = "subnet-0aaaaaaaaaaaaaaaa"
      vpc_id            = "vpc-0bbbbbbbbbbbbbbbb"
      availability_zone = "us-east-1b"
    }
  }

  expect_failures = [data.aws_subnet.app]
}

run "az_us_east_1e_rechazada" {
  command = plan
  variables { availability_zone = "us-east-1e" }
  expect_failures = [var.availability_zone]
}

run "az_us_east_1f_permitida" {
  command = plan
  variables { availability_zone = "us-east-1f" }

  override_data {
    target = data.aws_subnet.app
    values = {
      id                = "subnet-0fffffffffffffff0"
      vpc_id            = "vpc-0000000000000mock"
      availability_zone = "us-east-1f"
    }
  }

  assert {
    condition     = aws_ebs_volume.data.availability_zone == "us-east-1f"
    error_message = "El disco de datos debe seguir la AZ de la subred"
  }
}

run "subred_en_us_east_1e_rechazada" {
  command = plan
  variables { subnet_id = "subnet-0eeeeeeeeeeeeeeee" }

  override_data {
    target = data.aws_subnet.app
    values = {
      id                = "subnet-0eeeeeeeeeeeeeeee"
      vpc_id            = "vpc-0000000000000mock"
      availability_zone = "us-east-1e"
    }
  }

  expect_failures = [data.aws_subnet.app]
}

run "root_volume_size_configurable" {
  command = plan
  variables { root_volume_size = 40 }

  assert {
    condition     = alltrue([for d in aws_instance.app.root_block_device : d.volume_size == 40 && d.encrypted == true])
    error_message = "root_volume_size debe aplicarse al disco raíz, que sigue cifrado"
  }
}

run "root_volume_size_por_defecto_30" {
  command = plan

  assert {
    condition     = aws_instance.app.root_block_device[0].volume_size == 30
    error_message = "Con los valores por defecto el disco raíz debe ser de 30 GB"
  }
}

run "root_volume_size_29_rechazado" {
  command = plan
  variables { root_volume_size = 29 }
  expect_failures = [var.root_volume_size]
}

run "root_volume_size_20_rechazado" {
  command = plan
  variables { root_volume_size = 20 }
  expect_failures = [var.root_volume_size]
}

run "root_volume_size_mayor_de_100_rechazado" {
  command = plan
  variables { root_volume_size = 101 }
  expect_failures = [var.root_volume_size]
}
