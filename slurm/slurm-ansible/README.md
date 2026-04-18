# Slurm Cluster – Ansible Automation

A fully automated 5-node Slurm cluster built for practising the **NVIDIA AI Operations Professional** certification. The design mirrors the `kthw-ansible` k8s cluster in this repo: a single `config/cluster.yml` drives both VM provisioning (KVM/Terraform or VirtualBox/Vagrant) and Ansible configuration.

---

## Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│  192.168.57.0/24                                                    │
│                                                                     │
│  A) Management Layer (no user workloads run here)                   │
│  ┌──────────────────┐  ┌──────────────────┐  ┌──────────────────┐  │
│  │  slurmctld-1     │  │  slurmctld-2     │  │  slurmdbd        │  │
│  │  192.168.57.11   │  │  192.168.57.12   │  │  192.168.57.13   │  │
│  │  Primary Ctrl    │  │  Backup Ctrl     │  │  DB + MariaDB    │  │
│  │  slurmctld       │  │  slurmctld       │  │  slurmdbd        │  │
│  │  NFS server ─────┼──┼─▶ NFS client    │  │                  │  │
│  └──────────────────┘  └──────────────────┘  └──────────────────┘  │
│                                                                     │
│  B) Compute Layer (executes user jobs)                              │
│  ┌──────────────────┐  ┌──────────────────┐                        │
│  │  worker-1        │  │  worker-2        │                        │
│  │  192.168.57.21   │  │  192.168.57.22   │                        │
│  │  slurmd          │  │  slurmd          │                        │
│  └──────────────────┘  └──────────────────┘                        │
└─────────────────────────────────────────────────────────────────────┘
```

### Node roles

| Node | IP | Role | Key services |
|---|---|---|---|
| slurmctld-1 | 192.168.57.11 | Primary scheduler | slurmctld, munge, NFS server |
| slurmctld-2 | 192.168.57.12 | Backup scheduler | slurmctld, munge, NFS client |
| slurmdbd | 192.168.57.13 | Accounting database | slurmdbd, MariaDB, munge |
| worker-1 | 192.168.57.21 | Compute node | slurmd, munge |
| worker-2 | 192.168.57.22 | Compute node | slurmd, munge |

### Design decisions

**Why separate controllers from the database node?**  
The `slurmctld` scheduler must respond to job submissions in real time. Co-locating it with a database that may run slow queries under load degrades scheduling latency. Keeping them on dedicated VMs mirrors production HPC practice.

**Why an NFS share between the two controllers?**  
Slurm's HA failover requires both `slurmctld` instances to read from the same `StateSaveLocation`. The primary controller exports `/var/spool/slurmctld` via NFS; the backup mounts it. If the primary fails, the backup reads the last saved state and resumes scheduling without restarting jobs.

**Why MUNGE for authentication?**  
Every Slurm daemon (slurmctld, slurmdbd, slurmd) authenticates messages using MUNGE. All nodes must share the same `/etc/munge/munge.key`. The Ansible `munge` role generates the key on slurmctld-1, then slurps and distributes it atomically to all other nodes.

---

## Prerequisites

Install all host-side tools with:

```bash
./scripts/prereqs.sh
```

This installs: Ansible, python3-yaml, community.mysql collection, and either KVM+Terraform or Vagrant depending on `config/cluster.yml`.

**On macOS (Apple Silicon M-series)** — set `provider: vmware` in `cluster.yml`, then install the VMware Fusion Vagrant plugin:
```bash
vagrant plugin install vagrant-vmware-desktop
```
This plugin requires a Broadcom account and a (free) VMware Fusion licence.

Required Ansible collections (installed automatically by `prereqs.sh`):
- `community.general` — ufw, modprobe
- `community.mysql` — mysql_db, mysql_user
- `ansible.posix` — sysctl, mount

---

## Quick start

```bash
# 1. (Optional) customise node sizes, subnet, or provider
vim config/cluster.yml

# 2. Install host prerequisites (first time only)
./scripts/prereqs.sh

# 3. Provision VMs and deploy the full cluster
./scripts/up.sh

# 4. Verify
ssh ubuntu@192.168.57.11
sinfo           # show partitions and node status
squeue          # show job queue
srun -N 1 hostname    # run a trivial 1-node job
sbatch --wrap "sleep 30" # submit a batch job
```

---

## Configuration: `config/cluster.yml`

This is the **single source of truth**. Everything else is derived from it.

```yaml
cluster:
  name: slurm-cluster
  slurm_version: "23.11"    # Ubuntu 24.04 apt series

provider: kvm               # "kvm" (Terraform+libvirt, Linux) | "vmware" (Vagrant+Fusion, macOS M-series)

network:
  subnet: "192.168.57"
  controllers_first_octet: 11
  db_octet: 13
  workers_first_octet: 21

nodes:
  controllers:
    count: 2                # always 2 (primary + backup)
    cpus: 1
    memory: 1024            # MB

  database:
    cpus: 1
    memory: 1024            # MB

  workers:
    count: 2                # scale freely
    cpus: 2
    memory: 2048            # MB — raise for real GPU workloads
```

---

## Directory structure

```
slurm-ansible/
├── config/
│   └── cluster.yml                  # single source of truth
├── scripts/
│   ├── prereqs.sh                   # install host tools
│   └── up.sh                        # provision VMs + run Ansible
├── terraform/                       # KVM/libvirt infrastructure
│   ├── main.tf
│   ├── variables.tf
│   ├── outputs.tf
│   └── cloud-init/
│       ├── user-data.tpl
│       └── network-config.tpl
├── vagrant/
│   └── Vagrantfile                  # VirtualBox alternative
└── ansible/
    ├── ansible.cfg
    ├── inventory/
    │   └── inventory.py             # dynamic inventory from cluster.yml
    ├── group_vars/
    │   └── all.yml                  # directories, ports, DB credentials
    ├── playbooks/
    │   ├── site.yml                 # full cluster deployment
    │   ├── management.yml           # management layer only
    │   └── workers.yml              # compute nodes only
    └── roles/
        ├── common/                  # OS baseline on all nodes
        ├── munge/                   # MUNGE key generation + distribution
        ├── nfs/                     # NFS share for slurmctld state
        ├── mariadb/                 # MariaDB on database node
        ├── slurmdbd/                # Slurm Database Daemon
        ├── slurmctld/               # Slurm Controller Daemon
        └── slurmd/                  # Slurm Node Daemon (compute)
```

---

## Playbook reference

| Playbook | What it does |
|---|---|
| `site.yml` | Full cluster from scratch (default) |
| `management.yml` | Re-deploy controllers + database only |
| `workers.yml` | Re-deploy compute nodes only |

```bash
# Run a specific playbook
./scripts/up.sh --ansible-only --playbook workers.yml

# Or directly from the ansible/ directory
cd ansible
ansible-playbook playbooks/workers.yml
```

---

## Ansible inventory groups

| Group | Members | Purpose |
|---|---|---|
| `all` | all 5 nodes | cluster-wide variables |
| `controllers` | slurmctld-1, slurmctld-2 | slurmctld |
| `database` | slurmdbd | MariaDB + slurmdbd |
| `workers` | worker-1, worker-2 | slurmd |
| `management` | controllers + database | everything except compute |

---

## Ansible deployment flow (`site.yml`)

```
1. common        → all nodes    (apt packages, /etc/hosts, sysctl, firewall)
2. munge         → all nodes    (install, generate key on slurmctld-1, distribute)
3. nfs           → management   (export spool from slurmctld-1, mount on slurmctld-2)
4. mariadb       → database     (install, configure, create slurm_acct_db)
5. slurmdbd      → database     (install, deploy slurmdbd.conf, start)
6. slurmctld     → controllers  (serial: 1 — install, deploy slurm.conf, start,
                                  register cluster in accounting on primary)
7. slurmd        → workers      (install, deploy slurm.conf, start)
```

---

## Slurm component overview

### slurmctld (scheduler)
- Reads `slurm.conf` to know the cluster topology
- Maintains the job queue and assigns jobs to nodes
- Two instances configured: `slurmctld-1` (primary) and `slurmctld-2` (backup)
- Only one is active at a time; the other polls and takes over on failure

### slurmdbd (accounting daemon)
- Bridge between slurmctld and MariaDB
- Records every job, step, and resource-usage event
- Required for `sacct`, `sreport`, and fair-share scheduling

### slurmd (node daemon)
- Runs on each compute node
- Launches job steps, enforces resource limits (via cgroups), reports node health
- Connects to slurmctld on start-up and re-registers on reconnect

### MUNGE
- Shared-secret authentication used by all Slurm daemons
- Messages are signed with the shared `munge.key`; invalid signatures are rejected
- The key must be byte-identical on every node — the `munge` Ansible role ensures this

---

## Key configuration files on the nodes

| File | Node(s) | Purpose |
|---|---|---|
| `/etc/slurm/slurm.conf` | all | main Slurm config (cluster topology, scheduling policy, partitions) |
| `/etc/slurm/slurmdbd.conf` | slurmdbd | database daemon config (MariaDB credentials, log path) |
| `/etc/munge/munge.key` | all | shared authentication key (mode 0400, owner munge) |
| `/var/spool/slurmctld/` | slurmctld-1 (NFS) | controller state (job list, node states) |
| `/var/spool/slurmd/` | workers | per-node job spool |
| `/var/log/slurm/` | all | daemon log files |

---

## Ports

| Port | Protocol | Service | Direction |
|---|---|---|---|
| 6817 | TCP | slurmctld | workers → controllers, slurmdbd → controllers |
| 6818 | TCP | slurmd | controllers → workers |
| 6819 | TCP | slurmdbd | controllers → database |
| 3306 | TCP | MariaDB | slurmdbd (localhost) |
| 2049 | TCP | NFS | slurmctld-2 → slurmctld-1 |

---

## Common Slurm commands

```bash
# Cluster status
sinfo                         # partition and node states
sinfo -N -l                   # long format per node
scontrol show nodes           # detailed node info
scontrol show partitions      # partition config

# Job submission
srun -N 2 hostname            # interactive 2-node job
sbatch job.sh                 # submit batch script
sbatch --wrap "sleep 60"      # quick inline job

# Job monitoring
squeue                        # pending and running jobs
squeue -u $USER               # your jobs only
scontrol show job <jobid>     # detailed job info
scancel <jobid>               # cancel a job

# Accounting
sacct                         # completed jobs (today)
sacct -j <jobid> --format=JobID,State,CPUTime,MaxRSS
sreport cluster utilization   # utilisation report

# Administration
scontrol update NodeName=worker-1 State=RESUME   # bring node back online
scontrol reconfig              # reload slurm.conf without restart
sacctmgr list cluster          # registered clusters
sacctmgr list account          # accounting accounts
```

---

## Scaling

To add more worker nodes:

1. Edit `config/cluster.yml`: increment `nodes.workers.count`
2. Re-run `./scripts/up.sh` (Terraform adds the new VM; Ansible deploys slurmd)
3. The new node appears in `sinfo` within seconds of slurmd starting

To scale down: reduce the count and run `./scripts/up.sh --destroy` then `./scripts/up.sh`.

---

## Teardown

```bash
./scripts/up.sh --destroy
```

---

## Troubleshooting

**`sinfo` shows nodes in `drain` or `down` state**
```bash
# Check why the node was drained
sinfo -R
# Resume it
scontrol update NodeName=worker-1 State=RESUME Reason=fix
```

**`slurmd` won't start — munge authentication error**
```bash
# Verify munge key is identical on the failing node
ssh worker-1 'md5sum /etc/munge/munge.key'
ssh slurmctld-1 'md5sum /etc/munge/munge.key'
# Re-run the munge role to redistribute
cd ansible && ansible-playbook playbooks/workers.yml --tags munge
```

**slurmdbd fails to connect to MariaDB**
```bash
ssh slurmdbd 'journalctl -u slurmdbd -n 50'
# Check DB user and password in group_vars/all.yml
mysql -u slurm -p slurm_acct_db
```

**slurmctld-2 (backup) fails to mount NFS spool**
```bash
ssh slurmctld-1 'exportfs -v'      # verify NFS export exists
ssh slurmctld-2 'showmount -e 192.168.57.11'
ssh slurmctld-2 'mount | grep slurmctld'
```
