"""Drive actual Zenity dialogs; never mock their returned paths."""
import pathlib
import queue
import subprocess
import sys
import threading
import time

import pyatspi

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUTPUT = pathlib.Path(sys.argv[1]).resolve()
OUTPUT.mkdir(parents=True, exist_ok=True)
TITLE = "Export verification evidence"
messages = queue.Queue()
log = OUTPUT / "native-dialog.log"

def walk(node, depth=0):
    if depth > 20:
        return
    yield node
    try:
        for child in node:
            if child is not None:
                yield from walk(child, depth + 1)
    except Exception:
        return

def wait(label, probe, timeout=30):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        try:
            result = probe()
            if result is not None:
                return result
        except Exception:
            pass
        time.sleep(0.15)
    raise RuntimeError("timed out: " + label)

def dialog():
    for app in pyatspi.Registry.getDesktop(0):
        for node in app:
            if node.name == TITLE and node.getState().contains(pyatspi.STATE_SHOWING):
                return node
    return None

def button(root, labels):
    return next((n for n in walk(root)
                 if n.getRole() == pyatspi.ROLE_PUSH_BUTTON
                 and n.name.replace("_", "").lower() in labels
                 and (n.getState().contains(pyatspi.STATE_ENABLED)
                      or n.getState().contains(pyatspi.STATE_SENSITIVE))), None)

def click(node):
    action = node.queryAction()
    for i in range(action.nActions):
        if action.getName(i).lower() in ("click", "press", "activate"):
            if not action.doAction(i):
                raise RuntimeError("native action failed: " + node.name)
            return
    raise RuntimeError("no native click action: " + node.name)

def dump(root):
    return "\n".join(f"{n.getRoleName()} {n.name!r}" for n in walk(root))

proc = subprocess.Popen(
    ["racket", str(ROOT / "scripts/glaze-dialog-smoke.rkt"), str(OUTPUT)],
    cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    bufsize=1,
)
def read_log():
    with log.open("w", encoding="utf-8") as out:
        for line in proc.stdout:
            out.write(line)
            out.flush()
            print(line.rstrip(), flush=True)
            messages.put(line.rstrip())
threading.Thread(target=read_log, daemon=True).start()

def phase(expected):
    def probe():
        while not messages.empty():
            if messages.get_nowait() == expected:
                return True
        if proc.poll() is not None:
            raise RuntimeError(f"driver exited {proc.returncode}")
        return None
    wait(expected, probe)

active = None
try:
    phase("dialog-case: cancel")
    active = wait("cancel dialog", dialog)
    # GTK4 may expose SENSITIVE rather than ENABLED. Locate the actual
    # dialog by its exact title and use its native keyboard cancellation.
    def native_window():
        result = subprocess.run(["xdotool", "search", "--onlyvisible", "--name",
                                 "^" + TITLE + "$"], capture_output=True, text=True)
        ids = result.stdout.split()
        return ids[0] if len(ids) == 1 else None
    window = wait("unique native cancel window", native_window)
    subprocess.run(["xdotool", "windowfocus", "--sync", window], check=True)
    subprocess.run(["xdotool", "key", "--window", window, "Escape"], check=True)
    phase("dialog-case: save")
    # Do not use the closing dialog's cached AT-SPI objects. The next
    # Zenity process owns a different native X11 window.
    previous_window = window
    def next_window():
        candidate = native_window()
        return candidate if candidate and candidate != previous_window else None
    window = wait("new native save window", next_window)
    subprocess.run(["xdotool", "windowfocus", "--sync", window], check=True)
    active = wait("save dialog", dialog)
    (OUTPUT / "save-accessibility.txt").write_text(dump(active), encoding="utf-8")
    def filename():
        # The GtkFileChooser save name is a single-line editable entry.
        # Match the accessible name or the explicit label relation.
        fresh = dialog()
        if fresh is None:
            return None
        for node in walk(fresh):
            if node.getRole() not in (pyatspi.ROLE_TEXT, pyatspi.ROLE_ENTRY):
                continue
            if not node.getState().contains(pyatspi.STATE_EDITABLE):
                continue
            names = [node.name]
            for relation in node.getRelationSet():
                if relation.getRelationType() == pyatspi.RELATION_LABELLED_BY:
                    names.extend(relation.getTarget(i).name for i in range(relation.getNTargets()))
            if any("name" in n.lower().replace("_", "") for n in names):
                return node
        return None
    def entry_bounds():
        node = filename()
        if node is None:
            return None
        rect = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
        return (rect.x, rect.y, rect.width, rect.height) if rect.width > 0 and rect.height > 0 else None
    x, y, width, height = wait("visible save filename entry", entry_bounds)
    # GTK4's AT-SPI grabFocus can fail even for an editable entry.
    # A real pointer click on its exposed screen bounds followed by
    # keyboard input exercises the same native user action.
    subprocess.run(["xdotool", "mousemove", str(x + width // 2),
                    str(y + height // 2), "click", "1"], check=True)
    subprocess.run(["xdotool", "key", "ctrl+a"], check=True)
    subprocess.run(["xdotool", "type", "--clearmodifiers", str(OUTPUT / "native-evidence.json")], check=True)
    def filename_entered():
        node = filename()
        if node is None:
            return None
        text = node.queryText()
        value = text.getText(0, text.characterCount)
        return True if value == str(OUTPUT / "native-evidence.json") else None
    wait("exact native filename entered", filename_entered)
    # Activate the real native default action through the focused entry.
    # The Racket integration test checks the destination and every byte.
    subprocess.run(["xdotool", "key", "Return"], check=True)
    phase("dialog-case: complete")
    if proc.wait(timeout=10) != 0:
        raise RuntimeError("native dialog test failed")
    if not (OUTPUT / "dialog-report.json").is_file():
        raise RuntimeError("missing dialog evidence")
except Exception:
    try:
        if active is not None:
            (OUTPUT / "failure-accessibility.txt").write_text(dump(active), encoding="utf-8")
    except Exception:
        pass
    raise
finally:
    if proc.poll() is None:
        proc.kill()
        proc.wait()
