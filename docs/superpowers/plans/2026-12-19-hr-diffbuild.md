# `hr diffbuild`: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Where this runs:** the **Decompilation** repo (`tools/hr/`, `tools/tests/`, `docs/`), on a new branch cut from `main`. This plan lives in the Patch repo only because it was written there; copy it into the Decompilation repo's `docs/superpowers/plans/` as its first commit.

**Goal:** `hr diffbuild` explains every byte of a built module against the original and exits 1 when any range is unexplained, so a batch no longer needs a play-through to show the relink is faithful.

**Architecture:** The built module's layout is not the original's (sections move and resize, matched functions are cut out and their C objects appended, the runtime is replaced by LIBCMT members). So the tool walks the **built** image: the linker's `.map` gives every symbol's built VA and its object or library; `result.json`'s placements and `match.json` say where each original chunk, C function and C global came from; each built region is compared with its original bytes through the existing relocation normalisation in `roundtrip.py`. What no region owns must be fill, a linker-made section compared by content, or the header.

**Tech Stack:** Python 3.12, `pefile`, pytest (`tools/tests/`), the existing `hr` modules `pe`, `roundtrip`, `link`, `delink`, `match`, `runtime`, `symbols`.

**Spec:** `docs/superpowers/specs/2026-12-19-workflow-improvements-design.md`, item 2 (in the Patch repo).

## Global Constraints

- Lines at most 100 columns in C and headers; docs rows may be longer; commit messages as `feat(hr): ...`.
- No game files, compiler files or disassembly committed; tests that need the game or a toolchain use the `game` / `toolchain` markers and skip without them. Everything else uses `tmp_path` and fake images.
- The classification is a closed list. A new kind of difference found on a real build gets a **named kind with evidence in `docs/notes/diffbuild.md`**, never a blanket allow.
- It reads `build/<MOD>/out{sfx}/<file>`, its `.map`, and `delink{sfx}/result.json`, not `build/game/<file>` (which may be shifted or modded). `sfx` is `""` or `-shift<N>`.
- It builds nothing; it needs the last `hr build` (or `hr build --shift N`) to have run.
- Red/green TDD for every task. `hr check` stays green; docs/tools.md is updated in the same commit as the command.
- The Decompilation repo's own rules apply (`README.md`: hooks, guard, `hr lint`).

## Review Focus

- A built byte changed by hand in a copy of `out/GAMEF.DLL` is reported as unexplained, with its section, VA and the object it falls in, and the exit code is 1 (Task 5).
- A C function whose bytes differ from the original beyond relocation fields is unexplained, not "relinked" (Task 3).
- Fill between regions (`0xCC` in `.text`, `0x00` in data) is explained only while it is the linker's alignment fill: a non-fill byte in a gap is unexplained (Task 4).
- `--shift 16` output explains the same ranges as the unshifted one, with the shift applied (Task 5).
- A `// GLOBAL:` global's old range in the data blob differs only by the zeroed dead pointers, and its live copy matches the original initial bytes (Task 3).
- A modded build's extra C objects (`Dlg_dprintf`) are explained only with `--modded`; without the flag they are unexplained (Task 4).
- A missing `.map`, `result.json` or `match.json` ends with a message naming the command that makes it, exit code 2, not a traceback (Task 5).

---

### Task 1: The linker map with its objects

**Risk: low.**

**Files:**
- Create: `tools/hr/diffbuild.py` (starts here), `tools/tests/test_diffbuild.py`

**Interfaces:**
- Produces:
  - `@dataclass(frozen=True) MapEntry`: `section: int`, `offset: int`, `name: str`, `va: int`, `flags: str` (the `f` / `i` column, may be empty), `origin: str` (the object file, or `LIB:member` for a library member).
  - `read_map_entries(path: Path) -> list[MapEntry]`: every public in the `.map`, in file order. Same syntax `link.read_map` (`link.py:350`) reads, plus the origin column. A line it cannot parse is skipped only when it is a header or blank; any other unparsed line inside the publics table raises `ValueError` with the line number.
  - `read_map_sections(path: Path) -> list[tuple[int, int, int, str]]`: `(index, start_offset, length, name)` from the map's section table.

- [ ] **Step 1: Write the failing tests** in `test_diffbuild.py` using a short map text from a string (copy a few real lines' shapes: `0001:000003e2  _name  004013e2 f  obj` and `... f LIBCMT:strtok.obj`): a plain entry, a library entry (`origin == "LIBCMT:strtok.obj"`), a data entry without the `f`, a header line skipped, an unparseable table line raising `ValueError` that names its line number, and `read_map_sections` on a two-section table.
- [ ] **Step 2: Run `python -m pytest tools/tests/test_diffbuild.py -q`; expect FAIL** (module missing).
- [ ] **Step 3: Implement both readers** in `tools/hr/diffbuild.py`.
- [ ] **Step 4: Run the tests; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): diffbuild reads the linker map with its objects`.

---

### Task 2: What each built range is: the region model

**Risk: high** (this is the tool's core idea).

**Files:**
- Modify: `tools/hr/diffbuild.py`, `tools/tests/test_diffbuild.py`

**Interfaces:**
- Consumes: Task 1; `delink.load_result(path) -> DelinkResult` (`result.placements`: name and original range of each kept chunk), `match.linked(path)` and `match.linked_globals(path)` (frozensets of VAs), `runtime.load_runtime_txt(path)`, `SymbolTable.load(path)`.
- Produces:
  - `Kind` (a `str` enum): `ORIGINAL_CHUNK`, `C_FUNCTION`, `C_GLOBAL`, `RUNTIME`, `DEAD_BLOB`, `MODDED_C`, `LINKER_MADE`, `FILL`, `HEADER`.
  - `@dataclass(frozen=True) Region`: `kind: Kind`, `built_va: int`, `size: int`, `orig_va: int | None`, `name: str`.
  - `build_regions(entries: list[MapEntry], sections, result, linked: frozenset[int], linked_globals: frozenset[int], runtime: dict[int, tuple[str, str]], symbols, *, modded_names: frozenset[str] = frozenset()) -> list[Region]`: one region per placement (`ORIGINAL_CHUNK`, original VA from the placement), per linked function and global (`C_FUNCTION` / `C_GLOBAL`, built VA looked up by name in `entries`, size from `symbols`), per library member in `RUNTIME` (size from the next entry's VA, or the section end), the dead copy of each split global's old range as `DEAD_BLOB`, and the names in `modded_names` as `MODDED_C`. Regions are sorted by `built_va`; two regions that overlap raise `ValueError` naming both.
  - `gaps(regions, sections) -> list[tuple[int, int]]`: the built ranges inside `.text/.data/.rdata` that no region owns, for Task 4.

- [ ] **Step 1: Write the failing tests** with small hand-built inputs: a function chunk and a C function and a library member in `.text` give three regions in order; two overlapping placements raise `ValueError`; a split global yields one `C_GLOBAL` and one `DEAD_BLOB`; `gaps` returns the 4-byte hole between two regions and nothing for adjacent ones; a name in `modded_names` becomes `MODDED_C`.
- [ ] **Step 2: Run them; expect FAIL.**
- [ ] **Step 3: Implement `Kind`, `Region`, `build_regions`, `gaps`.** Look names up as the map spells them (leading underscore for C symbols, `_FUN_<va>` for hr's functions; read `link.py` and `delink.py` for the exact spelling and write it as one helper `map_name(symbol_name) -> str` that the tests pin).
- [ ] **Step 4: Run the tests; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): diffbuild turns the map and placements into regions`.

---

### Task 3: Comparing regions with the original

**Risk: high.**

**Files:**
- Modify: `tools/hr/diffbuild.py`, `tools/tests/test_diffbuild.py`

**Interfaces:**
- Consumes: Task 2; `roundtrip.ShiftMap(objects, anchors, branches)` and `roundtrip._compare_mapped(original, rebuilt, osec, m, value_map)` (`roundtrip.py:132` and `:158`); `PeImage.load`, `PeImage.relocs`.
- Produces:
  - `@dataclass(frozen=True) Finding`: `kind: Kind`, `built_va: int`, `size: int`, `name: str`, `detail: str`.
  - `compare_regions(original: PeImage, built: PeImage, regions: list[Region], anchors) -> list[Finding]`: for `ORIGINAL_CHUNK`, `C_FUNCTION` and `C_GLOBAL` regions, builds a `ShiftMap` whose objects are `(orig_va, size, built_va)` of those regions and runs the mapped comparison; absolute relocation fields and rel32 branch targets compare through the map, as in `roundtrip`. A region whose bytes differ outside relocation fields yields a `Finding` with the first differing offset. `DEAD_BLOB` regions compare equal except at original relocation sites inside split globals (the zeroed dead pointers). `RUNTIME` and `MODDED_C` regions yield no finding here (counted, not compared).

- [ ] **Step 1: Write the failing tests** with `SimpleNamespace` images (the style of `tools/tests/test_roundtrip.py:6-44`): equal chunk at a new address; a chunk with one differing byte gives one `Finding` naming it; a pointer field equal after mapping is explained, equal-bytes-but-wrong-target is a `Finding`; a split global with zeroed dead pointers is explained, one with a non-zero stray byte is not.
- [ ] **Step 2: Run them; expect FAIL.**
- [ ] **Step 3: Implement `compare_regions`**, calling the existing mapped comparison; do not duplicate its relocation logic. If `_compare_mapped` cannot take regions of three kinds as is, make the smallest change in `roundtrip.py` that lets it (keep its tests green) and say so in the commit.
- [ ] **Step 4: Run `python -m pytest tools/tests/test_diffbuild.py tools/tests/test_roundtrip.py -q`; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): diffbuild compares each built region with its original`.

---

### Task 4: What no region owns, and the report

**Risk: low.**

**Files:**
- Modify: `tools/hr/diffbuild.py`, `tools/tests/test_diffbuild.py`

**Interfaces:**
- Consumes: Tasks 2 and 3; `roundtrip.compare(original, rebuilt)` for imports, exports, resources and relocation content.
- Produces:
  - `explain_gaps(built: PeImage, gaps_) -> list[Finding]`: a gap is explained when every byte is `0xCC` (code) or `0x00` (data); otherwise one `Finding` per run of other bytes.
  - `linker_made(original, built) -> list[Finding]`: the `roundtrip.compare` differences of kinds `imports`, `exports`, `resources`, `relocs`, `tls`, `entry` as `Finding(kind=LINKER_MADE, ...)`.
  - `@dataclass Report`: `module: str`, `counts: dict[Kind, int]` (regions per kind), `bytes: dict[Kind, int]`, `unexplained: list[Finding]`; `Report.ok -> bool` is `not unexplained`; `Report.render() -> str`: one line per kind (`ORIGINAL_CHUNK  1204 regions  310212 bytes`), then each unexplained finding as `unexplained <section> <va> <size> <object>: <detail>`, then `GAMEF: N unexplained` or `GAMEF: explained`.
  - `diff_module(mod: str, sfx: str, *, modded: bool) -> Report`: loads the files named in Global Constraints and runs Tasks 1 to 4.
  - `MODDED_NAMES: frozenset[str] = frozenset({"_Dlg_dprintf"})`: the map names of functions that exist only under `#ifdef HR_MODDED` (today only `src/MINDSYS/dlg.c:140`). `diff_module` passes it to `build_regions` as `modded_names` only when `modded` is true. `match.json` does not record the build profile, so the flag is the user's word. A test scans `src/**/*.c` for `HR_MODDED` and fails when the number of `#ifdef HR_MODDED` blocks differs from `len(MODDED_NAMES)`, so a new modded function cannot be forgotten.

- [ ] **Step 1: Write the failing tests**: a gap of `CC CC CC` is explained, a gap with `CC 41 CC` gives one finding at the `41`; `Report.render()` of a two-finding report; `Report.ok` false with one finding; `diff_module` on a fake tree under `tmp_path` (map, result, match.json, two tiny images) is `ok` for the unmodified tree and not for the tree with one tampered byte; with a name in the modded list and `modded=False` the region is a finding, with `modded=True` it is not.
- [ ] **Step 2: Run them; expect FAIL.** **Step 3: Implement.** **Step 4: Run; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): diffbuild's report and the gaps between regions`.

---

### Task 5: The command, `hr check`, and the docs

**Risk: low.**

**Files:**
- Modify: `tools/hr/cli.py` (`_cmd_diffbuild`, parser entry near `_cmd_roundtrip`, line ~2496, and `build_parser`, line ~2587), `tools/hr/check.py` (`steps()`, line 20), `docs/tools.md` (a row after `hr roundtrip`, line ~101; update `hr check`, line ~100, and the "How they fit together" list, step 4), `docs/smoke-test.md`, `README.md` (the `hr check` step)
- Create: `docs/notes/diffbuild.md`
- Test: `tools/tests/test_diffbuild.py`, `tools/tests/test_check.py` if it exists, else add the order assertion to `test_diffbuild.py`

**Interfaces:**
- Produces: `hr diffbuild [MOD...] [--shift N] [--modded]`. No modules means all three. Prints each `Report.render()`; exit 1 if any report is not `ok`, 2 when an input file is missing (message names the command that makes it: `hr build` or `hr build --shift N`). `check.steps()` gains `("diffbuild", ...)` immediately after `("build", ...)` and before the launch checks.

- [ ] **Step 1: Write the failing tests**: `main(["diffbuild", "GAMEF"])` on the fake tree from Task 4 returns 0 and prints `GAMEF: explained`; with a tampered byte returns 1 and prints `unexplained`; with the tree missing its `.map` returns 2 and the message contains `hr build`; `check.steps()` labels contain `diffbuild` right after `build`.
- [ ] **Step 2: Run them; expect FAIL.** **Step 3: Implement the command and the step**; write `docs/notes/diffbuild.md` (the region kinds and what each proves and does not prove; why a same-offset diff does not work; how to read a report). **Step 4: Run `python -m pytest -n auto`; expect PASS.**
- [ ] **Step 5: Commit** `feat(hr): hr diffbuild, in hr check after build`.

---

### Task 6: The first real run, and the kinds it finds

**Risk: high** (this is where the model meets the real files; expect surprises).

**Files:**
- Modify: `tools/hr/diffbuild.py`, `tools/tests/test_diffbuild.py`, `docs/notes/diffbuild.md`
- Test: a `@pytest.mark.game` + `@pytest.mark.toolchain` test `test_diffbuild_on_the_real_build` in `test_diffbuild.py`

**Interfaces:** none new.

- [ ] **Step 1: Write the game-marked tests.** For each of `WHSHR`, `GAMEF`, `MINDSYS`: `diff_module(mod, "", modded=False).ok` after an `hr build`; and a tamper test that copies the module's `out/` folder to `tmp_path`, flips one byte inside a matched C function, and expects `not ok` with that function named.
- [ ] **Step 2: Run `hr build`, then `hr diffbuild`** on the real tree. Expect unexplained ranges the first time. Triage each one with `hr disasm`, `hr data` and the map: decide whether it is (a) a bug in the model, fix it with a failing test first; (b) a real difference, report it to the owner before anything else; or (c) a new legitimate kind, add it to `Kind` with its rule, its test and a paragraph with evidence in `docs/notes/diffbuild.md`.
- [ ] **Step 3: Repeat until all three modules report `explained` unshifted, with `--shift 16`, and (for MINDSYS) with `--modded` after `hr build --modded`.**
- [ ] **Step 4: Record** in `docs/notes/diffbuild.md`: the counts per kind for each module, how long the command takes, and what the report says about why the rebuilt `GAMEF.DLL` is not byte-identical (the input to workflow item 5).
- [ ] **Step 5: Run `hr check`; expect green. Commit** `feat(hr): diffbuild explains the real build`.

---

### After the six tasks

Open the PR against `main`. Workflow item 1 (retire the per-batch smoke checklist) starts once `hr diffbuild` is merged and its first real report is clean; it is a docs change (`docs/smoke-test.md`, the batch plan template) and needs its own small plan.
