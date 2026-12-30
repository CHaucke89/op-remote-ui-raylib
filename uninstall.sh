#!/usr/bin/env bash
# Remove op-remote-ui: restore ui.py and delete the install directory.
#   ./uninstall.sh [OPENPILOT_DIR]
set -euo pipefail

UI=openpilot/selfdrive/ui/ui.py
BEGIN="# >>> op-remote-ui >>>"
END="# <<< op-remote-ui <<<"

OP_DIR="${1:-${OPENPILOT_DIR:-}}"
if [ -z "$OP_DIR" ]; then
  if [ -f "$UI" ]; then OP_DIR="$PWD"; else OP_DIR=/data/openpilot; fi
fi
UI_PY="$OP_DIR/$UI"

if [ -f "$UI_PY" ] && grep -qxF "$BEGIN" "$UI_PY"; then
  # ui.py knows where it was installed.
  INSTALL_DIR="${INSTALL_DIR:-$(sed -n "/^$BEGIN\$/,/^$END\$/s/.*sys\.path\.append(\"\(.*\)\").*/\1/p" "$UI_PY")}"
  sed -i "/^$BEGIN\$/,/^$END\$/{/^$END\$/N;d}" "$UI_PY"
  echo "Restored $UI_PY"
fi

if [ -z "${INSTALL_DIR:-}" ]; then
  if [ -w /data ]; then INSTALL_DIR=/data/op-remote-ui; else INSTALL_DIR="$HOME/.local/share/op-remote-ui"; fi
fi

pkill -f "$INSTALL_DIR/stream_server.py" || true
if [ -e "$INSTALL_DIR/.git" ]; then
  rm -rf "$INSTALL_DIR/vendor"
  echo "$INSTALL_DIR is a git clone, so only its vendor directory was removed"
elif [ -f "$INSTALL_DIR/remote_ui_auto.py" ]; then
  rm -rf "$INSTALL_DIR"
  echo "Removed $INSTALL_DIR"
fi
echo "Reboot (or restart the UI) to finish."
