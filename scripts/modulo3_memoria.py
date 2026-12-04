#!/usr/bin/env python3
"""Genera presión progresiva y captura muestras del kernel en procesos separados."""

import argparse
import csv
import os
import resource
import subprocess
import time
from pathlib import Path


def counters(path):
    values = {}
    for line in Path(path).read_text().splitlines():
        name, value, *_ = line.split()
        values[name.rstrip(":")] = int(value)
    return values


def consume(output):
    output.with_name("pid_carga.txt").write_text(f"{os.getpid()}\n")
    x = []
    with output.open("w", newline="", buffering=1) as log:
        writer = csv.writer(log)
        writer.writerow(("epoch", "fase", "bloques", "minflt", "majflt"))

        def record(stage):
            usage = resource.getrusage(resource.RUSAGE_SELF)
            writer.writerow((f"{time.time():.6f}", stage, len(x), usage.ru_minflt, usage.ru_majflt))

        record("inicio")
        for block in range(1500):
            info = counters("/proc/meminfo")
            if info["SwapFree"] < 128 * 1024 and info["MemAvailable"] < 128 * 1024:
                break
            x.append(' ' * 10**6)
            if block % 20 == 0:
                record("asignacion")
            time.sleep(0.05)

        # Leer páginas de los primeros bloques da al kernel la oportunidad de
        # traer de vuelta páginas anónimas que haya enviado a swap.
        checksum = 0
        record("relectura")
        for _ in range(2):
            for block, payload in enumerate(x):
                for offset in range(0, len(payload), 4096):
                    checksum += ord(payload[offset])
                if block % 100 == 0:
                    record("relectura")
                time.sleep(0.003)
        if checksum == 0:
            raise RuntimeError("La prueba no pudo releer páginas asignadas")
        record("fin")
        print(f"Liberación controlada de {len(x) * 10**6} bytes de carga útil.", flush=True)


def sample(output):
    with (
        (output / "memoria.csv").open("w", newline="", buffering=1) as csv_file,
        (output / "meminfo.log").open("w", buffering=1) as mem_log,
        (output / "free_h.log").open("w", buffering=1) as free_log,
    ):
        writer = csv.writer(csv_file)
        writer.writerow((
            "epoch", "ram_total_kib", "ram_disponible_kib", "swap_total_kib",
            "swap_usado_kib", "minflt", "majflt", "free_ms",
        ))
        deadline = time.monotonic()
        while True:
            epoch = time.time()
            raw = Path("/proc/meminfo").read_text()
            fields = dict(line.split(":", 1) for line in raw.splitlines())
            info = {name: int(value.split()[0]) for name, value in fields.items()}
            stats = counters("/proc/vmstat")
            start = time.monotonic()
            free = subprocess.check_output(["free", "-h"], text=True)
            elapsed_ms = (time.monotonic() - start) * 1000
            mem_log.write(f"=== {epoch:.6f} UTC epoch ===\n{raw}\n")
            free_log.write(f"=== {epoch:.6f} UTC epoch / {elapsed_ms:.3f} ms ===\n{free}\n")
            writer.writerow((
                f"{epoch:.6f}", info["MemTotal"], info["MemAvailable"], info["SwapTotal"],
                info["SwapTotal"] - info["SwapFree"], stats["pgfault"] - stats["pgmajfault"],
                stats["pgmajfault"], f"{elapsed_ms:.3f}",
            ))
            deadline = max(deadline + 1, time.monotonic())
            time.sleep(max(0, deadline - time.monotonic()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("consume", "sample"))
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.mode == "consume":
        consume(args.output)
    else:
        sample(args.output)
