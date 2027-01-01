# AGENTS.en.md — English quickstart (the agent-facing contract)

The project's documents are in Chinese; this file is the **English contract** an outside agent
needs to drive the project without reading them. Authoritative details live in `AGENTS.md`
(constraints) and `design.md` (everything, with measured numbers).

**What this is**: a game project built *for* AI agents — the fork of Godot 4.8 with **LuaJIT
embedded as the engine scripting language** (GDScript retired). An agent writes the game in pure
Lua, plays it through the real engine, looks at the result as numbers (SSIM / pHash / ROI), and
tests the whole loop itself. Every capability is **one command → one JSON line → a fixed exit
code**, so it can run unattended.

## The one contract

| | |
|---|---|
| engine binary | `~/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64` (`$ISO_GODOT` overrides) |
| game project dir | `godot/` (the fork's project; `godot/main.lua` is the projection layer) |
| truth layer | `sim/game/*.lua` — pure Lua, deterministic, engine-free (millisecond-level) |
| artifacts | `out/run_<run_id>/` (only the last 10 runs are kept) |
| rule | **no rule in the projection layer**; the engine renders, the Lua sim decides |

## Exit codes (`failed_gate` ← fixed mapping, do not invent new ones)

| `failed_gate` | exit | who is to blame |
|---|---|---|
| `null` | 0 | all green |
| `sim` | 10 | gameplay logic wrong → fix `sim/game/` |
| `replay` | 11 | nondeterminism (random / float / iteration order) |
| `align` | 12 | tick mismatch between sim and projection |
| `state` | 13 | state invariant broken → read `state.json` |
| `frame` | 14 | frames missing / event window wrong |
| `motion` | 15 | picture frozen or teleporting |
| `log` | 16 | an error was swallowed → read `log_tail` |
| `api` | 17 | unknown engine API / unknown `--agent-op` |
| `visual` | 18 | picture tolerance exceeded (SSIM / pHash / ROI) |
| `timeout` | 124 | hard timeout |
| `crash` | 134 / 139 | engine/FFI level crash |

## Engine-side agent surface (`--agent-op`)

```
godot --headless --path godot --agent-op about          # one JSON line describing the agent surface
godot --path godot --agent-op shot  --agent-script "wait:20" --agent-out DIR   # one png + trace/plan
godot --path godot --agent-op play  --agent-script S --agent-out DIR           # project a run
godot --path godot --agent-op movie --agent-script S --agent-out DIR           # frame*.png sequence
godot --headless --path godot --agent-op sim    --agent-script S               # L0 sim in-process
godot --headless --path godot --agent-op diff --agent-a A.png --agent-b B.png  # PIXDIFF line
godot --headless --path godot --agent-op thumbs --agent-out MOVIEDIR          # thumbnail grid (headless ok)
godot --path godot --agent-op caps            # 27 engine probes (needs a real DISPLAY: 25/0/2)
godot --path godot --agent-gate "<script>" --agent-name demo2 --agent-out DIR  # 8-layer gate
```
- `shot` / `play` / `movie` need a renderer. **No `DISPLAY` is fine**: the fork re-execs itself
  under `xvfb-run -a` automatically. `--headless` is a dummy renderer → no pixels, never expects any.
- Unknown `--agent-op` → `AGENT_FAIL {"gate":"api","exit_code":17,…}` + exit 17 (never a silent 0).
- Other flags: `--agent-deterministic` (pin vsync/fps), `--agent-seed`, `--agent-probe <path>`,
  `--agent-timeline <path>`, `--agent-state <path>`, `--agent-replay <trace>`,
  `--agent-range a:b`, `--agent-loop`, `--agent-script S`, `--agent-out DIR`.
- Lua side (`gs.*` in the bridge): `agent_script`, `agent_replay`, `agent_fail`, `agent_exit_code`,
  `json_parse`, `json_stringify`, `bulk.{set_vec2,set_num,set_shader}`.

## Commands you will actually type

```bash
luajit sim/run.lua --script "right:60;pick;wait:60;ult" --json --replay   # L0, ms
luajit sim/run.lua --script S --text [--text-every 60]                    # world as ASCII
luajit sim/run.lua --script S --snap-out P    /  --script S --from-snap P # snapshot / branch
luajit tests/gate.lua --script S --name demo2                             # 8-layer gate (the main gate)
luajit tests/selftest.lua        # the gate's own self-test: 7 bad fixtures must fail in the expected layer
luajit tests/all.lua [--fast]     # ONE command: lint + lint --selftest + portable + snapshot (+selftest, gate)
luajit tests/lint.lua [--selftest]   # determinism lint of the truth layer (random/time/libm/pairs)
luajit tests/snapshot.lua        # snapshot/restore: per-tick sim_hash equality after restore
luajit tests/portable.lua        # sim_hash portability: JIT vs -joff vs -O0, no libm drift sources,
                                 #   and real cross-arch (aarch64 under qemu vs x86_64) when available
luajit tests/play.lua S out/dir  # project a run to state.json + shots
luajit tests/movie.lua S out/dir # per-frame movie + thumbs.png grid
luajit tests/caps.lua [--json]   # 27 engine capability probes (needs a real DISPLAY)
luajit tests/live.lua out/live   # interactive mode end-to-end (external process drives a real round)
luajit tests/asset.lua gen --name N --prompt "…" --ref P.png --res 1K --out ABSDIR
luajit tests/slice.lua --check godot/assets/<dir>   # sprite-sheet asset gate
luajit tests/editor.lua "open:res://main.tscn;tree;save:res://out.tscn"
```
Script vocabulary: `right:N` / `wait:N` / `goto:X,Y` / `pick` / `ult` / `whirl` / `state:P` /
`shot:P` / `quit`.

## Determinism rules (static, checked by `tests/lint.lua`)

- truth layer (`sim/game/`) must not use `math.random*`, `os.time|clock|date`, or libm-rich
  functions (`sin/cos/exp/log/pow/…` — they differ by 1 ulp across platforms).
  `+ - * /` and `math.sqrt` are IEEE correctly-rounded and safe.
  Verified for real: the same script gives a byte-identical `sim_hash` on x86_64 and on aarch64
  (cross-compiled LuaJIT under `qemu-aarch64-static`), and across JIT / interpreter / `-O0`.
- `pairs()` iteration order is not guaranteed → sort, or use `ipairs`.
- Per-line exemption: `-- lint:allow <rule>` (with a reason in the comment).
- Any optimization must keep `sim_hash` and the picture byte-identical: `gate --name demo2` →
  `ok=true ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`.

## Where to look next

- `AGENTS.md` §0 铁律 (rules), §2 projection-layer performance constraints, §8 the fully automated
  dev → test → UI-verification loop, §9 asset pipeline.
- `design.md` — the master document; §12 is the running log of what was measured and why.
- `GODOT_ARCH.md` — how to query the engine source with the `lens` tool instead of grepping.
- `~/iso_gen/godot/patches/*.patch` — the fork's own diffs against upstream Godot 4.8.
