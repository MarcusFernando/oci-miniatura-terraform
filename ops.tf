# Backup, IAM, acesso administrativo, logs e saídas.

# ---------------------------------------------------------------- Backup (Object Storage)

resource "oci_objectstorage_bucket" "backups" {
  compartment_id        = var.compartment_id
  namespace             = var.object_storage_namespace
  name                  = var.bucket_name
  access_type           = "NoPublicAccess"
  storage_tier          = "Standard"
  versioning            = "Enabled"
  object_events_enabled = true
}

# Opcional: regra NÃO bloqueada e sem versionamento; não recebe cópias automaticamente.
resource "oci_objectstorage_bucket" "immutable_backups" {
  count          = var.enable_immutable_backup_bucket ? 1 : 0
  compartment_id = var.compartment_id
  namespace      = var.object_storage_namespace
  name           = "${var.bucket_name}-immutable"
  access_type    = "NoPublicAccess"
  storage_tier   = "Standard"
  versioning     = "Disabled"

  retention_rules {
    display_name = "backup-retention-unlocked"
    duration {
      time_amount = var.immutable_retention_days
      time_unit   = "DAYS"
    }
  }
}

# Necessária para o serviço Object Storage executar as regras de ciclo de vida.
resource "oci_identity_policy" "objectstorage_service" {
  compartment_id = var.compartment_id
  name           = "candidate-objectstorage-lifecycle"
  description    = "Object Storage executa lifecycle (expiração de backups) neste compartment"
  statements = [
    "Allow service objectstorage-${var.region} to manage object-family in compartment id ${var.compartment_id}",
  ]
}

# Retenção finita para caber nos 20 GB da franquia; inclui versões anteriores.
resource "oci_objectstorage_object_lifecycle_policy" "backups" {
  namespace = var.object_storage_namespace
  bucket    = oci_objectstorage_bucket.backups.name

  rules {
    name        = "expire-postgres-dumps"
    action      = "DELETE"
    is_enabled  = true
    target      = "objects"
    time_amount = var.backup_retention_days
    time_unit   = "DAYS"
    object_name_filter {
      inclusion_prefixes = ["postgres/"]
    }
  }

  rules {
    name        = "expire-previous-versions"
    action      = "DELETE"
    is_enabled  = true
    target      = "previous-object-versions"
    time_amount = var.previous_version_retention_days
    time_unit   = "DAYS"
  }

  depends_on = [oci_identity_policy.objectstorage_service]
}

# ---------------------------------------------------------------- IAM de workload (instance principal)
# Dynamic groups do domínio padrão; em tenancies com Identity Domains, confirmar compatibilidade.

resource "oci_identity_dynamic_group" "workload" {
  for_each       = toset(["app", "db"])
  compartment_id = var.tenancy_ocid
  name           = "candidate-${each.key}"
  description    = "Instância ${each.key} do candidato"
  matching_rule  = "Any {instance.id = '${oci_core_instance.vm[each.key].id}'}"
}

resource "oci_identity_policy" "workload" {
  compartment_id = var.compartment_id
  name           = "candidate-workload"
  description    = "Menor privilégio: leitura de um segredo e escrita/leitura sem exclusão no bucket de backup"
  statements = [
    "Allow dynamic-group ${oci_identity_dynamic_group.workload["app"].name} to read secret-bundles in compartment id ${var.compartment_id} where target.secret.id = '${var.db_secret_id}'",
    "Allow dynamic-group ${oci_identity_dynamic_group.workload["db"].name} to read secret-bundles in compartment id ${var.compartment_id} where target.secret.id = '${var.db_secret_id}'",
    "Allow dynamic-group ${oci_identity_dynamic_group.workload["db"].name} to manage objects in compartment id ${var.compartment_id} where all {target.bucket.name = '${var.bucket_name}', any {request.permission = 'OBJECT_CREATE', request.permission = 'OBJECT_INSPECT', request.permission = 'OBJECT_READ'}}",
  ]
}

# ---------------------------------------------------------------- Acesso administrativo

resource "oci_bastion_bastion" "main" {
  bastion_type                 = "STANDARD"
  compartment_id               = var.compartment_id
  name                         = "candidatebastion"
  target_subnet_id             = oci_core_subnet.tier["mgmt"].id
  client_cidr_block_allow_list = var.bastion_client_cidrs
  max_session_ttl_in_seconds   = 3600
}

resource "oci_identity_policy" "operators" {
  compartment_id = var.compartment_id
  name           = "candidate-bastion-operators"
  description    = "Sessões Bastion e leitura de backups para restauração"
  statements = [
    "Allow group ${var.operator_group_name} to use bastion in compartment id ${var.compartment_id}",
    "Allow group ${var.operator_group_name} to manage bastion-session in compartment id ${var.compartment_id}",
    "Allow group ${var.operator_group_name} to read instance-family in compartment id ${var.compartment_id}",
    "Allow group ${var.operator_group_name} to read virtual-network-family in compartment id ${var.compartment_id}",
    "Allow group ${var.operator_group_name} to read instance-agent-plugins in compartment id ${var.compartment_id}",
    "Allow group ${var.operator_group_name} to read objects in compartment id ${var.compartment_id} where target.bucket.name = '${var.bucket_name}'",
  ]
}

# ---------------------------------------------------------------- Logs

resource "oci_logging_log_group" "main" {
  compartment_id = var.compartment_id
  display_name   = "candidate-logs"
}

locals {
  service_logs = merge(
    {
      lb_access = { service = "loadbalancer", category = "access", resource = oci_load_balancer_load_balancer.main.id }
      lb_error  = { service = "loadbalancer", category = "error", resource = oci_load_balancer_load_balancer.main.id }
    },
    var.enable_waf ? { waf = { service = "waf", category = "all", resource = module.waf[0].id } } : {}
  )
}

resource "oci_logging_log" "service" {
  for_each           = local.service_logs
  display_name       = "candidate-${replace(each.key, "_", "-")}"
  log_group_id       = oci_logging_log_group.main.id
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = var.log_retention_days
  configuration {
    source {
      category    = each.value.category
      resource    = each.value.resource
      service     = each.value.service
      source_type = "OCISERVICE"
    }
  }
}

# ---------------------------------------------------------------- Saídas

output "lb_ip_addresses" {
  value = oci_load_balancer_load_balancer.main.ip_address_details
}

output "listener" {
  value = { port = local.listener_port, tls = local.tls_enabled }
}

output "private_ips" {
  value = local.private_ip
}

output "bastion_id" {
  value = oci_bastion_bastion.main.id
}

output "backup_bucket" {
  value = oci_objectstorage_bucket.backups.name
}

output "optional_features" {
  value = { waf = var.enable_waf, nat_gateway = var.enable_nat_gateway }
}
