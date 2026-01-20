data "aws_availability_zones" "available" {
  state = "available"
}

# Reference region via datasource in case region tfvar is empty, and we're relying on env vars to configure it
data "aws_region" "current" {}

locals {
  natgw_count = length(var.public_cidrs) > 0 && length(var.private_cidrs) > 0 ? length(var.public_cidrs) : 0

  vpc = {
    cidr                 = lookup(var.vpc, "cidr", "172.16.0.0/20")
    dns_support          = lookup(var.vpc, "dns_support", true)
    dns_hostnames        = lookup(var.vpc, "dns_hostnames", true)
    enable_ipv6          = lookup(var.vpc, "enable_ipv6", false)
    vpg_asn              = lookup(var.vpc, "vpg_asn", 64523)
    vpg_naas_spoke_value = lookup(var.vpc, "vpg_naas_spoke_value", "awsu1")
  }
  short_identifier = format("%s-%s", var.tags.environment, "-vpc")
}



/*
** VPC and subnets
*/

resource "aws_vpc" "vpc" {
  cidr_block = local.vpc["cidr"]

  enable_dns_support   = local.vpc["dns_support"]
  enable_dns_hostnames = local.vpc["dns_hostnames"]

  # An AWS-provided /56 IPv6 CIDR block (can not configure address or size)
  assign_generated_ipv6_cidr_block = local.vpc["enable_ipv6"]

  #ags = merge(var.tags, map("Name", var.tags["Name"]))
  tags = merge(
    var.tags,
    tomap({ "Name" = format("%s", local.short_identifier) })
  )
}

resource "aws_subnet" "public" {
  count = length(var.public_cidrs)

  vpc_id            = aws_vpc.vpc.id
  availability_zone = element(data.aws_availability_zones.available.names, count.index)
  cidr_block        = var.public_cidrs[count.index]

  map_public_ip_on_launch         = true
  assign_ipv6_address_on_creation = aws_vpc.vpc.assign_generated_ipv6_cidr_block

  tags = merge(
    var.tags,
    tomap({ "Name" = format("%s-public", local.short_identifier) }),
    tomap({ "network" = "public", "availability-zone" = element(data.aws_availability_zones.available.names, count.index) })
  )
}

resource "aws_subnet" "private" {
  count = length(var.private_cidrs)

  vpc_id            = aws_vpc.vpc.id
  availability_zone = element(data.aws_availability_zones.available.names, count.index)
  cidr_block        = var.private_cidrs[count.index]

  assign_ipv6_address_on_creation = aws_vpc.vpc.assign_generated_ipv6_cidr_block

  tags = merge(
    var.tags,
    tomap({ "Name" = format("%s-private", local.short_identifier) }),
    tomap({ "network" = "private", "availability-zone" = element(data.aws_availability_zones.available.names, count.index) })
  )
}

/*
** Gateways (internet, nat, vpn, IPv6 egress-only)
*/

resource "aws_internet_gateway" "igw" {
  count  = length(aws_subnet.public) > 0 ? 1 : 0
  vpc_id = aws_vpc.vpc.id
  tags   = merge(
    tomap({ "Name" = aws_vpc.vpc.tags["Name"] }),
    var.tags
  )
}

resource "aws_egress_only_internet_gateway" "eigw" {
  count  = length(aws_subnet.private) > 0 && aws_vpc.vpc.assign_generated_ipv6_cidr_block ? 1 : 0
  vpc_id = aws_vpc.vpc.id
}

resource "aws_eip" "eip" {
  count = local.natgw_count
  tags  = merge(
    var.tags, 
    tomap({ "Name" = format("%s-nat", aws_vpc.vpc.tags["Name"]) })
  )

  depends_on = [aws_internet_gateway.igw]
}

//=============== Add NAT EIPs to Shield protection ===============
resource "aws_shield_protection" "igw_eip" {
  count        = local.natgw_count
  name         = "${var.tags.Name}-${var.role}-igw-${count.index}"
  resource_arn = "arn:aws:ec2:${var.env.region}:${var.env.account_id}:eip-allocation/${aws_eip.eip[count.index].id}"

  tags  = merge(
    var.tags, 
    tomap({ "Name" = format("%s-${var.role}-igw-${count.index}-shield", var.tags["Name"]) })
  )
}

resource "aws_nat_gateway" "nat" {
  count         = local.natgw_count
  subnet_id     = aws_subnet.public[count.index].id
  allocation_id = aws_eip.eip[count.index].id

  depends_on = [aws_internet_gateway.igw]

  tags          = merge(
    var.tags, 
    tomap({ "Name" = aws_vpc.vpc.tags["Name"] })
  )
}

resource "aws_vpn_gateway" "vgw" {
  vpc_id          = aws_vpc.vpc.id
  amazon_side_asn = local.vpc["vpg_asn"]

  tags = merge(
    var.tags, 
    tomap({ "Name" = local.short_identifier, "naas:spoke" = local.vpc["vpg_naas_spoke_value"] })
  )
}

/*
** Route tables and default routes
*/

resource "aws_route_table" "public" {
  count  = length(aws_subnet.public) > 0 ? 1 : 0
  vpc_id = aws_vpc.vpc.id
  tags   = merge(var.tags, tomap({ "Name" = format("%s-public", aws_vpc.vpc.tags["Name"]) }))

  propagating_vgws = [aws_vpn_gateway.vgw.id]
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  route_table_id = aws_route_table.public[0].id
  subnet_id      = aws_subnet.public[count.index].id
}

resource "aws_route" "ipv4_default_public" {
  count          = length(aws_route_table.public)
  route_table_id = aws_route_table.public[count.index].id
  gateway_id     = aws_internet_gateway.igw[0].id

  destination_cidr_block = "0.0.0.0/0"
}

resource "aws_route" "ipv6_default_public" {
  count          = length(aws_route_table.public)
  route_table_id = aws_route_table.public[count.index].id
  gateway_id     = aws_internet_gateway.igw[0].id

  destination_ipv6_cidr_block = "::/0"
}

resource "aws_route_table" "private" {
  count  = length(aws_subnet.private)
  vpc_id = aws_vpc.vpc.id
  tags   = merge(var.tags, tomap({ "Name" = format("%s-private", aws_vpc.vpc.tags["Name"]), "availability-zone" = aws_subnet.private[count.index].availability_zone }))

  propagating_vgws = [aws_vpn_gateway.vgw.id]
}

resource "aws_route_table_association" "private" {
  count          = length(aws_route_table.private)
  route_table_id = aws_route_table.private[count.index].id
  subnet_id      = element(aws_subnet.private[*].id, count.index)
}

resource "aws_route" "ipv4_default_private" {
  count          = length(aws_route_table.private) > 0 && local.natgw_count > 0 ? length(aws_route_table.private) : 0
  route_table_id = aws_route_table.private[count.index].id
  nat_gateway_id = element(aws_nat_gateway.nat[*].id, count.index)

  destination_cidr_block = "0.0.0.0/0"
}

resource "aws_route" "ipv6_default_private" {
  count                  = length(aws_route_table.private) > 0 && aws_vpc.vpc.assign_generated_ipv6_cidr_block ? length(aws_route_table.private) : 0
  route_table_id         = aws_route_table.private[count.index].id
  egress_only_gateway_id = aws_egress_only_internet_gateway.eigw[0].id

  destination_ipv6_cidr_block = "::/0"
}

/*
** VPC gateway endpoints for S3 & dynamodb + route table entries
*/

resource "aws_vpc_endpoint" "s3" {
  service_name = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_id       = aws_vpc.vpc.id
  tags         = merge(
    var.tags, tomap({ "Name" = format("%s-s3", local.short_identifier) })
  )
}

resource "aws_vpc_endpoint_route_table_association" "s3_public" {
  count           = length(aws_route_table.public)
  route_table_id  = aws_route_table.public[count.index].id
  vpc_endpoint_id = aws_vpc_endpoint.s3.id
}

resource "aws_vpc_endpoint_route_table_association" "s3_private" {
  count           = length(aws_route_table.private)
  route_table_id  = aws_route_table.private[count.index].id
  vpc_endpoint_id = aws_vpc_endpoint.s3.id
}

resource "aws_vpc_endpoint" "dynamodb" {
  service_name = "com.amazonaws.${data.aws_region.current.name}.dynamodb"
  vpc_id       = aws_vpc.vpc.id
  tags         = merge(var.tags, tomap({ "Name" = format("%s-dynamodb", aws_vpc.vpc.tags["Name"]) }))
}

resource "aws_vpc_endpoint_route_table_association" "dynamodb_public" {
  count           = length(aws_route_table.public)
  route_table_id  = aws_route_table.public[count.index].id
  vpc_endpoint_id = aws_vpc_endpoint.dynamodb.id
}

resource "aws_vpc_endpoint_route_table_association" "dynamodb_private" {
  count           = length(aws_route_table.private)
  route_table_id  = aws_route_table.private[count.index].id
  vpc_endpoint_id = aws_vpc_endpoint.dynamodb.id
}
