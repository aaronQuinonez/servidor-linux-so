#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "$0")/common.sh"
start_module modulo3

module_cleanup() {
    kernel_log kernel_oom.log 'out of memory|oom[-_ ]|oom killer|killed process|memory cgroup|page allocation failure'
}

if ! swapon --show=NAME --noheadings | grep -Fx /swapfile; then
    echo 'Se requiere /swapfile activo para el escenario B.' >&2
    exit 1
fi

printf 'epoch,fase\n' > "$out/fases.csv"
monitor vmstat_memoria.log vmstat -n -t 1
monitor muestreo.log python3 "$(dirname -- "$0")/modulo3_memoria.py" sample "$out"
phase reposo
sleep 5
check_monitors

phase carga
# Limitamos la duración aun si el invitado entra en presión severa.
timeout -k 5s 240s python3 "$(dirname -- "$0")/modulo3_memoria.py" consume \
    "$out/fallos_proceso.csv" > "$out/asignacion.log" 2> "$out/asignacion.log.stderr" &
workers=("$!")
result=0
wait "${workers[0]}" || result=$?
workers=()
phase recuperacion
printf '%s\n' "$result" > "$out/salida_carga.txt"
sleep 5
check_monitors
phase fin

case "$result" in
    0) ;;
    137)
        module_cleanup
        pid=$(<"$out/pid_carga.txt")
        if ! grep -Eiq "killed process $pid \(python3\)|task=python3.*pid=$pid([, ]|$)" "$out/kernel_oom.log"; then
            echo 'La carga recibió SIGKILL sin evidencia de OOM de Python en el kernel.' >&2
            exit "$result"
        fi
        ;;
    *) exit "$result" ;;
esac
