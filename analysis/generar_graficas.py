#!/usr/bin/env python3
"""Genera las tres figuras y el cuadro comparativo a partir de una ejecución."""

import argparse
import csv
import re
from datetime import datetime, timezone
from pathlib import Path
from statistics import median
from types import SimpleNamespace

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt


CPU_PHASES = {"inicial": "Inicial", "nice": "nice +15", "renice": "Tras renice"}
IO_PHASES = {
    "escritura_dd": "dd directo",
    "compresion": "Compresión",
    "descompresion": "Descompresión",
    "paralelo": "Paralelo",
    "sincronizacion": "Vaciado",
}
COLORS = ("#236887", "#bf5b38", "#37815a", "#775696", "#976127")
IO_FIELDS = ("rkB/s", "wkB/s", "aqu-sz", "r_await", "w_await", "%util")


def read_csv(path, **conversions):
    with path.open(newline="") as file:
        rows = list(csv.DictReader(file))
    if not rows:
        raise ValueError(f"{path}: no contiene muestras")
    for row in rows:
        for field, convert in conversions.items():
            row[field] = convert(row[field])
    return rows


def timestamp(value):
    instant = datetime.fromisoformat(value)
    if instant.tzinfo is None:
        instant = instant.replace(tzinfo=timezone.utc)
    return instant.timestamp()


def read_vmstat(path):
    rows = []
    fields = ("r", "b", "si", "so", "bi", "bo", "id", "wa")
    for line in path.read_text().splitlines():
        parts = line.split()
        if parts[:2] == ["r", "b"]:
            columns = {name: parts.index(name) for name in fields}
        elif parts and parts[0].isdigit():
            sample = {name: int(parts[index]) for name, index in columns.items()}
            sample["epoch"] = timestamp(" ".join(parts[-2:]))
            rows.append(sample)
    if len(rows) < 2:
        raise ValueError(f"{path}: no contiene muestras de vmstat por intervalo")
    # Jammy incluye un primer registro con promedios desde el arranque.
    return rows[1:]


def read_iostat(path, device):
    rows = []
    for line in path.read_text().splitlines():
        line = line.strip()
        if re.match(r"^\d{4}-\d{2}-\d{2}[T ]\d", line):
            rows.append({"epoch": timestamp(line), **dict.fromkeys(IO_FIELDS, 0.0)})
        elif line.startswith(("Device ", "Device:")):
            columns = {name: line.split().index(name) for name in IO_FIELDS}
        elif line.split()[:1] == [device]:
            values = line.split()
            rows[-1].update({name: float(values[index]) for name, index in columns.items()})
    if not any(row["rkB/s"] or row["wkB/s"] for row in rows):
        raise ValueError(f"{path}: iostat no registró actividad de {device}")
    return rows


def read_phases(path, names):
    rows = read_csv(path, epoch=float)
    if [row["fase"] for row in rows] != names:
        raise ValueError(f"{path}: la secuencia de fases está incompleta")
    epochs = [row["epoch"] for row in rows]
    if any(a >= b for a, b in zip(epochs, epochs[1:])):
        raise ValueError(f"{path}: las marcas de tiempo no avanzan")
    return dict(zip(names, epochs))


def select(rows, start, finish):
    # vmstat e iostat publican el final de un intervalo, redondeado al segundo.
    selected = [row for row in rows if start <= row["epoch"] < finish]
    if not selected:
        raise ValueError("No hay muestras en la ventana solicitada")
    return selected


def load(root):
    cpu_dir, mem_dir, io_dir = (root / f"modulo{number}" for number in (2, 3, 4))
    for folder in (cpu_dir, mem_dir, io_dir):
        if (folder / "estado.txt").read_text().strip() != "0":
            raise ValueError(f"{folder}: la ejecución del módulo falló")
    cpu = read_csv(
        cpu_dir / "cpu.csv", trabajador=int, pid=int, nice=int, cpu_pct=float, vcpu=int,
    )
    if {(row["fase"], row["trabajador"]) for row in cpu} != {
        (phase, worker) for phase in CPU_PHASES for worker in range(1, 5)
    } or len(cpu) != 12:
        raise ValueError("La comparación de CPU requiere cuatro procesos por fase")
    for stage, priorities in (
        ("inicial", [0, 0, 0, 0]), ("nice", [0, 0, 0, 15]), ("renice", [-10, 19, 0, 15]),
    ):
        actual = {r["trabajador"]: r["nice"] for r in cpu if r["fase"] == stage}
        if actual != dict(enumerate(priorities, start=1)):
            raise ValueError(f"Prioridades inesperadas en la fase {stage}")
    cpu_phases = read_phases(cpu_dir / "fases.csv", ["reposo", *CPU_PHASES, "fin"])
    cpu_vm = read_vmstat(cpu_dir / "vmstat_cpu.log")

    mem = read_csv(
        mem_dir / "memoria.csv", epoch=float, ram_total_kib=int, ram_disponible_kib=int,
        swap_total_kib=int, swap_usado_kib=int, minflt=int, majflt=int, free_ms=float,
    )
    mem_phases = read_phases(mem_dir / "fases.csv", ["reposo", "carga", "recuperacion", "fin"])
    mem_vm = read_vmstat(mem_dir / "vmstat_memoria.log")
    faults = read_csv(
        mem_dir / "fallos_proceso.csv", epoch=float, bloques=int, minflt=int, majflt=int,
    )
    if len(faults) < 2:
        raise ValueError("El proceso de memoria no registró suficientes muestras de fallos")
    mem_status = int((mem_dir / "salida_carga.txt").read_text())
    if mem_status not in (0, 137):
        raise ValueError(f"La carga de memoria terminó con estado {mem_status}")

    io_phases = read_phases(io_dir / "fases.csv", ["reposo", *IO_PHASES, "recuperacion", "fin"])
    io_vm = read_vmstat(io_dir / "vmstat_io.log")
    device = (io_dir / "dispositivo.txt").read_text().strip()
    io_disk = read_iostat(io_dir / "iostat_io.log", device)
    dd_log = (io_dir / "dd.log").read_text()
    match = re.search(r"^(\d+) bytes .*?copied,\s*([\d.]+) s,", dd_log, re.M)
    if not match or int(match[1]) != 4096 * 1024**2 or float(match[2]) <= 0:
        raise ValueError("dd.log no confirma la escritura directa completa de 4 GiB")
    if not (io_dir / "iotop.log").stat().st_size:
        raise ValueError("iotop.log está vacío")

    return SimpleNamespace(
        cpu=cpu, cpu_vm=cpu_vm, cpu_phases=cpu_phases, mem=mem, mem_vm=mem_vm,
        mem_phases=mem_phases, faults=faults, mem_status=mem_status, io_vm=io_vm, io_disk=io_disk,
        device=device, io_phases=io_phases, dd_bytes=int(match[1]), dd_seconds=float(match[2]),
    )


def save(fig, path):
    fig.savefig(path, dpi=300, facecolor="white")
    plt.close(fig)


def cpu_figure(data, folder):
    fig, ax = plt.subplots(figsize=(10, 5.3), layout="constrained")
    positions = range(1, 5)
    for phase_index, (phase, label) in enumerate(CPU_PHASES.items()):
        bars_x = [x + (phase_index - 1) * 0.24 for x in positions]
        rows = sorted(
            (r for r in data.cpu if r["fase"] == phase), key=lambda row: row["trabajador"],
        )
        bars = ax.bar(bars_x, [r["cpu_pct"] for r in rows], width=0.23,
                      color=COLORS[phase_index], label=label)
        ax.bar_label(bars, labels=[f"NI {r['nice']:+d}" for r in rows], fontsize=8, padding=3)
    ax.set(title="Escenario A · Reparto de CPU según prioridad", ylabel="% de una vCPU",
           ylim=(0, max(110, max(r["cpu_pct"] for r in data.cpu) + 15)))
    ax.set_xticks(list(positions), [f"Trabajador {x}" for x in positions])
    ax.legend(loc="upper left", ncols=3)
    ax.grid(axis="y", alpha=0.22)
    ax.set_axisbelow(True)
    save(fig, folder / "01_cpu_prioridad.png")


def curve(ax, rows, field, start, label, color, divisor=1):
    ax.plot([r["epoch"] - start for r in rows], [r[field] / divisor for r in rows],
            color=color, label=label, linewidth=1.6)


def decorate(axes):
    axes[-1].set_xlabel("Tiempo desde el inicio del muestreo (s)")
    for ax in axes:
        ax.set_ylim(bottom=0)
        ax.grid(alpha=0.22)
        ax.legend(loc="upper left")


def memory_figure(data, folder):
    fig, axes = plt.subplots(4, 1, sharex=True, figsize=(11, 10), layout="constrained")
    fig.suptitle("Escenario B · Presión de memoria, swap y fallos de página")
    start = data.mem_phases["reposo"]
    for row in data.mem:
        row["ram_usada_kib"] = row["ram_total_kib"] - row["ram_disponible_kib"]
    curve(axes[0], data.mem, "ram_usada_kib", start, "RAM usada (total − disponible)", COLORS[0], 1024)
    curve(axes[0], data.mem, "swap_usado_kib", start, "Swap usado", COLORS[1], 1024)
    axes[0].set_ylabel("MiB")
    for idx, (field, label) in enumerate((("si", "Swap-in"), ("so", "Swap-out"))):
        curve(axes[1], data.mem_vm, field, start, label, COLORS[idx], 1024)
    axes[1].set_ylabel("MiB/s")
    rates = [
        {
            "epoch": current["epoch"],
            **{f: (current[f] - prev[f]) / (current["epoch"] - prev["epoch"])
               for f in ("minflt", "majflt")},
        }
        for prev, current in zip(data.mem, data.mem[1:]) if current["epoch"] > prev["epoch"]
    ]
    for idx, (field, label) in enumerate((("minflt", "Menores"), ("majflt", "Mayores"))):
        curve(axes[2], rates, field, start, label, COLORS[idx])
    axes[2].set_yscale("symlog", linthresh=1)
    axes[2].set_ylabel("Fallos/s del sistema\n(escala simétrica log)")
    curve(axes[3], data.mem, "free_ms", start, "Duración de free -h", COLORS[2])
    axes[3].set_ylabel("ms")
    for ax in axes:
        ax.axvspan(data.mem_phases["carga"] - start,
                   data.mem_phases["recuperacion"] - start, color=COLORS[0], alpha=0.08)
    decorate(axes)
    save(fig, folder / "02_memoria_swap.png")


def io_figure(data, folder):
    fig, axes = plt.subplots(4, 1, sharex=True, figsize=(11, 10), layout="constrained")
    fig.suptitle(f"Escenario C · Rendimiento de E/S en {data.device}")
    start = data.io_phases["reposo"]
    curve(axes[0], data.io_disk, "rkB/s", start, "Lectura", COLORS[0], 1024)
    curve(axes[0], data.io_disk, "wkB/s", start, "Escritura", COLORS[1], 1024)
    axes[0].set_ylabel("MiB/s del disco")
    curve(axes[1], data.io_vm, "wa", start, "iowait", COLORS[1])
    axes[1].set_ylabel("% CPU")
    curve(axes[2], data.io_vm, "b", start, "Procesos bloqueados (b)", COLORS[2])
    axes[2].set_ylabel("Procesos")
    axes[2].yaxis.get_major_locator().set_params(integer=True)
    curve(axes[3], data.io_disk, "aqu-sz", start, "Cola promedio (aqu-sz)", COLORS[3])
    axes[3].set_ylabel("Solicitudes")
    for idx, (phase, label) in enumerate(IO_PHASES.items()):
        phases = list(data.io_phases)
        left = data.io_phases[phase] - start
        right = data.io_phases[phases[phases.index(phase) + 1]] - start
        for ax in axes:
            ax.axvspan(left, right, color=COLORS[idx], alpha=0.10)
        axes[0].text((left + right) / 2, 0.98 - 0.09 * (idx % 2), label, ha="center",
                     va="top", transform=axes[0].get_xaxis_transform(), fontsize=8)
    decorate(axes)
    save(fig, folder / "03_entrada_salida.png")


def peak(rows, field):
    return max(row[field] for row in rows)


def delta(rows, field):
    return rows[-1][field] - rows[0][field]


def summary(data, path):
    cpu = select(data.cpu_vm, data.cpu_phases["inicial"], data.cpu_phases["fin"])
    cpu_busy = 100 - min(r["id"] for r in cpu)
    cpu_r = peak(cpu, "r")
    vcpus = data.cpu[0]["vcpu"]
    cpu_confirmed = next((row for row in cpu if row["id"] <= 5 and row["r"] > vcpus), None)
    mem_idle = select(data.mem, data.mem_phases["reposo"], data.mem_phases["carga"])
    mem_load = select(data.mem, data.mem_phases["carga"], data.mem_phases["recuperacion"])
    mem_vm = select(data.mem_vm, data.mem_phases["carga"], data.mem_phases["recuperacion"])
    swap_start = next((r for r in mem_load if r["swap_usado_kib"] > peak(mem_idle, "swap_usado_kib")), None)
    swap_when = (
        f"{swap_start['epoch'] - data.mem_phases['carga']:.2f} s desde el inicio de la carga"
        if swap_start else "sin crecimiento observado durante la carga"
    )
    io_begin = data.io_phases["escritura_dd"]
    io_end = data.io_phases["recuperacion"]
    io_vm = select(data.io_vm, io_begin, io_end)
    io_disk = select(data.io_disk, io_begin, io_end)
    io_pressure = next((row for row in io_vm if row["b"] > 0 and row["wa"] > 0), None)
    io_util = peak(io_disk, "%util")
    speed = data.dd_bytes / 1024**2 / data.dd_seconds
    bottlenecks = (
        f"CPU con cola de ejecutables a los {cpu_confirmed['epoch'] - data.cpu_phases['inicial']:.1f} s"
        if cpu_confirmed else "CPU bajo carga. El muestreo no confirma saturación",
        "RAM con crecimiento de swap" if swap_start else "Presión de RAM. El muestreo no detectó crecimiento de swap",
        f"Disco virtual bajo presión. Bloqueo e iowait observados a los {io_pressure['epoch'] - io_begin:.1f} s"
        if io_pressure else "Disco virtual bajo carga. Bloqueo e iowait no coincidieron en las muestras",
    )
    lines = [
        "# Cuadro comparativo de escenarios", "",
        "| Escenario | ¿Qué recurso se saturó primero? | ¿Qué estrategia usa Linux para recuperarse? | ¿Qué se observó y qué se aprendió? |",
        "|---|---|---|---|",
        f"| A · CPU | {bottlenecks[0]}. Máx. no ocioso {cpu_busy} %, cola r máx. {cpu_r} con {vcpus} vCPU. "
        "| El planificador reparte el tiempo según la prioridad y sigue ejecutando procesos de menor peso. "
        "| El cuadro de procesos permite contrastar cuánto tiempo recibió cada trabajador cuando cambió su nice. |",
        f"| B · Memoria | {bottlenecks[1]}. Primer aumento de swap: {swap_when}. "
        "| El kernel puede recuperar caché y mandar páginas anónimas a swap. La relectura puede traerlas de vuelta. "
        f"| Swap pico {peak(mem_load, 'swap_usado_kib') / 1024:.2f} MiB y "
        f"{delta(mem_load, 'minflt'):,} fallos menores / {delta(mem_load, 'majflt'):,} mayores del sistema en la ventana medida. |",
        f"| C · E/S | {bottlenecks[2]}. "
        "| La capa de bloques encola solicitudes y despierta tareas conforme se completa la E/S. "
        f"| dd escribió a {speed:.2f} MiB/s. La cola llegó a {peak(io_disk, 'aqu-sz'):.2f} solicitudes y vmstat vio hasta {peak(io_vm, 'b')} procesos bloqueados. |",
        "", "## A · CPU por proceso", "",
        "El porcentaje se calcula a partir de los ticks de usuario y sistema en cada intervalo. "
        "100 % equivale a una vCPU. El trabajador 4 se relanza con `nice -n 15` al comenzar la segunda fase.", "",
        "| Fase | Trabajador | PID | Nice | % de una vCPU |",
        "|---|---:|---:|---:|---:|",
    ]
    lines += [
        f"| {CPU_PHASES[r['fase']]} | {r['trabajador']} | {r['pid']} | {r['nice']:+d} | {r['cpu_pct']:.2f} |"
        for r in data.cpu
    ]
    idle_latency = median(r["free_ms"] for r in mem_idle)
    load_latency = median(r["free_ms"] for r in mem_load)
    lines += [
        "", "## B · Memoria, swap y fallos", "",
        f"- RAM usada máxima {(mem_load[0]['ram_total_kib'] - min(r['ram_disponible_kib'] for r in mem_load)) / 1024:.2f} MiB. "
        f"MemAvailable mínima {min(r['ram_disponible_kib'] for r in mem_load) / 1024:.2f} MiB.",
        f"- Swap máximo de reposo {peak(mem_idle, 'swap_usado_kib') / 1024:.2f} MiB. Primer aumento {swap_when}.",
        f"- Picos de si/so {peak(mem_vm, 'si')} / {peak(mem_vm, 'so')} KiB/s.",
        f"- Carga Python de hasta {peak(data.faults, 'bloques') * 10**6:,} bytes útiles registrados. "
        f"Incremento de fallos del proceso entre sus muestras {delta(data.faults, 'minflt'):,} menores / "
        f"{delta(data.faults, 'majflt'):,} mayores.",
        f"- Mediana de duración de `free -h` {idle_latency:.3f} ms en reposo y {load_latency:.3f} ms bajo carga. "
        "La duración de ese comando es una aproximación a la respuesta del invitado.",
        f"- Resultado de la carga Python: {'liberación controlada' if data.mem_status == 0 else 'SIGKILL con evidencia OOM en el kernel'}.",
        "", "## C · Entrada y salida", "",
        f"- dd transfirió {data.dd_bytes:,} bytes en {data.dd_seconds:.6g} s ({speed:.2f} MiB/s).",
        f"- `{data.device}`: lectura/escritura máximas {peak(io_disk, 'rkB/s') / 1024:.2f} / "
        f"{peak(io_disk, 'wkB/s') / 1024:.2f} MiB/s. Colas `aqu-sz` máx. {peak(io_disk, 'aqu-sz'):.2f}.",
        f"- Máximos de latencia promedio de lectura/escritura {peak(io_disk, 'r_await'):.2f} / "
        f"{peak(io_disk, 'w_await'):.2f} ms. iowait máximo {peak(io_vm, 'wa')} % y b máximo {peak(io_vm, 'b')}.",
        f"- Máximos de bi/bo en vmstat {peak(io_vm, 'bi')} / {peak(io_vm, 'bo')} KiB/s para el invitado.",
    ]
    lines.append(f"- Pico de `%util` reportado por `iostat` {io_util:.2f} %.")
    if io_util > 100:
        lines.append(
            "- Se conserva el valor fuera del rango porcentual tal como aparece en el log. "
            "Para interpretar la presión de E/S se usan también la cola, la espera y las tareas bloqueadas. "
            "[Manual de iostat](https://github.com/sysstat/sysstat/blob/v12.5.2/man/iostat.in)"
        )
    path.write_text("\n".join(lines) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resultados", type=Path, default=Path(__file__).resolve().parents[1] / "resultados")
    base = parser.parse_args().resultados
    try:
        data = load(base)
        summary(data, base / "resumen_metricas.md")
        figures = base / "graficas"
        figures.mkdir(exist_ok=True)
        cpu_figure(data, figures)
        memory_figure(data, figures)
        io_figure(data, figures)
    except (OSError, ValueError, KeyError, IndexError) as error:
        parser.exit(1, f"No se pudo analizar la ejecución: {error}\n")


if __name__ == "__main__":
    main()
