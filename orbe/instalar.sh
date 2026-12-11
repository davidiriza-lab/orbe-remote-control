#!/bin/bash
# Compila e instala Orbe en /Applications y hace que se abra al iniciar sesión.
#
#   ./instalar.sh                 compila, instala, registra el inicio de sesión y abre el orbe
#   ./instalar.sh --solo-compilar compila en build/ sin instalar
#
# Cerrar o reinstalar el orbe NO apaga remote-control: vive en tmux (servidor `tmux -L orbe`).
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/Orbe.app"
AGENTE="$HOME/Library/LaunchAgents/io.github.davidiriza-lab.orbe.plist"
CARPETA="$(defaults read io.github.davidiriza-lab.orbe carpeta 2>/dev/null || echo "$HOME/proyectos")"

if ! command -v tmux >/dev/null 2>&1 && [ ! -x /opt/homebrew/bin/tmux ] && [ ! -x /usr/local/bin/tmux ]; then
	echo "FALTA  tmux. Instálalo con:  brew install tmux"
	exit 1
fi

CONSTRUIDA="$RAIZ/build/Orbe.app"
rm -rf "$CONSTRUIDA" "$RAIZ/build/Icono.iconset"
mkdir -p "$CONSTRUIDA/Contents/MacOS" "$CONSTRUIDA/Contents/Resources"
cp "$RAIZ/app/Info.plist" "$CONSTRUIDA/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 -o "$CONSTRUIDA/Contents/MacOS/Orbe" "$RAIZ/app/main.swift" -framework Cocoa

# Ícono: la propia app dibuja el orbe y aquí se arma en los tamaños que pide macOS.
ICONOS="$RAIZ/build/Icono.iconset"
mkdir -p "$ICONOS"
"$CONSTRUIDA/Contents/MacOS/Orbe" --icono "$RAIZ/build/icono-1024.png"
for lado in 16 32 128 256 512; do
	sips -z $lado $lado "$RAIZ/build/icono-1024.png" --out "$ICONOS/icon_${lado}x${lado}.png" >/dev/null
	doble=$((lado * 2))
	sips -z $doble $doble "$RAIZ/build/icono-1024.png" --out "$ICONOS/icon_${lado}x${lado}@2x.png" >/dev/null
done
iconutil -c icns "$ICONOS" -o "$CONSTRUIDA/Contents/Resources/Icono.icns"
codesign --force --sign - --identifier io.github.davidiriza-lab.orbe \
	-r='designated => identifier "io.github.davidiriza-lab.orbe"' "$CONSTRUIDA" 2>/dev/null
echo "App compilada"
[ "${1:-}" = "--solo-compilar" ] && exit 0

pkill -x Orbe 2>/dev/null || true
sleep 0.5
rm -rf "$APP"
cp -R "$CONSTRUIDA" "$APP"

mkdir -p "$(dirname "$AGENTE")"
cat > "$AGENTE" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>io.github.davidiriza-lab.orbe</string>
	<key>ProgramArguments</key>
	<array><string>/usr/bin/open</string><string>-g</string><string>$APP</string><string>--args</string><string>--al-iniciar-sesion</string></array>
	<key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST

open -g "$APP"
echo "Instalada y abierta: $APP"

# remote-control se niega a arrancar sin terminal en una carpeta no confiable.
if ! python3 -c "
import json,os,sys
d=json.load(open(os.path.expanduser('~/.claude.json')))
c=os.path.realpath(sys.argv[1])
ok=any(v.get('hasTrustDialogAccepted') and (c==k or c.startswith(k.rstrip('/')+'/')) for k,v in d.get('projects',{}).items())
sys.exit(0 if ok else 1)" "$CARPETA"; then
	echo
	echo "AVISO  $CARPETA todavía no es carpeta confiable para Claude."
	echo "       Corre una vez:  cd \"$CARPETA\" && claude   (responde que sí confías y sal con /exit)"
fi
