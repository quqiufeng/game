# design.md — AI agent 友好的游戏开发 / 测试 / UI 测试流程

> 目标：**AI 写游戏、AI 自己玩、AI 自己看画面、AI 自己改**。人只给想法与审美（taste）。
> 技术底座：**LuaJIT FFI + Lua**（逻辑层），Godot 4.8 官方二进制（渲染 / 输入 / 出帧）。
> 思路：**Sim / Render 分离 + 确定性 + 门禁**（不绑定任何具体引擎）。
> 本文所有「实测」结论均为本机（Linux + RTX 3080 + `DISPLAY=:0`）真跑过的，未验的标 `[待验]`。

---

## 0. 一句话

一条命令跑完「断言 → 回放 → 截图 → 看图 → 改」，**每次调用返回三元组**：
**结构化状态 JSON + 图片路径 + 日志尾**，退出码就是判据（0 绿 / 非 0 红 + 失败归因）。

---

## 1. 事实底座（先钉死，省得后面重复争）

> 分两类：**本机已验**（这台机器、这个版本上实测）· **跨项目前提**（设计依赖但换机器/版本要复核）。

### 1.1 本机已验（2026-12-31，Linux + RTX 3080）

| 事实 | 证据 |
|---|---|
| Godot 官方脚本只有 GDScript + C#；**不内置 Lua** | 官方文档；扩展走 GDExtension(C/C++/Rust) |
| 本机已装 **Godot 4.8-stable** 官方编辑器二进制 | `~/godot/Godot_v4.8-stable_linux.x86_64`（138MB，`--version` → `4.8.stable.official.6b1d9928d`） |
| **引擎源码就在盘上（与二进制同版本 4.8-stable）**，查 C++ 实现/自编直接用 | `~/iso_gen/godot/godot-4.8-stable`（432M，官方 tarball 解压，无 `.git`；`version.py` = 4.8/0/stable，`SConstruct`+`core/`+`scene/`+`servers/`+`modules/`+`platform/` 齐备）。换个版本 = 下 `https://github.com/godotengine/godot/releases/download/4.8-stable/godot-4.8-stable.tar.xz`（56,962,816 字节）解到同目录。**盘上只留 4.8**：老的 4.7.2 源码树和它编的 `libgodot-4.7.2-stable.so` 都已删（用户要求），route A/C 要用 libgodot 得从这份 4.8 源码自己编 |
| `godot3` **没装过**（apt 里只是候选 3.5.2） | `dpkg -l \| grep godot` 无输出 |
| headless 断言可用 | `--headless --path . --script res://tests/assert.gd`（`extends SceneTree`，`quit(0/1)`）→ rc=0 + `ASSERT PASS` |
| 输入注入 + 视口截图可用 | 真显示模式跑 `--fixed-fps 60`，`Input.action_press("ui_right")` + `await RenderingServer.frame_post_draw` + `get_viewport().get_texture().get_image().save_png()` → 640×360 PNG |
| 逐帧导出可用，但 **`--write-movie` 配 `--headless` 必崩** | 崩因 `texture_2d_get: Parameter "t" is null`（dummy 渲染器拿不到像素），signal 11；去掉 `--headless` 正常出 `f00000000.png`… |
| LuaJIT FFI 直驱 libgodot.so 也能跑 | 60 帧约 5s 出图；宿主是 luajit（旁边同名 `luajit.pck` 是模板构建硬约束） |
| 逻辑层「纯 Lua」= 引擎无关，**仍由 LuaJIT 跑** | Sim 层无 `love.*` / `godot.*` 调用；`luajit run.lua` 直接跑 |
| `dlsym` 取 C++ mangled 符号是坑 | 如 `_ZN13GodotInstance5startEv`；C++ ABI mangling 随版本/编译选项变，静默错配比链接报错更危险 |
| Godot 官方命令已覆盖 agent 需要的全部原语 | `--headless --script` / `--import --quit` / `--quit-after N` / `--fixed-fps N` / `--write-movie` / `Input.parse_input_event` |

---

## 2. 选型决策（四条路线，评审后定 D + A 备用）

| | 路线 | ABI 稳定 | 崩溃隔离 | 升级成本 | 调试 | 编辑器/导出 |
|---|---|---|---|---|---|---|
| **A** | godot-cpp 写**薄 GDExtension**，暴露极小 C ABI，LuaJIT FFI 调 | 高（只固定自己的 C ABI） | 弱（同进程） | 中 | 中 | 支持 |
| **B** | `gilzoide/lua-gdextension`（4.5+，有 LuaJIT 变体） | 中低（第三方黑盒） | 最弱（插件态，可崩编辑器） | 高（等上游跟 4.8） | 中高 | 支持 |
| **C** | luajit 当宿主 + FFI 直驱 `libgodot.so`（无编辑器、无 GDScript） | **低** | 中 | 高（每次核对符号/编译参数） | 高（无面板） | **不支持** |
| **D** | **纯 Lua Sim 跑断言/回放 + Godot 4.8 官方二进制做渲染/抽检** | **最高**（Sim 与引擎解耦） | **最强**（Sim 独立子进程） | **最低**（Sim 零升级成本） | **最低** | **完全支持** |

**决策：以 D 为主，A 作为「玩法必须强耦合 Godot 节点/物理」时的退路；C 只保留为探针（不再投入改造）；B 不做主力。**
理由：
- D 下「改代码 → 断言」是**毫秒级**（纯 Lua），只有要看画面才起 Godot（单次约 2–5s）——AI 的内环最短，花钱最少；
- Godot 侧只写**标准 GDScript 薄渲染/回放层**，升级 4.9/5.x 不需要重编任何绑定；
- 崩溃隔离天然成立：断言跑在 luajit 子进程，渲染跑在 godot 子进程，谁崩都不会带崩 agent 宿主；
- 反着改会踩的坑：把主逻辑塞进 C/GDExtension 桥（每次改逻辑都要重编）、或把主力押在 B（第三方 ScriptLanguageExtension 的编辑器属性导出/信号/热重载最易炸）、或继续 C（无编辑器、无导出模板、符号每版要跟）。

---

## 3. 架构（分层）

```
                      ┌──────────────────────────────────────────────┐
  L5  agent 工具面     │  iso_game { sim | play | shot | movie | diff }│  一次调用 = 三元组
                      └───────────────┬──────────────────────────────┘
                                      │ 同一份输入脚本（session 契约）
        ┌─────────────────────────────┴─────────────────────────────┐
        │  L4 门禁层  luajit tests/gate.lua（退出码+failed_gate 归因） │
        └───────┬─────────────────────────────────────┬─────────────┘
                │                                     │
   ┌────────────┴───────────┐          ┌──────────────┴──────────────┐
   │ L0 Sim（纯 Lua，确定性） │          │ L2 渲染适配器（Godot 4.8）    │
   │ sim/game/*.lua          │  state   │ res://main.tscn + main.gd    │
   │ 无 love.*/godot.*       │ ───────▶ │ 只画、只听输入、只落盘        │
   └─────────────────────────┘  JSON    └─────────────────────────────┘
        ▲                                     ▲
        │ luajit（headless，毫秒）             │ godot --fixed-fps 60 / --write-movie
   ┌────┴─────────────────────────────────────┴─────────────────────┐
   │ L1 会话契约：输入脚本词表 + state.json schema + 退出码字典      │
   └───────────────────────────────────────────────────────────────┘
```

**关键：L0 是唯一真相，L2 是它的「显示器」。** 同一份输入脚本喂给两边，两边都必须给出可比的 state（字段对齐）。

---

## 4. 接口契约

### 4.1 输入脚本（会话词表）

一串、`;` 分隔，两边同一套词：

```
right:30        按住右 30 帧（等价 --fixed-fps 下的 30 个逻辑 tick）
left:N / up:N / down:N
pick            选中最近物件
goto:X,Y        自动走到地面点
ult / whirl     技能（渲染侧复用对应的技能触发函数）
wait:N          空推 N 帧
state:/abs/s.json   在此刻落状态
shot:/abs/a.png     在此刻截图（渲染侧才有；headless 忽略）
quit            结束（返回 0）
```

**纪律：全部绑定逻辑 tick（`--fixed-fps 60`），不绑真实时间/渲染帧号**——hitstop、输入缓冲、边界滑移会让按帧硬塞的脚本漂移。headless 与渲染侧必须同 tick 同结果，否则视为门禁失败。

**单步时序（钉死，两边都照这个顺序，不许在别处抓图/落态）**：

```
apply_input(tick)  →  sim_step(tick)  →  sync_view()  →  emit_state()  →  capture_shot()
  读本 tick 输入      纯逻辑推进 1 tick    把 state 投影到画面     state: 在这步落盘   shot: 在这步落盘
```
`shot:` 与 `state:` **同一 tick 语义**：先落态再抓图（抓到的图反映的就是这份 state）。`frame_post_draw` 只用于等像素落盘，不改变 tick 归属。

### 4.2 state.json：`sim_state` 与 `render_diag` 必须分开

```jsonc
{
  "schema_version": 1,
  "engine": "luajit|godot",          // 只做记录，不参与哈希
  "sim_state": {                     // ★ 唯一真相：跨引擎比对 / 哈希都只对这个对象
    "tick": 120, "player": {"x": 1.0, "y": 2.0, "r": 0.5},
    "selected": null, "resource": 12.0, "wave": 3, "over": false, "winner": null,
    "bases": {"left": 120, "right": 90},
    "units": [{"id":1,"x":..,"lane":..,"side":"left","kind":"sword","hp":..,"max":..}]
  },
  "sim_hash": "…",                   // = sha256(canonical(sim_state))，canonical 见下
  "render_diag": {                   // ★ 仅 L2 探针，不进哈希（L0 不产、可为空）
    "frame": 120, "cam": {"ox":..,"oy":..,"s":..},
    "geom": {"hudH": 52, "sprRows": 1.5, "canvas": {"w":1280,"h":800}},
    "sprites": 8, "nbframes": 32, "nparts": 0, "npops": 0
  }
}
```
**canonical 化规则**（哈希的唯一算法）：键按字典序、数值统一 `%.4f`、整数值写成整数、数组按原序、`null` 写 `null`、无空白。
**谁参与哈希**：只有 `sim_state`。`engine` / `render_diag` / 时间戳 / 路径 / 渲染探针**必须剔除**（否则 `sprites` 一变哈希就变，跨引擎永远比不上）。
`render_diag.sprites`/`nbframes` 是「静默消失」探针（贴图没加载时数值全对但单位不见了）；`cam/geom` 是「看着像但偏了」探针（构图裁切）。
引擎特效探针（2026-12-31 新增，全是 tick 的纯函数、不看 delta）：`nflash`（Shader 受击闪白次数）、`nfade`（AnimationPlayer 淡出帧数）、`cam.shake` / `cam.zoom`（Camera2D 抖动幅度与缩放值）。场景里用 `expect` 的 `diag.` 前缀断言它们（如 `{"path":"diag.nflash","op":">=","value":1}`），由 `tests/agent.lua` 在门禁跑完后读 `gate_final.json` 的 `render_diag` 求值。

### 4.3 工具返回（agent 侧三元组）

```jsonc
{
  "ok": true,
  "failed_gate": null,          // 见 §5 映射表
  "exit_code": 0,
  "duration_ms": 4210,
  "run_id": "r-20261231-141502-7f3a",
  "state": "out/run_<id>/state.json",   // 大载荷只给路径 + 摘要
  "summary": {"wave":3,"resource":12.0,"units":7,"winner":null},
  "shots": ["out/run_<id>/a.png"],
  "log_tail": "…last 6 lines…", "log_truncated": false
}
```
**产物路径统一**：`out/run_<id>/`（可被 `ISO_GAME_OUT_DIR` 覆盖）；**不再用 `/tmp`**。
纪律：
- **不把大 JSON 塞进模型上下文**——给路径 + 摘要，按需 `read`；
- 每次调用独立 `run_id` 目录（防并发覆盖 / 残留锁），跑完保留最后 N 次；
- 失败必须带 `failed_gate` + `log_tail`，让 AI 能分清「逻辑错 / 注入超时 / 视觉门禁挂了 / 引擎崩了」。

### 4.3.1 agent 适配层（`tests/agent.lua` + `scenarios/*.json`）

返回仍是三元组，但补上 **归因** 与 **下一步**，默认 brief（不带 `log_tail`，`--verbose` 才给）：

```jsonc
{ "ok": false, "failed_gate": "expect", "exit_code": 19,
  "expect": {"total":5,"passed":4,"failed":[{"index":5,"path":"resource","op":">=",
             "want":4,"got":0,"tick":360}]},
  "owner": "L0", "file": "sim/game/sim.lua",
  "hint": "玩法数值没达到期望：改 sim/game/sim.lua 或 config.lua，或改场景的 expect",
  "next": "luajit sim/run.lua --script right:60;… --json" }
```
- `owner`：`L0`（玩法/确定性）· `L2`（投影 `godot/main.gd`）· `golden`（`test/golden/`）· `tooling`（门禁自身）；
- **场景文件**（`scenarios/<name>.json`）：`{name, script, layers?, golden?, expect:[{tick?,path,op,value,tol?}]}`，
  `op` = `== != > >= < <= approx exists`；`tick` 省略比末帧，`path` 支持点路径与数组下标（`units.0.hp`）；
- 命令：`luajit tests/agent.lua --scenario <name>` / `--all`（跑全部场景回一张 `{passed,failed,results[]}`
  表，回归用）/ `--list` / `--doctor`（godot 版本 · DISPLAY · golden 数 ·
  场景数 · 最近 run 一次看全）；`--movie [N]` 顺手录一段逐帧录像（`out/movie/<场景>/thumbs.png`，
  回 `movie{ok,dir,thumbs,frames}`，不进判据）；lite 工具走
  `iso_game{action="scenario"|"doctor", movie=true, movie_n=N}`。
- **场景自证**：`tests/selftest.lua` 第 7 个夹具故意写 `resource==99`，必须红在 `expect/19` 且带 hint/next。

---

## 5. 门禁八层（每层可单独跑，退出码 0/1）

| # | 层 | `failed_gate` | 拦什么 | 实现 |
|---|---|---|---|---|
| 1 | **Sim 断言** | `sim` | 玩法逻辑错（数值/规则/胜负） | `luajit sim/run.lua --script … --json`（毫秒级） |
| 2 | **回放一致性** | `replay` | 不确定性（同样输入不同结果） | `--replay` 跑两遍比 `sim_hash` |
| 3 | **日志门禁** | `log` | 「跑到了、抛了、又被吞掉」退出码仍是 0 | grep `SCRIPT ERROR\|Lua Error\|attempt to (call\|index) a nil`，排掉引擎自带噪声 |
| 4 | **帧到齐 / 事件窗口** | `frame` | 卡死、跑飞、假阳性 | 帧数到齐；关键事件（技能/命中/结算）的帧区间对得上 state 时间线 |
| 5 | **动效曲线阈值** | `motion` | 「画面静止但没报错」 | 平均变化/峰值/近似静止计数；补位移上下界防瞬移作弊 |
| 6 | **状态不变式** | `state` | 相机/单位/HP 关系成立（看着像数值错） | 吃 `state.json` 的 `sim_state` 断言 |
| 7 | **tick 对齐** | `align` | 两边同脚本不同结果 | `sim_hash` 逐 tick 相等（Godot 侧落 `state.json` 后比） |
| 8 | **视觉容差** | `visual` | 真的画错了 | **SSIM / pHash + 关键 ROI 阈值**（替代逐字节 golden） |

**API 存在性**（`api`，第 9 项，静态检查）：源码里每个 `Class.method` 都在引擎里——拦「改名/删除，不必等跑到那行」；纯静态，不跑游戏。

**`failed_gate` ↔ 退出码（固定映射，不许自创）**

| `failed_gate` | exit_code | 含义 / 下一步 |
|---|---|---|
| `null` | 0 | 全绿 |
| `sim` | 10 | 逻辑错 → 改 Sim |
| `replay` | 11 | 不确定 → 查随机/浮点/遍历序 |
| `align` | 12 | 两边 tick 不一致 → 查投影层有没有偷跑逻辑 |
| `state` | 13 | 不变式破 → 看 state.json |
| `frame` | 14 | 帧没到齐/事件窗口错 → 查卡死/await |
| `motion` | 15 | 画面静止/瞬移 → 查动画/VFX 是否被调 |
| `log` | 16 | 日志有错被吞 → 读 log_tail |
| `api` | 17 | 用了不存在的引擎 API |
| `visual` | 18 | 画面容差超阈 |
| `expect` | 19 | 场景 `expect` 断言不成立（`tests/agent.lua`）→ 看 `expect.failed[0]` 的 path/want/got |
| `timeout` | 124 | 硬超时（卡死） |
| `crash` | 134/139 | 引擎/FFI 级崩（SIGABRT/SIGSEGV） |

**golden 修订（重要）**：逐字节比对对 AI 迭代**必然过脆**（驱动微调、抗锯齿、字体 hinting、编码参数都红），红了 AI 会去「调渲染参数凑字节」，直接劣化画质。→ 默认档用容差；逐字节保留为 `--strict` 手动档。

**判别器要自证（坏输入夹具清单，缺一不可）**：判定器必须能抓住这 6 种人造坏输入，抓不住就不算门禁——
① 吞错日志（`print` 一句 error 但 exit 0）→ 层 3 红；
② 冻结帧（画面 10 帧全同）→ 层 5 红；
③ 单位坐标偏移（state 里 x 漂 5）→ 层 6 红；
④ 贴图缺失（`sprites=0`）→ 层 7/8 红；
⑤ 帧数不足（要求 120 帧只跑 60）→ 层 4 红；
⑥ 两边哈希不等（手工改 Godot state 一个字段）→ 层 7 红。

---

## 6. 崩溃隔离与超时（省事版）

```
每次调用 → setsid 子进程 + 硬超时 + 产物落 run_id 目录
  断言：15s    截帧/play：60s    --write-movie：120s
超时 → SIGTERM → 等 2s → SIGKILL（杀整个进程组：kill -TERM -<pgid>）
收尾 → 校验 pgid 已空（ps -o pgid= -g <pgid> 无行），否则再 KILL 一次；
        删 out/run_<id>/lock（run_id 锁文件），残留锁会让下一次同 id 调用假死
```
失败分桶：
- `EXIT_TIMEOUT`(124) — 卡死/死循环/引擎弹阻塞框
- `SIGSEGV(139) / SIGABRT(134)` — 引擎或 FFI 级崩（**先禁改渲染胶水**，查资源/输入）
- `ASSERT_FAIL`(10..18) — 喂回给 AI 改逻辑（按 §5 映射表定位）
- `GATE_FAIL` — 门禁红（带 `failed_gate` 指明哪层）

`log_tail` 截断策略：**只取最后 40 行 / 4000 字节**，超了写 `log_truncated: true` 并把全文留 `out/run_<id>/log.txt`（路径给在返回里，不塞进上下文）。

---

## 7. 目录与产物

```
~/godot/                          # 引擎（下载解压即用，不入仓库）
  Godot_v4.8-stable_linux.x86_64
<仓库>/
  sim/game/                       # L0 纯 Lua Sim（引擎无关，唯一真相）
    config.lua sim.lua json.lua
  sim/run.lua                     # L0 入口：--script / --json / --replay / --trace-out
  godot/                          # L2 Godot 4.8 渲染层（GDScript 薄层）
    project.godot main.tscn main.gd tests/assert.gd
  tests/                          # L4 门禁 + 入口（gate/play/movie/selftest.lua）+ 坏输入夹具
  test/golden/                    # 视觉基线（容差档 + 可选严格档）
  out/run_<id>/                   # ★ 产物统一落这里（state.json / trace.jsonl / PNG / log.txt）
```
产物文件名约定：`state.json`（末态）· `trace.jsonl`（逐 tick 的 sim_state）· `a.png`…（shot 步骤）· `log.txt`（子进程 stdout+stderr 全文）· `lock`（run_id 锁，收尾删）。

**编辑纪律**：AI 只写文本（`.tscn`/`.tres`/`.gd`/`.lua`），资源导入用 `godot --headless --import --quit`；**全程不开编辑器 GUI**（开了就变成「怎么让 AI 点编辑器」）。

---

## 8. 里程碑与验收判据

> 顺序按评审调整：**先把 L0 Sim 的确定性和哈希自检立住（M2a），再让 Godot 侧吃同一份脚本**——否则会先做出一个不可对齐的脚本方言。

| | 内容 | 验收（可跑出一条命令） |
|---|---|---|
| **M0** | 本文 + 环境基线（1.1 已验表） | `design.md` 存在 |
| **M1** | **契约冻结**：词表 + `sim_state`/`render_diag` 拆分 + 哈希规则 + 归因/退出码字典 + 单步时序 | §4/§5 无歧义，`schema_version=1` |
| **M2a** | **L0 Sim 确定性自检**：纯 Lua Sim + `--script`/`--json`/`--replay` + canonical 哈希 | 同脚本跑两遍 `sim_hash` 相同；`luajit sim/run.lua --replay` rc=0 |
| **M2** | Godot 4.8 渲染层吃同一份脚本（`TRACE=/PLAN=/OUT=` 驱动，trace 回放投影） | `luajit tests/play.lua "<script>" <outdir>` rc=0 且 PNG/JSON 落盘 ✅已验 |
| **M3** | **tick 对齐**：L0 与 L2 关键字段一致（先逻辑态，再单独验渲染探针） | 同脚本同 `sim_hash`，`diff` 为空 |
| **M4** | 八层门禁脚本化（`luajit tests/gate.lua`，`failed_gate` 归因） | exit 0/1；**6 个坏输入夹具全红**（§5 清单） |
| **M5** | 封 lite 工具 `iso_game{sim\|play\|shot\|movie\|diff}` | lite 一次调用拿到三元组，不看日志就能决定下一步 |
| **M6** | `--write-movie` 逐帧 + 缩略图网格 | 一张网格图看完 40 帧 |

---

## 9. 风险与边界（诚实）

- **taste 无法自动化**：好玩/好看留给人。
- **视觉模型会错**：读图只做「语义粗判」，精确断言一律用 `state.json`；两者互补，不单独依赖。
- **`--write-movie` + `--headless` 必崩**（已实测 signal 11）：逐帧必须真显示驱动（`DISPLAY` 或 `xvfb-run`）。
- **`--headless` 是 dummy 渲染器**：拿不到像素，别指望它截图。
- **FFI / mangled 符号（路线 C）**：只在 PoC 里用，不进主干。
- **第三方 Lua 插件（B）**：4.8 上未实测；若要用，先验脚本语言注册 + 热重载 + 导出模板三件事。
- **性能**：libgodot 路线实测 60 帧 ≈ 5s（含 PNG 编码）；`--write-movie` 已自报 `Encoding time 0.76 ms/frame`。要提速先拆 `sim_step / render / readback+encode` 三段看谁在花。

---

## 10. 素材生成链路（关键帧 → 动态 → 后处理）

> 省时间的关键：**别把"画素材"当成人的活**。一条命令出一条动作，AI 只做组装与验收。

### 10.1 两条顺序，别搞反（用途不同）

| 用途 | 顺序 | 说明 |
|---|---|---|
| 要**受控动作**（走路 / 攻击 / 大招） | 动画模型定动作 → 4×4 接触表 → Google AI(Nano Banana) 高清重绘 → 后处理 | 动作正确性由动画模型保证；AI 只负责高清，身份锁在同一张 4×4 图上 |
| 只要**轻微运动**（待机呼吸 / 水面 / 旗帜） | 关键帧 Google AI 出图 → SD 图生视频 | `sd-cli -M vid_gen`（SD1.5 + AnimateDiff）**不接 ControlNet**，幅度有限 |

### 10.2 关键帧：Google AI 出图（Nano Banana）

```
bin/img_nano.sh "<prompt>" --ref <同一张角色参考图> --size 1:1 --res 4K --out ~/iso_gen/nano --prefix knight
```
- 模型 `gemini-nano-banana-2.1`（走 apimart.ai；密钥 `~/.env: APIMART_API_KEY`）
- **`--ref` 必传且全程同一张**（不传 → 形象漂移、跨帧对不上、钱白花）
- `--res 1K/2K/4K`、`--n`；出图路径逐个打印在末尾

### 10.3 动态：SD 模型出动作

```
POSE_DIR=... POSE_FLIP=1 CONTROL_STRENGTH=0.55 OUT=... ./dw_anim.sh
```
- 后端 = `/opt/static_comfyui/anim.sh`（comfycli + sd.cpp，零 torch）
- 模型组合：底模（toonyou_alpha3 / sd15）· VAE `vae-ft-mse` · 运动模块 `mm_v2_prefixed` · 运动 LoRA `walkRL_conv` · ControlNet `control_openpose` + 逐帧骨架（`/opt/StaticPy/anim/pose_walk` 生成）
- `POSE_FLIP=1` 修「太空步 / 倒退」（模型照抄骨架迈步方向，须与脸同向）
- 产出：`anim.gif` + 逐帧 PNG

### 10.4 后处理：StaticPy ELF（切格/对齐/atlas/GIF 一律走它，别用 PIL/numpy/ImageMagick/ffmpeg）

```
cutout → split_grid(4×4 行优先) → align_head(x + 脚底 y) → pack_sprites(atlas + manifest) → frames_to_gif
```
- `bin/upscale 4x` = Real-ESRGAN；`2x` = 像素画 Scale2x
- 成品落点：`assets/nb/<name>_<anim>_<i>.png`（已接进渲染，`sprites`/`nbframes` 计数就是「贴图没加载」探针）

### 10.5 AI agent 怎么用这条链

- 素材生成是**一次性**动作，产物入 `assets/` 后由 golden / 状态断言覆盖；
- **生成结果必须验**：`frames_to_gif` 出预览 → 动效阈值（平均变化/峰值/静止帧）→ 读一帧图看；
- 提示词 / 参考图 / seed 写进随产物的一份 `meta.json`，否则下轮重出不可比、没法回溯是不是提示词改了。

---

## 11. 参考

- Godot 官方命令行：`--headless --script` / `--import --quit` / `--quit-after` / `--fixed-fps` / `--write-movie`；`Input.parse_input_event`；`Viewport.get_texture().get_image()`
- `gilzoide/lua-gdextension`（MIT，4.5+，LuaJIT 变体 asset/4119）— 若最终要 `.lua` 直接挂节点再评估
- 方法论：感知—推理—行动 的自动化闭环；Sim/Render 分离 + 确定性 + 分层门禁
