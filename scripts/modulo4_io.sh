#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "$0")/common.sh"
start_module modulo4

testfile=/tmp/testfile
owns_testfile=0
scratch=
module_cleanup() {
    local status=0
    if (( owns_testfile )); then rm -f -- "$testfile" || status=1; fi
    if [[ -n $scratch ]]; then rm -rf -- "$scratch" || status=1; fi
    kernel_log kernel_io.log 'i/o error|buffer i/o|blk_update_request|ext4|xfs|nvme|sata|(^|[^a-z])sd[a-z]+([^a-z]|$)|writeback|blocked for more|reset|timed out' || status=1
    return "$status"
}

if [[ $(findmnt -n -o FSTYPE --target /tmp) == tmpfs ]]; then
    echo 'La prueba requiere /tmp en el disco virtual.' >&2
    exit 1
fi
available=$(df -B1 --output=avail /tmp | tail -1)
if (( available < 9 * 1024 * 1024 * 1024 )); then
    df -h /tmp
    echo 'Se necesitan al menos 9 GiB libres en /tmp para la prueba y sus copias.' >&2
    exit 1
fi
if ! (set -o noclobber; : > "$testfile"); then
    echo "$testfile ya existe. Se conserva su contenido." >&2
    exit 1
fi
owns_testfile=1
scratch=$(mktemp -d /tmp/so-io.XXXXXX)

device=$(findmnt -n -o SOURCE --target /tmp)
disk=$(lsblk -ndo PKNAME "$device")
disk=${disk:-${device##*/}}
printf '%s\n' "$disk" > "$out/dispositivo.txt"
printf 'epoch,fase\n' > "$out/fases.csv"
monitor vmstat_io.log vmstat -n -t 1
monitor iostat_io.log iostat -xz -y -k -t "$disk" 1
monitor iotop.log iotop -b -o -P -t -d 1
phase reposo
sleep 5
check_monitors

run_io() {
    local log=$1 result=0
    shift
    timeout -k 5s 300s "$@" > "$out/$log" 2>&1 &
    workers=("$!")
    wait "${workers[0]}" || result=$?
    workers=()
    return "$result"
}

phase escritura_dd
run_io dd.log dd if=/dev/zero of=/tmp/testfile bs=1M count=4096 oflag=direct
phase compresion
run_io tar_compresion.log tar -czf "$scratch/testfile.tar.gz" -C /tmp testfile
phase descompresion
run_io tar_descompresion.log tar -xzf "$scratch/testfile.tar.gz" -C "$scratch"
test "$(stat -c %s "$scratch/testfile")" -eq 4294967296

phase paralelo
timeout -k 5s 300s dd if="$testfile" of=/dev/null bs=1M iflag=direct \
    > "$out/lectura1.log" 2>&1 &
workers+=("$!")
timeout -k 5s 300s dd if="$scratch/testfile" of=/dev/null bs=1M iflag=direct \
    > "$out/lectura2.log" 2>&1 &
workers+=("$!")
for i in 1 2; do
    timeout -k 5s 300s dd if="$testfile" of="$scratch/copia$i" bs=1M skip="$((i * 256))" \
        count=256 iflag=direct oflag=direct > "$out/escritura$i.log" 2>&1 &
    workers+=("$!")
done
for pid in "${workers[@]}"; do wait "$pid"; done
workers=()

phase sincronizacion
run_io sync.log sync -f "$testfile"
phase recuperacion
sleep 5
check_monitors
phase fin
