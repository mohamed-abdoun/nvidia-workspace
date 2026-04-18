#!/usr/bin/env python3
"""
Dynamic Ansible inventory that reads config/cluster.yml and emits groups:
  all, controllers, database, workers, management (=controllers+database)

Host vars exposed per node:
  node_name, node_ip, node_index, ansible_host, ansible_user,
  ansible_ssh_private_key_file

Cluster-wide vars exposed on the 'all' group:
  cluster_name, slurm_version, controller_ips, db_ip, worker_ips,
  first_controller, first_controller_ip
"""
import json
import os
import sys
import yaml

REPO_ROOT   = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
CONFIG_PATH = os.path.join(REPO_ROOT, 'config', 'cluster.yml')


def load_config():
    with open(CONFIG_PATH) as f:
        return yaml.safe_load(f)


def ip_for(subnet: str, last_octet: int) -> str:
    return f"{subnet}.{last_octet}"


def build_inventory(cfg: dict) -> dict:
    net   = cfg['network']
    nodes = cfg['nodes']
    ssh   = cfg['ssh']
    clus  = cfg['cluster']

    subnet             = net['subnet']
    ctrl_start         = net['controllers_first_octet']
    db_octet           = net['db_octet']
    workers_start      = net['workers_first_octet']
    ctrl_count         = nodes['controllers']['count']
    worker_count       = nodes['workers']['count']

    ssh_key  = os.path.expanduser(ssh['private_key'])
    ssh_user = ssh['user']

    def host_vars(name: str, ip: str, index: int) -> dict:
        return {
            'node_name':  name,
            'node_ip':    ip,
            'node_index': index,
            'ansible_host':               ip,
            'ansible_user':               ssh_user,
            'ansible_ssh_private_key_file': ssh_key,
        }

    hostvars    = {}
    controllers = []
    workers     = []

    for i in range(ctrl_count):
        name = f"slurmctld-{i + 1}"
        ip   = ip_for(subnet, ctrl_start + i)
        hostvars[name] = host_vars(name, ip, i)
        controllers.append(name)

    db_ip = ip_for(subnet, db_octet)
    hostvars['slurmdbd'] = host_vars('slurmdbd', db_ip, 0)

    for i in range(worker_count):
        name = f"worker-{i + 1}"
        ip   = ip_for(subnet, workers_start + i)
        hostvars[name] = host_vars(name, ip, i)
        workers.append(name)

    all_vars = {
        'cluster_name':          clus['name'],
        'slurm_version':         clus['slurm_version'],
        'controller_ips':        [ip_for(subnet, ctrl_start + i) for i in range(ctrl_count)],
        'db_ip':                 db_ip,
        'worker_ips':            [ip_for(subnet, workers_start + i) for i in range(worker_count)],
        'first_controller':      controllers[0] if controllers else '',
        'first_controller_ip':   ip_for(subnet, ctrl_start),
        'workers_cpus':          nodes['workers']['cpus'],
        'workers_memory':        nodes['workers']['memory'],
    }

    inventory = {
        'all': {
            'hosts': list(hostvars.keys()),
            'vars':  all_vars,
        },
        'controllers': {'hosts': controllers},
        'database':    {'hosts': ['slurmdbd']},
        'workers':     {'hosts': workers},
        # management = everything except compute nodes
        'management':  {'hosts': controllers + ['slurmdbd']},
        '_meta': {'hostvars': hostvars},
    }
    return inventory


def main():
    cfg       = load_config()
    inventory = build_inventory(cfg)

    if '--list' in sys.argv:
        print(json.dumps(inventory, indent=2))
    elif '--host' in sys.argv and len(sys.argv) > 2:
        host = sys.argv[sys.argv.index('--host') + 1]
        print(json.dumps(inventory['_meta']['hostvars'].get(host, {}), indent=2))
    else:
        print(json.dumps(inventory, indent=2))


if __name__ == '__main__':
    main()
