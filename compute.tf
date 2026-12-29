locals {
  vms = {
    app = { shape = var.app_shape, image = var.image_id_x86, flex = false, fd = "FAULT-DOMAIN-2" }
    db  = { shape = "VM.Standard.A1.Flex", image = var.image_id_arm, flex = true, fd = "FAULT-DOMAIN-3" }
  }
}

# PostgreSQL: VM A1 privada + volume de dados separado (sobrevive à troca da VM).
resource "oci_core_volume" "pgdata" {
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "candidate-pgdata"
  size_in_gbs         = var.db_data_volume_gbs
  vpus_per_gb         = 10

  lifecycle {
    precondition {
      condition     = !var.enforce_always_free_storage || local.total_block_storage_gbs <= 200
      error_message = "Boot (2 VMs) + volume de dados excedem 200 GB da franquia Always Free; ajuste tamanhos ou desligue enforce_always_free_storage conscientemente."
    }
  }
}

resource "oci_core_instance" "vm" {
  for_each            = local.vms
  availability_domain = var.availability_domain
  fault_domain        = each.value.fd
  compartment_id      = var.compartment_id
  display_name        = "candidate-${each.key}"
  shape               = each.value.shape

  # Requer criptografia em trânsito de volumes paravirtualizados (confirmar suporte por shape no plan).
  is_pv_encryption_in_transit_enabled = true

  dynamic "shape_config" {
    for_each = each.value.flex ? [1] : []
    content {
      ocpus         = var.db_ocpus
      memory_in_gbs = var.db_memory_gbs
    }
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.tier[each.key].id
    assign_public_ip = false
    nsg_ids          = [local.nsg[each.key]]
    hostname_label   = each.key
    private_ip       = local.private_ip[each.key]
  }

  source_details {
    source_type             = "image"
    source_id               = each.value.image
    boot_volume_size_in_gbs = var.boot_volume_gbs
  }

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  agent_config {
    plugins_config {
      name          = "Bastion"
      desired_state = "ENABLED"
    }
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = base64encode(local.user_data[each.key])
  }
}

locals {
  # IPs privados determinísticos para evitar dependência circular proxy→app→db.
  private_ip = {
    app = cidrhost(local.subnets.app.cidr, 10)
    db  = cidrhost(local.subnets.db.cidr, 10)
  }

  user_data = {
    app = join("\n", [templatefile("${path.module}/templates/app.sh.tftpl", {
      app_port  = var.app_port
      db_ip     = local.private_ip.db
      db_port   = local.db_port
      secret_id = var.db_secret_id
      }), templatefile("${path.module}/templates/proxy.sh.tftpl", {
      app_ip    = "127.0.0.1"
      app_port  = var.app_port
      lb_cidr   = local.subnets.lb.cidr
      http_port = local.proxy_port
    })])
    db = templatefile("${path.module}/templates/db.sh.tftpl", {
      db_port         = local.db_port
      app_cidr        = local.subnets.app.cidr
      secret_id       = var.db_secret_id
      namespace       = var.object_storage_namespace
      bucket          = var.bucket_name
      backup_hour_utc = format("%02d", var.backup_hour_utc)
    })
  }
}

resource "oci_core_volume_attachment" "pgdata" {
  attachment_type                     = "paravirtualized"
  instance_id                         = oci_core_instance.vm["db"].id
  volume_id                           = oci_core_volume.pgdata.id
  device                              = "/dev/oracleoci/oraclevdb"
  is_pv_encryption_in_transit_enabled = true
}
