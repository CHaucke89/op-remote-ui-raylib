"""Hooks Remote UI into the openpilot UI; ui.py calls install() (see install.sh).

Set OP_REMOTE_UI=0 to disable. Errors turn Remote UI off instead of taking the UI down.
"""

import os
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SERVER_RESTART_S = 10.0


class ServerProcess:
  """Keeps stream_server.py running as a child of the UI."""

  def __init__(self, cores: set[int]):
    self._cores = cores
    self._proc: subprocess.Popen | None = None
    self._started_at = 0.0

  def ensure_running(self) -> None:
    now = time.monotonic()
    if self._proc is not None and (self._proc.poll() is None or now - self._started_at < SERVER_RESTART_S):
      return
    self._started_at = now
    env = {
      **os.environ,
      "PYTHONPATH": os.pathsep.join(p for p in sys.path if p),  # lets the server import cereal
      "REMOTE_UI_PARENT_PID": str(os.getpid()),
    }
    self._proc = subprocess.Popen([sys.executable, os.path.join(HERE, "stream_server.py")], cwd=HERE, env=env,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # The UI pins itself to one core; the server shouldn't compete with it there.
    os.sched_setaffinity(self._proc.pid, self._cores)

  def stop(self) -> None:
    if self._proc is not None:
      self._proc.send_signal(signal.SIGINT)  # unlike SIGTERM, runs the server's cleanup
      self._proc.wait(timeout=5)


class AutoRemoteUI:
  def __init__(self, gui_app, cores: set[int]):
    from client_state import ClientStateReader

    self._gui_app = gui_app
    self._server = ServerProcess(cores)
    self._client_state = ClientStateReader()
    self._remote = None
    self._was_connected = False

  def update(self, rendered: bool) -> None:
    """Runs after the UI's own per-frame work, while the frame is still open for capture."""
    self._server.ensure_running()

    connected = self._client_state.connected()
    if connected:
      # The UI stops drawing when the display sleeps, which would freeze the stream.
      self._gui_app.set_should_render(True)
    elif self._was_connected:
      from openpilot.selfdrive.ui.ui_state import device
      self._gui_app.set_should_render(device.awake)
    self._was_connected = connected

    if connected and rendered:
      if self._remote is None:
        from remote_ui import RemoteUI
        self._remote = RemoteUI()
      self._remote.stream_frame()

  def close(self) -> None:
    try:
      if self._remote is not None:
        self._remote.close()
    finally:
      self._server.stop()
      self._client_state.close()


def install() -> None:
  if os.environ.get("OP_REMOTE_UI") == "0":
    return

  from openpilot.system.ui.lib.application import gui_app

  cores = os.sched_getaffinity(0)  # read before the UI pins itself
  orig_render = gui_app.render

  def render():
    auto = None
    try:
      auto = AutoRemoteUI(gui_app, cores)
    except Exception as e:
      print(f"remote_ui: disabled ({e!r})")

    try:
      for frame in orig_render():
        yield frame
        if auto is not None:
          try:
            auto.update(rendered=frame[0])
          except Exception as e:
            print(f"remote_ui: disabled ({e!r})")
            _close(auto)
            auto = None
    finally:
      if auto is not None:
        _close(auto)

  gui_app.render = render


def _close(auto: AutoRemoteUI) -> None:
  try:
    auto.close()
  except Exception as e:
    print(f"remote_ui: cleanup failed ({e!r})")
