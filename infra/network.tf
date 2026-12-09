# A small network for the one instance.
#
# The subnets are public: the instance has a public address, which it uses
# only for outbound connections (the Census and EIA servers, the package
# servers and the Cloudflare Tunnel). The security group has no inbound
# rule, so nothing on the internet can connect to the instance. A private
# subnet would need a NAT gateway, which costs more than the instance.

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # Two zones: if one zone has a problem, the Auto Scaling group starts the
  # replacement instance in the other one.
  zones = slice(data.aws_availability_zones.available.names, 0, 2)
}

resource "aws_vpc" "main" {
  cidr_block           = "10.42.0.0/24"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = var.name }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.name }
}

resource "aws_subnet" "public" {
  count = length(local.zones)

  vpc_id                  = aws_vpc.main.id
  availability_zone       = local.zones[count.index]
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 2, count.index)
  map_public_ip_on_launch = true

  tags = { Name = "${var.name}-${local.zones[count.index]}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = var.name }
}

resource "aws_route_table_association" "public" {
  count = length(aws_subnet.public)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# The default security group of a VPC lets its members talk to each other.
# This empties it, so that a resource put in it by accident has no access.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
}

resource "aws_security_group" "instance" {
  name        = "${var.name}-instance"
  description = "TRiP instance: no inbound, outbound to the internet"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${var.name}-instance" }
}

# No aws_vpc_security_group_ingress_rule resources: no inbound traffic.

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.instance.id
  description       = "HTTPS: Census, EIA, AWS, Cloudflare, package servers"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "http" {
  security_group_id = aws_security_group.instance.id
  description       = "HTTP: Ubuntu package servers (the packages are signed)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "tunnel_quic" {
  security_group_id = aws_security_group.instance.id
  description       = "Cloudflare Tunnel (QUIC)"
  ip_protocol       = "udp"
  from_port         = 7844
  to_port           = 7844
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "tunnel_http2" {
  security_group_id = aws_security_group.instance.id
  description       = "Cloudflare Tunnel (HTTP/2, used when QUIC is not available)"
  ip_protocol       = "tcp"
  from_port         = 7844
  to_port           = 7844
  cidr_ipv4         = "0.0.0.0/0"
}
