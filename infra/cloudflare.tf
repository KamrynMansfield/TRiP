# Cloudflare: the tunnel that brings the visitors to the instance, and the
# DNS record of the app.
#
#   visitor -> Cloudflare (TLS, WAF) -> tunnel -> cloudflared on the instance
#           -> http://127.0.0.1:10000 (the app)

data "cloudflare_zone" "main" {
  filter = {
    name = var.cloudflare_zone
  }
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "trip" {
  account_id = var.cloudflare_account_id
  name       = var.name
  # The routes of the tunnel are set here, not in a file on the instance.
  config_src = "cloudflare"
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "trip" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.trip.id

  config = {
    ingress = [
      {
        hostname = var.hostname
        service  = "http://127.0.0.1:10000"
      },
      {
        # all other host names
        service = "http_status:404"
      },
    ]
  }
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "trip" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.trip.id
}

resource "cloudflare_dns_record" "trip" {
  zone_id = data.cloudflare_zone.main.zone_id
  name    = var.hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.trip.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1 # "automatic", which a proxied record must have
  comment = "TRiP app, through a Cloudflare Tunnel. Managed by OpenTofu."
}
