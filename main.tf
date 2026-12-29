terraform {
  required_version = ">= 1.7.0, < 2.0.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 6.0"
    }
  }
}

provider "oci" {
  region = var.region
}

locals {
  tls_enabled   = var.tls_certificate_id != null
  listener_port = local.tls_enabled ? 443 : 80
  proxy_port    = 80
  db_port       = 5432

  vcn_cidr = "10.40.0.0/16"
  # Sub-redes: LB público; app com proxy, dados e gestão (Bastion) privados.
  subnets = {
    lb   = { cidr = "10.40.0.0/24", public = true }
    app  = { cidr = "10.40.2.0/24", public = false }
    db   = { cidr = "10.40.3.0/24", public = false }
    mgmt = { cidr = "10.40.4.0/24", public = false }
  }

  # 2 VMs (app com proxy, db) com boot de mesmo tamanho + volume de dados do PostgreSQL.
  total_block_storage_gbs = 2 * var.boot_volume_gbs + var.db_data_volume_gbs

  # Rótulo CIDR "All <region> Services In Oracle Services Network" (inclui Object Storage,
  # Vault/Secrets e yum regional).
  osn_cidr = data.oci_core_services.all.services[0].cidr_block
}

data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}
