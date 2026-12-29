terraform {
  required_version = ">= 1.7.0, < 2.0.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 6.0"
    }
  }
}
variable "compartment_id" { type = string }
variable "load_balancer_id" { type = string }
variable "waf_rate_limit_requests" { type = number }
# ---------------------------------------------------------------- WAF regional (opcional, desligado)
# Chaves de capability: conferir com `oci waf protection-capability list` antes de ligar.

resource "oci_waf_web_app_firewall_policy" "main" {
  compartment_id = var.compartment_id
  display_name   = "candidate-waf-policy"

  actions {
    name = "allow"
    type = "ALLOW"
  }

  actions {
    name = "block403"
    type = "RETURN_HTTP_RESPONSE"
    code = 403
    body {
      type = "STATIC_TEXT"
      text = "Forbidden"
    }
  }

  actions {
    name = "block429"
    type = "RETURN_HTTP_RESPONSE"
    code = 429
    body {
      type = "STATIC_TEXT"
      text = "Too Many Requests"
    }
  }

  request_rate_limiting {
    rules {
      name        = "rate-limit-per-ip"
      type        = "REQUEST_RATE_LIMITING"
      action_name = "block429"
      configurations {
        period_in_seconds          = 60
        requests_limit             = var.waf_rate_limit_requests
        action_duration_in_seconds = 60
      }
    }
  }

  request_protection {
    rules {
      name                       = "owasp-collaborative"
      type                       = "PROTECTION"
      action_name                = "block403"
      is_body_inspection_enabled = true
      # LFI, RCE Unix, XSS e SQLi (modo colaborativo) - chaves a confirmar.
      protection_capabilities {
        key     = "9300000"
        version = 1
      }
      protection_capabilities {
        key     = "9320000"
        version = 1
      }
      protection_capabilities {
        key     = "9410000"
        version = 1
      }
      protection_capabilities {
        key     = "9420000"
        version = 1
      }
    }
  }
}

resource "oci_waf_web_app_firewall" "main" {
  compartment_id             = var.compartment_id
  display_name               = "candidate-waf"
  backend_type               = "LOAD_BALANCER"
  load_balancer_id           = var.load_balancer_id
  web_app_firewall_policy_id = oci_waf_web_app_firewall_policy.main.id
}

output "id" { value = oci_waf_web_app_firewall.main.id }
