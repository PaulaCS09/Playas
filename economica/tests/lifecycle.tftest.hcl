# Ciclo de vida sin AWS (provider simulado).
# Ejecutar desde economica/: terraform init -backend=false && terraform test
#
# Qué NO cubre: prevent_destroy en aws_ebs_volume.data. Un plan que destruye o
# reemplaza el volumen falla con "Instance cannot be destroyed", pero ese error
# no es un objeto comprobable con expect_failures (se probó con
# plan_options { replace = [aws_ebs_volume.data] }: el run falla). Se comprueba
# por análisis estático (pytest de qa-engineer) y en la revisión del plan.
# Tampoco detecta reemplazos por atributos ForceNew del provider real (p. ej.
# availability_zone del volumen), que el mock no conoce.

mock_provider "aws" {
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
}

run "crear" {
  command = apply
}

# ignore_changes = [ami]: una AMI más reciente de AL2023 no cambia (ni
# reemplaza) la instancia, y por tanto no toca el disco de datos adjunto.
run "ami_nueva_no_cambia_la_instancia" {
  command = plan

  override_data {
    target = data.aws_ssm_parameter.al2023_ami
    values = { insecure_value = "ami-0000000000000bbbb", type = "String" }
  }

  assert {
    condition     = aws_instance.app.ami == "ami-0000000000000aaaa"
    error_message = "Una AMI nueva no debe modificar la instancia (ignore_changes = [ami])"
  }
  assert {
    condition     = aws_instance.app.id == run.crear.instance_id && aws_ebs_volume.data.id == run.crear.data_volume_id
    error_message = "La instancia y el disco de datos no deben reemplazarse"
  }
}

# Cambiar el tipo de instancia (p. ej. a t3.large por memoria) no debe
# reemplazar el disco de datos.
run "cambio_de_tipo_conserva_el_disco" {
  command = plan
  variables { instance_type = "t3.large" }

  assert {
    condition     = aws_ebs_volume.data.id == run.crear.data_volume_id
    error_message = "Cambiar instance_type no debe reemplazar el disco de datos"
  }
}
