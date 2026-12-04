#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C TZ=UTC
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
project=$PWD
export VAGRANT_HOME="$project/.vagrant_home"
export TMPDIR="$VAGRANT_HOME/tmp"
export MPLCONFIGDIR="$VAGRANT_HOME/matplotlib"
export VAGRANT_NO_COLOR=1
unset SO_BOOTSTRAP

if [[ ${1:-} == --ejecucion-bloqueada ]]; then
    shift
else
    if [[ $EUID -eq 0 ]]; then
        echo 'Ejecuta este script como tu usuario. Solo la instalación de paquetes usa sudo.' >&2
        exit 1
    fi
    if [[ $# -gt 1 || ( $# -eq 1 && $1 != --install-host ) ]]; then
        echo 'Uso: ./run_all.sh [--install-host]' >&2
        exit 2
    fi
    mkdir -p "$VAGRANT_HOME"
    # flock conserva el descriptor fuera del orquestador y sus hijos, incluida la VM.
    # Usamos un archivo distinto del que pudieron heredar procesos de versiones anteriores.
    status=0
    flock --nonblock --conflict-exit-code 75 --close "$VAGRANT_HOME/orquestador.lock" \
        bash "$project/run_all.sh" --ejecucion-bloqueada "$@" || status=$?
    if (( status == 75 )); then
        echo 'Ya hay una ejecución en este proyecto.' >&2
        exit 1
    fi
    exit "$status"
fi

mkdir -p "$TMPDIR" "$MPLCONFIGDIR" "$project/vms" "$project/resultados"

archive=
for path in resultados/modulo{1,2,3,4} resultados/graficas resultados/resumen_metricas.md resultados/ejecucion.log; do
    if [[ -e $path ]]; then
        if [[ -z $archive ]]; then
            mkdir -p resultados/historico
            archive=$(mktemp -d "resultados/historico/$(date +%Y%m%dT%H%M%SZ).XXXXXX")
        fi
        mv -- "$path" "$archive/"
    fi
done
exec > >(tee resultados/ejecucion.log) 2>&1
stage=host
trap 'status=$?; if (( status )); then printf "Falló la etapa %s (código %s).\n" "$stage" "$status" >&2; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf '=== Host Ubuntu / %s UTC ===\n' "$(date -Is)"
uname -srmo
df -h / /home "$project" "$TMPDIR"
lsmod | awk '$1 ~ /^(kvm($|_)|vbox)/'
if [[ -r /sys/module/kvm/parameters/enable_virt_at_load ]]; then
    printf 'KVM enable_virt_at_load=%s\n' "$(cat /sys/module/kvm/parameters/enable_virt_at_load)"
fi
available=$(df -B1 --output=avail "$project" | tail -1)
required=$((12 * 1024 * 1024 * 1024))
if [[ ! -s .vagrant/machines/default/virtualbox/id ]]; then
    required=$((19 * 1024 * 1024 * 1024))
fi
if (( available < required )); then
    echo "Espacio insuficiente en $project. Se requieren $((required / 1024 / 1024 / 1024)) GiB libres para esta ejecución." >&2
    exit 1
fi

if [[ ${1:-} == --install-host ]]; then
    bash provision/install_host.sh
fi
missing=()
for cmd in VBoxManage vagrant; do
    command -v "$cmd" >/dev/null || missing+=("$cmd")
done
if ! python3 -c 'import matplotlib' 2>/dev/null; then missing+=(python3-matplotlib); fi
if (( ${#missing[@]} )); then
    printf 'Dependencias faltantes: %s\n' "${missing[*]}" >&2
    echo 'Ejecuta ./run_all.sh --install-host desde una terminal local con acceso a sudo y a apt.' >&2
    exit 1
fi
VBoxManage --version
vagrant --version
if [[ ! -c /dev/vboxdrv ]]; then
    echo 'El controlador de VirtualBox no está disponible. Cárgalo con sudo modprobe vboxdrv.' >&2
    exit 1
fi
VBoxManage setproperty machinefolder "$project/vms"
VBoxManage list systemproperties | awk '/Default machine folder/'

stage=box
# Se descarga la box oficial de Canonical con su checksum publicado.
boxes=$(vagrant box list)
if ! awk '$1 == "ubuntu/jammy64" && $2 ~ /^\(virtualbox,/ { found=1 } END { exit !found }' <<< "$boxes"; then
    base=https://cloud-images.ubuntu.com/jammy/current
    file=jammy-server-cloudimg-amd64-vagrant.box
    checksums=$(curl -fsSL --retry 3 "$base/SHA256SUMS")
    checksum=$(awk -v file="$file" '{ sub(/^\*/, "", $2); if ($2 == file) print $1 }' <<< "$checksums")
    [[ $checksum =~ ^[[:xdigit:]]{64}$ ]]
    vagrant box add --name ubuntu/jammy64 --provider virtualbox \
        --checksum "$checksum" --checksum-type sha256 "$base/$file"
fi

stage=modulo1
mkdir -p resultados/modulo1
vagrant validate
boot_log=resultados/modulo1/arranque.log
if ! vagrant up --provider=virtualbox --provision --no-destroy-on-error |& tee "$boot_log"; then
    if grep -Eiq 'VERR_(SVM_IN_USE|VMX_IN_VMX_ROOT_MODE)|AMD-V is being used|VT-x is being used' "$boot_log"; then
        echo 'VirtualBox informa que KVM está ocupando AMD-V/VT-x.' >&2
        echo 'Tras cerrar las VMs KVM, ejecuta sudo modprobe -r kvm_amd kvm y vuelve a correr el flujo.' >&2
        exit 1
    fi
    if ! grep -Eiq 'mounting VirtualBox shared folders|unknown filesystem type.*vboxsf|modprobe vboxsf' "$boot_log"; then
        exit 1
    fi
    SO_BOOTSTRAP=1 vagrant up --provider=virtualbox --provision --no-destroy-on-error |
        tee resultados/modulo1/preparacion_vboxsf.log
    vagrant reload --no-provision | tee resultados/modulo1/remontaje.log
fi

vm_id=$(<.vagrant/machines/default/virtualbox/id)
VBoxManage showvminfo "$vm_id" --machinereadable > resultados/modulo1/virtualbox.log
if ! grep -Fq "CfgFile=\"$project/vms/" resultados/modulo1/virtualbox.log; then
    echo 'La VM registrada está fuera de vms/. Revisa su ubicación antes de ejecutar las cargas.' >&2
    exit 1
fi
if ! grep -Fxq "memory=1024" resultados/modulo1/virtualbox.log; then
    echo 'La configuración registrada de VirtualBox no tiene 1024 MiB.' >&2
    exit 1
fi
guest_disk_size='set -e
    root_device=$(findmnt -n -o SOURCE /)
    root_disk=$(lsblk -ndo PKNAME "$root_device")
    lsblk -bndo SIZE "/dev/$root_disk"
'
disk_bytes=$(vagrant ssh -c "$guest_disk_size" | tr -d '\r')
target_bytes=$((15 * 1024**3))
if [[ ! $disk_bytes =~ ^[0-9]+$ ]]; then
    echo 'No se pudo comprobar la capacidad del disco raíz del invitado.' >&2
    exit 1
fi
if (( disk_bytes > target_bytes )); then
    stage=disco
    if ! command -v qemu-img >/dev/null; then
        echo "La box trae $((disk_bytes / 1024**3)) GiB. Ejecuta ./run_all.sh --install-host para instalar qemu-utils y preparar la copia de 15 GiB." >&2
        exit 1
    fi
    if (( available < 19 * 1024**3 )); then
        echo 'Se necesitan 19 GiB libres para preparar el disco y ejecutar las pruebas.' >&2
        exit 1
    fi
    # La box oficial coloca la raíz en SCSI:0 y el disco de cloud-init en SCSI:1.
    original=$(awk -F '"' '$2 == "SCSI-0-0" { print $4 }' resultados/modulo1/virtualbox.log)
    if [[ $original != "$project/vms/"*/ubuntu-jammy-22.04-cloudimg.vmdk || ! -f $original ]]; then
        echo 'El disco de la VM no coincide con el formato esperado de la box Jammy.' >&2
        exit 1
    fi
    printf 'Preparando una copia de 15 GiB del disco de %s GiB.\n' "$((disk_bytes / 1024**3))"
    vagrant halt |& tee resultados/modulo1/apagado_disco.log
    VBoxManage showvminfo "$vm_id" --machinereadable > resultados/modulo1/virtualbox_apagada.log
    grep -Fxq 'VMState="poweroff"' resultados/modulo1/virtualbox_apagada.log
    disk_dir=$(mktemp -d "${original%/*}/disco-15g.XXXXXX")
    new_disk="$disk_dir/servidor-15g.vdi"
    boot_copy() {
        VBoxManage storageattach "$vm_id" --storagectl SCSI --port 0 --device 0 --type hdd --medium "$new_disk" &&
            vagrant up --provider=virtualbox --no-provision --no-destroy-on-error |& tee resultados/modulo1/arranque_15g.log &&
            [[ $(vagrant ssh -c "$guest_disk_size" | tr -d '\r') == "$target_bytes" ]]
    }
    if ! bash provision/disco_15g.sh "$original" "$new_disk" |& tee resultados/modulo1/copia_disco.log; then
        vagrant up --provider=virtualbox --no-provision --no-destroy-on-error
        exit 1
    fi
    if ! boot_copy; then
        echo 'La copia de 15 GiB no superó la comprobación. Restaurando el disco original.' >&2
        vagrant halt
        VBoxManage storageattach "$vm_id" --storagectl SCSI --port 0 --device 0 --type hdd --medium "$original"
        vagrant up --provider=virtualbox --no-provision --no-destroy-on-error
        exit 1
    fi
    printf 'Disco original conservado en %s\n' "$original"
    VBoxManage showvminfo "$vm_id" --machinereadable > resultados/modulo1/virtualbox.log
fi

stage=modulo1
vagrant ssh -c 'set -e
    hostnamectl
    mountpoint /vagrant/resultados
    test "$(nproc)" -eq 2
    awk '\''$1 == "/swapfile" && $3 >= 1048000 && $3 <= 1048576 { ok=1 } END { exit !ok }'\'' /proc/swaps
    test "$(sudo sysctl -n vm.swappiness)" -eq 60
    id admin_so
    sudo -u admin_so sudo -n id
    source=$(findmnt -n -o SOURCE /)
    disk=$(lsblk -ndo PKNAME "$source")
    test "$(lsblk -bndo SIZE "/dev/$disk")" -eq 16106127360
    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT
    free -h
    swapon --show
    df -h / /tmp
    dpkg-query -W htop procps iotop sysstat python3 stress-ng
' | tee resultados/modulo1/servidor.log

for stage in modulo2 modulo3 modulo4; do
    case "$stage" in
        modulo2) script=modulo2_procesos.sh ;;
        modulo3) script=run_modulo3.sh ;;
        modulo4) script=modulo4_io.sh ;;
    esac
    printf '\n=== %s / estabilización de 15 s ===\n' "$stage"
    sleep 15
    vagrant ssh -c "sudo systemd-run --quiet --wait --pipe --collect --unit=so-lab-$stage \
        -p RuntimeMaxSec=30min -p TimeoutStopSec=20s -p OOMPolicy=continue /opt/so-lab/$script"
    [[ $(<"resultados/$stage/estado.txt") == 0 ]]
done
stage=analisis
python3 analysis/generar_graficas.py --resultados "$project/resultados"
printf '\nEvidencias en %s/resultados. VM encendida.\n' "$project"
