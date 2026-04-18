#!/usr/bin/env bash
# prereqs.sh – Install all host-side prerequisites for the slurm-ansible automation.
#
# Supported host OS: Ubuntu 22.04 / 24.04 (apt-based) for kvm provider.
# For VMware Fusion (macOS M-series), install vagrant-vmware-desktop manually.
# Run as a regular user with sudo rights.
#
# Usage:
#   ./scripts/prereqs.sh            # auto-detect provider from config/cluster.yml
#   ./scripts/prereqs.sh vmware     # install Vagrant only (VMware plugin installed separately)
#   ./scripts/prereqs.sh kvm        # force KVM + Terraform prerequisites

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${REPO_ROOT}/config/cluster.yml"

# ── Colour helpers ────────────────────────────────────────────────────────────
log()     { echo -e "\033[1;32m[prereqs]\033[0m $*"; }
warn()    { echo -e "\033[1;33m[WARN]\033[0m $*"; }
err()     { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; }
die()     { err "$*"; exit 1; }
section() { echo -e "\n\033[1;36m══ $* ══\033[0m"; }

# ── Sanity checks ─────────────────────────────────────────────────────────────
[[ "$EUID" -eq 0 ]] && die "Run as a normal user with sudo rights, not as root."
command -v apt-get &>/dev/null || die "This script requires an apt-based Linux distro (Ubuntu 22.04+)."

# ── Architecture ──────────────────────────────────────────────────────────────
host_uname=$(uname -m)
case "${host_uname}" in
  x86_64)        HOST_ARCH="amd64" ; DEB_ARCH="amd64" ;;
  aarch64|arm64) HOST_ARCH="arm64" ; DEB_ARCH="arm64" ;;
  *) die "Unsupported architecture: ${host_uname}" ;;
esac
log "Host architecture: ${HOST_ARCH}"

# ── Provider detection ────────────────────────────────────────────────────────
if [[ $# -ge 1 ]]; then
  PROVIDER="$1"
else
  if command -v python3 &>/dev/null && python3 -c "import yaml" 2>/dev/null; then
    PROVIDER=$(python3 - "${CONFIG}" <<'EOF'
import sys, yaml
with open(sys.argv[1]) as f:
    print(yaml.safe_load(f)['provider'])
EOF
    )
  else
    warn "python3-yaml not yet installed; defaulting to 'kvm'. Pass provider as arg to override."
    PROVIDER="kvm"
  fi
fi
log "Provider: ${PROVIDER}"

if [[ "${HOST_ARCH}" == "arm64" && "${PROVIDER}" == "vmware" ]]; then
  log "VMware Fusion on Apple Silicon detected."
  log "Install vagrant-vmware-desktop plugin separately (requires a Broadcom licence):"
  log "  vagrant plugin install vagrant-vmware-desktop"
fi

# ── System update ─────────────────────────────────────────────────────────────
section "System update"
sudo apt-get update -qq
sudo apt-get upgrade -y -qq

# ── Common dependencies ───────────────────────────────────────────────────────
section "Common packages"
sudo apt-get install -y -qq \
  python3 \
  python3-pip \
  python3-yaml \
  python3-venv \
  git \
  curl \
  wget \
  openssl \
  tar \
  jq \
  gnupg \
  lsb-release \
  ca-certificates \
  software-properties-common \
  apt-transport-https

# ── SSH key ───────────────────────────────────────────────────────────────────
section "SSH key"
SSH_KEY="${HOME}/.ssh/id_rsa"
if [[ ! -f "${SSH_KEY}" ]]; then
  log "No SSH key found at ${SSH_KEY} – generating a new one …"
  mkdir -p "${HOME}/.ssh"
  chmod 700 "${HOME}/.ssh"
  ssh-keygen -t rsa -b 4096 -f "${SSH_KEY}" -N "" -C "slurm-cluster-$(hostname)"
  log "Generated ${SSH_KEY} and ${SSH_KEY}.pub"
else
  log "SSH key already exists at ${SSH_KEY}"
fi

# ── Ansible ───────────────────────────────────────────────────────────────────
section "Ansible"
if ! command -v ansible-playbook &>/dev/null; then
  sudo apt-get install -y -qq pipx
  pipx install --include-deps ansible
  pipx ensurepath
  export PATH="${HOME}/.local/bin:${PATH}"
  log "Ansible installed via pipx"
else
  log "Ansible already installed: $(ansible --version | head -1)"
fi

section "Ansible collections"
ansible-galaxy collection install \
  community.general \
  community.mysql \
  ansible.posix \
  --ignore-errors \
  2>/dev/null || true
log "Ansible collections installed (community.general, community.mysql, ansible.posix)"

install_hashicorp_repo() {
  if [[ ! -f /etc/apt/sources.list.d/hashicorp.list ]]; then
    log "Adding HashiCorp apt repository …"
    curl -fsSL https://apt.releases.hashicorp.com/gpg \
      | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
    echo "deb [arch=${DEB_ARCH} signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] \
https://apt.releases.hashicorp.com $(lsb_release -cs) main" \
      | sudo tee /etc/apt/sources.list.d/hashicorp.list > /dev/null
    sudo apt-get update -qq
  else
    log "HashiCorp repository already configured."
  fi
}

# ─────────────────────────────────────────────────────────────────────────────
if [[ "${PROVIDER}" == "vmware" ]]; then
  # VMware Fusion is used on macOS (Apple Silicon).
  # This script runs on Linux (the KVM host); on macOS install Vagrant and
  # the vagrant-vmware-desktop plugin manually via Homebrew or the installer.
  section "Vagrant (VMware Fusion)"
  if ! command -v vagrant &>/dev/null; then
    install_hashicorp_repo
    sudo apt-get install -y -qq vagrant
    log "Vagrant installed: $(vagrant --version)"
  else
    log "Vagrant already installed: $(vagrant --version)"
  fi
  warn "On macOS (Apple Silicon), install the VMware Fusion plugin manually:"
  warn "  vagrant plugin install vagrant-vmware-desktop"
  warn "A Broadcom licence is required for the plugin."

# ─────────────────────────────────────────────────────────────────────────────
elif [[ "${PROVIDER}" == "kvm" ]]; then

  section "KVM / QEMU / libvirt"
  sudo apt-get install -y -qq \
    qemu-kvm \
    qemu-utils \
    libvirt-daemon-system \
    libvirt-clients \
    libvirt-dev \
    bridge-utils \
    virt-manager \
    cpu-checker \
    genisoimage \
    cloud-image-utils

  sudo systemctl enable --now libvirtd

  for grp in libvirt kvm; do
    if ! id -nG "$USER" | grep -qw "${grp}"; then
      sudo usermod -aG "${grp}" "$USER"
      log "Added ${USER} to group ${grp}"
    fi
  done

  if sudo kvm-ok &>/dev/null; then
    log "KVM hardware acceleration is available."
  else
    warn "KVM hardware acceleration not detected. VMs will be slow (software emulation)."
    warn "Ensure virtualisation is enabled in BIOS/firmware."
  fi

  section "Terraform"
  if ! command -v terraform &>/dev/null; then
    install_hashicorp_repo
    sudo apt-get install -y -qq terraform
    log "Terraform installed: $(terraform --version | head -1)"
  else
    log "Terraform already installed: $(terraform --version | head -1)"
  fi

else
  die "Unknown provider '${PROVIDER}'. Use 'virtualbox' or 'kvm'."
fi

# ── Summary ───────────────────────────────────────────────────────────────────
section "Done"
echo ""
echo "  All prerequisites installed for provider '${PROVIDER}' on ${HOST_ARCH}."
echo ""
if id -nG "$USER" | grep -qw "libvirt" 2>/dev/null; then
  echo "  NOTE: You were added to the 'libvirt' and 'kvm' groups."
  echo "        Log out and back in (or run 'newgrp libvirt') for group changes to take effect."
  echo ""
fi
echo "  Next steps:"
echo "    1. Edit  config/cluster.yml  (adjust node counts, IPs, provider)"
echo "    2. Run   ./scripts/up.sh"
echo ""
