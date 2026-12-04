#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
source /etc/os-release
if [[ $ID != ubuntu || $(dpkg --print-architecture) != amd64 ]]; then
    echo 'La instalación automatizada corresponde a Ubuntu amd64.' >&2
    exit 1
fi
release=${UBUNTU_CODENAME:-$VERSION_CODENAME}
sudo -v
key_dir=$(mktemp -d)
trap 'rm -rf -- "$key_dir"' EXIT
packages=(python3-matplotlib qemu-utils)
sudo apt-get -o APT::Update::Error-Mode=any update
sudo apt-get install -y --no-install-recommends ca-certificates curl gnupg

add_repo() {
    local name=$1 key_url=$2 repo_url=$3 component=$4
    local keyring="/usr/share/keyrings/so-$name.gpg"
    curl -fsSL --retry 3 "$key_url" -o "$key_dir/$name.asc"
    gpg --homedir "$key_dir" --batch --yes --dearmor \
        -o "$key_dir/$name.gpg" "$key_dir/$name.asc"
    sudo install -m 0644 "$key_dir/$name.gpg" "$keyring"
    printf 'deb [arch=amd64 signed-by=%s] %s %s %s\n' \
        "$keyring" "$repo_url" "$release" "$component" |
        sudo tee "/etc/apt/sources.list.d/so-$name.list" >/dev/null
}

if ! command -v VBoxManage >/dev/null; then
    # La rama 7.2 de Oracle admite el kernel 7.0 del host desde 7.2.8.
    add_repo virtualbox https://download.virtualbox.org/virtualbox/debian/oracle_vbox_2016.asc \
        https://download.virtualbox.org/virtualbox/debian contrib
    packages+=(virtualbox-7.2 build-essential "linux-headers-$(uname -r)")
fi
if ! command -v vagrant >/dev/null; then
    add_repo hashicorp https://apt.releases.hashicorp.com/gpg https://apt.releases.hashicorp.com main
    packages+=(vagrant)
fi
sudo apt-get -o APT::Update::Error-Mode=any update
sudo apt-get install -y --no-install-recommends "${packages[@]}"
if [[ ! -c /dev/vboxdrv ]]; then
    sudo modprobe vboxdrv
fi
