output "controller_ips" {
  value = { for c in local.controllers : c.name => c.ip }
}

output "database_ip" {
  value = local.db_ip
}

output "worker_ips" {
  value = { for w in local.workers : w.name => w.ip }
}
