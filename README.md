# Orbe: Claude Code en tu Mac, desde el teléfono

Un orbe en el escritorio de tu Mac que mantiene encendido `claude remote-control`, para que desde la app de Claude en el teléfono le pidas algo a Claude y lo haga **en tu computadora**: con tus archivos, tu terminal y tus programas. Es gratis, el código está aquí para que lo leas antes de instalarlo, y se instala pegándole un mensaje a Claude.

![El Orbe encendido y apagado, sobre fondo oscuro y claro](diseno/vista-previa.png)

> Proyecto personal y **no oficial**, del Lab de David Iriza. No tiene relación con Anthropic ni está respaldado por Anthropic. "Claude" y "Claude Code" son marcas de Anthropic.

## Qué te queda instalado

| Pieza | Qué hace |
|---|---|
| **Orbe** (`/Applications/Orbe.app`) | Brilla mientras hay un Remote Control encendido (el suyo o uno que abras tú). Si no hay ninguno, un toque lo enciende en `~/proyectos`, dentro de tmux y sin ventanas. Se abre solo al iniciar sesión y gasta casi nada de CPU. |
| **`~/proyectos` con acceso a toda tu carpeta de inicio** | Las sesiones del teléfono empiezan en `~/proyectos`, pero pueden trabajar en cualquier carpeta tuya. No se mueve ni se renombra ningún proyecto. |
| **Memoria compartida** | Las sesiones del Orbe recuerdan lo mismo que tus chats de Claude en la computadora. Claude Code guarda la memoria por carpeta, y aquí `~/proyectos` y tu carpeta de inicio pasan a compartir la misma. |
| **Contexto compartido** (opcional) | Una sección en `~/.claude/CLAUDE.md` para escribir quién eres y en qué andas. Todas tus sesiones la leen. |

El orbe se ve así:

- **Encendido**: esfera de cristal naranja con el robotcito de Claude Code adentro, que parpadea; plasma girando, anillos orbitando y una onda de energía cada pocos segundos.
- **Apagado**: cristal ahumado con el robot tenue. Un toque lo enciende.
- **Clic derecho**: estado, carpetas de cada Remote Control, apagar el del orbe, ver su terminal y opciones.

## Requisitos

- Mac con macOS 13 o más nuevo.
- [Claude Code](https://code.claude.com) en la terminal, con sesión iniciada con tu cuenta de claude.ai en un plan **Pro, Max, Ultra, Team o Enterprise**. Remote Control no funciona con una API key. En Team y Enterprise, tu administrador tiene que activarlo.
- [Homebrew](https://brew.sh) (para instalar tmux) y las herramientas de línea de comandos de Apple (`xcode-select --install`).

## Instalar: pídeselo a Claude

Abre Claude Code en tu Mac y pega esto:

```text
Instala el Orbe de Remote Control en mi Mac. Baja las instrucciones completas con
curl -fsSL https://raw.githubusercontent.com/davidiriza-lab/orbe-remote-control/main/INSTALAR.md
y síguelas paso a paso. No muevas ninguno de mis proyectos.
```

Claude revisa tu sistema, te hace dos preguntas, respalda lo que vaya a cambiar y te pide que hagas tú solo lo que requiere tu contraseña o tu cuenta. Tarda unos 10 minutos.

Si antes quieres ver qué va a hacer, lee [`INSTALAR.md`](INSTALAR.md): son las mismas instrucciones que sigue Claude.

## En el teléfono

1. Instala la app de **Claude** y entra con la misma cuenta que usas en Claude Code.
2. Toca **Code**. Tu Mac aparece en la lista con un ícono de computadora y un punto verde mientras el orbe brilla. No hay que emparejar nada.
3. Abre una sesión: corre en tu Mac y la sigues desde el teléfono. También funciona desde [claude.ai/code](https://claude.ai/code).
4. Para recibir avisos, en Claude Code escribe `/config` y activa las notificaciones push.

La Mac tiene que estar encendida y despierta. Si se duerme o pierde internet, al volver se reconecta sola; si no, un toque al orbe.

Detalles oficiales de Remote Control: https://code.claude.com/docs/en/remote-control

## Cómo funciona

```
Teléfono (app de Claude, pestaña Code)
        │  HTTPS, a través de tu cuenta de Anthropic
        ▼
claude remote-control   ← vive en tmux (servidor `tmux -L orbe`, sesión `orbe-rc`)
        │  cada sesión que abres corre aquí, en ~/proyectos
        ▼
Tu Mac: archivos, terminal, programas, memoria de Claude
```

- El orbe detecta los procesos `claude remote-control` cada 2.5 segundos leyendo la lista de procesos del sistema, sin lanzar comandos.
- "Apagar el del orbe" solo apaga el que arrancó él. Nunca toca los que abriste tú en Terminal o VS Code.
- Cerrar o reinstalar el orbe no apaga Remote Control: sigue vivo en tmux.
- Las animaciones las dibuja macOS (Core Animation), por eso la app casi no usa CPU.

## Personalizar

- **Otra carpeta de trabajo**: `defaults write io.github.davidiriza-lab.orbe carpeta /ruta/a/tu/carpeta` y vuelve a abrir el orbe. Esa carpeta también tiene que ser confiable para Claude (corre ahí `claude remote-control` una vez y contesta que sí).
- **Ver la terminal de Remote Control**: clic derecho → *Ver su terminal*, o `tmux -L orbe attach -t orbe-rc`. `Ctrl-b d` la suelta sin apagarlo.
- **Bitácora**: `~/Library/Logs/Orbe/orbe.log`. Si se cayó: `~/Library/Logs/Orbe/ultima-caida.txt`.

## Archivos del repo

- `INSTALAR.md`: las instrucciones que sigue Claude.
- `orbe/`: la app (Swift, un solo archivo, sin Xcode) y su instalador `orbe/instalar.sh`.
- `scripts/configurar.sh`: prepara `~/proyectos`, une la memoria, agrega el contexto y revisa (`revisar`). Se puede correr varias veces y respalda antes de cambiar algo.
- `plantillas/contexto-compartido.md`: la plantilla de contexto.

## Quitarlo

```bash
pkill -x Orbe
rm -rf /Applications/Orbe.app ~/Library/LaunchAgents/io.github.davidiriza-lab.orbe.plist
tmux -L orbe kill-server   # solo si también quieres apagar el Remote Control que arrancó el orbe
```

Lo demás (la configuración de `~/proyectos`, la memoria compartida y la sección de contexto) es tuyo y puedes dejarlo. Las copias de lo que había antes quedaron como `*.bak-<fecha>` y en `~/.claude/respaldos-memoria-<fecha>/`.

## Licencia

MIT. Ver `LICENSE`.
