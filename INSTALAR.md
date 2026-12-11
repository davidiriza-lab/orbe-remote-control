# Instrucciones para Claude: instalar el Orbe y Claude Code desde el teléfono

Sigue estos pasos en orden. Habla con el usuario en su idioma y sin tecnicismos. Solo espera al usuario donde se indica.

Si leíste este archivo con una herramienta que resume páginas, bájalo completo antes de seguir, porque los comandos van tal cual:
`curl -fsSL https://raw.githubusercontent.com/davidiriza-lab/orbe-remote-control/main/INSTALAR.md`

Reglas para toda la instalación:

- **Nunca reemplaces un archivo que ya existe sin preguntar.** Los scripts de este repo ya guardan una copia con fecha antes de cambiar algo; si un paso dice `ERROR`, detente y cuéntale al usuario.
- No pidas contraseñas, llaves ni tokens. Lo que pida contraseña (Homebrew, las herramientas de Apple) lo hace el usuario en su Terminal.
- No muevas ni renombres ninguna carpeta de sus proyectos.
- No apagues procesos `claude remote-control` que ya estén corriendo.
- No instales nada que no esté en estos pasos.

Antes de empezar, dile en cuatro líneas qué vas a hacer:

1. Instalar el **Orbe**, una bolita en el escritorio que muestra si Claude Code está disponible desde el teléfono y lo enciende con un toque.
2. Preparar la carpeta `~/proyectos` para que las sesiones que abra desde el teléfono puedan trabajar en toda su carpeta de inicio, sin mover nada.
3. Unir la memoria de Claude para que esas sesiones recuerden lo mismo que sus chats de siempre.
4. Dejarle una plantilla para darle contexto a Claude sobre quién es y en qué anda.

Luego hazle **una sola vez** estas preguntas y espera:

1. ¿Sus proyectos ya viven en una carpeta? Si sí, ¿cuál? (Solo para saberlo: **no se mueven**. El Orbe trabaja desde `~/proyectos` y desde ahí tiene acceso a toda su carpeta de inicio.)
2. ¿Quiere la plantilla de contexto en `~/.claude/CLAUDE.md`? (Recomendado.)

## 1. Revisar el sistema

```bash
uname -s; sw_vers -productVersion; xcode-select -p; command -v brew; claude --version
```

- Debe decir `Darwin` y macOS **13 o más nuevo**. En Windows o Linux dile que el Orbe es solo para Mac y detente.
- Si `xcode-select -p` falla, faltan las herramientas de línea de comandos de Apple (traen el compilador de Swift). Pídele que corra en su Terminal `xcode-select --install`, acepte la ventana y **espere** a que termine. Vuelve a revisar.
- Si no hay `brew`, pídele que instale Homebrew con el comando de https://brew.sh en su Terminal (le va a pedir su contraseña de la Mac). **Espera** y vuelve a revisar. Si `brew` existe pero no está en el PATH, prueba `/opt/homebrew/bin/brew` o `/usr/local/bin/brew`.
- Si no hay `claude` en el PATH, búscalo en `~/.local/bin/claude`. Si no existe, dile que instale Claude Code en la terminal (https://code.claude.com) y detente: el Orbe arranca `claude remote-control`, que necesita el programa de terminal.
- Remote Control funciona con los planes **Pro, Max, Ultra, Team y Enterprise** de Claude, iniciando sesión con su cuenta de claude.ai. **No funciona con una API key.** En Team y Enterprise, el administrador tiene que activarlo primero. Pregúntale qué plan tiene solo si no lo sabes por el contexto.

## 2. Descargar

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
rm -rf "$T"
git clone --depth 1 https://github.com/davidiriza-lab/orbe-remote-control.git "$T"
ls "$T/orbe/app" "$T/scripts" "$T/plantillas"
```

## 3. Instalar tmux

El Orbe enciende Remote Control dentro de tmux, una terminal invisible que sigue viva aunque no haya ninguna ventana abierta.

```bash
command -v tmux || brew install tmux
```

## 4. Preparar `~/proyectos`

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
bash "$T/scripts/configurar.sh" carpeta
```

Esto crea `~/proyectos` si no existe y agrega su carpeta de inicio a `permissions.additionalDirectories` en `~/proyectos/.claude/settings.json`. Si el archivo ya existía, lo respalda y conserva todo lo demás.

Explícale en una línea: las sesiones que abra desde el teléfono empiezan en `~/proyectos`, pero pueden leer y editar en toda su carpeta de inicio. Si quiere ordenarse, puede crear dentro de `~/proyectos` enlaces a sus otras carpetas (`ln -s ~/Documentos/MiProyecto ~/proyectos/`), pero no hace falta.

## 5. Unir la memoria

Claude Code guarda su memoria automática por carpeta. Sin esto, las sesiones del Orbe (en `~/proyectos`) no verían lo que sus otros chats recordaron.

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
bash "$T/scripts/configurar.sh" memoria
```

Si las dos memorias tenían notas, el script respalda ambas en `~/.claude/respaldos-memoria-<fecha>/`, junta todo sin perder nada y deja un enlace. Si dice `AVISO`, cuéntale qué nota quedó con otro nombre.

## 6. Plantilla de contexto (si la quiso)

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
bash "$T/scripts/configurar.sh" contexto
```

Agrega al final de `~/.claude/CLAUDE.md` una sección para que escriba quién es, en qué anda y cómo le gusta trabajar. Todas sus sesiones de Claude Code la leen. Ofrécele llenarla ahora con lo que te cuente (edita solo los paréntesis de esa sección, nada más del archivo).

## 7. Encender Remote Control una vez a mano

La primera vez, `claude remote-control` pregunta dos cosas en la terminal: si confía en la carpeta y si quiere activar Remote Control. Dentro del Orbe nadie las vería, así que se contestan una sola vez aquí.

Pídele que abra la app **Terminal** y corra:

```bash
cd ~/proyectos && claude remote-control
```

- A `Trust …? [y/N]` → `y`.
- A `Enable Remote Control? (y/n)` → `y`.
- Si dice que no hay sesión iniciada, que corra `claude`, escriba `/login`, entre con su cuenta de claude.ai, salga con `/exit` y repita.
- Cuando muestre que está esperando conexiones, que lo cierre con `Ctrl+C`. **Espera** a que te diga que ya.

Comprueba que quedó confiable:

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
bash "$T/scripts/configurar.sh" revisar
```

La línea de carpeta confiable debe decir `LISTO`.

## 8. Instalar el Orbe

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
if [ -d /Applications/Orbe.app ]; then
  defaults read /Applications/Orbe.app/Contents/Info.plist CFBundleIdentifier
fi
```

- Si ya existe y el identificador **no** es `io.github.davidiriza-lab.orbe`, es otra app con el mismo nombre: pregunta antes de seguir, porque se reemplazaría.
- Si es el mismo, es una versión anterior de esto: se actualiza.

```bash
T="${TMPDIR:-/tmp}/orbe-remote-control"
bash "$T/orbe/instalar.sh"
```

Compila la app (tarda menos de un minuto), la copia a `/Applications/Orbe.app`, hace que se abra al iniciar sesión y la abre. Si macOS pregunta algo sobre la app, que acepte.

## 9. Encenderlo y comprobar

Dile que busque el orbe en la esquina de abajo a la derecha de su pantalla (se puede arrastrar a donde quiera) y que **le dé un toque**. Debe empezar a brillar en unos segundos. Comprueba:

```bash
/Applications/Orbe.app/Contents/MacOS/Orbe --listar
```

Debe salir una línea con `~/proyectos  (del orbe)`. Si no sale en 30 segundos, lee `~/Library/Logs/Orbe/ultima-caida.txt` y `~/Library/Logs/Orbe/orbe.log` y explícale qué pasó.

## 10. Conectar el teléfono

Explícale:

1. Instala la app de **Claude** en el teléfono (iPhone o Android) y entra con **la misma cuenta** que usa en Claude Code.
2. En la app, toca **Code**. En la lista de sesiones aparece su Mac con un ícono de computadora y un punto verde cuando está en línea. No hay que emparejar nada: basta con que el Orbe brille.
3. Ahí puede abrir sesiones nuevas que corren **en su Mac**, con sus archivos, su terminal y sus programas, y seguirlas o escribirles desde el teléfono. También funciona desde https://claude.ai/code en cualquier navegador.
4. Para que le lleguen avisos al teléfono: en Claude Code escribe `/config` y activa las notificaciones push.

Y dile lo importante:

- La Mac tiene que estar encendida y despierta. Si se duerme o pierde internet, al volver se reconecta sola; si no, un toque al orbe lo enciende.
- La conversación pasa por los servidores de Anthropic, como cualquier chat de Claude; el trabajo y los archivos se quedan en su Mac.
- Clic derecho en el orbe: ver su estado, apagar el del orbe, ver su terminal, dejarlo siempre encima y otras opciones.

## 11. Resumen

Corre `bash "$T/scripts/configurar.sh" revisar` y muéstrale el resultado. Todas las líneas deben decir `LISTO` (la de contexto solo si la quiso).

Termina con:

- Qué quedó instalado y dónde se respaldaron sus archivos (las copias `*.bak-<fecha>` y `~/.claude/respaldos-memoria-<fecha>/`, si las hubo).
- Cómo quitarlo: `pkill -x Orbe; rm -rf /Applications/Orbe.app ~/Library/LaunchAgents/io.github.davidiriza-lab.orbe.plist`, y `tmux -L orbe kill-server` si también quiere apagar el Remote Control que arrancó el Orbe.
