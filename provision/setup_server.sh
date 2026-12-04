#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
timeout 300 cloud-init status --wait
hostnamectl set-hostname servidor-so-grupo

if ! id admin_so >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash admin_so
fi
usermod -aG sudo admin_so
# Se entra con sudo -iu admin_so desde la cuenta SSH de Vagrant.
printf 'admin_so ALL=(ALL:ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/90-admin-so
chmod 0440 /etc/sudoers.d/90-admin-so
visudo -cf /etc/sudoers.d/90-admin-so

apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
apt-get -o DPkg::Lock::Timeout=300 upgrade -y
apt-get -o DPkg::Lock::Timeout=300 install -y --no-install-recommends \
    openssh-server htop procps iotop sysstat python3 stress-ng
apt-get clean
systemctl enable --now ssh

# La box suele traer vboxsf. Si falta, la primera ejecución sin montajes lo prepara.
if ! modprobe -q vboxsf; then
    apt-get -o DPkg::Lock::Timeout=300 install -y --no-install-recommends \
        "linux-modules-extra-$(uname -r)" virtualbox-guest-utils
    modprobe vboxsf
    apt-get clean
fi

if [[ ! -e /swapfile ]]; then
    swap_tmp=$(mktemp /swapfile.XXXXXX)
    trap 'rm -f -- "$swap_tmp"' EXIT
    dd if=/dev/zero of="$swap_tmp" bs=1M count=1024 status=none
    mv -T -- "$swap_tmp" /swapfile
    trap - EXIT
fi
test -f /swapfile
test "$(stat -c %s /swapfile)" -eq 1073741824
chmod 0600 /swapfile
if ! swapon --noheadings --show=NAME | grep -Fx /swapfile; then
    mkswap /swapfile
    swapon /swapfile
fi
if ! grep -Eq '^[[:space:]]*/swapfile[[:space:]]+' /etc/fstab; then
    printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
fi
cat > /etc/sysctl.d/99-servidor-so.conf <<'SYSCTL'
vm.swappiness = 60
kernel.task_delayacct = 1
SYSCTL
sysctl -p /etc/sysctl.d/99-servidor-so.conf

install -d -m 0755 /opt/so-lab
install -m 0755 /tmp/so-lab-scripts/*.sh /opt/so-lab/
install -m 0644 /tmp/so-lab-scripts/*.py /opt/so-lab/
