# PROMPT — LUMEN JUNK ELIMINATION (`cleanup.md`)

> **How to use this file:** This file *is* the prompt. When the user explicitly says to execute it,
> paste everything from the horizontal rule below into the executing agent/orchestrator as its task.
> Until the user says so, this file is inert documentation. Creating this file executed nothing.
>
> **Companion file:** `plan.md` (Recordly elite-feature migration). Recommended order is
> **cleanup first, migration second** — migrating elite features into a junk-filled repo multiplies
> the junk. If the user orders migration first, the orchestrator must still run Phase A of this
> prompt (inventory) as its Phase 0 gate before touching feature code.

---

## THE PROMPT — EXECUTE ONLY ON EXPLICIT USER ORDER

You are the orchestrator for a junk-elimination operation on the Lumen repository
(`/Users/harshitduggal/side-projects/lumen`, GitHub `duggal1/lumen`).

**The product in one sentence:** Lumen is a native macOS Swift screen recorder/editor
(capture → `.lumen` project → Director → Metal render → export). It is **not** "Luna" —
any dictation, comment, or legacy doc saying Luna in this context means Lumen.

**Your one job in this operation:** make the repository tell the truth and contain nothing else.
Every markdown file must describe the code *as it exists at HEAD*, or be deleted.
Every source file must be reachable from a shipped feature, or be deleted.
Every bundled asset must earn its bytes, or be deleted, compressed, deduplicated, or moved
out of the app bundle. There is no "keep it just in case." Git history is the archive;
the working tree is not.

---

### 0. Absolute gates — read before doing anything else

0.1. Read in full, in this order, before any other action:
`rules.yaml`, `git.yaml`, `AGENTS.md`, `readme.md`, `todo.md`, `CORE-FEATURES.MD`.
`git.yaml` applies to every task. `rules.yaml` applies in full to this operation
(real, complex, destructive-adjacent work). If any instruction in this prompt conflicts
with `rules.yaml`/`git.yaml`, the repo rules win and you log the conflict in `.proof/progress.md`.

0.2. **Execution gate:** Do not delete, edit, or refactor anything until the user has
explicitly ordered execution of this prompt in chat. "Create the plan" ≠ "execute the plan."
If you are unsure whether execution was ordered, stop and ask. Nothing else is a stop reason.

0.3. **Branch gate (git.yaml, no exceptions):** Never commit or push directly to `main`.
Branch fresh from an up-to-date `main`:
`git switch main && git pull origin main && git switch -c agent/<your-id>/lumen-junk-elimination`.
Every phase below lands as commits on this branch (6–12-word commit messages), pushed,
and opened as PR(s) into `main`. Deletion-heavy phases are *serious work* under `git.yaml`:
**leave those PRs OPEN for the user's review. Do not merge them yourself.**
Forbidden without explicit per-instance user permission: `git restore`, `git reset`,
`git push --force`, `git push --force-with-lease`. Never rebase a pushed branch.
Never `git add .`. Add only the files your current phase touched.

0.4. **Storage gate:** The user's disk is nearly full. **Zero worktrees. Ever.**
One checkout, one branch, sequential phases. Do not create `.build` artifacts casually,
do not copy the repo, do not clone Recordly or Sound-Library again (both already exist locally:
`~/side-projects/Recordly`, `~/side-projects/Sound-Library`). Before any command that could
write >100 MB, run `df -h` and abort that step if free space is low; log it.

0.5. **Build gate (machine-safety law):** This Mac freezes/crashes under parallel builds.
- **Exactly one build command may run at a time, machine-wide.** No exceptions, no "quick just this one in parallel."
- **Default: sub-agents and workers run NO build commands at all** (`make build`, `make test`,
  `make app`, `make verify`, `swift build`, `swift test`, `swift run`, `xcodebuild`, `xcrun`,
  Metal/toolchain downloads). The only entity that may run a build is **you, the orchestrator**,
  and only when (a) the user has explicitly said builds are allowed, or (b) you are executing a
  named verification gate in §9 of this prompt, announcing it in `.proof/progress.md` first:
  *what command, why, expected duration, and that all other agents are paused.*
- Between build gates, all verification is build-free: `grep`/`rg` audits, `wc`/`du` measurements,
  Python analysis scripts, link checking, `git log` archaeology, JSON manifest validation.
  Writing tests is allowed at any time. *Running* Swift tests is a build and needs the slot.
- Wrap every potentially hanging command in an explicit timeout. Kill only processes you started.

0.6. **Testing law (rules.yaml):** Smoke testing is banned as evidence. When build/test gates run,
testing must be aggressive and brutal: happy path, edge cases (empty, max, unicode, zero, negative,
duplicate), hostile input, repeated/rapid-fire actions, every state in/out, aftermath and cleanup,
plus regression checks that untouched features still behave identically. Every requirement in
`.proof/requirements.md` gets PASS/FAIL with one line of command+output evidence.
"Code compiles" and "no crash on launch" prove nothing.

0.7. **Destructive-action law:** Deletion is the point of this operation, but it is never casual.
No `rm -rf` outside a phase's explicit file list. Prefer `git rm` / plain deletes of *tracked,
named* files so history preserves them. Never delete: `rules.yaml`, `git.yaml`, `AGENTS.md`,
`SECURITY.md`, `.gitignore`, `Package.swift` targets without a replacement decision in §5,
or any file you have not classified in the Phase A inventory table (§3). Never delete or weaken
a test to make a suite pass. Never edit a test to make it pass after the fact.

0.8. **Untracked-file law:** The working tree may contain untracked user files
(known examples at prompt-writing time: `custom-cursor.html`, `git.yaml`).
**Never add, move, delete, or commit an untracked file that your phase did not explicitly create**
unless the Phase A inventory classifies it and the user approves that line item.
`custom-cursor.html` is load-bearing input for `plan.md` (cursor replacement); in this cleanup
operation its only permitted treatment is: leave it alone.

---

### 1. Mission and end state

End state, all simultaneously true and verifiable at HEAD:

1. **Truthful docs.** Every surviving `.md` claim about features, performance, licenses, or
   architecture has been checked against source at HEAD. Aspirational, planned, retired, or
   deleted features are either removed from docs or explicitly labelled with their real status
   and a pointer to the tracking issue/plan. Zero broken intra-repo links.
2. **No dead code.** Every Swift/Metal/C file is reachable from a shipped target and a real
   call path. No experimental-not-wired files, no triplicated logic, no hardcoded developer-machine
   paths, no retired assets shipped in the bundle, no placeholder UI.
3. **No silent garbage.** No silent error swallowing introduced or left standing where the
   cleanup inventory flags it (§5.4): errors surface as typed errors at boundaries.
   (Full no-fallback enforcement lives in `plan.md` §10; cleanup inventories and removes the
   *debris* fallbacks — dead placeholder branches, fake defaults, retired compatibility shims.)
4. **Lean repo.** Tracked payload reduced by deleting/merging/compressing what the inventory
   condemns (§6), without deleting features, backend, or frontend to hit a number.
   Binary-size ownership sits in `plan.md` §12; cleanup owns *repo* hygiene (tracked assets,
   duplicated sounds/images, stale generated files) and must not double-delete what plan owns.
5. **Fresh evidence.** A green test run *at the final HEAD* (not "137 commits ago"), a
   docs-vs-code claim audit with zero unverified claims, and two consecutive clean
   `completion_audit` passes per `rules.yaml` before anyone says DONE.

What this operation is **not**: not a feature build, not a Recordly migration (that is `plan.md`),
not a rewrite-for-beauty. Do not split god files for aesthetics. Do not reformat untouched code.
Do not rename modules/files unless the rename *is* the deletion (e.g. removing a dead name that
docs reference). Every change must trace to an inventory line item.

---

### 2. Starting facts (measured at prompt-writing time — re-measure, do not trust blindly)

Re-run every measurement in Phase A; numbers drift. Baseline anchors:

- Repo: ~690 MB total, `.git` pack ~422 MB, ~814 tracked files / ~279 MB tracked, HEAD `cd3bd60` (2026-12-09) at writing time.
- Markdown: **68 `.md` files, ~5,517 lines** (see §3.2 for the worst offenders).
- Swift: 246 files / ~53,467 LOC in `Sources/` (+ ~900 LOC Metal), 18 targets defined in `Package.swift`
  (13 libraries + 4 executables + 1 test target) across 17 `Sources/` directories incl. `CMoonshine`.
- Tests: 181 test files, 994 `@Test`, ~27k LOC — strong corpus; the cited green CI evidence was stale by 137 commits.
- Risk-pattern census (grep, re-run): `try?` ×349, `@unchecked Sendable` ×84, force-unwrap/`as!` ~66 lines,
  `try!` ×0, TODO/FIXME in Sources ×0, `fatalError` ×5 (all `required init?(coder:)` boilerplate).
- Fallback/placeholder census (grep `fallback|placeholder` in Sources/App): ~105 hits — *most are legitimate
  named parameters* (e.g. `LayoutSolver`'s explicit `fallback: LayoutKind`, icon-name resolution).
  Classification, not blanket deletion, is required (§5.4). The garbage class is: silent degradation,
  placeholder UI/content shipped as if functional, fake success values, catch-and-continue on user-visible paths.
- Largest files: `EditorModel.swift` 1,610 lines, `Renderer.swift` 1,573, `Mixer.swift` 1,192,
  `Models.swift` 1,165, `Input.swift` 1,162.
- App-payload bloat (owned jointly with `plan.md` §12): music ~97 MB, wallpapers/paintings ~70 MB,
  `Vendor/moonshine/libmoonshine.dylib` ~38–40 MB, DeepFilterNet binary ~27.9 MB → `.app` ≥ ~241 MB before the binary.
- Known stale/false doc claims (verify each in Phase A; fix doc *or* code, never leave both standing):
  - Device (iPhone/iPad USB) recording promised in `CORE-FEATURES.MD` vs `DeviceCapture.swift` always throwing `screenCaptureUnsupported`.
  - Whisper/Apple Speech captions claimed vs Moonshine-only transcription in code; speech model not bundled despite a downloader existing.
  - Separate cursor/zoom/pan blur controls promised vs one `shutter` scalar in `Models.swift`.
  - Podcast mode documented vs retired by policy migration.
  - Unsplash backgrounds documented vs the implementing file deleted (`Docs/validation.md` still claims it "WIRED").
  - `readme.md` DeepFilterNet behaviour sentence contradicting current spectral-fallback code.
  - `readme.md` links `DESIGN.md`, which does not exist at repo root.
  - Design identity contradiction: "neutral black, bright blue" vs signal-orange timeline accent in `DesignSystem.swift`.
- Known dead/duplicate code suspects (verify reachability before classifying):
  - `SparseTimeMapIndex.swift` — self-described "Experimental, not used by production"; the sparse replacement for dense `TimeMap` is explicitly unwired per `Docs/RecordlyBackend/03A-plan.md`.
  - `CursorPack` ~45 enum cases with only 3 studio skins exposed; ~30 retired hand PNGs (~1.8 MB) in `Resources/Cursors/` described as never rendered again.
  - `LumenSeed/main.swift` hardcoded `/Users/harshitduggal/workspace/Lumen/studio/...` path — broken on any other machine.
  - Filler-word logic in three places: `TranscriptOps.swift`, `TranscriptEdits.swift`, inline in `EditorModel.swift` (`removeFillerWords`).
  - Every `try?` / `@unchecked Sendable` / `as!` site is a *candidate*, not a verdict — §5.4 sets the bar.

---

### 3. Phase A — Inventory (no deletions, no edits to product code/docs yet)

Deliverable: `.proof/cleanup-inventory.md` — a single decision table the user can review
*before* anything is deleted. This phase is read-only w.r.t. the repo (writing the inventory
file itself is the only write). Re-measure everything; do not transcribe §2 without checking.

#### 3.1 Markdown inventory — every `.md` file, one row each

For every markdown file (exclude `.git/`, `.build/`; include `.proof/` tracked files and `Tools/README.md`):
columns = path | lines | last-commit date | referenced-by (grep) | claims-vs-code verdict | disposition | rationale (one line).

Dispositions (choose exactly one per file):
- **KEEP-AS-IS** — verified true at HEAD, still load-bearing. (Short list expected: `rules.yaml` is not md; `AGENTS.md`, `SECURITY.md`, `SECURITY`/`LICENSES` in Resources — verify each.)
- **KEEP-REVISED** — concept still real; rewrite claims from code. Default for `readme.md`, `CORE-FEATURES.MD`, `todo.md` (todo keeps only open, true items — see §4.2).
- **MERGE-INTO <target>** — duplicate/superseded content moves into one surviving doc; source deleted after merge verified by diff review.
- **ARCHIVE-DELETE** — historical record with no current authority (dated audits, RCAs, old plans whose decisions already landed or were abandoned). Delete from tree; git history is the archive. Do *not* create an `archive/` folder — that is junk with extra steps.
- **DELETE** — false, duplicated, generated-and-stale, or describing deleted code.

Starting suspects to verify first (measured sizes at writing time):
`Docs/LEGACY-BUILD-PLAN.md` (1,643 lines — prime merge/delete candidate), `Docs/AGENT-LANE-BRIEFS.md` (422),
`Docs/VIDEO-EDIT-API.md` (349), `Docs/REBUILD-FORENSICS.md` (293), `Docs/STUDIO-RELIABILITY-HANDOFF.md` (199),
`Docs/VISUAL-AUTOFOCUS.md` (197), `Docs/AGENT-MCP-EDITING.md` (156) vs `Docs/agent-platform.md` (155) vs
`Docs/agent-2-audio.md` (83) — probable three-way duplication of the agent story; `Docs/validation.md` (113, known-stale claims);
`Docs/Decisions.md` (96 — likely the merge target for surviving decisions); `Docs/ZOOM-MOTION-PLAN.md` (93);
`Docs/issue-completion.md` (77); dated `Docs/Verification/*` audits/RCAs/reports (design-audit, hang-RCA, audio-RCA,
FINAL-REPORT, run-001/run-002/baseline reports, CORE-01/02, conformance, timeline-today, ui-map, play-plan, A4-*);
`Docs/Part-03/plan.md`, `Docs/Part-04/*`, `Docs/Part-05/*` (multi-part plans — classify per part: landed / abandoned / still-open);
`Docs/RecordlyBackend/01A–06A-plan.md` (micro-plans; extract still-open invariants into `Docs/Decisions.md` or `todo.md`, then delete the set — do not leave six partial plans masquerading as current truth);
`Docs/CORE-RECOVERY-2026-11-28.md`, `Docs/Lanes.md` (17 lines — merge or delete), `Docs/AUDIO-PIPELINE.md` (63 — verify vs current `LumenAudio`/`DeepFilterNet` code),
`.proof/bluesync-*` and `.proof/studio-refinement-*` tracked state files (superseded by current `.proof/requirements.md` discipline),
`Resources/Sounds/LICENSES.md` (182 lines — KEEP only if every bundled sound still maps to a licence entry; coordinate with `plan.md` §9 sound rebuild, which will replace the sound set),
`Tools/README.md` (74 — verify tool existence), `web/README.md`, root `todo.md` (187 — rewrite, §4.2), `readme.md` (73 — rewrite, §4.3).

#### 3.2 Code inventory — dead/duplicated/suspect, evidence before verdict

For each candidate: path | reachability evidence (`grep` callers, target membership in `Package.swift`) |
verdict (DELETE / FIX / KEEP-WITH-JUSTIFICATION) | smallest safe action.
Methods: `grep -rn` for symbol references across Sources/App/Tests/Tools; `git log --follow` for last-touch;
check `Package.swift` target paths; check bundle-copy scripts (`Tools/make-app.sh`, `Makefile`) for asset reachability.
Candidates from §2 are starting points only — the inventory must also sweep for: unreachable files in target
directories, unreferenced enum cases/assets, duplicate implementations of the same concept (search by
concept keywords, e.g. filler, transcript, layout, cursor), debug/harness code shipped in release targets
(verify `DebugHarness`, `SyncHarness`, `PerformanceHarness`, `LumenRecordDemo`, `LumenSeed` roles —
keep only if a shipped/released tool actually consumes them), and files referenced only by stale docs.

#### 3.3 Asset inventory

`du -sh` every tracked asset tree; for each: size | consumed-by (bundle script / code loader) | licence/provenance |
disposition (KEEP / COMPRESS / DEDUPE / EXTERNALISE-decision / DELETE).
Known trees: `App/public/assets/music` (~97 MB), `App/public/assets/wallpapers` (~70 MB),
`App/public/assets/typing` (~5.1 MB), `App/public/assets/cursor-clicks`, `Resources/TypingPacks` (~4.4 MB),
`Resources/Sounds` (~916 KB), `Resources/Cursors` (retired PNGs), `Vendor/moonshine` (~38 MB dylib),
`Sources/LumenAudio/Resources/DeepFilterNet` (~27.9 MB), `readme-assets/` (verify every referenced SVG/PNG still used by `readme.md`).

#### 3.4 Claim-audit seed list

Every feature/performance/licence claim in `readme.md`, `CORE-FEATURES.MD`, `Docs/validation.md`, `todo.md`
becomes a checklist row: claim | code evidence (file:line) | TRUE / FALSE / UNPROVEN.
FALSE → doc corrected or claim deleted in Phase B. UNPROVEN → downgraded to honest "not yet verified"
wording or deleted; never upgraded by wishful editing. §2 lists the known rows; find the rest.

**Phase A gate:** inventory table complete, totals measured, disposition for every file/asset/candidate.
Present it to the user (in chat + `.proof/cleanup-inventory.md`). Proceed to Phase B only on explicit go.

---

### 4. Phase B — Markdown purge and truth rewrite

Order matters: extract surviving truth first, delete second, rewrite last. Never delete a doc
whose still-true content has no surviving home.

4.1 **Extract:** Move still-valid invariants/decisions from every MERGE-INTO/ARCHIVE-DELETE source into
their surviving homes (`Docs/Decisions.md` for decisions, `todo.md` §4.2 for open work, `readme.md` §4.3
for product truth). Diff-review each extraction; a merge that silently drops a load-bearing constraint is a failure.

4.2 **`todo.md` rewrite (single source of open work):** keep only items verified open at HEAD.
Delete completed items (git log is the record), delete items describing deleted features,
delete duplicates of inventory gate items now tracked here. Every surviving item gets:
evidence link (file:line or test name), owner-track if it belongs to `plan.md`, and the verify command that will prove it done.

4.3 **`readme.md` + `CORE-FEATURES.MD` truth rewrite:** rewrite claims from code, not from old docs.
For each §3.4 row marked FALSE: either the feature gets implemented by `plan.md` work (then the doc
waits for that PR — do not pre-claim it) or the claim is deleted now. Fix the `DESIGN.md` broken link
(create the file only if `plan.md` design track owns it; otherwise remove the link).
Unbuilt capabilities (device capture, Whisper/Apple speech, separate blur controls, Podcast mode, Unsplash)
appear **nowhere** as present-tense features. Performance language must match measured reality or be removed;
"extremely light" and similar unmeasured superlatives are deleted unless §9 measurements earn them back.

4.4 **Link integrity:** after deletions, grep the whole repo for every deleted path/filename;
fix or remove every reference (docs, code comments, scripts, `Makefile`, CI). Zero broken links is a gate (§9).

4.5 **One doc per concern law:** agent platform = exactly one surviving doc; audio pipeline = exactly one;
verification process = exactly one short doc (dated reports deleted, process kept). If two docs describe
the same subsystem, that is a Phase B failure regardless of freshness.

---

### 5. Phase C — Dead-code and debris purge (per module, smallest safe batches)

Execute only inventory-verdicted items, module by module (`LumenCore` → `LumenProject` → `LumenDirector` →
`LumenCapture` → `LumenAnalysis` → `LumenAudio` → `LumenSpeech` → `LumenRender` → `LumenExport` →
`LumenControl` → `LumenUI` → executables). For each batch: delete → update references → build-gate test (§9) → commit (6–12 words) → next batch. Never batch two modules' deletions into one commit.

5.1 **Unreachable/experimental code:** delete files with zero production references and no shipped-tool
consumer (prime suspect: `SparseTimeMapIndex.swift` — if the dense `TimeMap` stays, the sparse file goes;
wiring it up is `plan.md` §11 territory, not a cleanup improvisation). Delete means delete; no commenting-out, no `if false` graveyards.

5.2 **Triplicated logic:** filler-word/transcript logic exists in three places (§2). Collapse to exactly one
implementation in its owning module; other sites call it. Behaviour-preservation is proven by the existing
tests for filler removal — if coverage is missing, write the characterisation test *first* (test-writing needs no build slot).

5.3 **Dead assets-in-code & hardcoded paths:** trim `CursorPack` to skins that actually ship (full cursor
replacement is `plan.md` §11 — cleanup only removes entries/skins/assets proven unrendered);
delete retired cursor PNGs proven unshipped; fix-or-delete `LumenSeed`'s hardcoded workspace path
(fix = relative/configured path with a real consumer; delete = if no consumer exists).

5.4 **`try?` / `@unchecked Sendable` / force-unwrap triage:** cleanup does **not** mass-rewrite these —
it inventories every site (349 / 84 / ~66 at writing time) and classifies:
(a) *user-visible silent swallow* → ticket it in `todo.md` for `plan.md` §10 no-fallback enforcement, delete only if the enclosing code is itself dead;
(b) *provably-safe idiom* (e.g. best-effort cache, optional UI polish) → KEEP-WITH-JUSTIFICATION comment added;
(c) *dead enclosing code* → deleted with §5.1.
Output is a classified list with counts before/after. Claiming a number without the list is forbidden.

5.5 **God-file rule:** do not split `EditorModel.swift`/`Renderer.swift`/`Mixer.swift`/`Models.swift`/`Input.swift`
for elegance. Split only where a deletion or a `plan.md` rebuild already requires surgery, and then only
along existing seams. Vanity refactors are junk generation, not junk removal.

5.6 **Placeholder/fake-success debris:** shipped placeholder UI, fake default content presented as real,
"coming soon" surfaces, compatibility shims for retired formats with no surviving readers — inventory and
delete (or ticket to `plan.md` §10 where replacement behaviour is designed). Legitimate explicit defaults
(user-selectable settings with named values) are not placeholders and survive.

---

### 6. Phase D — Repo asset diet (cleanup-owned slice only)

Goal: tracked payload visibly smaller, zero features lost. `plan.md` §12 owns the <100 MB `.app` gate;
this phase owns repo-side hygiene so that gate becomes reachable:

6.1 Deduplicate: same bytes in two trees (sounds, wallpapers, cursor PNGs, fonts) → one canonical copy + references updated. Verify with hashes (`shasum`), update `Resources/Sounds/manifest.json`-style manifests and CI hash checks accordingly.

6.2 Stale generated/binary files in git (old previews, demo exports, duplicate icons at multiple sizes with no consumer): DELETE per inventory verdict. Never rewrite git history (no filter-branch/filter-repo, no force push) — history shrink needs explicit user order; log it as an option in the inventory instead.

6.3 Compression/externalisation *decisions* are recorded in the inventory (which trees, target sizes, licence constraints) and executed under `plan.md` §12 where the app-bundle consequences are measured. Cleanup executes only lossless/no-behaviour-change steps (dedupe, dead-file deletion, format conversion with pixel/audio identity checks where applicable).

6.4 Every deleted asset: grep loaders, bundle scripts, manifests, docs; update all of them in the same commit. A deleted asset still referenced anywhere is a failed batch.

---

### 7. Phase E — Evidence refresh

7.1 The stale green-CI claim (137 commits behind at writing time) is void. `Docs/Verification/*` dated
evidence is deleted in Phase B; the *process* for fresh evidence is §9 of this prompt. No doc may cite a
test count, benchmark, or CI run that is not from the final HEAD of this operation.

7.2 `Docs/validation.md`-style status claims are either re-verified line-by-line against HEAD in Phase B
or deleted. "WIRED"/"PASS" stamps without a same-HEAD command+output are deleted on sight.

---

### 8. Sub-agent orchestration for this cleanup (if the user authorises sub-agents)

- **No worktrees. One checkout. One branch.** Storage law (§0.4) outranks parallelism convenience.
- Max concurrent sub-agents: **5** for cleanup (inventory/read work parallelises safely; deletion does not).
- **Serialised file ownership:** you assign each sub-agent a disjoint file set *in writing* before launch.
  Two agents never edit the same file. Shared files (`readme.md`, `CORE-FEATURES.MD`, `todo.md`,
  `Docs/Decisions.md`, `Package.swift`) are orchestrator-only edits.
- **Build law applies to sub-agents absolutely:** sub-agents run **zero** build commands (§0.5).
  Their verification toolkit is `grep`/`rg`, `wc`, `du`, `git log`, Python scripts, and test-drafting.
  Any sub-agent report claiming "tests pass" without an orchestrator-run build gate behind it is rejected.
- Suggested tracks: (1) markdown inventory + claim audit, (2) code reachability/dead-code audit,
  (3) asset inventory + dedupe analysis, (4) `try?`/Sendable/fallback census, (5) independent reviewer
  (fresh context, re-runs the §9 checklist, edits nothing except `.proof/review.md`).
- Sub-agent reports must cite file:line evidence. "Looks dead" is not evidence; zero-reference grep output is.
- You cross-examine every sub-agent verdict against the repo yourself before acting on it.
  Sub-agents propose; the orchestrator (and, at gates, the user) disposes.

---

### 9. Verification gates (orchestrator-run, build-slot rules in §0.5)

Run in order; each gate is a named build slot announced in `.proof/progress.md` with all other work paused:

G1. **Doc/link gate (no build):** link checker over all surviving `.md` (every relative link resolves);
grep for every deleted path returns zero hits outside `.git` and this prompt file; claim-audit table (§3.4)
shows zero FALSE/UNPROVEN rows remaining in surviving docs.
G2. **Census gate (no build):** `wc -l` markdown total reported before/after; dead-code inventory shows zero
remaining DELETE-verdict items; asset `du` before/after table; `try?`/Sendable census re-run with classified list.
G3. **Build+test gate (build slot):** full existing suite at final HEAD via the repo's own commands
(`make test` lane as defined in `Makefile`, then `make verify` only if the user authorised builds).
Record exact command, duration, pass/fail counts. Any failure: fix root cause or revert that batch;
never weaken/delete a test to pass; never claim green from a partial lane.
G4. **Completion audit (rules.yaml, two consecutive clean passes):** re-read the user's original execution
order + `.proof/requirements.md`; PASS/FAIL per requirement with evidence; fix-and-rerun on any FAIL/UNVERIFIED.
Then independent review (§8 track 5) before DONE. If independent review is impossible, report
`DONE-SELF-GRADED` and say so first — never silently self-grade.

---

### 10. Acceptance checklist (definition of done — every box evidenced)

- [ ] Inventory (§3) existed before the first deletion and every deletion traces to a row in it.
- [ ] Markdown count/lines reduced; every survivor verified true at HEAD; broken links = 0.
- [ ] `readme.md`/`CORE-FEATURES.MD` contain zero FALSE claims (device capture, Whisper/Apple, blur controls, Podcast, Unsplash rows resolved one way or the other, in writing).
- [ ] Zero unreachable source files; triplicated filler logic = 1 implementation; hardcoded dev-machine paths = 0 in shipped targets.
- [ ] Retired/unrendered assets deleted; duplicates merged; tracked-size before/after measured and reported.
- [ ] `try?`/`@unchecked Sendable` census classified site-by-site; no silent-swallow site deleted *or* kept without a classification.
- [ ] Fresh full-suite evidence at final HEAD (command + counts + duration), or an honest BLOCKED naming the exact missing permission/build authorisation.
- [ ] Two clean completion-audit passes + independent review (or explicit DONE-SELF-GRADED).
- [ ] PR(s) open against `main` with: summary, inventory link, test evidence, "what to check" (5 lines);
      deletion PRs left OPEN for the user — merging them is the user's act, not yours.
- [ ] `.proof/progress.md` tells the whole story: did / result / next, one line per turn, including abandoned approaches.

---

### 11. Forbidden actions (any one = operation failure, stop and report)

Committing/pushing to `main` · force push / reset / restore / rebase of pushed branches · worktrees ·
parallel builds or sub-agent builds · `git add .` into a dirty tree · deleting uninventoried files ·
deleting/weakening tests to go green · editing tests to match broken code · keeping "just in case" files ·
creating archive folders · pre-claiming `plan.md` features in docs · smoke-test evidence ·
GUI launches that steal focus (headless rules in `rules.yaml` govern all testing) ·
touching untracked user files (`custom-cursor.html`, `git.yaml`) · running anything in this prompt
without the user's explicit execution order.

---

### 12. Reporting

During execution: `.proof/progress.md`, one line per turn (did / result / next).
At phase gates: short chat report — inventory tables, gate evidence, exact next decision needed.
At completion: the `rules.yaml` final-report format exactly
(`STATUS: DONE | DONE-SELF-GRADED | BLOCKED`, not-done first, requirements with evidence,
tested-how, changed files, assumptions). VALUABLE truth over comforting summary: a truthful
"these 40 files could not be proven dead, here is why" beats a fake "junk eliminated."

---

### Appendix A — Inventory table skeleton (copy into `.proof/cleanup-inventory.md`)

| Path | Lines/size | Last touched | Referenced by | Claim verdict | Disposition | Evidence (file:line / grep) |
|---|---|---|---|---|---|---|
| `Docs/LEGACY-BUILD-PLAN.md` | 1643 | … | … | … | MERGE-INTO/DELETE (verify) | … |

### Appendix B — Decision-log entry skeleton (one per contested item)

```
Item: <path/symbol>
Verdict: DELETE | FIX | KEEP-WITH-JUSTIFICATION
Evidence: <grep counts, callers, git log, bundle-script lines>
Risk if wrong: <what breaks, how §9 gates catch it>
Approved by: user (chat, date) | orchestrator evidence <link>
```

### Appendix C — Pre-flight checklist (run before Phase B, no deletions yet)

- [ ] `rules.yaml`, `git.yaml`, `AGENTS.md` read in full; conflicts logged.
- [ ] On fresh `agent/<id>/lumen-junk-elimination` branch from pulled `main`; tree state recorded (untracked files listed, untouched).
- [ ] `df -h` recorded; no-worktree law acknowledged.
- [ ] Phase A inventory complete and presented; user go received.
- [ ] Build calendar: gates G3 slots announced-empty until their phase; all sub-agents briefed on §0.5 verbatim.

*End of prompt. Execute nothing from this file until the user says so.*
