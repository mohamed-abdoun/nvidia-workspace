variable "cluster_name" {
  description = "Cluster name prefix applied to all libvirt resources"
  type        = string
  default     = "slurm-cluster"
}

variable "subnet" {
  description = "First three octets of the /24 management network (e.g. '192.168.57')"
  type        = string
  default     = "192.168.57"
}

variable "controllers_first_octet" {
  description = "Last octet of the first controller node; subsequent controllers increment by 1"
  type        = number
  default     = 11
}

variable "db_octet" {
  description = "Last octet of the database (slurmdbd) node"
  type        = number
  default     = 13
}

variable "workers_first_octet" {
  description = "Last octet of the first worker node; subsequent workers increment by 1"
  type        = number
  default     = 21
}

variable "controllers_count" {
  description = "Number of slurmctld nodes (2 = primary + backup)"
  type        = number
  default     = 2
}

variable "workers_count" {
  description = "Number of compute (slurmd) nodes"
  type        = number
  default     = 2
}

variable "controllers_cpus" {
  type    = number
  default = 1
}

variable "controllers_memory" {
  description = "Memory in MiB"
  type        = number
  default     = 1024
}

variable "database_cpus" {
  type    = number
  default = 1
}

variable "database_memory" {
  description = "Memory in MiB"
  type        = number
  default     = 1024
}

variable "workers_cpus" {
  type    = number
  default = 2
}

variable "workers_memory" {
  description = "Memory in MiB"
  type        = number
  default     = 2048
}

variable "ubuntu_image_url" {
  description = "Ubuntu 24.04 cloud image URL. up.sh sets this automatically based on host arch."
  type        = string
  default     = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
}

variable "arch" {
  description = "Target VM architecture: amd64 or arm64."
  type        = string
  default     = "amd64"
}

variable "libvirt_pool" {
  description = "libvirt storage pool to use"
  type        = string
  default     = "slurm"
}

variable "ssh_public_key_path" {
  description = "Path to the SSH public key injected into every VM via cloud-init"
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}
