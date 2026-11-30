# Contrato con economica/scripts/deploy.sh: no renombrar sin actualizarlo.
# public_dns y public_ip cambian en cada stop/start (sin EIP); el valor del
# State es el de la última lectura (apply o refresh).

output "region" {
  description = "Región de AWS del stack"
  value       = local.region
}

output "instance_id" {
  description = "ID de la EC2 única (destino de los comandos SSM)"
  value       = aws_instance.app.id
}

output "public_dns" {
  description = "DNS público de la EC2 (cambia en cada stop/start)"
  value       = aws_instance.app.public_dns
}

output "public_ip" {
  description = "IP pública automática de la EC2 (cambia en cada stop/start)"
  value       = aws_instance.app.public_ip
}

output "availability_zone" {
  description = "AZ de la EC2 y del disco de datos"
  value       = aws_ebs_volume.data.availability_zone
}

output "data_volume_id" {
  description = "ID del volumen EBS de datos (montado en /opt/playas-data)"
  value       = aws_ebs_volume.data.id
}

output "security_group_id" {
  description = "SG de la EC2 (solo HTTP 80 de entrada)"
  value       = aws_security_group.app.id
}

output "ecr_backend_repository_url" {
  description = "URL del repositorio ECR del backend"
  value       = aws_ecr_repository.app["backend"].repository_url
}

output "ecr_frontend_repository_url" {
  description = "URL del repositorio ECR del frontend"
  value       = aws_ecr_repository.app["frontend"].repository_url
}

output "ecr_registry" {
  description = "Host del registro ECR (<cuenta>.dkr.ecr.<región>.amazonaws.com), para docker login"
  value       = split("/", aws_ecr_repository.app["backend"].repository_url)[0]
}

output "app_url" {
  description = "URL HTTP de la aplicación"
  value       = "http://${aws_instance.app.public_dns}"
}

output "health_url" {
  description = "URL del health check del backend a través de nginx"
  value       = "http://${aws_instance.app.public_dns}/api/health"
}
