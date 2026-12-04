# Trabajo final de Sistemas Operativos

El proyecto final del curso implementa un servidor Ubuntu 22.04 y analiza su comportamiento bajo cargas de CPU, memoria y entrada/salida. El flujo automatizado configura la VM con 2 vCPU, 1024 MiB de RAM y un disco dinámico de 15 GiB. Vagrant publica SSH en la interfaz local del host y monta `resultados/` en el invitado. VirtualBox guarda las nuevas VM en `vms/`. La box y los temporales de Vagrant se descargan en `.vagrant_home/`, dentro del proyecto en `/home`.

Los scripts generan `resultados/` durante la ejecución local. Para arrancar una VM ya aprovisionada, usa `VAGRANT_HOME="$PWD/.vagrant_home" vagrant up --no-provision`.

## Primera ejecución en Ubuntu

Desde una terminal del host, como usuario normal, con conexión a los repositorios:

```bash
./run_all.sh --install-host
```

La opción instala paquetes mediante APT. Cuando faltan las herramientas, añade los repositorios firmados de Oracle y HashiCorp. VirtualBox 7.2 admite el kernel 7.0 del host desde la versión 7.2.8. El script descarga la box oficial Jammy desde Canonical y verifica su SHA-256. [VirtualBox 7.2.8](https://download.virtualbox.org/virtualbox/7.2.8/UserManual.pdf#page=475) · [Instalación de Vagrant](https://developer.hashicorp.com/vagrant/install) · [Imágenes de Ubuntu Jammy](https://cloud-images.ubuntu.com/jammy/current/)

La box oficial trae un VMDK dinámico de 40 GiB. El orquestador apaga brevemente la VM para copiar la raíz a un VDI dinámico de 15 GiB mediante `qemu-img`, incluido en `qemu-utils`. Conserva el VMDK original en `vms/` como respaldo y valida el tamaño por SSH. Si falla el arranque con el VDI, vuelve a conectar el original.

Con las dependencias instaladas, ejecuta `./run_all.sh`. El flujo conserva las evidencias previas en `resultados/historico/`. El archivo `resultados/ejecucion.log` registra la etapa y el código de salida si algo falla. La VM queda encendida. Si VirtualBox informa `VERR_SVM_IN_USE` o que AMD-V está ocupado, cierra las VM KVM, ejecuta `sudo modprobe -r kvm_amd kvm` en el host y vuelve a ejecutar el flujo.

## Evidencias del informe

| Carpeta | Evidencias |
|---|---|
| `resultados/modulo1/` | Aprovisionamiento, versión de Ubuntu, usuario y sudo, SSH, almacenamiento, swap y herramientas instaladas. |
| `resultados/modulo2/` | `cpu.csv` compara tres intervalos de diez segundos con cuatro trabajadores. Incluye capturas `ps aux`, árboles, prioridad efectiva, sesión de `htop` y logs de `vmstat` y `mpstat`. |
| `resultados/modulo3/` | Muestras por segundo de `free -h`, `/proc/meminfo` y `vmstat`. Registra fallos del sistema y del proceso Python. La carga asigna bloques de un millón de bytes cada 50 ms, hasta 1500 bloques o hasta alcanzar la reserva de memoria, y relee páginas para observar swap-in cuando el kernel haya paginado. |
| `resultados/modulo4/` | Escritura directa de 4 GiB, compresión, extracción y cuatro trabajos paralelos. `iotop`, `iostat` y `vmstat` registran la actividad. Los archivos de prueba se limpian al terminar. |
| `resultados/graficas/` | Tres PNG a 300 dpi, uno para cada escenario. |
| `resultados/resumen_metricas.md` | Cuadro de la sección 5 y métricas tomadas de la ejecución. |

Los módulos se ejecutan en serie con 15 segundos de estabilización y registran intervalos de reposo. Los recolectores guardan los datos en `/run` durante cada prueba y copian las evidencias a la carpeta compartida al salir. Los fallos globales se calculan con `pgfault − pgmajfault` y `pgmajfault` de `/proc/vmstat`. El consumo de CPU se calcula con deltas de ticks del proceso. `vmstat` mide actividad agregada del invitado e `iostat` reporta el disco virtual de la prueba.

## Capturas y video

```bash
export VAGRANT_HOME="$PWD/.vagrant_home"
vagrant ssh
```

Dentro de la VM puedes usar `htop --tree`, `sudo iotop -o` y `sudo -iu admin_so`. En otra sesión SSH puedes repetir un escenario para capturarlo en vivo con `sudo /opt/so-lab/modulo2_procesos.sh`, `sudo /opt/so-lab/run_modulo3.sh` o `sudo /opt/so-lab/modulo4_io.sh`. Copia las evidencias de la ejecución que quieras conservar antes de repetir un módulo manualmente, porque cada módulo escribe en su carpeta habitual. Para reproducir la captura de `htop` desde el host:

```bash
scriptreplay --timing resultados/modulo2/htop.timing --log-out resultados/modulo2/htop.typescript
```

El PDF pide un informe de al menos 20 páginas, con teoría, explicación de herramientas, capturas, gráficas y análisis técnico, y un video de 5 a 8 minutos. Usa las observaciones de tu VM para redactar el análisis y preparar la demostración.
