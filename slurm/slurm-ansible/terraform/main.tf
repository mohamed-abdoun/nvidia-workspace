terraform {
  required_version = ">= 1.5"
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "~> 0.8.0"
    }
  }
}

provider "libvirt" {
  uri = "qemu:///system"
}

# ── Locals ────────────────────────────────────────────────────────────────────
locals {
  machine_type = (var.arch == "arm64" || var.arch == "aarch64") ? "virt" : "pc"

  # Same XSLT workaround as k8s cluster: switches cloud-init CD-ROM bus to SCSI
  # so it works on both ARM (virt) and x86 (pc) machine types.
  cloudinit_scsi_xslt = <<-XSLT
    <?xml version="1.0" ?>
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      <xsl:output omit-xml-declaration="yes" indent="yes"/>
      <xsl:template match="node()|@*">
        <xsl:copy><xsl:apply-templates select="node()|@*"/></xsl:copy>
      </xsl:template>
      <xsl:template match="/domain/devices/disk[@device='cdrom']/target/@bus">
        <xsl:attribute name="bus">scsi</xsl:attribute>
      </xsl:template>
      <xsl:template match="/domain/devices/disk[@device='cdrom']/address"/>
    </xsl:stylesheet>
  XSLT

  controllers = [for i in range(var.controllers_count) : {
    name  = "slurmctld-${i + 1}"
    ip    = "${var.subnet}.${var.controllers_first_octet + i}"
    index = i
  }]

  db_ip = "${var.subnet}.${var.db_octet}"

  workers = [for i in range(var.workers_count) : {
    name  = "worker-${i + 1}"
    ip    = "${var.subnet}.${var.workers_first_octet + i}"
    index = i
  }]

  all_nodes = concat(
    local.controllers,
    [{ name = "slurmdbd", ip = local.db_ip }],
    local.workers,
  )

  hosts_entries  = join("\n", [for n in local.all_nodes : "${n.ip} ${n.name}"])
  ssh_public_key = file(pathexpand(var.ssh_public_key_path))
}

# ── Storage pool ──────────────────────────────────────────────────────────────
resource "libvirt_pool" "slurm" {
  name = var.libvirt_pool
  type = "dir"

  target {
    path = "/var/lib/libvirt/images/${var.libvirt_pool}"
  }
}

# ── Network ───────────────────────────────────────────────────────────────────
resource "libvirt_network" "slurm" {
  name      = "${var.cluster_name}-net"
  mode      = "nat"
  addresses = ["${var.subnet}.0/24"]
  autostart = true

  dns {
    enabled    = true
    local_only = false
  }
}

# ── Base image volume ─────────────────────────────────────────────────────────
resource "libvirt_volume" "ubuntu_base" {
  name   = "${var.cluster_name}-ubuntu-base.qcow2"
  pool   = libvirt_pool.slurm.name
  source = var.ubuntu_image_url
  format = "qcow2"
}

# ── Controllers (slurmctld-1, slurmctld-2) ────────────────────────────────────
resource "libvirt_volume" "controllers" {
  for_each = { for c in local.controllers : c.name => c }

  name           = "${var.cluster_name}-${each.key}.qcow2"
  pool           = libvirt_pool.slurm.name
  base_volume_id = libvirt_volume.ubuntu_base.id
  format         = "qcow2"
  size           = 20 * 1024 * 1024 * 1024 # 20 GiB
}

resource "libvirt_cloudinit_disk" "controllers" {
  for_each = { for c in local.controllers : c.name => c }

  name = "${var.cluster_name}-${each.key}-cloudinit.iso"
  pool = libvirt_pool.slurm.name

  user_data = templatefile("${path.module}/cloud-init/user-data.tpl", {
    hostname       = each.key
    ssh_public_key = local.ssh_public_key
    hosts_entries  = local.hosts_entries
  })

  network_config = templatefile("${path.module}/cloud-init/network-config.tpl", {
    ip      = each.value.ip
    gateway = "${var.subnet}.1"
  })
}

resource "libvirt_domain" "controllers" {
  for_each = { for c in local.controllers : c.name => c }

  name    = "${var.cluster_name}-${each.key}"
  vcpu    = var.controllers_cpus
  memory  = var.controllers_memory
  machine = local.machine_type

  cpu { mode = "host-passthrough" }
  xml { xslt = local.cloudinit_scsi_xslt }

  cloudinit = libvirt_cloudinit_disk.controllers[each.key].id

  network_interface {
    network_id     = libvirt_network.slurm.id
    addresses      = [each.value.ip]
    wait_for_lease = false
  }

  disk { volume_id = libvirt_volume.controllers[each.key].id }

  console {
    type        = "pty"
    target_type = "serial"
    target_port = "0"
  }

  graphics {
    type        = "spice"
    listen_type = "address"
    autoport    = true
  }
}

# ── Database node (slurmdbd) ──────────────────────────────────────────────────
resource "libvirt_volume" "database" {
  name           = "${var.cluster_name}-slurmdbd.qcow2"
  pool           = libvirt_pool.slurm.name
  base_volume_id = libvirt_volume.ubuntu_base.id
  format         = "qcow2"
  size           = 30 * 1024 * 1024 * 1024 # 30 GiB for job history
}

resource "libvirt_cloudinit_disk" "database" {
  name = "${var.cluster_name}-slurmdbd-cloudinit.iso"
  pool = libvirt_pool.slurm.name

  user_data = templatefile("${path.module}/cloud-init/user-data.tpl", {
    hostname       = "slurmdbd"
    ssh_public_key = local.ssh_public_key
    hosts_entries  = local.hosts_entries
  })

  network_config = templatefile("${path.module}/cloud-init/network-config.tpl", {
    ip      = local.db_ip
    gateway = "${var.subnet}.1"
  })
}

resource "libvirt_domain" "database" {
  name    = "${var.cluster_name}-slurmdbd"
  vcpu    = var.database_cpus
  memory  = var.database_memory
  machine = local.machine_type

  cpu { mode = "host-passthrough" }
  xml { xslt = local.cloudinit_scsi_xslt }

  cloudinit = libvirt_cloudinit_disk.database.id

  network_interface {
    network_id     = libvirt_network.slurm.id
    addresses      = [local.db_ip]
    wait_for_lease = false
  }

  disk { volume_id = libvirt_volume.database.id }

  console {
    type        = "pty"
    target_type = "serial"
    target_port = "0"
  }

  graphics {
    type        = "spice"
    listen_type = "address"
    autoport    = true
  }
}

# ── Workers ───────────────────────────────────────────────────────────────────
resource "libvirt_volume" "workers" {
  for_each = { for w in local.workers : w.name => w }

  name           = "${var.cluster_name}-${each.key}.qcow2"
  pool           = libvirt_pool.slurm.name
  base_volume_id = libvirt_volume.ubuntu_base.id
  format         = "qcow2"
  size           = 50 * 1024 * 1024 * 1024 # 50 GiB for job output
}

resource "libvirt_cloudinit_disk" "workers" {
  for_each = { for w in local.workers : w.name => w }

  name = "${var.cluster_name}-${each.key}-cloudinit.iso"
  pool = libvirt_pool.slurm.name

  user_data = templatefile("${path.module}/cloud-init/user-data.tpl", {
    hostname       = each.key
    ssh_public_key = local.ssh_public_key
    hosts_entries  = local.hosts_entries
  })

  network_config = templatefile("${path.module}/cloud-init/network-config.tpl", {
    ip      = each.value.ip
    gateway = "${var.subnet}.1"
  })
}

resource "libvirt_domain" "workers" {
  for_each = { for w in local.workers : w.name => w }

  name    = "${var.cluster_name}-${each.key}"
  vcpu    = var.workers_cpus
  memory  = var.workers_memory
  machine = local.machine_type

  cpu { mode = "host-passthrough" }
  xml { xslt = local.cloudinit_scsi_xslt }

  cloudinit = libvirt_cloudinit_disk.workers[each.key].id

  network_interface {
    network_id     = libvirt_network.slurm.id
    addresses      = [each.value.ip]
    wait_for_lease = false
  }

  disk { volume_id = libvirt_volume.workers[each.key].id }

  console {
    type        = "pty"
    target_type = "serial"
    target_port = "0"
  }

  graphics {
    type        = "spice"
    listen_type = "address"
    autoport    = true
  }
}
