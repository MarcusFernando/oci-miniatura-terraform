# Testes com provider simulado: sem credenciais, sem rede OCI, sem segredos reais.
# Validam a lógica do Terraform, não o comportamento/quotas/preços da OCI.
mock_provider "oci" {}

override_data {
  target = data.oci_core_services.all
  values = {
    services = [{
      id          = "ocid1.service.oc1..example"
      name        = "All EXA Services In Oracle Services Network"
      cidr_block  = "all-exa-services-in-oracle-services-network"
      description = "example"
    }]
  }
}

variables {
  region                   = "example-region-1"
  tenancy_ocid             = "ocid1.tenancy.oc1..example"
  compartment_id           = "ocid1.compartment.oc1..example"
  availability_domain      = "example-ad"
  image_id_x86             = "ocid1.image.oc1..examplex86"
  image_id_arm             = "ocid1.image.oc1..examplearm"
  ssh_public_key           = "ssh-ed25519 AAAAexample"
  object_storage_namespace = "example"
  bucket_name              = "example-backups"
  bastion_client_cidrs     = ["192.0.2.0/24"]
  operator_group_name      = "example-operators"
  db_secret_id             = "ocid1.vaultsecret.oc1..example"
  tls_certificate_id       = "ocid1.certificate.oc1..example"
}

run "default_secure_topology" {
  command = plan

  assert {
    condition     = length(oci_core_nat_gateway.main) == 0 && length(module.waf) == 0
    error_message = "NAT e WAF devem estar desligados por padrão."
  }
  assert {
    condition     = anytrue([for r in oci_core_route_table.private.route_rules : r.destination_type == "SERVICE_CIDR_BLOCK"]) && !anytrue([for r in oci_core_route_table.private.route_rules : r.destination == "0.0.0.0/0"])
    error_message = "Rota privada deve usar Service Gateway e não ter rota default."
  }
  assert {
    condition     = alltrue([for vm in oci_core_instance.vm : vm.create_vnic_details[0].assign_public_ip == "false"])
    error_message = "App e banco devem ser privados."
  }
  assert {
    condition     = alltrue([for k, s in oci_core_subnet.tier : s.prohibit_public_ip_on_vnic == (k != "lb")])
    error_message = "Só a sub-rede do LB pode ser pública."
  }
  # Garantia estrutural conservadora: não aceitar segunda declaração de regra NSG
  # nos arquivos Terraform locais; regras são necessariamente do recurso auditado.
  assert {
    condition     = sum([for f in fileset(path.module, "**/*.tf") : length(regexall("(?m)^[[:space:]]*resource[[:space:]]+\"oci_core_network_security_group_security_rule\"", file("${path.module}/${f}")))]) == 1
    error_message = "Todas as regras NSG devem estar no único recurso controlado; declaração adicional não é permitida."
  }
  assert {
    condition     = alltrue([for k, r in local.nsg_rules : r.peer != "0.0.0.0/0" || k == "lb_in" if r.dir == "INGRESS" && r.type == "CIDR_BLOCK"]) && oci_core_network_security_group_security_rule.rule["lb_in"].source == "0.0.0.0/0" && oci_core_network_security_group_security_rule.rule["lb_in"].tcp_options[0].destination_port_range[0].min == 443 && oci_core_network_security_group_security_rule.rule["lb_in"].tcp_options[0].destination_port_range[0].max == 443 && oci_core_network_security_group_security_rule.rule["lb_in"].protocol == "6"
    error_message = "Única ingress 0.0.0.0/0 deve ser TCP/443 no LB."
  }
  assert {
    condition     = oci_load_balancer_listener.public.port == 443 && length(oci_load_balancer_listener.public.ssl_configuration) == 1
    error_message = "Listener deve ser HTTPS/443 com certificado."
  }
  assert {
    condition     = toset(oci_load_balancer_listener.public.ssl_configuration[0].protocols) == toset(["TLSv1.2", "TLSv1.3"])
    error_message = "TLS deve aceitar apenas versões 1.2 e 1.3."
  }
  assert {
    condition     = alltrue([for vm in oci_core_instance.vm : vm.is_pv_encryption_in_transit_enabled && vm.instance_options[0].are_legacy_imds_endpoints_disabled]) && oci_core_volume_attachment.pgdata.is_pv_encryption_in_transit_enabled
    error_message = "Criptografia em trânsito e desativação do IMDS legado são obrigatórias."
  }
  assert {
    condition     = strcontains(base64decode(oci_core_instance.vm["db"].metadata["user_data"]), "systemctl enable --now candidate-pg-backup.timer")
    error_message = "Timer de backup deve ser habilitado."
  }
  assert {
    condition     = oci_load_balancer_backend.proxy.port == 80 && oci_load_balancer_load_balancer.main.shape_details[0].maximum_bandwidth_in_mbps == 10
    error_message = "LB 10 Mbps deve apontar para o proxy."
  }
  assert {
    condition     = oci_core_instance.vm["db"].shape == "VM.Standard.A1.Flex" && oci_core_instance.vm["app"].shape == "VM.Standard.E2.1.Micro"
    error_message = "Shapes devem ser os elegíveis ao Always Free."
  }
  assert {
    condition     = tonumber(oci_core_volume.pgdata.size_in_gbs) + sum([for vm in oci_core_instance.vm : tonumber(vm.source_details[0].boot_volume_size_in_gbs)]) <= 200
    error_message = "Armazenamento em bloco deve caber em 200 GB."
  }
  assert {
    condition     = oci_objectstorage_bucket.backups.access_type == "NoPublicAccess" && oci_objectstorage_bucket.backups.versioning == "Enabled"
    error_message = "Bucket de backup deve ser privado e versionado."
  }
  assert {
    condition     = strcontains(base64decode(oci_core_instance.vm["db"].metadata["user_data"]), "candidate-pg-backup.timer") && !strcontains(base64decode(oci_core_instance.vm["db"].metadata["user_data"]), "PASSWORD '")
    error_message = "user_data do banco deve agendar backup e não conter senha literal."
  }
  assert {
    condition     = toset([for r in oci_core_security_list.mgmt.egress_security_rules : r.destination]) == toset([local.subnets.app.cidr, local.subnets.db.cidr]) && alltrue([for r in oci_core_security_list.mgmt.egress_security_rules : r.protocol == "6" && r.tcp_options[0].min == 22 && r.tcp_options[0].max == 22]) && length(oci_core_security_list.mgmt.ingress_security_rules) == 0
    error_message = "A sub-rede do Bastion deve ter só saída SSH para app e banco."
  }
  assert {
    condition     = strcontains(base64decode(oci_core_instance.vm["app"].metadata["user_data"]), "TimeoutStartSec=2100") && strcontains(base64decode(oci_core_instance.vm["app"].metadata["user_data"]), "systemctl start --no-block candidate-app")
    error_message = "O app deve esperar o segredo sem travar a instalação do Nginx."
  }
}

run "optional_waf_and_nat_enabled" {
  command = plan
  variables {
    enable_waf         = true
    enable_nat_gateway = true
  }
  assert {
    condition     = length(module.waf) == 1 && length(oci_core_nat_gateway.main) == 1 && length(oci_logging_log.service) == 3
    error_message = "Com flags ligadas, WAF, NAT e log de WAF devem existir."
  }
  assert {
    condition     = anytrue([for r in oci_core_route_table.private.route_rules : r.destination == "0.0.0.0/0"])
    error_message = "NAT ligado deve adicionar rota default privada."
  }
}

run "reject_http_without_flag" {
  command = plan
  variables {
    tls_certificate_id = null
  }
  expect_failures = [oci_load_balancer_listener.public]
}

run "http_lab_explicit" {
  command = plan
  variables {
    tls_certificate_id  = null
    allow_insecure_http = true
  }
  assert {
    condition     = oci_load_balancer_listener.public.port == 80 && length(oci_load_balancer_listener.public.ssl_configuration) == 0
    error_message = "Modo laboratório deve usar HTTP/80 sem TLS."
  }
}

run "reject_storage_over_free" {
  command = plan
  variables {
    db_data_volume_gbs = 150
  }
  expect_failures = [oci_core_volume.pgdata]
}

run "reject_world_bastion" {
  command = plan
  variables {
    bastion_client_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.bastion_client_cidrs]
}

run "reject_plaintext_secret" {
  command = plan
  variables {
    db_secret_id = "senha-em-claro"
  }
  expect_failures = [var.db_secret_id]
}
