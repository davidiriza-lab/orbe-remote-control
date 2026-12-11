#!/bin/bash
# Configura Claude Code para trabajar desde el teléfono con el Orbe. Se puede correr varias veces.
#
#   configurar.sh revisar     muestra qué está listo y qué falta (no cambia nada)
#   configurar.sh carpeta     crea ~/proyectos y le da acceso a toda tu carpeta de inicio
#   configurar.sh memoria     une la memoria automática de ~ y de ~/proyectos en una sola
#   configurar.sh contexto    agrega la plantilla de contexto compartido a ~/.claude/CLAUDE.md
#
# Antes de cambiar un archivo que ya existe guarda una copia con la fecha. Nunca borra nada tuyo.
set -euo pipefail

RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
CARPETA="${ORBE_CARPETA:-$HOME/proyectos}"
FECHA="$(date +%Y%m%d-%H%M%S)"

case "${1:-}" in
revisar | carpeta | memoria | contexto) ;;
*)
	sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
	exit 1
	;;
esac

command -v python3 >/dev/null || { echo "FALTA  python3 (viene con las herramientas de línea de comandos: xcode-select --install)"; exit 1; }

export RAIZ CARPETA FECHA
exec python3 - "$1" <<'PY'
import json, os, re, shutil, sys
from pathlib import Path

accion = sys.argv[1]
HOME = Path.home()
CARPETA = Path(os.environ["CARPETA"]).expanduser()
FECHA = os.environ["FECHA"]
RAIZ = Path(os.environ["RAIZ"])
CLAUDE = HOME / ".claude"
MARCA = "## Contexto compartido con Claude en el teléfono"


def clave(ruta: Path) -> str:
    # Claude Code guarda cada carpeta en ~/.claude/projects/ cambiando todo lo que no es letra o número por "-".
    return re.sub(r"[^A-Za-z0-9]", "-", str(ruta))


MEM_HOME = CLAUDE / "projects" / clave(HOME) / "memory"
MEM_CARPETA = CLAUDE / "projects" / clave(CARPETA.resolve() if CARPETA.exists() else CARPETA) / "memory"


def respaldar(archivo: Path) -> Path:
    copia = archivo.with_name(f"{archivo.name}.bak-{FECHA}")
    shutil.copy2(archivo, copia)
    return copia


def corta(ruta) -> str:
    s = str(ruta)
    return "~" + s[len(str(HOME)):] if s.startswith(str(HOME)) else s


def confiable() -> bool:
    try:
        datos = json.loads((HOME / ".claude.json").read_text())
    except Exception:
        return False
    real = str(CARPETA.resolve()) if CARPETA.exists() else str(CARPETA)
    for k, v in (datos.get("projects") or {}).items():
        if isinstance(v, dict) and v.get("hasTrustDialogAccepted"):
            if real == k or real.startswith(k.rstrip("/") + "/"):
                return True
    return False


def ajustes_ok() -> bool:
    f = CARPETA / ".claude" / "settings.json"
    try:
        dirs = json.loads(f.read_text()).get("permissions", {}).get("additionalDirectories", [])
    except Exception:
        return False
    return any(Path(os.path.expanduser(d)).resolve() == HOME.resolve() for d in dirs)


def memoria_ok() -> bool:
    return MEM_CARPETA.is_symlink() and MEM_CARPETA.resolve() == MEM_HOME.resolve()


def contexto_ok() -> bool:
    f = CLAUDE / "CLAUDE.md"
    return f.exists() and MARCA in f.read_text()


# ---------- revisar ----------
if accion == "revisar":
    def linea(ok, texto):
        print(("LISTO  " if ok else "FALTA  ") + texto)
    linea(CARPETA.is_dir(), f"carpeta de trabajo {corta(CARPETA)}")
    linea(ajustes_ok(), f"{corta(CARPETA)}/.claude/settings.json da acceso a toda tu carpeta de inicio")
    linea(confiable(), f"{corta(CARPETA)} es carpeta confiable para Claude")
    linea(memoria_ok(), "memoria automática unida entre ~ y " + corta(CARPETA))
    linea(contexto_ok(), "sección de contexto compartido en ~/.claude/CLAUDE.md")
    linea(Path("/Applications/Orbe.app").exists(), "Orbe instalado en /Applications")
    sys.exit(0)

# ---------- carpeta ----------
if accion == "carpeta":
    CARPETA.mkdir(parents=True, exist_ok=True)
    f = CARPETA / ".claude" / "settings.json"
    f.parent.mkdir(parents=True, exist_ok=True)
    datos = {}
    if f.exists():
        try:
            datos = json.loads(f.read_text())
        except json.JSONDecodeError as e:
            print(f"ERROR  {corta(f)} no es JSON válido ({e}). No lo toco.")
            sys.exit(1)
    if ajustes_ok():
        print(f"IGUAL  {corta(f)} ya da acceso a {corta(HOME)}")
        sys.exit(0)
    if f.exists():
        print(f"COPIA  {corta(respaldar(f))}")
    permisos = datos.setdefault("permissions", {})
    dirs = permisos.setdefault("additionalDirectories", [])
    dirs.append(str(HOME))
    f.write_text(json.dumps(datos, indent=2, ensure_ascii=False) + "\n")
    print(f"LISTO  {corta(f)}: agregué {HOME} a permissions.additionalDirectories")
    sys.exit(0)

# ---------- memoria ----------
if accion == "memoria":
    if memoria_ok():
        print("IGUAL  la memoria ya está unida")
        sys.exit(0)
    if MEM_CARPETA.is_symlink():
        print(f"ERROR  {corta(MEM_CARPETA)} ya es un enlace a otra parte ({os.readlink(MEM_CARPETA)}). No lo toco.")
        sys.exit(1)
    MEM_HOME.mkdir(parents=True, exist_ok=True)
    if MEM_CARPETA.exists():
        respaldo = CLAUDE / f"respaldos-memoria-{FECHA}"
        shutil.copytree(MEM_HOME, respaldo / "inicio")
        shutil.copytree(MEM_CARPETA, respaldo / "carpeta")
        print(f"COPIA  {corta(respaldo)}")
        indice_home = MEM_HOME / "MEMORY.md"
        lineas = indice_home.read_text().splitlines() if indice_home.exists() else []
        for archivo in sorted(MEM_CARPETA.iterdir()):
            destino = MEM_HOME / archivo.name
            if archivo.name == "MEMORY.md":
                nuevas = [l for l in archivo.read_text().splitlines() if l.strip() and l not in lineas]
                lineas += nuevas
                print(f"UNIDO  MEMORY.md (+{len(nuevas)} líneas)")
                continue
            if destino.exists():
                if archivo.is_file() and destino.is_file() and archivo.read_bytes() == destino.read_bytes():
                    continue
                destino = MEM_HOME / f"{archivo.stem}-de-carpeta{archivo.suffix}"
                lineas.append(f"- [{destino.stem}]({destino.name}) — venía de {corta(CARPETA)}; tenía el mismo nombre que {archivo.name}")
                print(f"AVISO  {archivo.name} ya existía con otro contenido; quedó como {destino.name}")
            shutil.move(str(archivo), str(destino))
        if lineas:
            indice_home.write_text("\n".join(lineas) + "\n")
        shutil.rmtree(MEM_CARPETA)  # ya está respaldada y su contenido se movió
    MEM_CARPETA.parent.mkdir(parents=True, exist_ok=True)
    MEM_CARPETA.symlink_to(MEM_HOME)
    print(f"LISTO  {corta(MEM_CARPETA)} → {corta(MEM_HOME)}")
    sys.exit(0)

# ---------- contexto ----------
if accion == "contexto":
    f = CLAUDE / "CLAUDE.md"
    if contexto_ok():
        print("IGUAL  ~/.claude/CLAUDE.md ya tiene la sección de contexto compartido")
        sys.exit(0)
    plantilla = (RAIZ / "plantillas" / "contexto-compartido.md").read_text()
    CLAUDE.mkdir(exist_ok=True)
    if f.exists():
        print(f"COPIA  {corta(respaldar(f))}")
        actual = f.read_text()
        f.write_text(actual.rstrip("\n") + "\n\n---\n\n" + plantilla)
    else:
        f.write_text(plantilla)
    print("LISTO  agregué la sección al final de ~/.claude/CLAUDE.md (lo que ya tenía no cambió)")
    sys.exit(0)
PY
