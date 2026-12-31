# design.md — AI agent 友好的游戏开发 / 测试 / UI 测试流程

> 目标：**AI 写游戏、AI 自己玩、AI 自己看画面、AI 自己改**。人只给想法与审美（taste）。
> 技术底座：**LuaJIT FFI + Lua**（逻辑层），Godot 4.8 官方二进制（渲染 / 输入 / 出帧）。
> 思路：**Sim / Render 分离 + 确定性 + 门禁**（不绑定任何具体引擎）。
> 本文所有「实测」结论均为本机（Linux + RTX 3080 + `DISPLAY=:0`）真跑过的，未验的标 `[待验]`。

---

## 0. 一句话

一条命令跑完「断言 → 回放 → 截图 → 看图 → 改」，**每次调用返回三元组**：
**结构化状态 JSON + 图片路径 + 日志尾**，退出码就是判据（0 绿 / 非 0 红 + 失败归因）。

### 0.1 这不是「给游戏加个测试脚本」，是一种新的开发模式

**agent 端到端就是开发者**：写游戏代码 → 自己玩 → 自己看画面 → 自己测流程 → 自己改。
人只给想法与审美（taste），不下场敲代码、不用人肉复现、不用「我跑过」的口头结论。
四种能力各自都有**一条命令 + 一行 JSON 判据**（全在本仓库真跑过）：

| 能力 | 是什么 | 命令 | 判据（agent 读这个） |
|---|---|---|---|
| **写** | 玩法规则写成纯 Lua（`sim/game/`），是唯一真相、毫秒级、引擎无关 | `luajit sim/run.lua --script "…" --json --replay` | `sim_hash` + 不变式；逻辑错在这里就停，不必起引擎 |
| **玩** | 输入用**脚本词表**（`right:N/pick/ult/whirl/goto:X,Y/wait:N/…`）驱动真引擎跑真回合 | `luajit tests/gate.lua --script "…"` / `tests/play.lua` | 一行 JSON：`ok/failed_gate/exit_code/run_id/state/shots/note` |
| **看** | 画面是**数字 + 图**：先读 `ssim/phash/roi` 六个数字，超阈才 `read` png；整段动画看缩略图网格 | `iso_game action=diff a=… b=…` / `shot` / `luajit tests/movie.lua …` | `mean/peak/changed_frac/ssim/phash/roi`；`THUMBS OK frames=N` |
| **测** | 八层门禁 + 判别器自证（它抓不住坏输入就不算门禁） | `luajit tests/gate.lua …` / `tests/selftest.lua` / `tests/caps.lua` | `failed_gate` 归因表（sim 10…visual 18 / timeout 124 / crash 134·139）；selftest 7 夹具全红 |

**为什么这是「新」的**（不是把老流程自动化）：

1. **判据是机器可读的**：退出码 + 一行 JSON 的 `failed_gate` 决定「哪一层、谁来背」，
   agent 不用猜、不用问人，直接跳去改对应文件（`sim/game/` 或投影层或资源）。
2. **确定性把「看画面」变成本地可验证**：同脚本 → 同画面 / 同 `sim_hash`，
   于是「视觉」可以被断言（SSIM/pHash/ROI），而不是靠人眼说「看着差不多」。
3. **门禁自己也被测**（`selftest.lua` 的坏输入夹具）：防「跑到了但报错被吞」的假绿。
4. **引擎向 agent 开口**：分叉引擎的 `--agent-probe / --agent-timeline / --agent-deterministic`
   让 agent 能问「引擎是什么」「这帧慢在哪」，而不是靠猜（§12.1）。
5. **无人值守**（serve/wake 也一样）：全链路就是上面这些命令，不需要人点任何东西。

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
| headless 断言可用 | `--headless --path . --script res://tests/assert.lua`（`extends SceneTree`，`quit(0/1)`）→ rc=0 + `ASSERT PASS` |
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
- Godot 侧只写薄的**渲染/回放层**（2026-12-31 起：引擎内嵌 LuaJIT ScriptLanguage，脚本是 `.lua` 不是 `.gd`，见 §12.2），升级 4.9/5.x 不需要重编任何绑定；
- 崩溃隔离天然成立：断言跑在 luajit 子进程，渲染跑在 godot 子进程，谁崩都不会带崩 agent 宿主；
- 反着改会踩的坑：把主逻辑塞进 C/GDExtension 桥（每次改逻辑都要重编）、或把主力押在 B（第三方 ScriptLanguageExtension 的编辑器属性导出/信号/热重载最易炸）、或继续 C（无编辑器、无导出模板、符号每版要跟）。

---

## 3. 架构（两层：引擎 + Lua）

```
   ┌──────────────────────────────────────────────────────────────┐
   │ 引擎  C++ 分叉（~/iso_gen/godot/godot-4.8-stable）            │
   │  modules/luajit  LuaLanguage : ScriptLanguage（.lua 直接挂节点）│
   │  main.cpp        --agent-probe / --agent-timeline / -determ.  │
   │  节点/渲染/音频/物理/出帧：什么 lua 做不到就在这儿改 C++        │
   └───────────────────────────────┬──────────────────────────────┘
                                   │ 引擎调脚本（_ready/_process/…）
   ┌───────────────────────────────┴──────────────────────────────┐
   │ Lua 层（全部脚本，无 GDScript）                                │
   │  sim/game/*.lua + sim/run.lua   玩法真值（确定性，ms 级回放）   │
   │  godot/main.lua + player_dot.lua 投影：只画、只听输入、只落盘   │
   │  tests/*.lua                    门禁/自证/能力探针/录像       │
   └──────────────────────────────────────────────────────────────┘
```

**关键：玩法真值在 Lua（`sim/game/*.lua`），引擎只负责把它画出来。** 同一份输入脚本喂两边，
两边必须给出可比的 state（字段对齐）。**没有中间适配层**：缺能力改引擎 C++（`modules/luajit` +
`main.cpp`），不再在引擎外面包壳。
**Lua 直接调 Godot API**（`gs.new/static/singleton` + userdata 的 `__index`/`__newindex` 就是方法/属性）：
不逐能力写包装，`godot/main.lua` 里 `gs.new("SpriteFrames")`、`sf.set_animation_speed(...)` 直接就是引擎对象；
只有 Lua 层真做不到的（引擎内部行为：启动参数、帧循环、确定性旋钮）才改 C++。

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
  "render_diag": {                   // ★ 仅投影层探针，不进哈希（Lua Sim 不产、可为空）
    "frame": 120, "cam": {"ox":..,"oy":..,"s":..},
    "geom": {"hudH": 52, "sprRows": 1.5, "canvas": {"w":1280,"h":800}},
    "sprites": 8, "nbframes": 32, "nparts": 0, "npops": 0
  }
}
```
**canonical 化规则**（哈希的唯一算法）：键按字典序、数值统一 `%.4f`、整数值写成整数、数组按原序、`null` 写 `null`、无空白。
**谁参与哈希**：只有 `sim_state`。`engine` / `render_diag` / 时间戳 / 路径 / 渲染探针**必须剔除**（否则 `sprites` 一变哈希就变，跨引擎永远比不上）。
`render_diag.sprites`/`nbframes` 是「静默消失」探针（贴图没加载时数值全对但单位不见了）；`cam/geom` 是「看着像但偏了」探针（构图裁切）。
引擎特效探针（2026-12-31 新增，全是 tick 的纯函数、不看 delta）：`nflash`（Shader 受击闪白次数）、`nfade`（AnimationPlayer 淡出帧数）、`cam.shake` / `cam.zoom`（Camera2D 抖动幅度与缩放值）。探针值直接在 `gate_final.json` 的 `render_diag` 里读（没有场景 expect 层）。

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

### 4.4 互动模式（外部 `luajit -e` 像玩家一样操控这一局）

前三条契约都是「**回放式**」：先跑完 sim，再让引擎投影一段 trace。
互动模式是「**实时式**」：引擎里的内嵌 LuaJIT 直接 `require("sim")` 跑**同一份 `sim/game/` 模块**，
外部进程（`luajit -e`，或任何能写文件的 agent）把命令**追加**到 `<dir>/cmd`，
引擎每帧只读新增字节、推进 tick、投影，并把当帧真值写 `<dir>/state.json`。
**和真人玩没有区别，只是手换成了外部进程**。

```bash
ISO_LIVE=$HOME/iso_gen/live1 godot --path godot &          # 起一局（不读 trace）
luajit -e 'local f=io.open(os.getenv("HOME").."/iso_gen/live1/cmd","a"); f:write("key right 1\n"); f:close()'
luajit -e 'local f=io.open(os.getenv("HOME").."/iso_gen/live1/cmd","a"); f:write("key right 0\nact pick\nshot /abs/e.png\nlog /abs/in.json\nquit\n"); f:close()'
luajit -e 'print(require("json").decode(io.open(os.getenv("HOME").."/iso_gen/live1/state.json"):read("*a")).sim_state.tick)'
```

命令（一行一条，追加写，引擎按字节偏移只吃完整行）：

| 命令 | 语义 |
|---|---|
| `key right 1` / `key right 0` | 按下 / 抬起一个方向键（right/left/up/down）——等价真人按住/松手 |
| `act pick` / `act ult` / `act whirl` | 单次动作 |
| `step N` | 空推 N tick（等价 `wait:N`，不按键） |
| `shot /abs/a.png` | 截图落盘（在帧末 post_draw 抓） |
| `log /abs/in.json` | 把这一局的输入日志（`{t,k,d}` / `{t,a}`）写出来 |
| `quit` | 结束这一局 |

`<dir>/state.json` 每帧原子重写（`tmp` + `rename`）：`{schema_version, engine, frame, sim_state, sim_hash, render_diag}`
—— 与 §4.2 同一份契约，所以门禁的断言/哈希照用。

**纪律（互动模式不破坏分层）**：

- 引擎里跑的是**同一份 `sim/game/` Lua 模块**（`package.path` 指到 `res://../sim/game/`），
  **不在投影层重写玩法规则**——投影层仍然只是把 `sim_state` 画成画面。
- 确定性照旧：互动那一局的 `input_log.json` 拿回纯 `luajit sim/run.lua` 重放，
  `sim_hash` 必须与互动那局**完全相同**（`luajit tests/live.lua` 就断言这件事）。
- 一局只有一个写 `cmd` 的人：**命令零副作用地追加**（`a` 模式），谁写谁负责；引擎不锁文件。
- `STATE` 是**当帧真值**，不是缓存语义——agent 想等就轮询 `state.json` 的 `frame` 变大。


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
  sim/game/                       # 玩法真值（纯 Lua，引擎无关，唯一真相）
    config.lua sim.lua json.lua
  sim/run.lua                     # Sim 入口：--script / --json / --replay / --trace-out
  godot/                          # 投影层（本地分叉引擎 + LuaJIT：main.lua / player_dot.lua）
    project.godot main.tscn main.lua player_dot.lua tests/*.lua  # 探针也是 Lua
  tests/                          # 门禁 + 入口（gate/play/movie/selftest.lua）+ 坏输入夹具
  test/golden/                    # 视觉基线（容差档 + 可选严格档）
  out/run_<id>/                   # ★ 产物统一落这里（state.json / trace.jsonl / PNG / log.txt）
```
产物文件名约定：`state.json`（末态）· `trace.jsonl`（逐 tick 的 sim_state）· `a.png`…（shot 步骤）· `log.txt`（子进程 stdout+stderr 全文）· `lock`（run_id 锁，收尾删）。

**编辑纪律**：AI 只写文本（`.tscn`/`.tres`/`.gd`/`.lua`），资源导入用 `godot --headless --import --quit`；**全程不开编辑器 GUI**（开了就变成「怎么让 AI 点编辑器」）。

---

## 8. 里程碑与验收判据

> 顺序按评审调整：**先把 Lua Sim 的确定性和哈希自检立住（M2a），再让 Godot 侧吃同一份脚本**——否则会先做出一个不可对齐的脚本方言。

| | 内容 | 验收（可跑出一条命令） |
|---|---|---|
| **M0** | 本文 + 环境基线（1.1 已验表） | `design.md` 存在 |
| **M1** | **契约冻结**：词表 + `sim_state`/`render_diag` 拆分 + 哈希规则 + 归因/退出码字典 + 单步时序 | §4/§5 无歧义，`schema_version=1` |
| **M2a** | **Lua Sim 确定性自检**：纯 Lua Sim + `--script`/`--json`/`--replay` + canonical 哈希 | 同脚本跑两遍 `sim_hash` 相同；`luajit sim/run.lua --replay` rc=0 |
| **M2** | Godot 4.8 渲染层吃同一份脚本（`TRACE=/PLAN=/OUT=` 驱动，trace 回放投影） | `luajit tests/play.lua "<script>" <outdir>` rc=0 且 PNG/JSON 落盘 ✅已验 |
| **M3** | **tick 对齐**：Lua Sim 与投影层关键字段一致（先逻辑态，再单独验渲染探针） | 同脚本同 `sim_hash`，`diff` 为空 |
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

---

## 12. 分叉 AI-agent 版引擎：要改什么（todolist）

> 前提判断：引擎的能力面是收敛的（2D 节点 / 渲染 / 音频 / 物理 / UI 就这么几样），
> 之前这套「Lua Sim + 投影 + 八层门禁」是把 AI 友好**包在引擎外面**，代价全在适配层；
> 现在已把 LuaJIT 嵌进引擎并删掉适配层（§12.2），下面这些继续下沉进引擎分支。
> 顺序 = 收益/成本比，前 4 条是地基，不先做后面都得返工。

| | 改动 | 为什么进引擎（而不是留在外面） | 判据 |
|---|---|---|---|
| **F0** | **确定性内核**：固定 `physics_ticks_per_second`、禁 `randf()` 走自带 `RandomNumberGenerator(seed)`、帧时间禁用 `delta` 只看 tick | 确定性现在是靠约定守的（`use_fixed_seed`、`--fixed-fps`），引擎里本来就该是默认 | 同脚本跑两遍 `sim_hash` 相同（现在靠 Lua Sim 才有） |
| **F1** | **逐 tick 状态吐出**：内置 `dbg_state` 钩子，每 tick 序列化实体状态（canonical JSON + hash） | 现在 `sim_state` 在 Lua、`render_diag` 在 GDScript，两边得靠 trace/plan 文件配对，配错就是「对齐失败」 | 引擎直接吐 `state.jsonl`，外部零配对 |
| **F2** | **输入脚本化**：`--script "right:60;ult;wait:120"` 由引擎解析，注入语义输入而非真实设备事件 | 现在词表解析在 `tests/gate.lua`，换项目就得重写一份 | 引擎内置词表 + 可扩展动作注册 |
| **F3** | **回放/轨迹**：`--replay trace.jsonl` 逐帧重放 + 循环播放，录像可换视角 | 现在回放要重启进程重跑脚本，迭代慢 | 一条命令回放任意 tick 区间 |
| **F4** | **失败归因**：失败时直接报「哪一层的哪个不变量」+ 退出码（沿用 §5 的 10–18 字典） | 归因现在在 `tests/gate.lua`，是外部脚本；引擎自带才能在引擎内部定位 | 坏输入夹具（`swallow_log`/`freeze`/`coord`/…）全红且分层正确 |
| **F5** | **截图/录像原生**：tick 定帧截图、`--write-movie` 与 `--headless` 不打架 | 实测 `--write-movie` + `--headless` 必崩（signal 11），这是引擎的洞不是用户的 | headless 出帧不崩 |
| **F6** | **能力自省**：`--caps` 内置 27 项探针（现在 `godot/tests/caps.lua`） | 换版本/换分支第一件事就是跑它，不该由项目各自维护 | 打印 `{pass,fail,na,results}` |
| **F7** | **golden 基线**：图片 diff = mean/peak/changed_frac/ssim/phash/roi（现在 `godot/tests/pixdiff.lua`）+ `--bless` | 视觉回归是通用需求，每个项目重写一份是浪费 | 一条命令比图、给 ROI 数值 |
| **F8** | **agent 直连**：一个 MCP/CLI 口，`gate/sim/play/shot/diff/movie/caps` 返回三元组（§4.3） | 现在封在 lite 工具 `helper/iso_game.lua` 里，换个 agent 就得再写 | 任意 agent 一次调用拿到 `{ok, failed_gate, exit_code, …}` |

**不做的**：把玩法规则挪进引擎（GDScript 不写规则这条是对的，别为了省一层就破坏）；
用引擎物理/导航当玩法真值（破坏确定性）；导出打包（是另一个问题，别混进来）。

**保留的底牌**（分叉后直接搬，别重写）：Lua 真值/引擎投影分离、八层门禁归因、`caps.lua` 27 项探针、
`render_diag` 契约、素材链（§10）——它们已经验过了，分叉只是把地基换掉，上层照用。

### 12.1 已动手：引擎侧三个 `--agent-*` 开关（F6 第一片 + F0/F1 各一片，2026-12-31 实测通过）

补丁 `~/iso_gen/godot/patches/0001-agent-flags.patch`（**只改 `main/main.cpp` 一个文件**，+99 行），
编出的定制二进制 `~/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64`：

| 开关 | 做什么 | 属于 |
|---|---|---|
| `--agent-probe <path>` | 写引擎事实 JSON（engine / version_hash / physics_ticks_per_second / physics_jitter_fix / max_fps / 10 个 class 在不在）后退出 | F6 |
| `--agent-timeline <path>` | 每帧追加一行 JSONL：`{frame,tick,steps,process_us,physics_us,frame_us,nodes,loop_us,nav_us,sync_us,draw_us}`（后四个是 process 内子相位，累计自 process_begin；`draw_us-process_us` 是 `RenderingServer::draw` 段） | F1 |
| `--agent-deterministic` | 一步钉死确定性旋钮：jitter_fix=0、physics 60Hz、max_fps=60、fixed_fps=60、vsync 关 | F0 |

- 验证（`--agent-probe`）：`rc=0`，10 个 class 全 `true`；`--agent-deterministic` 之后 probe 里
  `physics_jitter_fix=0.0, max_fps=60`（默认是 0.5 / 0）。
- 验证（`--agent-timeline`）：`TRACE/PLAN/OUT` 跑一次 61 帧的 play → 时间线 **61 行**，字段齐。
**用 trace 做性能归因（2026-12-31 实测，361 帧 `right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120`）**：
- **不开 `--agent-deterministic` 时 `frame_us` p50=16662us**，一开就掉到 **p50=316us**——那 16.6ms 不是 CPU 活，
  是 `RenderingServer::draw` 里 **vsync 阻塞**（present 等待），量性能必须带 `--agent-deterministic`（vsync 关）。
- 关 vsync 后 `process_us` avg **343us**，子相位：`main_loop->process`（Lua `_process` + 场景树）**42%（146us）**、
  `RenderingServer::sync`/nav **≈0**、`RenderingServer::draw` **57%（197us）**；`physics_us` 10.5us。
- 起始帧（frame 0）另有 **4.4~6ms** 的一次性开销（建节点/贴图/着色器编译），`nodes` 1585 → 1620（特效节点增长 35）。
- 结论（优化的着手处）：Lua 侧每帧 146us 是大头之一（`godot/main.lua` 的 `_process` 每帧遍历投影 + `queue_redraw`），
  `draw` 197us 是渲染命令 flush；要压帧时间先看这两个数，改完用同一条 timeline 前后对比。
**第一刀（2026-12-31）：`godot/main.lua` 的投影改成「值没变就不写引擎」**——单位位置的 `position`、`frame`、
shader 的 `flash`、血条 `bg/fg.position` 与 `fg.size`、相机 `offset/zoom`、`fx_anim.seek` 全加脏值缓存
（`unit_last[id]` / `cam_last_ox/oy/zoom` / `fade_seeked`），单位消失时清缓存。
量法：在 `_process` 里用 `os.clock()` 卡 `sync_view` 边界（临时插桩，跑完还原）：
**sync_view 49.5us → 35.7us（-28%）**；`loop_us` 在噪声内（145.9 → 145.8，run 间 ±5%），
因为 `loop_us` 里有 ~96us 是引擎 `SceneTree::process`+`message flush`，不是 Lua。
门禁复验：`--name demo2` → `ok=true exit 0`，`ssim=0.9924 phash_hd=0`，`sim_hash` 逐 tick 不变
（脏值缓存只省写、不改画面）。下一刀该砍 `RenderingServer::draw` 的 197us 与首帧 4.4ms。

**第二刀（2026-12-31）：两个压力场景（大量动态元素 / 大量数据传递）**

压测夹具（`~/iso_gen/godot/perf/`，不入库）：`mkstress.lua` 造 **2001 行 × 40 单位 = 7.4MB** 的 trace；
`bench.sh <trace> <plan> <outdir> [label]` 跑引擎并汇总 `frame_avg/p50/p90`、`loop_avg`、`draw_avg`、`nodes`、wall。
**量性能必须带 `--agent-deterministic`**（vsync 关），否则 `frame_us` 量到的是 present 等待的 16.6ms。

| 优化 | 打在哪 | 效果（2001 帧 × 40 单位） |
|---|---|---|
| fast JSON 解析器（C++ 直接建 Lua 表） | `modules/luajit/lua_bridge.cpp` `FastJsonParser` + `gs_json_parse` 走它 | 启动 `trace_parse` **546ms → 238ms**（2.3x），wall 3102 → 2646ms |
| StringName 键缓存 | `lua_bridge.cpp` `cached_sn`（registry 表：Lua 字符串 → `StringName*`），`obj_index/newindex`、`gs_get/set` 都用 | `loop_us` 488 → 382us，`frame_us` 787 → 695us |
| 单位 = 1 个 Node2D 根 | `godot/main.lua` `_get_unit_node`：spr/bg/fg 挂到 `root` 下、偏移固定 | 每单位每帧写 1 次 `position`（原来 3 次） |
| 重绘/文本脏值 | `player_dot.queue_redraw()` 只在选中或位置变时调；`hud_label.text` 只在文本变时写 | 省掉每帧一次 `_draw` 与一次字符串写 |

**结果（同一条 2001 帧压测，`--agent-deterministic`）**：
`frame_avg 787 → 695us`（p50 741 → 671），`loop_avg 488 → 382us`，`frames_sum 1574 → 1390ms`，
`wall 3102 → 2646ms`；`trace_parse 546 → 242ms`。
门禁复验：`gate demo2` → `ok=true`，`ssim=0.9924 phash_hd=0 roi_hud=1.0000 roi_board=0.9914`（画面逐字节未变）；
`tests/selftest.lua` PASS（7/7），`tests/caps.lua` → `CAPS pass=25 fail=0 na=2 total=27`。

**OpenResty 的 table 优化库（table.new / table.clear）查过了，在这台机器上无用**：它们本来就是 LuaJIT
内建（`require("table.new")` / `require("table.clear")` 直接可用，跟 OpenResty 是同一套 C 实现，无需额外库）。
试着把 `godot/main.lua` 的热点全换成它（`states/hashes/unit_nodes/unit_hp/unit_last/hit_tick` 预分配、
`sync_view` 的 `alive` 表逐帧 `table.clear` 复用、`unit_last[id]=tnew(0,8)`、只读 `EMPTY` 哨兵替
`or {}`、复用 Vector2 表替 `gs.Vector2`）→ A/B 三轮：**frame_avg 725us（tn）vs 683us（原），没有收益**，
已还原。原因：这个负载的瓶颈不在 Lua 表分配，而在**桥的每帧调用**（`Object::set` / 属性 get / 方法闭包）。
顺手砍了一个实测点：`spr.material` 原来每帧对每个单位是一次属性 get（还要造一个 `ObjBox` userdata）→
建节点时缓存进 `nd.mat`，`loop_us` 均值 **368 → 349us**（-5%）。
**第三刀（2026-12-31）：桥的两条路——方法闭包缓存 + 批量通道（`gs.bulk.*`）**

| 改动 | 打在哪 | 效果（2001 帧 × 40 单位，`--agent-deterministic`） |
|---|---|---|
| 方法闭包缓存 | `lua_bridge.cpp` `push_cached_method`：registry 弱键表 `userdata → {名→闭包}`，闭包多带一个 `StringName*` upvalue（省每次 callp 的 intern） | `loop_us` 338 持平（本法在**热点属性写上**，方法调用只在闪白/选中时发生 → 本项目里收益≈0）；留着是给「每帧大量方法调用」的场景 |
| **批量通道 `gs.bulk.*`** | `lua_bridge.cpp` `gs_bulk_set_vec2/set_num/set_shader` + `gs.bulk` 表；`godot/main.lua` 投影第 2 步改成「先纯 Lua 算完 → 四次 bulk 一次写完」 | **`loop_us` 338 → 221us（-35%），`frame_us` 663 → 533us（-20%）** |

- 批量通道的 API（一次跨桥写 n 个节点的同一属性/同一方法）：
  `gs.bulk.set_vec2(nodes, "position", xy, n)`（xy 平铺 `{x1,y1,…}`）、`gs.bulk.set_num(nodes, "frame", vals, n)`、
  `gs.bulk.set_shader(mats, "flash", vals, n)`；第 4 个参数 n 是有效条数（Lua 侧复用缓冲只覆写前 n 项，零分配）。
- 结论：**瓶颈是「每次跨桥 + 每个 Object::set」**，不是 Lua 表分配（table.new 无收益）也不是方法闭包。
  能省的都省在「减少跨桥次数」上；再往下要动的是节点数/渲染命令数（`draw` 段 ~300us）。
- 门禁复验：`gate demo2` → `ok=true`，`ssim=0.9924 phash_hd=0 roi_hud=1.0000 roi_board=0.9914`（画面逐字节未变）；
  `tests/selftest.lua` PASS；`tests/caps.lua` → `CAPS pass=25 fail=0 na=2 total=27`（一次 24/1 是抖的，重跑即 25/0）。
- 踩过的坑（再改 bridge 会踩）：`cached_sn` 的 cache-miss 分支 `rawset` 已经吃掉 key+ud，只该 `lua_pop(L, 1)`
  （多弹一个把调用方的 value 弹掉 → Lua 侧报 `table index is nil`，`_process` 每帧静默失败）。
- 剩下的（下一刀）：`loop_us` 382us 里仍有 ~146us 是引擎 `SceneTree::process` + message flush（与本项目无关），
  `draw` 段 ~300us 是 1600+ 节点/命令的 flush；要再压得动节点数（棋盘 TileMapLayer + 每单位 3 节点）或合批。
- 验证（整体）：用该二进制跑全量门禁
  `ISO_GODOT=<自编二进制> luajit tests/gate.lua --script "right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120" --name demo2`
  → `ok=true exit 0`，`ssim=0.9924 phash_hd=0 roi_hud=1.0000 roi_board=0.9914`（自编二进制与官方行为一致）。
- 成本：全量编 **15min**（`scons -j6 linker=mold target=editor debug_symbols=no accesskit=no`，前置
  `python3 -m venv ~/iso_gen/godot/.venv-scons && pip install scons zstandard`；缺 `zstandard` 会在
  `certs_compressed.gen.h` 退出 255）；**改 `main.cpp` 增量 12s**。
- 三个坑（再动引擎会踩）：① `ClassDB` 在 `setup()` 解析参数时还没注册（classes 全 `false`）→ 发射点必须放在
  `setup2()` 里 `register_scene_types()`+`initialize_modules()` 之后；② 在那里 `return ERR_HELP` 会走半截 teardown
  → **段错误 rc=139**，必须 `fflush(stdout); _exit(0);` 硬退；③ `static Ref<FileAccess>` 会在进程退出（引擎已拆完）
  时才析构 → **段错误 rc=139**，要 `new Ref<FileAccess>` 堆上永不放（同理静态对象别碰引擎资源）。
- 所以「改引擎」这条路是通的：**改一个 C++ 文件 → 12s 出二进制 → 用 `ISO_GODOT` 跑门禁验收**。
  下一片可选 F2（`--script` 进引擎）或 F4（失败归因退出码 10–18 进引擎）。

### 12.2 已动手：把 LuaJIT 内嵌成引擎的脚本语言（GDScript 退场，2026-12-31 实测通过）

**为什么值得做（人的判断，别反着改）**：GDScript 也是脚本语言，但它只活在 Godot 生态里——大模型对它
不熟、写起来要现学现猜。换成人人都熟的 Lua 之后，「ai 写游戏」这一环的摩擦直接归零：模型不需要学新
语法就能改 `godot/main.lua`，和 `sim/game/` 那套纯 Lua 唯一真相也用同一门语言。代价只是引擎里多一个
~900 行的 `ScriptLanguage` 模块（改动集中在 `modules/luajit/`，升级 Godot 时单独 rebase）。

分叉引擎 `~/iso_gen/godot/godot-4.8-stable` 新增 **`modules/luajit/`**（6 个 .cpp/.h + SCsub，~900 行），
注册 `LuaLanguage : ScriptLanguage`（`get_extension() = "lua"`、`get_name() = "LuaJIT"`），链 LuaJIT 2.1 静态库
`/usr/local/lib/libluajit-5.1.a`（头 `/usr/local/include/luajit-2.1`）。**游戏脚本现在是 `godot/main.lua` +
`godot/player_dot.lua`**，`main.tscn` 挂 `script = ExtResource("main.lua")`，`main.gd` / `player_dot.gd` 已删。

结构（都在 `modules/luajit/`）：

| 文件 | 职责 |
|---|---|
| `lua_language.*` | 单例 `lua_State`（`luaL_openlibs` + 注册桥），ScriptLanguage 的纯虚接口（调试/分析类给空实现） |
| `lua_script.*` | `LuaScript : Script`：持源码；`reload()` 编译校验 + 扫顶层 `function xxx(` 名字表；`instance_create` 造实例 |
| `lua_instance.*` | `LuaInstance : ScriptInstance`：**每实例一个 env 表**，chunk 以它为环境跑（5.1 `lua_setfenv`），`_ready/_process/_notification` 走 `callp` 派发；env 的 `__index/__newindex` 让 `x = 1` 优先落节点属性、不是属性才当脚本全局 |
| `lua_bridge.*` | Godot ↔ Lua 值转换 + `gs` 库 + 对象 userdata 元表（`__index` = 方法闭包或属性，`__newindex` = `Object::set`，`__call` 风格的方法调用） |
| `lua_format.*` | `ResourceFormatLoaderLua`（认 `.lua`、返回 `LuaScript`），`.tscn` 的 `ExtResource` 才加载得进来 |

桥（Lua 侧全局 `gs`）：`new / static / singleton / load / call / set / get / connect / json_parse /
json_stringify / print / free / error / Vector2 / Vector3 / Vector2i / Color / NodePath / bytes_from_string`。
值转换：`Object` → userdata（存 `ObjectID` + 对 `RefCounted` 持一个 `Ref<>` 强引用）；`Vector2/Color/...` → tagged table
（`{__t="Vector2",x=,y=}`）；`Array` → 带 `godot.array` 元表的表（空数组也往返得回来）；`Dictionary` 的 null →
`NULL` 哨兵 lightuserdata（Lua 表存不下 nil）。

踩过的坑（再动它会踩）：
1. **SCsub 的 LIBS 必须塞主 `env`**（`env.Append(LIBS=[File("/usr/local/lib/libluajit-5.1.a"),"m","dl"])`）；
   写在 `env_modules.Clone()` 上不进最终链接；mold 不认 `.a` 后缀的裸路径，要 `File()` 对象。
2. **LuaJIT 是 5.1 API**：没有 `lua_absindex` / `lua_rawlen` / `luaL_tolstring`，用 `lua_objlen` 等替代。
3. **`ScriptInstance` 读写 env 必须 rawget/rawset**：`lua_getfield` 会触发 `__index` → `Object::get` →
   `script_instance->get` → 无限递归，LuaJIT 报 `stack overflow` PANIC。
4. **`Object::set` 返回 void**：要传 `&valid` 判属性是否存在，否则脚本顶层赋值全被吞（chunk 跑完了但
   `_ready` 不在 env 里，表现为「脚本加载了却什么都不触发」）。
5. **`RefCounted` 的生命周期**：C++ 侧 `Variant` 析构会对 RefCounted `unreference()`，光存 `ObjectID` 的
   userdata 会看到对象立刻被释放（`<freed godot object>`）→ userdata 里要 `Ref<RefCounted> hold`，`__gc` 时析构。
6. **`LuaLanguage::finish()` 不要 `lua_close`**：关闭时跑 `__gc` 释放引擎资源会落在 RenderingServer /
   ResourceCache 已拆之后 → 退出时 SIGSEGV；VM 那几 MB 留给 OS（代码里留了注释）。
7. **`to_variant` 遍历 `lua_next`**：`lua_pop(1)` 之后 `-2` 已经不是 key 了 → 先取 key 再取 value 再 pop。
8. `LuaScript` 不能再 bind `set_source_code` / `get_source_code`（`Script` 基类已绑，报 already has a method）。

另外四个小接口：`gs.singleton` 走 `Engine::get_singleton_object`，`gs.static` 走
`ClassDB::get_method(...)->call(nullptr, ...)`；`RenderingServer.frame_post_draw` 信号由 `gs.connect` 接（Lua 闭包
→ `CallableCustom` 子类 `CallableCustomLua`，registry `luaL_ref` 存函数）；trace/plan/state 的 JSON 用
`gs.json_parse` / `gs.json_stringify`（= `JSON::parse_string` / `JSON::stringify(v,"",sort=true)`，与 GDScript 版一致）。

验收（本机实测）：
- `luajit tests/gate.lua --script "right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120" --name demo2`
  → `ok=true exit 0`，`ssim=0.9924 phash_hd=0 roi_hud=1.0000 roi_board=0.9914`（与 GDScript 版门禁同结果档）。
- `luajit tests/selftest.lua` → SELFTEST PASS（6 夹具全对，rc=0）。
- `luajit tests/play.lua "right:60;pick;wait:60;ult" out/play_lua` / `luajit tests/movie.lua "right:30;wait:30" out/mov96 6`
  → 正常落 trace/plan/log/PNG/缩略图。
- 默认引擎路径已从官方二进制换成 `~/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64`
  （`tests/{gate,play,movie,caps,agent}.lua`、`helper/iso_game.lua`）；`ISO_GODOT=` 仍可覆盖。
- `tests/gate.lua` 的 api 层扫描从 `godot/*.gd` 改成 `godot/*.lua`（游戏脚本换语言，探针随后也全部转成 `.lua`）。
- 探针全部转完（`godot/tests/{assert,pixdiff,api_check,thumbs,caps}.lua`），**仓库里已无 `.gd` 文件**。
  `caps.lua`（27 项能力探针）用 **coroutine 复刻 `await`**：`_process` 每帧 resume 一次，`wait(n)` = yield n 次，
  `snap()` 直接取上一帧已画好的视口纹理（不用等 `frame_post_draw`）。实测 `CAPS pass=25 fail=0 na=2 total=27`，
  与 GDScript 版逐项同结果（na 两项是本机没 speech-dispatcher / 没接 MIDI 设备）。
- 为 caps 补的三个 gs 助手（`modules/luajit/lua_bridge.cpp`）：
  - `gs.const(cls, name)` → ClassDB 整数/枚举常量（`Viewport.MSAA_2X`、`Environment.BG_CANVAS`…），取不到回 nil；
  - `gs.packed(kind, v)` → `string|int32|float32|vector2|color` 返回对应 PackedArray（推回 Lua 仍是普通 table），
    `kind="bytes"` 返回**带 `godot.bytes` metatable 的盒子**（`PackedByteArray` 推回 Lua 是 string，类型会丢，
    `PacketPeerUDP.put_packet` 这类实参必须用它；`to_variant` 见 `godot.bytes` 就还原成 PackedByteArray）；
  - `RID` 推成一枚带 `godot.rid` metatable 的 userdata，`to_variant` 还原（导航 `get_navigation_map()` 这类
    返回值能直接再传回 `NavigationServer2D.map_force_update`，但**不能**在 Lua 里当对象调方法）。
  踩坑：`AnimationNodeBlendTree.add_node(name, node)` 第二参必须是 `AnimationNode`（传 `Animation` 会
  `p_node.is_null()` 报错）；Array→PackedStringArray/PackedInt32Array 的隐式转换是通的，只有 PackedByteArray 不通。

### 12.3 「大量纯计算」下沉到 C + FFI（`native/`，2026-12-31 实测通过）

分工（**别搞反**）：

| 热点 | 写在哪 | 为什么 |
|---|---|---|
| 每帧跨桥 / 写 Godot 对象（`node.position=…`、`set_shader_parameter`） | fork 的 `modules/luajit/lua_bridge.cpp` | Godot 对象是引擎内 C++，FFI 摸不到，只有 bridge 能碰 |
| **纯数值计算**（不碰对象：图像统计、空间查询、寻路、超长序列化） | **仓库根 `native/*.c` + `godot/ffi_native.lua`** | 过了 FFI 边界就只是内存+数字，不必改引擎、不必重编 12s |

已落地：`native/pixdiff.c`（`game_pixdiff_stats`：mean/changed_frac/ssim/peak，一次算完一个矩形）+
`native/build.sh`（`cc -O2 -fPIC -shared -Wall -Wextra … -lm`）+ `godot/ffi_native.lua`
（唯一的 `ffi.cdef`/`ffi.load` 点，`abi=1` 版本不符就返回 nil）。

- 引擎内**能用 FFI**（实测）：`require("ffi")` 成功，`ffi.load("…/native/libgame_native.so")` 成功并调通。
  `godot/ffi_native.lua` 自己按 `res://../native/`（引擎里）→ `GAME_NATIVE_LIB` → `./native/`（纯 luajit）找库。
- `godot/tests/pixdiff.lua` 改成**优先 C、拿不到就回退纯 Lua**（两条路输出**逐字节相同**，用 `diff` 验过）：
  640×360 一对图，`A=… B=… godot --headless --path godot --script res://tests/pixdiff.lua`
  墙钟 **0.353s → 0.167s**（省掉的 186ms 全是 Lua 像素循环；剩下的是引擎启动 167ms，
  说明像素计算已压到 ≈0）。门禁 `gate demo2` → `ok=true`，`ssim=0.9924 phash_hd=0`。
- 纪律（踩过的坑就这么避）：
  - **不许 -ffast-math**，累加顺序与 Lua 版一致（行优先、double、不减顺序）→ 结果逐位相同，golden 不用重掷；
  - C 里**不许 rand/时间/全局状态**（`sim_hash` 必须只随输入变）；跨机/跨编译器要能一致；
  - 拿不到 `.so` 时必须能回退（`pcall(require,"ffi_native")` → nil），别让 headless/别架构直接崩；
  - 别把 `ffi.cast("T*", lua_string)` 的指针存起来（字符串被 GC 就是悬垂指针）——当场用完就丢。
- 判断要不要 C：先用 `luajit` 量一遍（现成：`~/iso_gen/godot/perf/simport.lua`，2000 tick：
  `step=1ms`、`state+encode=31ms`、`sha256=9ms`）——**41ms 的 sim 不值得重写**；要 C 的是
  「几十万次循环」那种（像素统计、上千单位的空间查询/寻路）。
