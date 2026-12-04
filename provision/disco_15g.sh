#!/usr/bin/env bash
# Construye un VDI nuevo a partir de un disco Jammy apagado. El origen se abre para lectura.
set -euo pipefail
export LC_ALL=C
source_image=$1
destination=$2
target_bytes=$((15 * 1024**3))
[[ ! -e $destination ]]
scratch=$(mktemp -d "${TMPDIR:-/tmp}/so-disco.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

qemu-img convert -O raw -S 4096 "$source_image" "$scratch/origen.raw"
layout=$(sfdisk --json "$scratch/origen.raw" | python3 -c '
import json
import sys
disk = json.load(sys.stdin)["partitiontable"]
parts = disk["partitions"]
if disk["label"] != "dos" or disk["sectorsize"] != 512 or len(parts) != 1:
    sys.exit("Se esperaba el disco Jammy con una sola partición Linux en MBR.")
part = parts[0]
if part["type"] != "83" or not part.get("bootable") or part["start"] < 2048:
    sys.exit("La partición de arranque no coincide con la box Jammy.")
print(part["start"], part["size"])
')
read -r start sectors <<< "$layout"
offset=$((start * 512))
capacity=$((target_bytes - offset))
if (( capacity <= 0 || capacity % 4096 != 0 )); then
    echo 'El inicio de la partición no admite el tamaño solicitado.' >&2
    exit 1
fi
dd if="$scratch/origen.raw" of="$scratch/arranque" bs=512 count="$start" status=none
dd if="$scratch/origen.raw" of="$scratch/raiz.ext4" bs=4M iflag=skip_bytes,count_bytes \
    skip="$offset" count="$((sectors * 512))" conv=sparse status=none
rm -- "$scratch/origen.raw"

if [[ $(blkid -p -o value -s TYPE "$scratch/raiz.ext4") != ext4 ]]; then
    echo 'El filesystem raíz de Jammy debe ser ext4.' >&2
    exit 1
fi
check_fs() {
    local status=0
    e2fsck -fp "$scratch/raiz.ext4" || status=$?
    (( status <= 1 ))
}
check_fs
if (( sectors * 512 > capacity )); then
    resize2fs "$scratch/raiz.ext4" "$((capacity / 1024))K"
fi
truncate -s "$capacity" "$scratch/raiz.ext4"
resize2fs "$scratch/raiz.ext4"
check_fs

truncate -s "$target_bytes" "$scratch/final.raw"
dd if="$scratch/arranque" of="$scratch/final.raw" bs=4M conv=notrunc status=none
dd if="$scratch/raiz.ext4" of="$scratch/final.raw" bs=4M oflag=seek_bytes seek="$offset" \
    conv=sparse,notrunc status=none
printf 'start=%s, size=%s, type=83, bootable\n' "$start" "$((capacity / 512))" |
    sfdisk --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 1 "$scratch/final.raw"
# Conservamos el cargador anterior, la firma MBR y el área de GRUB antes de la partición.
cmp -n 446 "$scratch/arranque" "$scratch/final.raw"
cmp -i 512:512 -n "$((offset - 512))" "$scratch/arranque" "$scratch/final.raw"
qemu-img convert -O vdi -S 4096 "$scratch/final.raw" "$scratch/servidor.vdi"
qemu-img info --output=json "$scratch/servidor.vdi" |
    python3 -c 'import json, sys; info = json.load(sys.stdin); sys.exit(info["virtual-size"] != 15 * 1024**3)'
mv -T -- "$scratch/servidor.vdi" "$destination"
