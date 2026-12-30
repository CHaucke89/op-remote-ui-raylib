#!/usr/bin/env bash
# Install op-remote-ui into a sunnypilot (or openpilot) checkout. Safe to re-run.
#
#   ./install.sh [OPENPILOT_DIR]
#   curl -fsSL https://raw.githubusercontent.com/CHaucke89/op-remote-ui-raylib/main/install.sh | bash
#
# Env: OPENPILOT_DIR (default /data/openpilot, or the current directory if it's a checkout)
#      INSTALL_DIR   (default /data/op-remote-ui, or ~/.local/share/op-remote-ui without /data)
#      REPO_TARBALL  (where to download from when not run from a clone)
set -euo pipefail

REPO_TARBALL="${REPO_TARBALL:-https://github.com/CHaucke89/op-remote-ui-raylib/archive/refs/heads/main.tar.gz}"
FILES=(remote_ui_auto.py remote_ui.py touch_injector.py frame_streamer.py client_state.py remote_ui_protocol.py
       stream_server.py remote_ui_client.js remote_ui.css remote_ui.webmanifest requirements.txt uninstall.sh)
UI=openpilot/selfdrive/ui/ui.py
BEGIN="# >>> op-remote-ui >>>"
END="# <<< op-remote-ui <<<"

die() { echo "error: $*" >&2; exit 1; }

OP_DIR="${1:-${OPENPILOT_DIR:-}}"
if [ -z "$OP_DIR" ]; then
  if [ -f "$UI" ]; then OP_DIR="$PWD"; else OP_DIR=/data/openpilot; fi
fi
[ -d "$OP_DIR" ] || die "$OP_DIR not found (pass your sunnypilot directory as the first argument)"
OP_DIR="$(cd "$OP_DIR" && pwd)"
UI_PY="$OP_DIR/$UI"

if [ -z "${INSTALL_DIR:-}" ]; then
  if [ -w /data ]; then INSTALL_DIR=/data/op-remote-ui; else INSTALL_DIR="$HOME/.local/share/op-remote-ui"; fi
fi

# Check everything up front, so a failed install leaves the checkout untouched.
[ -d "$OP_DIR/openpilot/cloudypilot/system/remote_ui" ] && die "cloudypilot already has Remote UI built in; turn it on in Developer settings"
[ -f "$UI_PY" ] || die "$UI_PY not found; this needs a current sunnypilot or openpilot branch"
grep -q "import raylib_nb" "$OP_DIR/openpilot/system/ui/lib/application.py" ||
  die "this branch doesn't use the raylib_nb bindings; update it and try again"
grep -q '^if __name__ == "__main__":' "$UI_PY" || die "don't know how to patch this version of $UI_PY"

# The same interpreter runs the UI and the server, so it must be openpilot's.
PY=""
for p in "$OP_DIR/.venv/bin/python" /usr/local/venv/bin/python "$(command -v python3 || true)"; do
  if [ -x "$p" ] && "$p" -c "import raylib_nb" 2>/dev/null; then PY="$p"; break; fi
done
[ -n "$PY" ] || die "no Python with openpilot's packages found; run 'tools/op.sh setup' in $OP_DIR first"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Sources: next to this script, or downloaded (curl | bash).
SRC="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
if [ ! -f "$SRC/remote_ui_auto.py" ]; then
  echo "Downloading $REPO_TARBALL"
  SRC="$TMP/src"
  mkdir "$SRC"
  curl -fsSL "$REPO_TARBALL" | tar -xz -C "$SRC" --strip-components=1
fi

mkdir -p "$INSTALL_DIR"
INSTALL_DIR="$(cd "$INSTALL_DIR" && pwd)"

echo "Installing dependencies into $INSTALL_DIR/vendor"
NEW_VENDOR="$INSTALL_DIR/vendor.new"
rm -rf "$NEW_VENDOR"
{ command -v uv >/dev/null && uv pip install --quiet --no-cache --python "$PY" --target "$NEW_VENDOR" -r "$SRC/requirements.txt"; } ||
  "$PY" -m pip install --quiet --no-cache-dir --target "$NEW_VENDOR" -r "$SRC/requirements.txt" ||
  { rm -rf "$NEW_VENDOR"; die "could not install dependencies (is the device online?)"; }
rm -rf "$INSTALL_DIR/vendor"
mv "$NEW_VENDOR" "$INSTALL_DIR/vendor"

for f in "${FILES[@]}"; do
  [ "$SRC/$f" -ef "$INSTALL_DIR/$f" ] || cp "$SRC/$f" "$INSTALL_DIR/$f"
done

# Add one marked block to ui.py, replacing any earlier one.
cat > "$TMP/block" <<BLOCK
$BEGIN
try:
  sys.path.append("$INSTALL_DIR")
  import remote_ui_auto
  remote_ui_auto.install()
except Exception as e:
  print(f"remote_ui: not loaded ({e!r})")
$END

BLOCK
# uninstall.sh removes the block together with the blank line after it.
sed "/^$BEGIN\$/,/^$END\$/{/^$END\$/N;d}" "$UI_PY" |
  awk -v block="$TMP/block" '/^if __name__ == "__main__":/ { while ((getline line < block) > 0) print line } { print }' > "$TMP/ui.py"
"$PY" -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$TMP/ui.py" || die "patching $UI_PY failed; it was not changed"
cat "$TMP/ui.py" > "$UI_PY"  # keeps the file's mode

# Older versions could leave a server behind that holds the port.
pkill -f "$INSTALL_DIR/stream_server.py" || true

IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
echo
echo "Installed. Reboot (or restart the UI), then open http://${IP:-DEVICE_IP}:8081"
echo "Updating or switching branches undoes the change to ui.py; re-run this script afterwards."
echo "To remove: $INSTALL_DIR/uninstall.sh $OP_DIR"
