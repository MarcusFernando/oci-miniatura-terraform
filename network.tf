resource "oci_core_vcn" "main" {
  compartment_id = var.compartment_id
  cidr_blocks    = [local.vcn_cidr]
  display_name   = "candidate-vcn"
  dns_label      = "candidate"
}

# A security list padrão da VCN vem com SSH 0.0.0.0/0; é esvaziada e não é usada.
resource "oci_core_default_security_list" "default" {
  manage_default_resource_id = oci_core_vcn.main.default_security_list_id
  display_name               = "candidate-default-empty"
}

# Security list vazia: nas sub-redes lb, app e db o controle é feito por NSG.
resource "oci_core_security_list" "empty" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-empty"
}

# O endpoint do Bastion não aceita NSG: a saída SSH dele até as VMs fica na security list.
resource "oci_core_security_list" "mgmt" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-mgmt"

  dynamic "egress_security_rules" {
    for_each = toset([local.subnets.app.cidr, local.subnets.db.cidr])
    content {
      destination      = egress_security_rules.value
      destination_type = "CIDR_BLOCK"
      protocol         = "6"
      stateless        = false
      tcp_options {
        min = 22
        max = 22
      }
    }
  }
}

resource "oci_core_internet_gateway" "main" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-igw"
  enabled        = true
}

# Service Gateway: acesso privado (sem internet) a Object Storage, Vault/Secrets,
# Logging e yum regional.
resource "oci_core_service_gateway" "main" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-sgw"
  services {
    service_id = data.oci_core_services.all.services[0].id
  }
}

# NAT opcional e desligado por padrão: preço e quota em tenancy só Always Free não comprovados.
resource "oci_core_nat_gateway" "main" {
  count          = var.enable_nat_gateway ? 1 : 0
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-nat"
  block_traffic  = false
}

resource "oci_core_route_table" "public" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-rt-public"
  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.main.id
  }
}

resource "oci_core_route_table" "private" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-rt-private"
  route_rules {
    destination       = local.osn_cidr
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.main.id
  }
  dynamic "route_rules" {
    for_each = var.enable_nat_gateway ? [1] : []
    content {
      destination       = "0.0.0.0/0"
      destination_type  = "CIDR_BLOCK"
      network_entity_id = oci_core_nat_gateway.main[0].id
    }
  }
}

resource "oci_core_subnet" "tier" {
  for_each                   = local.subnets
  compartment_id             = var.compartment_id
  vcn_id                     = oci_core_vcn.main.id
  cidr_block                 = each.value.cidr
  display_name               = "candidate-${each.key}"
  dns_label                  = each.key
  route_table_id             = each.value.public ? oci_core_route_table.public.id : oci_core_route_table.private.id
  security_list_ids          = [each.key == "mgmt" ? oci_core_security_list.mgmt.id : oci_core_security_list.empty.id]
  prohibit_public_ip_on_vnic = !each.value.public
}

resource "oci_core_network_security_group" "tier" {
  for_each       = toset(["lb", "app", "db"])
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "candidate-${each.key}"
}

locals {
  nsg = { for k, v in oci_core_network_security_group.tier : k => v.id }

  # Regras stateful (retorno implícito). proto: "6" TCP, "17" UDP.
  # Única origem 0.0.0.0/0 é a porta do listener (443 com TLS; 80 só em laboratório).
  base_rules = {
    lb_in     = { nsg = "lb", dir = "INGRESS", peer = "0.0.0.0/0", type = "CIDR_BLOCK", proto = "6", port = local.listener_port }
    lb_to_app = { nsg = "lb", dir = "EGRESS", peer = local.nsg["app"], type = "NETWORK_SECURITY_GROUP", proto = "6", port = local.proxy_port }
    app_in    = { nsg = "app", dir = "INGRESS", peer = local.nsg["lb"], type = "NETWORK_SECURITY_GROUP", proto = "6", port = local.proxy_port }
    app_db    = { nsg = "app", dir = "EGRESS", peer = local.nsg["db"], type = "NETWORK_SECURITY_GROUP", proto = "6", port = local.db_port }
    db_in     = { nsg = "db", dir = "INGRESS", peer = local.nsg["app"], type = "NETWORK_SECURITY_GROUP", proto = "6", port = local.db_port }
  }

  # Por VM privada: SSH só a partir da sub-rede de gestão (endpoint Bastion), HTTPS/HTTP para
  # serviços Oracle via SGW (yum regional usa HTTP/HTTPS), DNS/NTP/IMDS do link-local OCI.
  per_vm_rules = merge([
    for t in ["app", "db"] : {
      "${t}_ssh"    = { nsg = t, dir = "INGRESS", peer = local.subnets.mgmt.cidr, type = "CIDR_BLOCK", proto = "6", port = 22 }
      "${t}_osn443" = { nsg = t, dir = "EGRESS", peer = local.osn_cidr, type = "SERVICE_CIDR_BLOCK", proto = "6", port = 443 }
      "${t}_osn80"  = { nsg = t, dir = "EGRESS", peer = local.osn_cidr, type = "SERVICE_CIDR_BLOCK", proto = "6", port = 80 }
      "${t}_imds"   = { nsg = t, dir = "EGRESS", peer = "169.254.169.254/32", type = "CIDR_BLOCK", proto = "6", port = 80 }
      "${t}_dns"    = { nsg = t, dir = "EGRESS", peer = "169.254.169.254/32", type = "CIDR_BLOCK", proto = "17", port = 53 }
      "${t}_ntp"    = { nsg = t, dir = "EGRESS", peer = "169.254.169.254/32", type = "CIDR_BLOCK", proto = "17", port = 123 }
    }
  ]...)

  # Só com NAT ligado: saída HTTP/HTTPS para a internet.
  nat_rules = var.enable_nat_gateway ? merge([
    for t in ["app", "db"] : {
      "${t}_inet443" = { nsg = t, dir = "EGRESS", peer = "0.0.0.0/0", type = "CIDR_BLOCK", proto = "6", port = 443 }
      "${t}_inet80"  = { nsg = t, dir = "EGRESS", peer = "0.0.0.0/0", type = "CIDR_BLOCK", proto = "6", port = 80 }
    }
  ]...) : {}

  nsg_rules = merge(local.base_rules, local.per_vm_rules, local.nat_rules)
}

resource "oci_core_network_security_group_security_rule" "rule" {
  for_each                  = local.nsg_rules
  network_security_group_id = local.nsg[each.value.nsg]
  direction                 = each.value.dir
  protocol                  = each.value.proto
  stateless                 = false
  description               = each.key
  source                    = each.value.dir == "INGRESS" ? each.value.peer : null
  source_type               = each.value.dir == "INGRESS" ? each.value.type : null
  destination               = each.value.dir == "EGRESS" ? each.value.peer : null
  destination_type          = each.value.dir == "EGRESS" ? each.value.type : null

  dynamic "tcp_options" {
    for_each = each.value.proto == "6" ? [1] : []
    content {
      destination_port_range {
        min = each.value.port
        max = each.value.port
      }
    }
  }

  dynamic "udp_options" {
    for_each = each.value.proto == "17" ? [1] : []
    content {
      destination_port_range {
        min = each.value.port
        max = each.value.port
      }
    }
  }
}
