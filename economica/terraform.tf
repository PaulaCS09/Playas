terraform {
  required_version = "~> 1.17.1"

  # State remoto en el mismo bucket por cuenta de Learner Lab que los demás
  # stacks (rag-playas-tfstate-<account_id>). El bucket se pasa con
  # -backend-config=<raíz>/backend.hcl (ver backend.hcl.example).
  # use_lockfile bloquea con <key>.tflock en S3. La CI valida con
  # init -backend=false.
  backend "s3" {
    key          = "economica/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}
