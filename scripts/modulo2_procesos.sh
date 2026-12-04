#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "$0")/common.sh"
start_module modulo2

load='while true; do echo "cargando..." > /dev/null; done'
pids=()
ticks_per_second=$(getconf CLK_TCK)
processors=$(nproc)

spawn_worker() {
    local slot=$1 priority=$2
    nice -n "$priority" bash -c "$load" "carga-cpu-$((slot + 1))" &
    pids[slot]=$!
    workers=("${pids[@]}")
}

cpu_ticks() {
    local stat_line
    local -a fields
    read -r stat_line < "/proc/$1/stat"
    read -ra fields <<< "${stat_line##*) }"
    printf '%s\n' "$((fields[11] + fields[12]))"
}

sample() {
    local stage=$1 start end i
    local -a before after
    ps aux > "$out/ps_aux_$stage.log"
    ps -ef --forest > "$out/arbol_$stage.log"
    ps -o pid,ppid,ni,stat,pcpu,pmem,args -p "$(IFS=,; echo "${pids[*]}")" \
        > "$out/procesos_$stage.txt"
    start=$(date +%s.%N)
    for i in "${!pids[@]}"; do before[i]=$(cpu_ticks "${pids[i]}"); done
    sleep 10
    for i in "${!pids[@]}"; do after[i]=$(cpu_ticks "${pids[i]}"); done
    end=$(date +%s.%N)
    for i in "${!pids[@]}"; do
        awk -v stage="$stage" -v worker="$((i + 1))" -v pid="${pids[i]}" \
            -v ni="$(ps -o ni= -p "${pids[i]}")" -v ticks="$((after[i] - before[i]))" \
            -v hz="$ticks_per_second" -v start="$start" -v end="$end" -v vcpu="$processors" '
                BEGIN { printf "%s,%d,%d,%d,%.3f,%.2f,%d,%d\n", stage, worker, pid, ni,
                    end-start, 100*ticks/(hz*(end-start)), ticks, vcpu }' >> "$out/cpu.csv"
    done
}

printf 'epoch,fase\n' > "$out/fases.csv"
printf 'fase,trabajador,pid,nice,segundos,cpu_pct,ticks,vcpu\n' > "$out/cpu.csv"
monitor vmstat_cpu.log vmstat -n -t 1
monitor mpstat_cpu.log mpstat -P ALL 1
ps aux > "$out/ps_aux_reposo.log"
phase reposo
sleep 5
phase inicial
for i in 0 1 2 3; do spawn_worker "$i" 0; done
sleep 1

# Se guarda una sesión de terminal que luego se puede reproducir con scriptreplay.
(sleep 2; printf q) | timeout -k 2s 10s script --quiet --return \
    --log-out "$out/htop.typescript" --log-timing "$out/htop.timing" \
    --command 'stty rows 32 cols 132; TERM=xterm htop --tree --delay=10' >/dev/null

sample inicial
phase nice
stop_jobs "${pids[3]}"
unset 'pids[3]'
workers=("${pids[@]}")
spawn_worker 3 15
sleep 1
sample nice
phase renice
{
    renice -n -10 -p "${pids[0]}"
    renice -n 19 -p "${pids[1]}"
} > "$out/renice.log"
sleep 1
sample renice
phase fin
check_monitors
