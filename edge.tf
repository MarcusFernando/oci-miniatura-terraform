# Borda: [WAF opcional, desligado] -> LB flexível 10 Mbps (TLS) -> proxy.

resource "oci_load_balancer_load_balancer" "main" {
  compartment_id             = var.compartment_id
  display_name               = "candidate-lb"
  shape                      = "flexible"
  is_private                 = false
  subnet_ids                 = [oci_core_subnet.tier["lb"].id]
  network_security_group_ids = [local.nsg["lb"]]
  shape_details {
    minimum_bandwidth_in_mbps = 10
    maximum_bandwidth_in_mbps = 10
  }
}

resource "oci_load_balancer_backend_set" "proxy" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  name             = "proxy"
  policy           = "ROUND_ROBIN"
  health_checker {
    protocol          = "HTTP"
    port              = local.proxy_port
    url_path          = "/healthz"
    return_code       = 200
    interval_ms       = 30000
    timeout_in_millis = 5000
    retries           = 3
  }
}

resource "oci_load_balancer_backend" "proxy" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  backendset_name  = oci_load_balancer_backend_set.proxy.name
  ip_address       = oci_core_instance.vm["app"].private_ip
  port             = local.proxy_port
}

resource "oci_load_balancer_rule_set" "security_headers" {
  count            = local.tls_enabled ? 1 : 0
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  name             = "security_headers"
  items {
    action = "ADD_HTTP_RESPONSE_HEADER"
    header = "Strict-Transport-Security"
    value  = "max-age=31536000"
  }
}

resource "oci_load_balancer_listener" "public" {
  load_balancer_id         = oci_load_balancer_load_balancer.main.id
  name                     = local.tls_enabled ? "https" : "http-lab"
  default_backend_set_name = oci_load_balancer_backend_set.proxy.name
  port                     = local.listener_port
  protocol                 = "HTTP"
  rule_set_names           = local.tls_enabled ? [oci_load_balancer_rule_set.security_headers[0].name] : []

  dynamic "ssl_configuration" {
    for_each = local.tls_enabled ? [1] : []
    content {
      certificate_ids         = [var.tls_certificate_id]
      protocols               = ["TLSv1.2", "TLSv1.3"]
      cipher_suite_name       = "oci-default-http2-tls-12-13-ssl-cipher-suite-v1"
      verify_peer_certificate = false
    }
  }

  lifecycle {
    precondition {
      condition     = local.tls_enabled || var.allow_insecure_http
      error_message = "Informe tls_certificate_id (HTTPS 443). HTTP sem TLS só com allow_insecure_http = true (laboratório)."
    }
  }
}

# WAF regional é módulo opcional, desligado por padrão.
module "waf" {
  count                   = var.enable_waf ? 1 : 0
  source                  = "./modules/waf"
  compartment_id          = var.compartment_id
  load_balancer_id        = oci_load_balancer_load_balancer.main.id
  waf_rate_limit_requests = var.waf_rate_limit_requests
}
