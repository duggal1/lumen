#!/usr/bin/env python3
"""No-fallback census for Lumen (plan.md section 10, cleanup.md section 5.4).

Reproducible, build-free. Scans Sources/**/*.swift and reports, per module:
  try? / try! / @unchecked Sendable / fatalError / force-cast (as!) /
  the words fallback+placeholder / nil-coalescing with a literal default.

Every pattern hit is classified into exactly one of:
  silent-swallow                 error dropped, caller sees success/nil/empty
  fake-default                   invented value presented as real/measured
  placeholder                    shipped stand-in content/UI
  legitimate-explicit-default    section 10.3: named in code, visible in the
                                 published schema/settings, covered by a test
                                 or provably-safe idiom (see OVERRIDES notes)

Classification = explicit OVERRIDES (matched by filename + substring, so line
moves do not break them; these encode sites a human read) else documented
heuristics. Heuristic rows for modules outside LumenControl are starting
points for their owning track, not verdicts.

Usage: python3 Tools/fallback-census/census.py [--report PATH]
Writes REPORT.md next to this script by default; prints counts to stdout.
Gate (plan.md 10.2): the census count of any touched module must not increase.
"""

import argparse
import pathlib
import re
import sys
from collections import Counter, defaultdict

ROOT = pathlib.Path(__file__).resolve().parents[2]
OWNED_MODULE = "LumenControl"

PATTERNS = {
    "try?": re.compile(r"\btry\?"),
    "try!": re.compile(r"\btry!"),
    "@unchecked Sendable": re.compile(r"@unchecked\s+Sendable"),
    "fatalError": re.compile(r"\bfatalError\b"),
    "force-cast as!": re.compile(r"\bas!"),
    "word:fallback": re.compile(r"(?i)\b\w*fallback\w*\b"),
    "word:placeholder": re.compile(r"(?i)\b\w*placeholder\w*\b"),
}
# Literal-default coalescing: `?? "x"`, `?? 0`, `?? 2`, `?? true`, `?? []`, ...
COALESCE_LITERAL = re.compile(
    r"\?\?\s*(\"[^\"]*\"|\[\]|true|false|-?\d+(?:\.\d+)?)\b"
)
COALESCE_IDENT = re.compile(r"\?\?\s*(?:input\.\w+|op\.\w+|\(start\b)")

# (filename, substring, category, justification) -- first match wins.
LEGIT = "legitimate-explicit-default"
OVERRIDES = [
    # --- A10 resolved sites (specific first; these substrings must vanish) ---
    ("Tools+VideoEdit.swift", "input.at ?? input.start", "fake-default",
     "RESOLVED A10: split_clip invented its playhead from start; now need(at) throws INVALID_ARGUMENTS."),
    ("Tools+VideoEdit.swift", "input.end ?? (start + 2)", "fake-default",
     "RESOLVED A10: add_caption fabricated a two-second caption span; start and end are now required."),
    ("Tools+VideoEdit.swift", "input.start ?? 0", "fake-default",
     "RESOLVED A10: add_caption fabricated start 0; now need(start)."),
    ("Tools+VideoEdit.swift", "input.focusX ?? 0.5", "fake-default",
     "RESOLVED A10: fixed/element zoom silently centred a missing focus_x at 0.5; both coordinates now required."),
    ("Tools+VideoEdit.swift", "input.focusY ?? 0.5", "fake-default",
     "RESOLVED A10: fixed/element zoom silently centred a missing focus_y at 0.5; both coordinates now required."),
    ("Tools+VideoEdit.swift", "clock(input.basis", LEGIT,
     "basis default is published in VideoEditSchemas.basis (def: source); MCPVideoEditToolsTests calls add_caption/cut_span without basis and expects the documented source clock. Removing it is a patch request, not silent breakage."),
    ("Tools+VideoEdit.swift", "decodeIfPresent", LEGIT,
     "partial-JSON carrier: ToolRegistry.call rejects missing declared-required fields before decode."),
    ("Tools+VideoEdit.swift", "gainChanged", LEGIT,
     "nil gain means no gain change was requested, which is exactly false here; no value is fabricated."),
    ("Tools+VideoEdit.swift", "input.time ?? 0", LEGIT, "render_preview time published def 0."),
    ("Tools+VideoEdit.swift", "input.duration ?? 0", LEGIT, "render_preview duration schema: 0 uses the project duration."),
    ("Tools+VideoEdit.swift", "?? 960", LEGIT, "render_preview max_width published def 960."),
    ("Tools+VideoEdit.swift", "?? 1", LEGIT, "render_preview frames published def 1."),
    ("Tools+VideoEdit.swift", "?? false", LEGIT, "render_preview/export_final boolean published defs (png, wait, overwrite, export_stems)."),
    ("Tools+Project.swift", "op.scale ?? 2", LEGIT, "patch zoom_add published schema def 2."),
    ("Tools+Project.swift", "op.speed ?? 2", LEGIT, "patch ramp_set published schema def 2."),
    ("Tools+Project.swift", "op.focusX ?? 0.5", LEGIT, "patch zoom schema def 0.5 for focus_x."),
    ("Tools+Project.swift", "op.focusY ?? 0.5", LEGIT, "patch zoom schema def 0.5 for focus_y."),
    ("MCP.swift", "try? JSONSerialization.jsonObject(with: data)", LEGIT,
     "guard-else returns the JSON-RPC parse error (-32700); the do/catch substitutes are the loud path itself."),
    ("MCP.swift", "as? Bool) ?? false", LEGIT,
     "a wrong-typed dry_run is rejected above; absent dry_run is false by protocol."),
    ("AuditLog.swift", "try? files.createDirectory", LEGIT,
     "best-effort directory creation; an open() failure after it is logged (A10)."),
    ("AuditLog.swift", "attributesOfItem(atPath: fileURL.path)", LEGIT,
     "rotation size probe only; failure means no rotation and the append still proceeds."),
    ("Policy.swift", "try? encoder.encode(snapshot)", "silent-swallow",
     "RESOLVED A10: snapshot encode failure dropped policy persistence with no signal; now logged as a fault."),
    ("Policy.swift", "try? FileManager.default.createDirectory(at: dir", "silent-swallow",
     "RESOLVED A10: policy directory creation failure was dropped; now logged as a fault."),
    ("Policy.swift", "try? FileManager.default.setAttributes", "silent-swallow",
     "RESOLVED A10: 0600-permission enforcement failure was dropped; now logged as a fault."),
    ("Policy.swift", "let decoded = try? JSONDecoder().decode(Store.self, from: data)", "silent-swallow",
     "corrupt store decode: the refresh path keeps the in-memory store, and the init path must not overwrite the file (A10)."),
    ("AgentBridge.swift", "try? JSONValue.parse(replyText)", LEGIT,
     "else-branch throws BridgeError.protocolError carrying the offending reply prefix."),
    ("AgentBridge.swift", "?? -1", LEGIT,
     "peer JSON-RPC error without a code: -1 is the conventional unknown code and the message is still surfaced."),
    ("AgentBridge.swift", '?? "application/octet-stream"', LEGIT,
     "peer image block without a MIME type: explicit octet-stream, block still delivered."),
    # --- LumenControl, read site-by-site for the A10 slice ---
    ("Tools+VideoEdit.swift", "func clock",
     LEGIT, "basis default is published in VideoEditSchemas.basis (def: source); MCPVideoEditToolsTests calls add_caption/cut_span without basis and expects the documented source clock. Removing it is a patch request, not silent breakage."),
    ("Tools+VideoEdit.swift", "input.speed ?? 2",
     LEGIT, "published schema default def: 2 for set_speed speed; explicit values still validated 0.25...16."),
    ("Tools+VideoEdit.swift", "input.scale ?? 2",
     LEGIT, "published schema default def: 2 for set_zoom scale; explicit values still validated 1.1...4."),
    ("Tools+VideoEdit.swift", "input.preset ??", LEGIT, "export_final preset published def 1080p30-h264."),
    ("Tools+VideoEdit.swift", "input.includeAudio ?? true", LEGIT, "export_final published def true."),
    ("Tools+VideoEdit.swift", "?? 960", LEGIT, "render_preview max_width published def 960."),
    ("Tools+Media.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier: ToolRegistry.call rejects missing declared-required fields before decode; absent optionals keep their documented tool defaults."),
    ("Tools+Project.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier: ToolRegistry.call rejects missing declared-required fields before decode."),
    ("Tools+Record.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier with schema-published defs (ToolSchemas record_start)."),
    ("Tools+Actuate.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier with schema-published defs (ToolSchemas actuate/run_script)."),
    ("Tools+Demo.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier; required fields enforced by ToolRegistry.call."),
    ("Tools+Status.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier; required fields enforced by ToolRegistry.call."),
    ("Tools+PostProcess.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier; required fields enforced by ToolRegistry.call."),
    ("Tools+Options.swift", "decodeIfPresent", LEGIT, "partial-JSON carrier; required fields enforced by ToolRegistry.call."),
    ("Policy.swift", '?? ["read"]', LEGIT, "default-deny floor: an unknown client gets read-only, never actuate/network; named in every Policy query."),
    ("Policy.swift", "?? []", LEGIT, "default-deny: no bundle/path grants for an unknown client."),
    ("Policy.swift", "decodeIfPresent", LEGIT, "old policy files without peer metadata keep existing grants (explicit compat rule)."),
    ("JSONValue.swift", "try? c.decode", LEGIT, "type-probe chain: Bool/Double/String/array probes, final object decode still throws; malformed JSON fails loudly."),
    ("JSONValue.swift", "try? stringValue2", "fake-default", "TICKET: unencodable value renders as empty text. Needs a throwing text API; ripples to every caller."),
    ("JSONValue.swift", 'return "{}"', "fake-default", "TICKET: jsonText returns {} for unencodable values (e.g. NaN). Needs a throwing/validating API at call sites."),
    ("AgentBridge.swift", "try? JSONDecoder().decode(JSONValue.self", LEGIT, "optional structured-content probe: nil is handled by callers falling back to the text content block."),
    ("Transports.swift", "try? JSONSerialization.jsonObject(with: lineData)", LEGIT, "peek-only parse to spot notifications/cancelled and the request id; the authoritative parse and its parse error live in MCPServer.handle."),
    ("Transports.swift", "try? FileManager.default.removeItem(at: path)", LEGIT, "stale socket cleanup at bind/shutdown; failure surfaces as the subsequent bind/listen error."),
    ("Transports.swift", "try? FileManager.default.removeItem(at: pidURL)", LEGIT, "pidfile cleanup at shutdown; a leftover pidfile is revalidated by readers."),
    ("Transports.swift", "try? String(String(ProcessInfo", "silent-swallow", "TICKET: daemon pidfile write failure is invisible; lumen-cli discovery then relies on the socket path only."),
    ("AuditLog.swift", "try? files.removeItem(at: previous)", LEGIT, "rotation is best-effort: if removing the old log fails the append still lands in the current file."),
    ("AuditLog.swift", "try? files.moveItem(at: fileURL, to: previous)", LEGIT, "rotation is best-effort: failure keeps appending to the current file."),
    ("AuditLog.swift", "try? Data(contentsOf: fileURL)", LEGIT, "read-only settings-tab tail: a missing log truthfully reads as an empty list."),
    ("Daemon.swift", "try? FileManager.default.removeItem(at: socketPath)", LEGIT, "stale socket cleanup at startup; a real failure surfaces as the bind error."),
    ("Daemon.swift", "try? String(contentsOf: pidURL", LEGIT, "pid probe: unreadable pidfile yields nil (no live daemon claim), which callers treat as not-running."),
    ("Voice.swift", "try? Data(contentsOf: cached)", LEGIT, "best-effort voice cache read; a miss regenerates or fails at the HTTP layer with a typed error."),
    ("Voice.swift", "try? data.write(to: cached", LEGIT, "best-effort voice cache write; the synthesized audio is still returned to the caller."),
    ("Voice.swift", "try? FileManager.default.createDirectory(at: cacheDirectory", LEGIT, "best-effort cache directory; the subsequent write/read path reports real failures."),
    ("Tools+Demo.swift", "try? FileManager.default.removeItem(at: generated.url)", LEGIT, "cleanup of a generated temp file on the error path; the original typed error still propagates."),
    ("Tools+Media.swift", "try? FileManager.default.removeItem(at: generated.url)", LEGIT, "cleanup of a generated temp file on the error path; the original typed error still propagates."),
    ("Engine.swift", "try? FileManager.default.removeItem(at: directory)", LEGIT, "recovery-directory cleanup when recovery is not kept; the recovery decision itself already threw/succeeded typed."),
    ("MCP.swift", 'request["params"] as? [String: Any] ?? [:]', LEGIT, "initialize params are optional per MCP; negotiation then selects the newest supported protocol version explicitly."),
    ("Tools+Project.swift", 'op.basis ?? "output"', "fake-default", "TICKET: patch split/paste ops silently default to the output clock while the video-edit tools default to source; unify the clock rule and cover with tests before changing."),
    ("Engine.swift", "mixed?.lufs ?? -120", "fake-default", "TICKET: QA loudness reports -120 LUFS as if measured when no mix exists; needs a null/absent field (payload-shape change)."),
    ("Engine.swift", "mixed?.truePeakDb ?? -120", "fake-default", "TICKET: QA true-peak fabricated when no mix exists; see loudness row."),
    ("MCP.swift", 'return "{}"', "fake-default", "JSON-RPC envelope falls back to {} if serialization still fails after sanitizing; an agent sees an empty object instead of an internal-error reply."),
    ("MCP.swift", "Internal error", LEGIT, "serialization failure after sanitizing returns an explicit JSON-RPC -32603 envelope instead of an empty object (A10)."),
    ("MarkerSink.swift", "try? await engine.addMarker", "silent-swallow", "demo-script markers (zoom ground truth) lost with no signal when the runtime rejects them."),
    ("Jobs.swift", "return try? journal.read(id)", "silent-swallow", "corrupt/unreadable job journal reads as 'no such job' at the wait/status boundary."),
    ("Policy.swift", "try? Data(contentsOf: self.fileURL)", "silent-swallow", "unreadable/corrupt policy file falls into the fresh-token path and can overwrite existing grants."),
    ("Policy.swift", "try? data.write(to: fileURL", "silent-swallow", "grant/token persistence failure is invisible; in-memory grants silently vanish on restart."),
    ("AuditLog.swift", "try? JSONEncoder().encode(entry)", "silent-swallow", "an audit entry that fails to encode is dropped with no signal."),
    ("Tools+Demo.swift", "try? await runtime.stopRecording()", "silent-swallow", "recovery stop failure is hidden; the caller only sees the original error with no retained-project note."),
]


def classify(module, fname, pattern, line, file_text):
    for ofile, needle, category, why in OVERRIDES:
        if fname == ofile and needle in line:
            return category, why
    if module == OWNED_MODULE and pattern == "word:placeholder":
        return "placeholder", "heuristic(exact word); owning track to confirm shipped stand-in vs API name"
    if pattern == "word:placeholder":
        return "placeholder", "heuristic(exact word)"
    if pattern == "fatalError":
        return LEGIT, "required init?(coder:) boilerplate unreachable in this nib-less app" if "coder" in line else "heuristic: crash-on-programmer-error site"
    if pattern == "@unchecked Sendable":
        if "OSAllocatedUnfairLock" in file_text or "NSLock" in file_text:
            return LEGIT, "heuristic: lock-guarded unchecked Sendable (verify per type)"
        return "silent-swallow", "heuristic: unchecked concurrency trust with no lock found in file"
    if pattern == "try!":
        return "fake-default", "heuristic: crash instead of a typed error"
    if pattern == "force-cast as!":
        return "silent-swallow", "heuristic: force-cast crashes instead of a typed error"
    if pattern == "word:fallback":
        return "fake-default", "heuristic: fallback-named site; owning track to classify against section 10.3"
    if pattern == "try?":
        if "removeItem" in line:
            return LEGIT, "heuristic: best-effort cleanup removal"
        if "??" in line or re.search(r"return\s+(\[\]|\"\"|\{\}|0|nil|false|true)", line):
            return "fake-default", "heuristic: failure converted to a literal/nil result"
        return "silent-swallow", "heuristic: error dropped, execution continues"
    if pattern == "coalesce-literal":
        return "fake-default", "heuristic: literal default; check for a published schema def (section 10.3) or a test"
    return "silent-swallow", "heuristic"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", default=str(pathlib.Path(__file__).with_name("REPORT.md")))
    parser.add_argument("--sources", default=str(ROOT / "Sources"))
    args = parser.parse_args()

    sources = pathlib.Path(args.sources)
    files = sorted(sources.rglob("*.swift"))
    counts = {}          # module -> Counter(pattern)
    sites = []           # (module, relpath, lineno, pattern, category, why, line)
    for path in files:
        rel = path.relative_to(sources)
        module = rel.parts[0] if len(rel.parts) > 1 else "(root)"
        text = path.read_text(errors="ignore")
        per = counts.setdefault(module, Counter())
        for lineno, line in enumerate(text.splitlines(), 1):
            for name, rx in PATTERNS.items():
                hits = len(rx.findall(line))
                if hits:
                    per[name] += hits
                    cat, why = classify(module, path.name, name, line, text)
                    sites.append((module, str(rel), lineno, name, cat, why, line.strip()))
            n = len(COALESCE_LITERAL.findall(line)) + len(COALESCE_IDENT.findall(line))
            if n:
                per["coalesce-literal"] += n
                if module == OWNED_MODULE:
                    cat, why = classify(module, path.name, "coalesce-literal", line, text)
                    sites.append((module, str(rel), lineno, "coalesce-literal", cat, why, line.strip()))

    pattern_order = list(PATTERNS) + ["coalesce-literal"]
    grand = Counter()
    for per in counts.values():
        grand.update(per)

    out = []
    out.append("# Fallback census (plan.md §10 / cleanup.md §5.4) — generated by Tools/fallback-census/census.py")
    out.append("")
    out.append("Method: every `try?`, `try!`, `@unchecked Sendable`, `fatalError`, `as!`,")
    out.append("`fallback`/`placeholder` word and literal-default `??` site in Sources/,")
    out.append("classified as silent-swallow / fake-default / placeholder /")
    out.append("legitimate-explicit-default (§10.3: named in code, visible in the published")
    out.append("schema/settings, covered by a test — or a provably-safe idiom).")
    out.append("Re-run: `python3 Tools/fallback-census/census.py`. Gate: no touched")
    out.append("module's census count may increase (plan.md §10.2).")
    out.append("")
    out.append("## Per-module counts")
    out.append("")
    out.append("| module | files | " + " | ".join(pattern_order) + " |")
    out.append("|---|---:|" + "---:|" * len(pattern_order))
    file_counts = Counter(p.relative_to(sources).parts[0] for p in files if len(p.relative_to(sources).parts) > 1)
    for module in sorted(counts):
        row = counts[module]
        out.append("| {} | {} | {} |".format(
            module, file_counts[module],
            " | ".join(str(row.get(p, 0)) for p in pattern_order)))
    out.append("| **TOTAL** | **{}** | {} |".format(
        sum(file_counts.values()),
        " | ".join("**{}**".format(grand.get(p, 0)) for p in pattern_order)))
    out.append("")

    by_cat = defaultdict(Counter)
    for module, _rel, _ln, _pat, cat, _why, _line in sites:
        by_cat[module][cat] += 1
    out.append("## Classification summary (pattern sites; coalesce-literal sites listed for LumenControl only)")
    out.append("")
    out.append("| module | silent-swallow | fake-default | placeholder | legitimate-explicit-default |")
    out.append("|---|---:|---:|---:|---:|")
    for module in sorted(by_cat):
        c = by_cat[module]
        out.append("| {} | {} | {} | {} | {} |".format(
            module, c["silent-swallow"], c["fake-default"], c["placeholder"], c[LEGIT]))
    out.append("")

    owned = [s for s in sites if s[0] == OWNED_MODULE]
    out.append("## LumenControl site list (A10 owned module)")
    out.append("")
    out.append("| site | pattern | category | justification |")
    out.append("|---|---|---|---|")
    for _m, rel, lineno, pat, cat, why, line in owned:
        snippet = (line[:100] + "…") if len(line) > 100 else line
        out.append("| {}:{} `{}` | {} | {} | {} |".format(rel, lineno, snippet.replace("|", "\\|"), pat, cat, why))
    out.append("")
    out.append("## Other modules: category counts only (owning tracks classify; heuristics in census.py)")
    out.append("")
    for module in sorted(by_cat):
        if module == OWNED_MODULE:
            continue
        c = by_cat[module]
        out.append("- {}: silent-swallow={}, fake-default={}, placeholder={}, legitimate={}".format(
            module, c["silent-swallow"], c["fake-default"], c["placeholder"], c[LEGIT]))
    out.append("")
    report = "\n".join(out) + "\n"
    pathlib.Path(args.report).write_text(report)

    print("module files " + " ".join(pattern_order))
    for module in sorted(counts):
        row = counts[module]
        print("{} {} {}".format(module, file_counts[module],
                                " ".join("{}={}".format(p, row.get(p, 0)) for p in pattern_order)))
    print("TOTAL {} {}".format(sum(file_counts.values()),
                               " ".join("{}={}".format(p, grand.get(p, 0)) for p in pattern_order)))
    print("LumenControl classified sites: {}".format(len(owned)))
    for cat in ["silent-swallow", "fake-default", "placeholder", LEGIT]:
        print("  LumenControl {}={}".format(cat, by_cat[OWNED_MODULE][cat]))
    print("report: {}".format(args.report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
