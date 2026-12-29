variable "region" {
  type        = string
  description = "Região OCI. Para franquia Always Free, deve ser a home region da tenancy."
}

variable "tenancy_ocid" {
  type        = string
  description = "OCID da tenancy (dynamic groups do domínio padrão são criados na raiz)."
}

variable "compartment_id" { type = string }
variable "availability_domain" { type = string }

variable "image_id_x86" {
  type        = string
  description = "Imagem Oracle Linux 9 x86_64 compatível com VM.Standard.E2.1.Micro (app com proxy)."
}

variable "image_id_arm" {
  type        = string
  description = "Imagem Oracle Linux 9 aarch64 compatível com VM.Standard.A1.Flex (PostgreSQL)."
}

variable "ssh_public_key" {
  type        = string
  description = "Chave SSH PÚBLICA para sessões via OCI Bastion."
}

variable "object_storage_namespace" { type = string }

variable "bucket_name" {
  type        = string
  description = "Bucket privado de backups lógicos do PostgreSQL."
}

variable "bastion_client_cidrs" {
  type = list(string)
  validation {
    condition     = length(var.bastion_client_cidrs) > 0 && alltrue([for cidr in var.bastion_client_cidrs : can(cidrhost(cidr, 0)) && !endswith(cidr, "/0")])
    error_message = "Informe CIDRs válidos e restritos para o Bastion (nenhum /0)."
  }
}

variable "operator_group_name" {
  type        = string
  description = "Grupo IAM já existente de operadores (Bastion e leitura/restauração de backups)."
}

variable "db_secret_id" {
  type        = string
  description = "OCID de um segredo do OCI Vault, criado FORA do Terraform, com a senha do papel 'app' do PostgreSQL. Evita senha no state."
  validation {
    condition     = startswith(var.db_secret_id, "ocid1.vaultsecret.")
    error_message = "db_secret_id deve ser o OCID de um segredo do OCI Vault (ocid1.vaultsecret...)."
  }
}

# ---------------------------------------------------------------- TLS / borda

variable "tls_certificate_id" {
  type        = string
  default     = null
  description = "OCID de certificado do OCI Certificates para o listener HTTPS 443. Sem ele, só é aceito HTTP se allow_insecure_http = true."
}

variable "allow_insecure_http" {
  type        = bool
  default     = false
  description = "Somente laboratório: permite listener HTTP/80 sem TLS quando não há certificado."
}

variable "enable_waf" {
  type        = bool
  default     = false
  description = "WAF regional OCI no LB. Desligado por padrão; elegibilidade/custo em tenancy só Always Free não comprovados."
}

variable "waf_rate_limit_requests" {
  type    = number
  default = 300
  validation {
    condition     = var.waf_rate_limit_requests >= 1
    error_message = "waf_rate_limit_requests deve ser >= 1."
  }
}

variable "enable_nat_gateway" {
  type        = bool
  default     = false
  description = "NAT opcional para saída à internet. Desligado: Service Gateway cobre yum regional e serviços OCI; preço/quota do NAT em Always Free não comprovados."
}

# ---------------------------------------------------------------- Compute

variable "app_shape" {
  type    = string
  default = "VM.Standard.E2.1.Micro"
}

variable "db_ocpus" {
  type    = number
  default = 1
  validation {
    condition     = var.db_ocpus >= 1 && var.db_ocpus <= 2
    error_message = "db_ocpus deve ficar entre 1 e 2 (limite conservador da franquia A1)."
  }
}

variable "db_memory_gbs" {
  type    = number
  default = 6
  validation {
    condition     = var.db_memory_gbs >= 1 && var.db_memory_gbs <= 12
    error_message = "db_memory_gbs deve ficar entre 1 e 12 (limite conservador da franquia A1)."
  }
}

variable "boot_volume_gbs" {
  type    = number
  default = 50
  validation {
    condition     = var.boot_volume_gbs >= 50
    error_message = "boot_volume_gbs >= 50 (padrão documentado; o mínimo citado de 47 GB não é usado)."
  }
}

variable "db_data_volume_gbs" {
  type    = number
  default = 50
  validation {
    condition     = var.db_data_volume_gbs >= 50
    error_message = "Block volume OCI tem mínimo de 50 GB."
  }
}

variable "enforce_always_free_storage" {
  type        = bool
  default     = true
  description = "Bloqueia plano se boot (2 VMs) + volume de dados excederem 200 GB."
}

variable "app_port" {
  type    = number
  default = 8080
  validation {
    condition     = var.app_port >= 1024 && var.app_port <= 65535 && floor(var.app_port) == var.app_port
    error_message = "app_port deve ser porta TCP não privilegiada válida."
  }
}

# ---------------------------------------------------------------- Backup / logs

variable "backup_hour_utc" {
  type    = number
  default = 3
  validation {
    condition     = var.backup_hour_utc >= 0 && var.backup_hour_utc <= 23 && floor(var.backup_hour_utc) == var.backup_hour_utc
    error_message = "backup_hour_utc entre 0 e 23."
  }
}

variable "backup_retention_days" {
  type    = number
  default = 14
  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 365
    error_message = "backup_retention_days entre 1 e 365."
  }
}

variable "log_retention_days" {
  type    = number
  default = 30
  validation {
    condition     = contains([30, 60, 90, 120, 150, 180], var.log_retention_days)
    error_message = "OCI Logging aceita retenção em múltiplos de 30 até 180 dias."
  }
}


variable "previous_version_retention_days" {
  type    = number
  default = 14
  validation {
    condition     = var.previous_version_retention_days >= 1 && floor(var.previous_version_retention_days) == var.previous_version_retention_days
    error_message = "previous_version_retention_days deve ser inteiro positivo."
  }
}

variable "enable_immutable_backup_bucket" {
  type        = bool
  default     = false
  description = "Cria bucket adicional privado com retention rule não travada; não copia objetos automaticamente."
}

variable "immutable_retention_days" {
  type    = number
  default = 14
  validation {
    condition     = var.immutable_retention_days >= 1 && floor(var.immutable_retention_days) == var.immutable_retention_days
    error_message = "immutable_retention_days deve ser inteiro positivo."
  }
}
