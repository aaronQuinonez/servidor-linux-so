#!/usr/bin/env bash
export LC_ALL=C TZ=UTC S_TIME_FORMAT=ISO
export PYTHONUNBUFFERED=1

start_module() {
    module=$1
    [[ $EUID -eq 0 && $(hostname -s) == servidor-so-grupo ]] ||
        { echo 'Ejecuta este módulo como root dentro de la VM.' >&2; exit 1; }
    mountpoint -q /vagrant/resultados ||
        { echo 'Falta el montaje /vagrant/resultados.' >&2; exit 1; }
    exec 8>/run/lock/so-lab.lock
    flock -n 8 || { echo 'Ya se está ejecutando una prueba en la VM.' >&2; exit 1; }

    out=$(mktemp -d "/run/so-${module}.XXXXXX")
    mkdir -p "/vagrant/resultados/$module"
    monitors=()
    workers=()
    start_epoch=$(date +%s)
    trap finish_module EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
}

stop_jobs() {
    if [[ $# -gt 0 ]]; then
        kill "$@" 2>/dev/null || true
        wait "$@" 2>/dev/null || true
    fi
}

monitor() {
    local log=$1
    shift
    stdbuf -oL -eL "$@" > "$out/$log" 2> "$out/$log.stderr" &
    monitors+=("$!")
}

check_monitors() {
    local pid log
    for pid in "${monitors[@]}"; do
        if ! kill -0 "$pid" 2>/dev/null; then
            echo "Un monitor de $module se detuvo. Revisa los archivos .stderr." >&2
            return 1
        fi
    done
    for log in "$out"/*.stderr; do
        case "${log##*/}" in
            asignacion.log.stderr|kernel_*.log.stderr) continue ;;
        esac
        if [[ -s $log ]]; then
            printf 'El monitor escribió en stderr (%s).\n' "${log##*/}" >&2
            return 1
        fi
    done
}

phase() {
    printf '%s,%s\n' "$(date +%s.%N)" "$1" >> "$out/fases.csv"
}

kernel_log() {
    local log=$1 pattern=$2
    {
        printf '=== dmesg desde %s UTC ===\n' "$(date -d "@$start_epoch" '+%F %T')"
        dmesg --time-format iso --since "$(date -d "@$start_epoch" '+%F %T')" |
            awk -v pattern="$pattern" 'tolower($0) ~ pattern' || return 1
        printf '\n=== journalctl -k ===\n'
        journalctl -k --since "@$start_epoch" --no-pager -o short-iso |
            awk -v pattern="$pattern" 'tolower($0) ~ pattern'
    } > "$out/$log" 2> "$out/$log.stderr"
}

finish_module() {
    local status=$?
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    stop_jobs "${workers[@]}"
    stop_jobs "${monitors[@]}"
    if declare -F module_cleanup >/dev/null; then
        module_cleanup || status=1
    fi
    printf '%s\n' "$status" > "$out/estado.txt"
    if ! cp -- "$out"/* "/vagrant/resultados/$module/"; then
        echo "No se copiaron todas las evidencias. Se conservan en $out." >&2
        exit 1
    fi
    rm -r -- "$out"
    exit "$status"
}
