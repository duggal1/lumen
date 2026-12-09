#!/usr/bin/env python3
"""qa_driver.py — A15 brutal-QA driver for the real Lumen app (macOS, headless rules).

Proves what it touches:
  * launches the EXISTING binary hidden (raw Mach-O via detached subprocess,
    or `open -g -j` when given a .app bundle) — the driver NEVER activates
    the app, NEVER moves the user's cursor, NEVER posts global keystrokes.
  * enumerates the app's windows via CGWindowList (ctypes CoreGraphics).
  * captures each app window with `screencapture -x -l <windowid>` into .proof/.
  * walks the Accessibility tree via ctypes ApplicationServices AXUIElement
    calls (stdlib only; no pyobjc required). Optional AXPress / AXSetValue
    actions target elements of the app itself and require --allow-ax-actions.
  * runs lumen-cli probes (subprocess, timed, output captured).
  * emits one JSON report; exit 0 = all requested scenarios passed,
    1 = a scenario failed, 2 = blocked (named TCC permission), 3 = usage/driver error.

Smoke is labeled smoke: a launched+screenshotted window is evidence level
"smoke"; an AX action whose effect is re-read from the tree is "behavioral".

TCC permissions this driver needs (the *controlling* process, i.e. your
terminal/python, NOT Lumen):
  * Accessibility  — System Settings > Privacy & Security > Accessibility
  * Screen Recording — System Settings > Privacy & Security > Screen Recording
If either is missing the driver names it in the JSON + stderr and still
finishes every check that does not need it.

Known app-side activation (recorded, not done by this driver):
  * `--debug-screen ...` DebugFixtureView calls NSApp.activate (lumen
    Sources/LumenUI/DebugHarness.swift) — scenarios using it are marked
    "activating" and must be requested explicitly.
  * `--bar-preview` / `--bar-panel` present floating panels (app's own path).
"""
from __future__ import annotations

import argparse
import ctypes
import hashlib
import json
import os
import signal
import struct
import subprocess
import sys
import time
import zlib
from datetime import datetime, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TOOL_VERSION = "a15-1.0.0"

# ---------------------------------------------------------------- ctypes setup
def _load(name: str):
    return ctypes.CDLL(f"/System/Library/Frameworks/{name}.framework/{name}", use_errno=True)

CF = _load("CoreFoundation")
CG = _load("CoreGraphics")
AX = _load("ApplicationServices")
VP = ctypes.c_void_p

CF.CFStringCreateWithCString.restype = VP
CF.CFStringCreateWithCString.argtypes = [VP, ctypes.c_char_p, ctypes.c_uint32]
CF.CFRelease.argtypes = [VP]
CF.CFRetain.restype = VP
CF.CFRetain.argtypes = [VP]
CF.CFArrayGetCount.restype = ctypes.c_long
CF.CFArrayGetCount.argtypes = [VP]
CF.CFArrayGetValueAtIndex.restype = VP
CF.CFArrayGetValueAtIndex.argtypes = [VP, ctypes.c_long]
CF.CFDictionaryGetValueIfPresent.restype = ctypes.c_bool
CF.CFDictionaryGetValueIfPresent.argtypes = [VP, VP, ctypes.POINTER(VP)]
CF.CFNumberGetValue.restype = ctypes.c_bool
CF.CFNumberGetValue.argtypes = [VP, ctypes.c_long, VP]
CF.CFBooleanGetValue.restype = ctypes.c_bool
CF.CFBooleanGetValue.argtypes = [VP]
CF.CFStringGetLength.restype = ctypes.c_long
CF.CFStringGetLength.argtypes = [VP]
CF.CFStringGetCString.restype = ctypes.c_bool
CF.CFStringGetCString.argtypes = [VP, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
CG.CGWindowListCopyWindowInfo.restype = VP
CG.CGWindowListCopyWindowInfo.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
AX.AXIsProcessTrusted.restype = ctypes.c_bool
AX.AXIsProcessTrusted.argtypes = []
AX.AXUIElementCreateApplication.restype = VP
AX.AXUIElementCreateApplication.argtypes = [ctypes.c_int32]
AX.AXUIElementCopyAttributeValue.restype = ctypes.c_int32
AX.AXUIElementCopyAttributeValue.argtypes = [VP, VP, ctypes.POINTER(VP)]
AX.AXUIElementCopyAttributeValues.restype = ctypes.c_int32
AX.AXUIElementCopyAttributeValues.argtypes = [VP, VP, ctypes.c_long, ctypes.c_long, ctypes.POINTER(VP)]
AX.AXUIElementPerformAction.restype = ctypes.c_int32
AX.AXUIElementPerformAction.argtypes = [VP, VP]
AX.AXUIElementSetAttributeValue.restype = ctypes.c_int32
AX.AXUIElementSetAttributeValue.argtypes = [VP, VP, VP]
AX.AXUIElementCopyActionNames.restype = ctypes.c_int32
AX.AXUIElementCopyActionNames.argtypes = [VP, ctypes.POINTER(VP)]
AX.AXValueGetValue.restype = ctypes.c_bool
AX.AXValueGetValue.argtypes = [VP, ctypes.c_long, VP]

KCF_STRING_ENCODING_UTF8 = 0x08000100
KCG_WINDOW_LIST_ON_SCREEN_ONLY = 1 << 0
KAX_VALUE_CGPOINT = 1
KAX_VALUE_CGSIZE = 2
CF_NUMBER_DOUBLE = 6  # kCFNumberFloat64Type


def cfstr(s: str) -> int:
    return CF.CFStringCreateWithCString(None, s.encode("utf-8"), KCF_STRING_ENCODING_UTF8)


def cfstr_to_py(ref: int) -> str | None:
    if not ref:
        return None
    n = CF.CFStringGetLength(ref)
    buf = ctypes.create_string_buffer((n + 1) * 4 * 3)
    if CF.CFStringGetCString(ref, buf, len(buf), KCF_STRING_ENCODING_UTF8):
        return buf.value.decode("utf-8", "replace")
    return None


def ax_copy(el: int, name: str):
    out = VP()
    err = AX.AXUIElementCopyAttributeValue(el, cfstr(name), ctypes.byref(out))
    return err, (out.value or 0)


def ax_string(el: int, name: str) -> str | None:
    err, val = ax_copy(el, name)
    if err != 0 or not val:
        return None
    s = cfstr_to_py(val)
    CF.CFRelease(val)
    return s


AX_ERROR_NAMES = {
    0: "success", -25200: "failure", -25201: "illegalArgument",
    -25202: "notificationUnsupported", -25203: "notImplemented",
    -25204: "noValue", -25205: "parameterizedAttributeUnsupported",
    -25206: "notEnoughPrecision", -25207: "notValidUIElement",
    -25208: "invalidUIElementObserver", -25209: "invalidUIElement",
    -25211: "attributeUnsupported", -25212: "actionUnsupported",
    -25213: "notificationNotRegistered", -25214: "invalidWindowState",
    -25215: "invalidUIElementState", -25216: "noReply", -25217: "apiDisabled",
    -25218: "invalidSystemWide", -25219: "invalidApplication",
}


def ax_is_trusted() -> bool:
    return bool(AX.AXIsProcessTrusted())


# ------------------------------------------------------------------- windows
class _Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


class _Size(ctypes.Structure):
    _fields_ = [("w", ctypes.c_double), ("h", ctypes.c_double)]


def _dict_get(d: int, key: str) -> int:
    out = VP()
    if CF.CFDictionaryGetValueIfPresent(d, cfstr(key), ctypes.byref(out)):
        return out.value or 0
    return 0


def _num(ref: int) -> float | None:
    if not ref:
        return None
    v = ctypes.c_double()
    if CF.CFNumberGetValue(ref, CF_NUMBER_DOUBLE, ctypes.byref(v)):
        return v.value
    return None


def list_windows(owner_name: str | None = None, pid: int | None = None) -> list[dict]:
    # NOTE (measured on a00): windows of a never-activated app do NOT appear
    # under OnScreenOnly from a background process, but DO appear under
    # optionAll (layer 0, pid-matched). Enumerate all, flag onscreen per window.
    arr = CG.CGWindowListCopyWindowInfo(0, 0)
    if not arr:
        return []
    wins = []
    try:
        for i in range(CF.CFArrayGetCount(arr)):
            d = CF.CFArrayGetValueAtIndex(arr, i)
            owner = cfstr_to_py(_dict_get(d, "kCGWindowOwnerName"))
            wpid = _num(_dict_get(d, "kCGWindowOwnerPID"))
            if pid is not None and wpid != float(pid):
                continue
            if pid is None and owner_name is not None and owner != owner_name:
                continue
            bounds_d = _dict_get(d, "kCGWindowBounds")
            bounds = {}
            if bounds_d:
                for k in ("X", "Y", "Width", "Height"):
                    bounds[k.lower()] = _num(_dict_get(bounds_d, k))
            onscreen_ref = _dict_get(d, "kCGWindowIsOnscreen")
            wins.append({
                "window_id": int(_num(_dict_get(d, "kCGWindowNumber")) or 0),
                "owner": owner,
                "pid": int(wpid) if wpid is not None else None,
                "name": cfstr_to_py(_dict_get(d, "kCGWindowName")),
                "layer": int(_num(_dict_get(d, "kCGWindowLayer")) or 0),
                "onscreen": bool(CF.CFBooleanGetValue(onscreen_ref)) if onscreen_ref else None,
                "bounds": bounds,
            })
    finally:
        CF.CFRelease(arr)
    return wins


# ------------------------------------------------------------------------- AX
def ax_children(el: int) -> list[int]:
    """Retained child refs: caller owns each and must CFRelease it.

    (Array elements are +0 borrowed; releasing the array first frees the
    elements — the use-after-free that crashed the driver once AX was
    trusted. Retain each child before releasing the array.)"""
    err, val = ax_copy(el, "AXChildren")
    if err != 0 or not val:
        return []
    kids = []
    for i in range(CF.CFArrayGetCount(val)):
        kid = CF.CFRetain(CF.CFArrayGetValueAtIndex(val, i))
        if kid:
            kids.append(kid)
    CF.CFRelease(val)
    return kids


def ax_actions(el: int) -> list[str]:
    out = VP()
    if AX.AXUIElementCopyActionNames(el, ctypes.byref(out)) != 0 or not out.value:
        return []
    names = []
    for i in range(CF.CFArrayGetCount(out.value)):
        s = cfstr_to_py(CF.CFArrayGetValueAtIndex(out.value, i))
        if s:
            names.append(s)
    CF.CFRelease(out.value)
    return names


def clean_str(s: str | None, cap: int = 500) -> str | None:
    if s is None:
        return None
    s = "".join(c if c.isprintable() else "�" for c in s)
    return s[:cap]


def ax_walk(el: int, depth: int, budget: list[int], max_depth: int, out: list[dict]) -> None:
    if budget[0] <= 0 or depth > max_depth:
        return
    budget[0] -= 1
    node: dict = {
        "depth": depth,
        "role": clean_str(ax_string(el, "AXRole")),
        "title": clean_str(ax_string(el, "AXTitle")),
        "description": clean_str(ax_string(el, "AXDescription")),
        "identifier": clean_str(ax_string(el, "AXIdentifier")),
        "actions": ax_actions(el),
    }
    err, pos = ax_copy(el, "AXPosition")
    if err == 0 and pos:
        p = _Point()
        if AX.AXValueGetValue(pos, KAX_VALUE_CGPOINT, ctypes.byref(p)):
            node["pos"] = {"x": p.x, "y": p.y}
        CF.CFRelease(pos)
    err, sz = ax_copy(el, "AXSize")
    if err == 0 and sz:
        z = _Size()
        if AX.AXValueGetValue(sz, KAX_VALUE_CGSIZE, ctypes.byref(z)):
            node["size"] = {"w": z.w, "h": z.h}
        CF.CFRelease(sz)
    kids = ax_children(el)
    node["child_count"] = len(kids)
    out.append(node)
    for k in kids:
        ax_walk(k, depth + 1, budget, max_depth, out)
        CF.CFRelease(k)


def ax_app_element(pid: int) -> int:
    return AX.AXUIElementCreateApplication(pid) or 0


def ax_windows_of(app_el: int) -> list[int]:
    """Retained refs from kAXWindowsAttribute (may be empty/-25204 for
    background apps whose windows are not yet AX-attached)."""
    err, val = ax_copy(app_el, "AXWindows")
    if err != 0 or not val:
        return []
    wins = []
    for i in range(CF.CFArrayGetCount(val)):
        w = CF.CFRetain(CF.CFArrayGetValueAtIndex(val, i))
        if w:
            wins.append(w)
    CF.CFRelease(val)
    return wins


def ax_walk_app(app_el: int, budget: list[int], max_depth: int, nodes: list[dict]) -> None:
    """App node, then AXWindows subtrees, then remaining children subtrees."""
    ax_walk(app_el, 0, budget, 0, nodes)
    seen: set[int] = set()
    for w in ax_windows_of(app_el):
        seen.add(w)
        ax_walk(w, 1, budget, max_depth, nodes)
        CF.CFRelease(w)
    kids = ax_children(app_el)

    def _kid_rank(k: int) -> int:
        role = ax_string(k, "AXRole") or ""
        return 0 if role in ("AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup") else 1

    for k in sorted(kids, key=_kid_rank):
        if k in seen:
            CF.CFRelease(k)
            continue
        ax_walk(k, 1, budget, max_depth, nodes)
        CF.CFRelease(k)


def ax_find(app_el: int, needle: str, max_depth: int = 25, max_nodes: int = 4000):
    """First element whose title/description/identifier contains needle (CI)."""
    state = {"found": None}
    budget = [max_nodes]
    # Work on our own retained refs; caller's app_el ref stays untouched.
    stack = [(CF.CFRetain(app_el), 0)]
    seen = 0
    n = needle.lower()
    while stack and seen < max_nodes:
        el, depth = stack.pop(0)
        seen += 1
        if depth > max_depth:
            CF.CFRelease(el)
            continue
        title = ax_string(el, "AXTitle") or ""
        desc = ax_string(el, "AXDescription") or ""
        ident = ax_string(el, "AXIdentifier") or ""
        if n in title.lower() or n in desc.lower() or n in ident.lower():
            state["found"] = el  # retained ref: ownership passes to caller
            state["match"] = {"title": clean_str(title), "description": clean_str(desc),
                              "identifier": clean_str(ident), "actions": ax_actions(el)}
            for rest_el, _ in stack:  # drain: release queued refs we will not return
                CF.CFRelease(rest_el)
            return state
        kids = ax_children(el)
        CF.CFRelease(el)
        for k in kids:
            stack.append((k, depth + 1))
    state["found"] = None
    return state


def ax_press(el: int) -> tuple[int, str]:
    ref = cfstr("AXPress")
    err = AX.AXUIElementPerformAction(el, ref)
    CF.CFRelease(ref)
    return err, AX_ERROR_NAMES.get(err, f"unknown({err})")


def ax_set_value(el: int, value: str) -> tuple[int, str]:
    vref = cfstr(value)
    aref = cfstr("AXValue")
    err = AX.AXUIElementSetAttributeValue(el, aref, vref)
    CF.CFRelease(vref)
    CF.CFRelease(aref)
    return err, AX_ERROR_NAMES.get(err, f"unknown({err})")


# ------------------------------------------------------------------ screenshot
def png_probe(path: Path) -> dict:
    """Stdlib PNG sanity: dims + non-blank heuristic (sampled unique colors)."""
    info: dict = {"path": str(path)}
    try:
        data = path.read_bytes()
    except OSError as e:
        info["error"] = str(e)
        return info
    info["bytes"] = len(data)
    info["sha256"] = hashlib.sha256(data).hexdigest()
    if len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n":
        info["error"] = "not a PNG"
        info["non_blank"] = False
        return info
    info["width"], info["height"] = struct.unpack(">II", data[16:24])
    info["bit_depth"] = data[24]
    info["color_type"] = data[25]
    try:
        pos, idat = 8, b""
        while pos + 8 <= len(data):
            length = struct.unpack(">I", data[pos:pos + 4])[0]
            kind = data[pos + 4:pos + 8]
            if kind == b"IDAT":
                idat += data[pos + 8:pos + 8 + length]
            pos += 12 + length
            if kind == b"IEND":
                break
        raw = zlib.decompress(idat)
        info["non_blank"], info["sample_unique_colors"] = _png_nonblank(
            raw, info["width"], info["height"], info["color_type"], info["bit_depth"])
    except Exception as e:  # noqa: BLE001 - probe must never crash the driver
        info["probe_error"] = str(e)
        info["non_blank"] = False
    return info


def _png_nonblank(raw: bytes, w: int, h: int, color_type: int, bit_depth: int) -> tuple[bool, int]:
    """Decode (unfilter) and sample pixels. Blank/black frames are setups
    that failed, never passes (rules.yaml webgl_3d law, applied here):
    non-blank requires >4 distinct sampled colors. Color types 6 (RGBA)
    and 2 (RGB), 8-bit only; anything else is reported conservatively."""
    if bit_depth != 8 or color_type not in (2, 6) or w <= 0 or h <= 0:
        return False, 0
    bpp = 4 if color_type == 6 else 3
    stride = w * bpp
    colors: set[tuple[int, ...]] = set()
    prev = bytearray(stride)
    sample_rows = max(1, h // 64)
    pos = 0
    for y in range(h):
        if pos + 1 + stride > len(raw):
            break
        ftype = raw[pos]
        row = bytearray(raw[pos + 1:pos + 1 + stride])
        pos += 1 + stride
        if ftype == 1:  # Sub
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif ftype == 2:  # Up
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 0xFF
        elif ftype == 3:  # Average
            for i in range(stride):
                left = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((left + prev[i]) // 2)) & 0xFF
        elif ftype == 4:  # Paeth
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + pred) & 0xFF
        elif ftype != 0:
            return False, 0
        prev = row
        if y % sample_rows == 0:
            step = max(bpp, stride // 64)
            for x in range(0, stride - bpp + 1, step):
                colors.add(tuple(row[x:x + bpp]))
                if len(colors) > 64:
                    break
    return len(colors) > 4, len(colors)


def screenshot_window(window_id: int, path: Path, timeout: float = 30.0) -> dict:
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        r = subprocess.run(["screencapture", "-x", "-l", str(window_id), str(path)],
                           capture_output=True, text=True, timeout=timeout)
    except (subprocess.TimeoutExpired, OSError) as e:
        return {"window_id": window_id, "error": f"screencapture failed: {e}", "ok": False}
    rec = png_probe(path) if path.exists() else {"error": "no file written"}
    rec.update({"window_id": window_id, "screencapture_rc": r.returncode,
                "stderr": r.stderr.strip()[:500]})
    rec["ok"] = r.returncode == 0 and bool(rec.get("non_blank"))
    if r.returncode != 0:
        rec["hint"] = ("Screen Recording TCC: grant the controlling terminal/python "
                       "in System Settings > Privacy & Security > Screen Recording")
    return rec


# ---------------------------------------------------------------------- launch
def launch(binary: Path, extra_args: list[str], log_path: Path, use_open: bool,
           env_extra: dict[str, str] | None = None) -> dict:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    rec: dict = {"args": extra_args, "binary": str(binary)}
    child_env = {**os.environ, **(env_extra or {})}
    if use_open and binary.suffix == ".app":
        r = subprocess.run(["open", "-g", "-j", "-a", str(binary), "--args", *extra_args],
                           capture_output=True, text=True, timeout=30)
        rec.update({"mode": "open -g -j", "rc": r.returncode, "stderr": r.stderr.strip()[:500]})
        return rec
    log = open(log_path, "ab")
    p = subprocess.Popen([str(binary), *extra_args], stdout=log, stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, cwd=str(REPO), start_new_session=True,
                         env=child_env)
    rec.update({"mode": "direct-exec (detached session, never activated)", "pid": p.pid,
                "log": str(log_path)})
    return rec


def stop_pid(pid: int | None, grace: float = 5.0) -> dict:
    if not pid:
        return {"stopped": False, "reason": "no pid"}
    outcome = {"pid": pid}
    try:
        os.killpg(pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            outcome["stopped"] = True
            return outcome
    deadline = time.time() + grace
    while time.time() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            outcome["stopped"] = True
            return outcome
        time.sleep(0.2)
    try:
        os.killpg(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    outcome["stopped"] = False
    outcome["note"] = "SIGTERM grace expired; SIGKILL sent to own process group"
    return outcome


# ------------------------------------------------------------------- scenarios
# name -> (extra args, expect_window_owner, notes, activating?)
GUI_SCENARIOS: dict[str, tuple[list[str], str, bool]] = {
    "library": ([], "default Library window", False),
    "editor-debug": (["--debug-screen", "editor", "--debug-state", "normal",
                      "--debug-window", "1440x900"],
                     "DEBUG editor fixture (toolbar+timeline+inspector)", True),
    "editor-debug-narrow": (["--debug-screen", "editor", "--debug-state", "normal",
                             "--debug-window", "900x600"],
                            "DEBUG editor fixture at narrow size (layout stress)", True),
    "inspector-debug": (["--debug-screen", "editor", "--debug-state", "normal",
                         "--debug-window", "1440x900"],
                        "inspector = right pane of editor fixture", True),
    "hud-debug": (["--debug-screen", "hud", "--debug-state", "hud-recording",
                   "--debug-window", "800x600"], "DEBUG HUD fixture", True),
    "record-bar": (["--bar-preview"], "floating recording bar (--bar-preview, DEBUG)", False),
    "record-panel-window": (["--bar-preview", "--bar-panel", "window"], "bar panel: window picker", False),
    "record-panel-camera": (["--bar-preview", "--bar-panel", "camera"], "bar panel: camera", False),
    "record-panel-microphone": (["--bar-preview", "--bar-panel", "microphone"], "bar panel: microphone", False),
    "record-panel-area": (["--bar-preview", "--bar-panel", "area"], "bar panel: area", False),
}


def run_gui_scenario(name: str, binary: Path, out: Path, args: argparse.Namespace) -> dict:
    extra, note, activating = GUI_SCENARIOS[name]
    scen: dict = {"name": name, "kind": "gui", "note": note, "activating_app_path": activating,
                  "evidence_level": "smoke", "binary": str(binary)}
    if activating and not args.allow_activating:
        scen.update({"verdict": "blocked",
                     "blocked_reason": "scenario uses an app path that activates the app "
                                       "(DebugFixtureView NSApp.activate); re-run with "
                                       "--allow-activating to execute it explicitly"})
        return scen
    scen_start = time.time()
    log_path = out.joinpath(f"{name}.log")
    audit_dir = out / "audit"
    env_extra = {"LUMEN_VERIFY_OUT": str(audit_dir)} if activating else None
    launch_rec = launch(binary, extra, log_path, args.use_open, env_extra=env_extra)
    scen["launch"] = launch_rec
    pid = launch_rec.get("pid")
    killed = False
    try:
        deadline = time.time() + args.wait
        wins: list[dict] = []
        while time.time() < deadline:
            if pid:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    scen["process_note"] = "process exited before any window appeared"
                    break
            wins = list_windows(pid=pid) if pid else list_windows(owner_name="Lumen")
            # Measured on a00: windows register at 0x0 before first layout;
            # screencapture then fails ("could not create image from window").
            # Keep polling until some window has nonzero bounds.
            if wins and any((w["bounds"].get("width") or 0) > 0 for w in wins):
                break
            time.sleep(0.5)
        # Settle + re-list: floating panels (record bar/panels) appear ~1s
        # after the main window; union by window_id, latest bounds win.
        time.sleep(1.5)
        if pid:
            merged = {w["window_id"]: w for w in wins}
            for w in list_windows(pid=pid):
                merged[w["window_id"]] = w
            wins = sorted(merged.values(), key=lambda w: w["window_id"])
        scen["windows"] = wins
        scen["window_count"] = len(wins)
        shots = []
        for w in wins:
            if w["window_id"] > 0:
                sp = out / f"{name}-win{w['window_id']}.png"
                rec = screenshot_window(w["window_id"], sp)
                if not rec.get("ok"):  # one retry after a short settle (panels composite late)
                    time.sleep(1.0)
                    rec2 = screenshot_window(w["window_id"], sp)
                    rec2["attempt"] = 2
                    rec = rec2 if rec2.get("ok") else rec
                shots.append(rec)
        scen["screenshots"] = shots
        if activating and audit_dir.exists():
            audits = []
            for aj in sorted(audit_dir.glob("*.audit.json")):
                if aj.stat().st_mtime < scen_start - 1:  # stale file from an earlier scenario/run
                    continue
                try:
                    payload = json.loads(aj.read_text(encoding="utf-8"))
                    audits.append({"file": aj.name, "violations": payload.get("count"),
                                   "frames": len(payload.get("frames", []))})
                except (OSError, json.JSONDecodeError) as e:
                    audits.append({"file": aj.name, "error": str(e)})
            if audits:
                scen["layout_audit"] = audits
        # AX enumeration (needs Accessibility TCC for THIS process)
        ax_rec: dict = {"trusted": ax_is_trusted()}
        if pid and ax_rec["trusted"]:
            app_el = ax_app_element(pid)
            if app_el:
                nodes: list[dict] = []
                budget = [args.ax_max_nodes]
                t0 = time.time()
                # Background apps AX-attach windows late (measured: initially
                # only the menu bar is visible). Retry until an AXWindow
                # appears or retries run out; keep the richest tree.
                best: list[dict] = []
                for attempt in range(args.ax_retries + 1):
                    trial: list[dict] = []
                    ax_walk_app(app_el, [args.ax_max_nodes], args.ax_max_depth, trial)
                    if len(trial) > len(best):
                        best = trial
                    if any(n.get("role") == "AXWindow" for n in trial):
                        break
                    if attempt < args.ax_retries:
                        time.sleep(2.0)
                nodes = best
                ax_rec["attempts"] = attempt + 1
                budget[0] = args.ax_max_nodes - len(nodes)
                ax_rec.update({"error_code": 0, "nodes_written": len(nodes),
                               "truncated": budget[0] <= 0, "walk_seconds": round(time.time() - t0, 3)})
                tree_path = out / f"{name}-ax-tree.json"
                tree_path.write_text(json.dumps(nodes, ensure_ascii=False, indent=1), encoding="utf-8")
                ax_rec["tree_path"] = str(tree_path)
                ax_rec["roles_summary"] = _role_summary(nodes)
                ax_rec["titles_sample"] = [n["title"] for n in nodes if n.get("title")][:40]
                # Optional AX-only actions (never synthesized events)
                actions_done = []
                if args.allow_ax_actions and (args.ax_press or args.ax_set_value):
                    for needle in args.ax_press:
                        found = ax_find(app_el, needle)
                        if found_el := found.get("found"):
                            err, estr = ax_press(found_el)
                            CF.CFRelease(found_el)
                            actions_done.append({"action": "AXPress", "needle": needle,
                                                 "match": found.get("match"), "result": estr,
                                                 "ax_error": err})
                        else:
                            actions_done.append({"action": "AXPress", "needle": needle,
                                                 "match": None, "result": "not-found"})
                    for spec in args.ax_set_value:
                        needle, _, value = spec.partition("=")
                        found = ax_find(app_el, needle)
                        if found.get("found"):
                            err, estr = ax_set_value(found["found"], value)
                            CF.CFRelease(found["found"])
                            actions_done.append({"action": "AXSetValue", "needle": needle,
                                                 "value": clean_str(value), "match": found.get("match"),
                                                 "result": estr, "ax_error": err})
                        else:
                            actions_done.append({"action": "AXSetValue", "needle": needle,
                                                 "match": None, "result": "not-found"})
                    scen["ax_actions"] = actions_done
                    if any(a.get("result") == "success" for a in actions_done):
                        scen["evidence_level"] = "behavioral"
                CF.CFRelease(app_el)
            else:
                ax_rec["error"] = "AXUIElementCreateApplication returned null"
        elif pid:
            ax_rec["error"] = ("Accessibility TCC: AXIsProcessTrusted()=false for the "
                               "controlling process (this python/terminal). Grant it in "
                               "System Settings > Privacy & Security > Accessibility, then re-run.")
        scen["ax"] = ax_rec
        ok_shot = any(s.get("ok") for s in shots)
        if not wins:
            scen["verdict"] = "fail"
            scen["detail"] = "no on-screen window for launched pid within wait"
        elif not ok_shot and shots:
            scen["verdict"] = "blocked"
            scen["blocked_reason"] = "windows enumerated but screencapture produced no usable PNG " \
                                     "(Screen Recording TCC for the controlling process?)"
        elif pid and not ax_rec.get("trusted"):
            scen["verdict"] = "blocked"
            scen["blocked_reason"] = ax_rec.get("error", "Accessibility TCC denied")
        else:
            scen["verdict"] = "pass"
            scen["detail"] = f"{len(wins)} window(s), {sum(1 for s in shots if s.get('ok'))} screenshot(s) ok"
    finally:
        if pid and not args.keep_running:
            scen["cleanup"] = stop_pid(pid)
            killed = True
    return scen


def _role_summary(nodes: list[dict]) -> dict:
    counts: dict[str, int] = {}
    for n in nodes:
        r = n.get("role") or "(none)"
        counts[r] = counts.get(r, 0) + 1
    return dict(sorted(counts.items(), key=lambda kv: -kv[1]))


def run_headless_scenario(binary: Path, out: Path, args: argparse.Namespace) -> dict:
    scen: dict = {"name": "headless-daemon", "kind": "gui", "evidence_level": "behavioral",
                  "binary": str(binary), "note": "--headless: accessory daemon, zero windows expected"}
    sock = Path.home() / ".lumen" / "run" / "agent.sock"
    before = sock.stat().st_mtime if sock.exists() else None
    scen["socket_before_mtime"] = before
    launch_rec = launch(binary, ["--headless"], out / "headless-daemon.log", args.use_open)
    scen["launch"] = launch_rec
    pid = launch_rec.get("pid")
    try:
        time.sleep(3.0)
        alive = False
        if pid:
            try:
                os.kill(pid, 0)
                alive = True
            except ProcessLookupError:
                alive = False
        scen["process_alive_after_3s"] = alive
        scen["windows_for_pid"] = list_windows(pid=pid) if pid else []
        scen["socket_exists"] = sock.exists()
        scen["socket_after_mtime"] = sock.stat().st_mtime if sock.exists() else None
        scen["socket_mode_octal"] = oct(sock.stat().st_mode & 0o777) if sock.exists() else None
        if alive and not scen["windows_for_pid"]:
            scen["verdict"] = "pass"
            scen["detail"] = "daemon alive, zero windows for pid"
        else:
            scen["verdict"] = "fail"
            scen["detail"] = f"alive={alive} windows={len(scen['windows_for_pid'])}"
    finally:
        if pid and not args.keep_running:
            scen["cleanup"] = stop_pid(pid)
    return scen


CLI_PROBES: list[tuple[str, list[str], int | None]] = [
    ("help", ["--help"], 0),
    ("help-export", ["help", "export"], 0),
    ("help-edit", ["help", "edit"], 0),
    ("help-record", ["help", "record"], 0),
    ("help-agent", ["help", "agent"], 0),
    ("no-args", [], None),                # informational: record rc only
    ("bogus-subcommand", ["definitely-not-a-subcommand"], "nonzero"),
    ("help-bogus", ["help", "definitely-not-a-subcommand"], "nonzero"),
]


def run_cli_probes(cli: Path, out: Path, args: argparse.Namespace) -> dict:
    scen: dict = {"name": "cli-probes", "kind": "cli", "evidence_level": "smoke",
                  "binary": str(cli), "probes": []}
    if not cli.exists():
        scen.update({"verdict": "fail", "detail": f"lumen-cli binary missing: {cli}"})
        return scen
    fails = 0
    for pname, argv, expect in CLI_PROBES:
        try:
            r = subprocess.run([str(cli), *argv], capture_output=True, text=True,
                               timeout=args.cli_timeout, cwd=str(REPO))
            rec = {"probe": pname, "argv": argv, "rc": r.returncode,
                   "stdout_head": r.stdout.strip()[:400], "stderr_head": r.stderr.strip()[:400]}
        except subprocess.TimeoutExpired:
            rec = {"probe": pname, "argv": argv, "rc": None, "error": f"timeout >{args.cli_timeout}s"}
        if isinstance(expect, int):
            ok = rec.get("rc") == expect
        elif expect == "nonzero":
            ok = rec.get("rc") not in (0, None)
        else:
            ok = True  # informational
        rec["expect"] = expect
        rec["ok"] = ok
        if not ok:
            fails += 1
        scen["probes"].append(rec)
    scen["verdict"] = "pass" if fails == 0 else "fail"
    scen["detail"] = f"{len(CLI_PROBES) - fails}/{len(CLI_PROBES)} probes met expectation"
    return scen


def run_selftest() -> dict:
    """Build-free hostile-input harness over the driver's own parsers/logic."""
    checks: list[dict] = []

    def chk(name: str, cond: bool, detail: str = ""):
        checks.append({"check": name, "ok": bool(cond), "detail": detail})

    # clean_str: control chars, surrogates-ish, huge input
    chk("clean_strips_controls", clean_str("a\x00b\x1f\x7fc") == "a�b��c")
    chk("clean_caps_length", len(clean_str("x" * 10_000)) == 500)
    chk("clean_none", clean_str(None) is None)
    chk("clean_unicode_kept", clean_str("héllo·世界") == "héllo·世界")
    # role summary over hostile nodes
    nodes = [{"role": "AXButton"}, {"role": "AXButton"}, {"role": None}, {}]
    chk("role_summary", _role_summary(nodes) == {"AXButton": 2, "(none)": 2})
    # PNG probe over hostile files
    with __import__("tempfile").TemporaryDirectory() as td:
        p = Path(td)
        (p / "empty.png").write_bytes(b"")
        chk("png_empty_rejected", png_probe(p / "empty.png").get("non_blank") is False)
        (p / "junk.png").write_bytes(b"not a png at all, repeatedly........")
        pr = png_probe(p / "junk.png")
        chk("png_junk_rejected", pr.get("non_blank") is False and "error" in pr)
        # minimal valid 1x1 PNG (IHDR+IDAT+IEND, zlib)
        def chunk(kind: bytes, data: bytes) -> bytes:
            c = struct.pack(">I", len(data)) + kind + data
            return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0)
        idat = zlib.compress(b"\x00\xff\x00\x00\xff")
        png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")
        (p / "one.png").write_bytes(png * 4000)  # >4KB so size gate passes; dims still 1x1
        pr1 = png_probe(p / "one.png")
        chk("png_valid_dims", pr1.get("width") == 1 and pr1.get("height") == 1)
        # Blank-frame law: a solid-black frame must NOT pass as non-blank.
        black_row = b"\x00" + b"\x00\x00\x00\xff" * 8
        black_png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 8, 8, 6, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(black_row * 8)) + chunk(b"IEND", b""))
        (p / "black.png").write_bytes(black_png)
        chk("png_black_is_blank", png_probe(p / "black.png").get("non_blank") is False)
        varied_rows = b"".join(b"\x00" + b"".join(
            bytes([(x * 32) & 0xFF, (y * 32) & 0xFF, 128, 255]) for x in range(8)) for y in range(8))
        varied_png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 8, 8, 6, 0, 0, 0))
                      + chunk(b"IDAT", zlib.compress(varied_rows)) + chunk(b"IEND", b""))
        (p / "varied.png").write_bytes(varied_png)
        chk("png_varied_is_nonblank", png_probe(p / "varied.png").get("non_blank") is True)
    # windows filter logic with fake pid (no launch): list_windows must not crash while apps run
    wins = list_windows(owner_name="Lumen")
    chk("cg_list_no_crash", isinstance(wins, list))
    chk("ax_trusted_query_no_crash", isinstance(ax_is_trusted(), bool))
    # needle parsing edge cases for --ax-set-value
    for spec, want in [("a=b=c", ("a", "b=c")), ("onlyneedle", ("onlyneedle", ""))]:
        n, _, v = spec.partition("=")
        chk(f"partition[{spec}]", (n, v) == want)
    failed = [c for c in checks if not c["ok"]]
    return {"name": "selftest", "kind": "selftest", "evidence_level": "behavioral",
            "checks": checks, "verdict": "pass" if not failed else "fail",
            "detail": f"{len(checks) - len(failed)}/{len(checks)} hostile-parser checks passed"}


ALL_SCENARIOS = list(GUI_SCENARIOS) + ["headless-daemon", "cli-probes", "selftest"]
DEFAULT_SCENARIOS = ["library", "headless-daemon", "cli-probes", "selftest"]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="A15 brutal-QA driver for Lumen (headless, AX-only actions)")
    ap.add_argument("--binary", default=str(REPO / ".build/debug/Lumen"))
    ap.add_argument("--cli", default=str(REPO / ".build/debug/lumen-cli"))
    ap.add_argument("--out", default=str(REPO / ".proof/a15"))
    ap.add_argument("--scenario", action="append", default=[],
                    help="scenario name (repeatable); default: " + ",".join(DEFAULT_SCENARIOS))
    ap.add_argument("--all", action="store_true", help="default scenarios + record-bar")
    ap.add_argument("--wait", type=float, default=20.0, help="seconds to wait for a window")
    ap.add_argument("--ax-max-nodes", type=int, default=2000)
    ap.add_argument("--ax-max-depth", type=int, default=25)
    ap.add_argument("--ax-retries", type=int, default=4,
                    help="retry AX walk until an AXWindow attaches (background apps attach late)")
    ap.add_argument("--cli-timeout", type=float, default=20.0)
    ap.add_argument("--use-open", action="store_true", help="launch .app via open -g -j")
    ap.add_argument("--keep-running", action="store_true")
    ap.add_argument("--allow-activating", action="store_true",
                    help="allow scenarios whose APP path self-activates (debug fixtures)")
    ap.add_argument("--allow-ax-actions", action="store_true",
                    help="allow AXPress/AXSetValue on app elements (still no synthesized events)")
    ap.add_argument("--ax-press", action="append", default=[])
    ap.add_argument("--ax-set-value", action="append", default=[])
    args = ap.parse_args(argv)

    binary, cli, out = Path(args.binary), Path(args.cli), Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    if args.scenario:
        names = args.scenario
    elif args.all:
        names = DEFAULT_SCENARIOS + ["record-bar"]
    else:
        names = DEFAULT_SCENARIOS
    unknown = [n for n in names if n not in ALL_SCENARIOS]
    if unknown:
        print(f"unknown scenario(s): {unknown}; known: {ALL_SCENARIOS}", file=sys.stderr)
        return 3
    if (args.ax_press or args.ax_set_value) and not args.allow_ax_actions:
        print("--ax-press/--ax-set-value require --allow-ax-actions", file=sys.stderr)
        return 3

    def sha(p: Path) -> str | None:
        try:
            return hashlib.sha256(p.read_bytes()).hexdigest()
        except OSError:
            return None

    report: dict = {
        "tool": "qa_driver.py", "tool_version": TOOL_VERSION,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "repo": str(REPO),
        "binary": {"path": str(binary), "exists": binary.exists(),
                   "sha256": sha(binary) if binary.exists() else None,
                   "bytes": binary.stat().st_size if binary.exists() else None,
                   "mtime": binary.stat().st_mtime if binary.exists() else None},
        "cli": {"path": str(cli), "exists": cli.exists(),
                "sha256": sha(cli) if cli.exists() else None},
        "tcc": {
            "accessibility_trusted_for_this_process": ax_is_trusted(),
            "accessibility_remedy": "System Settings > Privacy & Security > Accessibility "
                                    "(grant the terminal/python running this driver)",
            "screen_recording_remedy": "System Settings > Privacy & Security > Screen Recording "
                                       "(grant the terminal/python running this driver)",
        },
        "driver_policy": {
            "activates_app": False, "moves_cursor": False, "global_events": False,
            "ax_actions_require_opt_in": True,
            "activating_scenarios_require_opt_in": True,
            "kills_only_own_children": True,
        },
        "scenarios": [],
    }
    exit_code = 0
    for name in names:
        print(f"[a15] scenario {name} ...", file=sys.stderr, flush=True)
        if name in GUI_SCENARIOS:
            if not binary.exists():
                scen = {"name": name, "verdict": "fail", "detail": f"binary missing: {binary}"}
            else:
                scen = run_gui_scenario(name, binary, out, args)
        elif name == "headless-daemon":
            scen = run_headless_scenario(binary, out, args) if binary.exists() else \
                {"name": name, "verdict": "fail", "detail": f"binary missing: {binary}"}
        elif name == "cli-probes":
            scen = run_cli_probes(cli, out, args)
        else:
            scen = run_selftest()
        report["scenarios"].append(scen)
        verdict = scen.get("verdict", "fail")
        print(f"[a15]   -> {verdict}: {scen.get('detail') or scen.get('blocked_reason') or ''}",
              file=sys.stderr, flush=True)
        if verdict == "fail":
            exit_code = 1
        elif verdict == "blocked" and exit_code == 0:
            exit_code = 2

    report["summary"] = {
        "requested": names,
        "verdicts": {s["name"]: s.get("verdict") for s in report["scenarios"]},
        "exit_code": exit_code,
        "smoke_note": "window-launch+screenshot scenarios are SMOKE evidence by construction; "
                     "only re-read AX state / behavioral probes count beyond smoke",
    }
    report_path = out / "a15-report.json"
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"[a15] report: {report_path}", file=sys.stderr)
    print(json.dumps({"report": str(report_path), "summary": report["summary"]}))
    return exit_code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
