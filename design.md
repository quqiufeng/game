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
tools/img_nano.sh "<prompt>" --ref <同一张角色参考图> --size 1:1 --res 4K --out ~/iso_gen/nano --prefix knight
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
| **F0** | **确定性内核**：固定 `physics_ticks_per_second`、禁 `randf()` 走自带 `RandomNumberGenerator(seed)`、帧时间禁用 `delta` 只看 tick | 确定性现在是靠约定守的（`use_fixed_seed`、`--fixed-fps`），引擎里本来就该是默认 | 同脚本跑两遍 `sim_hash` 相同（✅ 2027-01-01 改法：钉**时间基**而不是禁 delta，见 §12.1「F0 落地片」） |
| **F1** | **逐 tick 状态吐出**：内置 `dbg_state` 钩子，每 tick 序列化实体状态（canonical JSON + hash） | 现在 `sim_state` 在 Lua、`render_diag` 在 GDScript，两边得靠 trace/plan 文件配对，配错就是「对齐失败」 | 引擎直接吐 `state.jsonl`，外部零配对（✅ 2027-01-01 `--agent-state`，见 §12.1） |
| **F2** | **输入脚本化**：`--script "right:60;ult;wait:120"` 由引擎解析，注入语义输入而非真实设备事件 | 现在词表解析在 `tests/gate.lua`，换项目就得重写一份 | 引擎内置词表 + 可扩展动作注册（✅ 2027-01-01 `--agent-script` → `gs.agent_script()`，见 §12.1） |
| **F3** | **回放/轨迹**：`--replay trace.jsonl` 逐帧重放 + 循环播放，录像可换视角 | 现在回放要重启进程重跑脚本，迭代慢 | 一条命令回放任意 tick 区间（✅ 2027-01-01 `--agent-replay/--agent-range/--agent-loop`，见 §12.1） |
| **F4** | **失败归因**：失败时直接报「哪一层的哪个不变量」+ 退出码（沿用 §5 的 10–18 字典） | 归因现在在 `tests/gate.lua`，是外部脚本；引擎自带才能在引擎内部定位 | 坏输入夹具全红且分层正确（✅ 2027-01-01 两片：Lua 错误 → `AGENT_FAIL` 行 + exit 16；`gs.agent_fail` 归因通道 + 字典在引擎侧，见 §12.1） |
| **F5** | **截图/录像原生**：tick 定帧截图、`--write-movie` 与 `--headless` 不打架 | 实测 `--write-movie` + `--headless` 必崩（signal 11），这是引擎的洞不是用户的 | headless 出帧不崩（✅ 2027-01-01 已修：见 §12.1「F5 第一片」） |
| **F6** | **能力自省**：`--caps` 内置 27 项探针（现在 `godot/tests/caps.lua`） | 换版本/换分支第一件事就是跑它，不该由项目各自维护 | 打印 `{pass,fail,na,results}`（✅ 2027-01-01 第一片：`--agent-op about` 引擎自述 agent 面；27 项设备探针仍跑项目 `caps.lua`（`--agent-op caps`） |
| **F7** | **golden 基线**：图片 diff = mean/peak/changed_frac/ssim/phash/roi（现在 `godot/tests/pixdiff.lua`）+ `--bless` | 视觉回归是通用需求，每个项目重写一份是浪费 | 一条命令比图、给 ROI 数值（✅ 2027-01-01：diff 已进引擎 `--agent-op diff`（进程内跑 pixdiff.lua，少一次启动）；`--bless` **有意留在项目**——golden 的命名/目录/「画面为什么变了」是项目约定与交付纪律，见 §8.3，挪进引擎反而没了把关 |
| **F8** | **agent 直连**：一个 MCP/CLI 口，`gate/sim/play/shot/diff/movie/caps` 返回三元组（§4.3） | 现在封在 lite 工具 `helper/iso_game.lua` 里，换个 agent 就得再写 | 任意 agent 一次调用拿到 `{ok, failed_gate, exit_code, …}`（✅ 2027-01-01 `--agent-gate` + `--agent-op sim|diff|play|shot|movie|thumbs|caps`，全部进引擎，见 §12.1） |

**不做的**：把玩法规则挪进引擎（GDScript 不写规则这条是对的，别为了省一层就破坏）；
用引擎物理/导航当玩法真值（破坏确定性）；导出打包（是另一个问题，别混进来）。

**保留的底牌**（分叉后直接搬，别重写）：Lua 真值/引擎投影分离、八层门禁归因、`caps.lua` 27 项探针、
`render_diag` 契约、素材链（§10）——它们已经验过了，分叉只是把地基换掉，上层照用。

**F5 第一片（2027-01-01，已修）：`--write-movie` + `--headless` 必崩 signal 11**
- 根因：`servers/movie_writer/movie_writer.cpp` `MovieWriter::add_frame()` 取
  `viewport_get_texture(viewport_find_from_screen_attachment(MAIN_WINDOW_ID))` → headless（dummy 渲染器）
  没有屏幕附着视口 → RID 是空的 → `texture_2d_get()` 返回 null Image → 下一行 `vp_tex->get_size()` 直接段错误。
- 修法（补丁 `~/iso_gen/godot/patches/0002-movie-headless-guard.patch`，只改这一个文件）：
  `main_vp_texture.is_null()` 与 `vp_tex.is_null()` 两处早退 + `WARN_PRINT` 一次（「headless display has
  no viewport texture - frame capture skipped」），不写帧但不崩。
- 判据：`godot --headless --path godot --fixed-fps 60 --write-movie <p>.png --quit-after 30` → **rc=0**
  （原来 134/139 core dump），日志里那一条 WARNING 之后引擎正常跑完整局；**带显示的正常录像不受影响**
  （`luajit tests/movie.lua …` → `THUMBS OK frames=31`），`gate --name demo2` → ok=true ssim=1.0000。
- 增量编（13~19s）：`cd ~/iso_gen/godot/godot-4.8-stable && ~/iso_gen/godot/.venv-scons/bin/scons -j6
  platform=linuxbsd target=editor debug_symbols=no linker=mold accesskit=no c_compiler_launcher=ccache
  cpp_compiler_launcher=ccache progress=no`。**改完 C 必须重编**（编的是 bin/ 下那个 162MB 的二进制）。
- 说明：headless 下渲染器是 dummy，本来就没有可截的画面 —— 这一片的目标是「不崩、不吞错」，
  要真出帧仍然得用有显示的驱动；下一步若要 headless 真出帧得走 offscreen Vulkan（尚未做）。

**F8 第三片（2027-01-01）：`--agent-op movie|thumbs|caps` —— F8 的全部子命令进引擎，iso_game 只剩壳**
- `movie`：同 shot/play 的路子（VM 里跑 sim 写 trace/plan → set env），额外
  `Engine::set_write_movie_path(outdir+"/frame.png")` + 自己 `MovieWriter::find_writer_for_file`
  → 正常启动时 `movie_writer->begin()` 就会录。判据：`xvfb-run … --agent-op movie --agent-script "wait:20"`
  → rc=0，outdir 里 61 帧 `frame*.png` + trace/plan。
- `thumbs`：内嵌 VM 跑项目的 `godot/tests/thumbs.lua`（`run_agent_scenetree`：`self.quit` 壳 + `_initialize`）。
  没有命令行 user args → 用环境变量 `AGENT_THUMBS_DIR/AGENT_THUMBS_N` 兜底（thumbs.lua 加了三行）。
  判据：`--headless --agent-op thumbs --agent-out <movie dir>` → `THUMBS OK … frames=61 picked=12 grid=1280x540`。
- `caps`：`agent_op == "caps"` 时把 `script` 设成 `res://tests/caps.lua`（引擎按普通 `--script` 路径跑探针）。
  **坑（顺序）**：这行必须在 `main_scene` 解析**之前**（`Main::start` 里 `if (script.is_empty() && game_path.is_empty())`），
  否则 `game_path` 也被填上 → 游戏场景和探针**都**启动，日志冒出游戏自己的 `ERROR: TRACE 未设置`。
  判据：真显示 `godot --path godot --agent-op caps` → rc=0 `CAPS PASS pass=25 fail=0 na=2`。
- **xvfb 下 caps 是 23/2**（`tween` / `physics_characterbody2d` 挂）—— `luajit tests/caps.lua` 包 xvfb 也**同样 23/2**，
  所以是显示环境的事，不是这一刀引入的；测 caps 用真 DISPLAY。

**F8 第二片（2027-01-01）：`--agent-op <sim|diff|play|shot>` —— 一个进程里跑完 L0+投影**
- 复用 `--agent-script` / `--agent-out`，新增 `--agent-a` / `--agent-b`（diff 的两张图）。
- 三个 `luajit` 脚本不用再起第二个进程，全靠 `LuaBridge::run_agent_lua(path, args)`（造 `arg` 表
  → `luaL_loadfile` → `lua_pcall`，和 `run_agent_gate` 同一套路）：

| op | 引擎做什么 | 判据（实测） |
|---|---|---|
| `sim` | 把 `sim/run.lua` 塞进内嵌 VM（`--script S --json --replay --out DIR`） | rc=0，stdout 末行是 state JSON（`sim_hash=2521e9…`），并打 `REPLAY OK` |
| `diff` | 走 `run_agent_pixdiff`：设 `A`/`B` 环境变量 + 造一个 `self = {quit=os.exit}` 壳 → 载项目 `godot/tests/pixdiff.lua` → 调 `_initialize()`（比原来 `--headless --script res://tests/pixdiff.lua` 少一次进程启动） | rc=0 + `PIXDIFF {"changed_frac":0,…,ssim":1,…}` |
| `shot` / `play` | 先在 VM 里跑 `sim/run.lua` 写 `trace.jsonl`/`plan.json` 到 outdir，再 `set_environment(TRACE/PLAN/OUT)` + `fixed_fps=60` → **接着走正常启动**（项目 main.lua 读到 env 就投影、抓图、自己退出） | `xvfb-run -a godot --rendering-driver vulkan --path godot --agent-op shot --agent-script "wait:40" --agent-out DIR` → rc=0，DIR 里 `a.png`（**std 42.7** 真画面）、`trace.jsonl`、`plan.json`；日志 `[godot] shot … tick=60 640x360` |
- **坑**：`shot` 必须给真显示（`xvfb-run` + vulkan）；`--headless` 是 dummy 渲染器，rc=0 但**不写 png**
  （`ls DIR` 只有 trace/plan）——这和「headless 没像素」是同一件事。
- **坑**：`diff` 的 `A`/`B` 用相对路径会 `PIXDIFF_ERR 打开失败`：引擎 cwd 在 `--path godot/` 下，
  传绝对路径。
- 回归：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`；`tests/caps.lua` → pass=25 fail=0 na=2。

**F8 落地片（2027-01-01）：`--agent-gate` —— 引擎自己的三元组入口（不再依赖 lite 的 iso_game 工具）**
- 分工：**接口归引擎，层判据归项目**。引擎负责「一条命令 → 一行 JSON + 固定退出码」这条契约，
  八层的实际检查仍是项目的 `tests/gate.lua`（判别器与 selftest 夹具不动）。
- 实现（`main/main.cpp` + `lua_bridge.cpp`）：`--agent-gate <script> [--agent-name N] [--agent-out DIR]`
  在 `ScriptServer::init_languages()` 之后、主场景之前：把 gate 脚本路径按项目约定
  `ProjectSettings.globalize_path("res://") + "../tests/gate.lua"` 拼出来，交给**内嵌 Lua VM**
  （`run_agent_gate()`：造一张 `arg` 表、`luaL_loadfile` + `lua_pcall`）。gate.lua 自己 `print` 三元组
  并 `os.exit(exit_code)` → 引擎进程的退出码**就是**门禁的退出码。
- 兜底：gate 脚本不存在 → `AGENT_FAIL {"gate":"api","exit_code":17,…}` + `_exit(17)`；
  gate 跑完却没 exit → `AGENT_FAIL {"gate":"log","exit_code":16,…}` + `_exit(16)`。
- 判据（实测）：
  - 正例 `--headless --path godot --agent-gate "<demo2 词表>" --agent-name demo2 --agent-out <dir>`
    → **rc=0** + 一行 `{"ok":true,"failed_gate":null,"exit_code":0,…,ssim=1.0000 phash_hd=0}`。
  - 反例（换个词表但沿用 golden 名 demo2）→ `{"ok":false,"failed_gate":"visual","exit_code":18,…}`
    且符号/退出码一致（失败直接归因到层）。
- 回归：`tests/caps.lua` → pass=25 fail=0 na=2。

**F6 第一片（2027-01-01）：`--agent-op about` —— 引擎自述 agent 面（换版本第一件事）**
- 动机：新会话/新分支最想知道的是「这个二进制到底有哪些 agent 能力」，原来是 grep `main.cpp`。
- 实现：`agent_op == "about"` → 一行 JSON + `_exit(0)`，不启动任何服务/场景（`--headless` 也秒回）：
  `{"ok":true,"exit_code":0,"engine":"godot","version":…,"fork":"lite-agent","features":{deterministic,seed,probe,timeline,state,script,replay,gate,fail_reason,headless_movie},"ops":[…],"flags":[…],"lua":{"gs":[agent_script,agent_replay,agent_fail,agent_exit_code,bulk,json_parse,json_stringify]}}`
- 判据：`godot --headless --path godot --agent-op about` → rc=0，stdout 恰好 1 行 `AGENT_ABOUT {…}`
  （实测 features 10 项全 true、ops 9 个、flags 15 个）。
- 说明：27 项**设备**探针（shader/物理/音频…）仍是项目的 `godot/tests/caps.lua`，由 `--agent-op caps` 跑；
  `about` 只描述**引擎自带的 agent 面**，两者不重叠。

**F4 第二片（2027-01-01）：`gs.agent_fail(gate, note)` —— 归因字典与通道移到引擎，判据仍归项目**
- 分工：**退出码字典（10–18 / 124 / 139）和 `AGENT_FAIL` 行格式归引擎**；「哪一层红了、note 写什么」
  仍是项目的判据（`tests/gate.lua` 八层检查一字未改）。
- 实现：`lua_bridge.cpp` 加 `agent_exit_dict[]` + `agent_gate_exit_code()`，暴露两个 Lua 函数：
  - `gs.agent_fail(gate, note)` → 打一行
    `AGENT_FAIL {"gate":"visual","exit_code":18,"note":"SSIM=0.9300 < 0.98 (golden=demo2)"}`
    + `fflush`，**返回**退出码（不自己退出——调用方还要先打自己的三元组行）；
  - `gs.agent_exit_code(gate)` → 查字典（不认识 → 1）。
  `tests/gate.lua` 收尾处：三元组 JSON 打完之后，`if not ok and gs and gs.agent_fail then`
  走引擎通道，并用返回的码覆盖本地 `EXIT` 查表。
- 回退纪律还在：纯 `luajit tests/gate.lua` 下没有 `gs`，那条 if 不成立，行为与改前**逐字节相同**。
- 判据（实测，`--agent-gate` 跑在引擎里）：
  - 正例 → rc=0，**0 行** `AGENT_FAIL`，三元组 `"ok":true`
  - 反例（换词表沿用 golden 名 demo2）→ rc=18，一行
    `AGENT_FAIL {"gate":"visual","exit_code":18,"note":"SSIM=0.9300 < 0.98 (golden=demo2)"}`
    与三元组里的 `failed_gate`/`exit_code` 一致
  - 纯 luajit：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`（不变）

**F4 第一片（2027-01-01）：Lua 运行/编译错误 → 引擎自己报「哪一层 + 退出码」**
- 症状（改前）：`lua: … error running …` 只是一行 `ERR_PRINT`，进程**照样 exit 0**；归因全靠外部
  `tests/gate.lua` 去 grep 日志。跑一次引擎的 agent 拿不到任何结构化失败信息。
- 改法：`modules/luajit/lua_bridge.cpp` 加 `report_agent_fail(gate, exit_code, note)` ——
  只打**一行**、`fflush`、然后 `SceneTree::quit(exit_code)`（无树时 `OS::set_exit_code`），并加
  `agent_fail_reported` 幂等闸（一处错不再刷屏）。三处错误路径接上（都是 `log` 层 = 16）：
  `lua_instance.cpp` 的编译错 / `lua_pcall` 运行错 / 方法调用错，`lua_script.cpp` 的语法检查错。
- 判据：写一个 `--@base SceneTree` 且 `_process` 里 `error("boom")` 的脚本 →
  `rc=16` + stdout 一行
  `AGENT_FAIL {"gate":"log","exit_code":16,"note":"lua _process() error: … boom from lua"}`。
- 回归：`gate --name demo2` → `ok=true ssim=1.0000`；`gate --bad swallow_log` → 仍 `failed_gate=log
  exit_code=16`；`tests/caps.lua` → `pass=25 fail=0 na=2`。
- 坑（编译）：`lua_script.cpp` 原来没 include `lua_bridge.h`（用 `LuaBridge::` 要补），
  `lua_bridge.cpp` 用 `OS` 要 `#include "core/os/os.h"`、用 `SceneTree` 要
  `#include "scene/main/scene_tree.h"`；都是 .cpp 内的 include，不碰 core 头（全量重编 6m38s 的坑见 F0 小节）。

**F0 落地片（2027-01-01）：确定性钉在「时间基」上，**不禁 delta**（用户要求：不能和引擎的 delta 驱动冲突）**
- 设计：不动 `Main::iteration` 的 delta 驱动、不要求玩法代码「别看 delta」。只把**喂给引擎的时间源**钉成常数，
  delta 驱动的物理/动画/粒子照原样跑，但因为 delta 恒定 + 步数恒定，结果就是确定的。
- `--agent-deterministic` 现在一次钉 6 个旋钮（全在 `main/main.cpp` 一个文件）：
  `fixed_fps=60`（`MainTimerSync` 每帧发 1/60 的 process_step）、`physics_ticks_per_second=60` +
  `max_physics_steps_per_frame=1`（**恰好 1 步/帧**）、`physics_jitter_fix=0`（不抖）、
  `delta_smoothing=false`（不经平滑/平均，delta 就是 1/60）、`Math::seed(agent_seed)`（全局 RNG 定种，
  `randf()/randi()` 确定）、`max_fps=60` + vsync 关。
- 新增 `--agent-seed <N>`（默认 20270101），要换随机流就改这个数。
- **`Math::randomize()` 在确定性下是空操作**（2027-01-01 补）：`core/math/math_funcs.cpp` 里加
  `static bool random_locked`（`--agent-deterministic` 时置 true），`randomize()` 直接 return；
  `Math::seed(n)` 仍可用（显式种子本身就是确定的）。`--agent-probe` 多吐 `random_locked` 字段
  （开 flag = true / 普通 = false）。→ 于是「约定」清零：玩法代码调 randomize() 也破不了确定性。
  **坑（编译时间）**：别把开关声明写进 `core/math/math_funcs.h` —— core 头一改全量重编 **6m38s**；
  改用 `math_funcs.cpp` 里 `namespace LiteFork { set_random_locked(…) }` + `main/main.cpp` 里前置声明，
  只编 2 个 cpp，**16.5s**（增量编从 13s 涨到 16.5s 是因为连 core 库一起重链，正常）。
- `--agent-probe` 现在把这几个旋钮也吐出来（`max_physics_steps_per_frame / delta_smoothing /
  agent_deterministic / agent_seed / fixed_fps`），agent 可自查而不必猜。
- 判据（都实测）：
  - 同命令跑两遍 `--agent-deterministic --write-movie`（xvfb + vulkan，40 帧）→
    **40 帧 PNG 逐字节相同**（35 帧 md5 汇总 `e93744f9…` 两次一致）。
  - 不开 flag 的普通模式**没被动过**：probe 里 `jitter_fix=0.5 / max_fps=0 / max_physics_steps=8 /
    delta_smoothing=true / fixed_fps=-1`（对照开 flag 的 `0.0 / 60 / 1 / false / 60`）。
  - 门禁：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`；`tests/play.lua` 普通模式出帧正常（std 42.7）。

**F1/F2/F3 落地片（2027-01-01）**：三个 `--agent-*` 开关，把「词表解析 / 逐帧状态 / 区间回放」从项目脚本挪进引擎。
补丁改了三个文件（`main/main.cpp`、`modules/luajit/lua_bridge.cpp`、`modules/luajit/lua_instance.cpp`），增量编 ~13s。

| 开关 | 引擎做什么 | Lua 侧怎么用 | 判据 |
|---|---|---|---|
| `--agent-script "<词表>"` | **C++ 解析** `"right:60;pick;ult"` → 数组 `{cmd,arg}` | `gs.agent_script()` 返回 `{n=4, {cmd="right",arg="60"}, …}`（`gs.json_parse` 都不用） | 启动日志 `[godot] agent_script n=4 first=right:60` |
| `--agent-state <path>` | 每帧调一次 Lua 钩子 `_agent_state()`，把返回值写成 `{"frame":N,"tick":T,"state":<钩子返回的 JSON>}` 一行 | `main.lua` 里定义 `function _agent_state() return gs.json_stringify({sim_state=…,sim_hash=…,render_diag=…}) end` | `st.jsonl` 行数 == 帧数；每行有 `state.sim_hash` |
| `--agent-replay <trace> [--agent-range a:b] [--agent-loop]` | 引擎持有 trace 路径 + 区间 + 循环标志 | `gs.agent_replay()` 返回 `{path,from,to,loop}`；`main.lua` 的 tick 推进按 `replay_from/replay_to/replay_loop` 夹 | `--agent-range 100:130 --write-movie` → **32 帧**（100..130 + 末帧）；`--agent-loop` 跑到被 kill（1284 帧没自己停） |

**坑（F1 必读）**：Lua 脚本是用 `lua_setfenv` 跑的，**全局不在 `_G` 里** →
C++ 里 `lua_getglobal(L, "_agent_state")` 永远拿不到。修法：`LuaInstance::create_env()` 在
`lua_pcall` 之后从 env 里取 `_agent_state`，存到 registry 键 `"godot.agent_state_fn"`；
`LuaBridge::call_agent_state()` 用 `lua_getfield(L, LUA_REGISTRYINDEX, "godot.agent_state_fn")` 取。
（症状：`--agent-state` 的文件被建出来但 **0 行**、没有任何报错——因为 `lua_getglobal` 只是拿到 nil。）

门禁复验：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`；`tests/selftest.lua` → PASS。

**F5 第二片（2027-01-01 实测）：headless 真出帧 = `xvfb-run`**（引擎不用改）：
`xvfb-run -a godot --rendering-driver vulkan --path godot --fixed-fps 60 --write-movie out/x.png --quit-after 10`
→ rc=0、10 张 640x360 真画面（`std≈43`，不是黑帧）。`--display-driver headless` 是 dummy 渲染器，
永远没有像素；要有像素就得给它一个 X 显示（Xvfb 就是最小的那个）。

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
  （F2/F4 已于 2027-01-01 落地，见 §12.1 各「落地片」小节。）

**启动账本（2027-01-01 结账：boot 已拆到毫秒级，剩下的都不值得动）**

`[boot] total` 现在是 **106ms**（原 286ms），四段全部量清：

| 段 | ms | 还能砍吗 |
|---|---|---|
| `trace_parse`（7.4MB / 2001 行） | **61** | 已两刀 240→61；剩 read 4 + json_parse ~57，再压要重写表构造（省 ~20ms，不值） |
| 素材加载（49 个 PNG：16 走 + 16 攻 + 16 特效 + 地图 1152×648） | **33** | PNG 解码，I/O+解码硬成本 |
| `_build_scene`（建 ~30 个节点 + TileMap 80 格 + 音效 WAV） | **11** | 已很小 |
| plan_parse | 0 | — |
| （引擎侧，不在 boot 里）Vulkan/窗口初始化 | **~600** | 引擎固定成本，见第五刀 |

- 结论：**项目侧启动可优化空间到此为止**（106ms 里 61ms 是 JSON、33ms 是 PNG 解码）。
  墙钟 ~860ms 的其余 ~600ms 是 Vulkan init，不是我们的代码。
- 测量手法（下次要拆 boot 就照抄）：`os.clock()` 打点分三段，临时 `print` 跑一次 bench 再还原——
  **不改提交内容**（本次临时补丁已还原，工作区干净）。

**第七刀（2027-01-01）：`FastJsonParser` 数字快路径（Clinger exact path）→ trace_parse 再砍 30ms**

- 上一条留的话：「剩 90ms = read 4ms + json_parse 81ms（640k 数字 + 80k 表），要再压得动 strtod」。
  拆开量（纯数字数组 2MB / 502251 个数）：**parse 33ms**，即数字解析占 json 时间的一大半。
- 改法（`modules/luajit/lua_bridge.cpp` `FastJsonParser::parse_number_fast`）：整数/定点小数、
  尾数 ≤ 2^53、小数位 ≤ 22 → `(double)mant / P10[frac]` 就是**正确舍入**的结果（Clinger exact path），
  不用 strtod（它每次都过 locale + 长串扫描）。**只吃它确定的那部分**：带指数 `e`、尾数超 2^53、
  或没扫到数字 → `return false` 原路回 strtod，语义不变。
- 正确性判据（两条，都是硬数据）：
  1. 独立 C 夹具拿 trace 里**全部 502251 个数字 token**逐个与 `strtod` 比 `memcmp` →
     **handled 100.0% / mismatch 0**（逐位相同，不是「差不多」）；
  2. 引擎内 `gs.json_parse` 解析同一批数字 → FNV 对 `%.17g` 结果与纯 luajit 参照值 **都是 `351764bc`**。
- 数字（三次）：`trace_parse 90 → 60 / 64 / 64ms`；2MB 纯数字数组 parse **33 → 12ms**（2.75x）；
  `frame_avg` 不变（553–578us，都在 ±5% 噪声里）。
- 门禁：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`；
  `tests/selftest.lua` → PASS；增量编 12s。
- 坑：`P10[23]` 放在类内要写 `static constexpr`（写 `static const` 报
  `'constexpr' needed for in-class initialization`）。

**第六刀（2027-01-01）：trace_parse 240ms 里 151ms 是那行 `line:match("^%s*(.-)%s*$")`**

- 定位（先拆成本，别猜）：写了个探针（引擎里 `--script`）把 boot 的三步分开量 ——
  `read=4ms / gs.json_parse 全量=81ms / 遍历=0~1ms / 单量那行 pattern trim=**151ms**`。
  240ms 里 **62%** 是每行一次「去掉首尾空白」的 Lua pattern：`(.-)` 要把 3.7KB 行整条复制一遍
  再扫一遍 pattern（2001 行 = 7.4MB 复制 + 7.4MB 扫描），比 JSON 解析本身还贵。
- 为什么可以直接删掉：`gs.json_parse` 走的是 `FastJsonParser`，`parse_value()` 开头 `ws()`、
  收尾也 `ws()` + 比对 `P.p == P.end`，**首尾空白它自己吃**；`f:lines()` 已经剥掉了换行。
- 改法（`godot/main.lua` trace 解析循环，占 3 行）：只看首字节 ——
  `local c0 = line:byte(1)`；只有 `c0` 是 32/9（真的以空白开头）才走老的 trim；空行直接跳。
  常见行（`{"sim_hash":…`）这条 path 上**一个 pattern 都不跑、一次字符串拷贝都没有**。
- 数字（2001 帧 × 40 单位 7.4MB，三次）：`trace_parse 240ms → 90 / 91 / 90ms`（-62%），
  `[boot] total 286ms → 135ms`；`frame_avg` 不变（556/547/569，都在 ±5% 噪声里，本来就是启动期成本）。
- 门禁：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`（画面逐字节未变）；
  `tests/selftest.lua` → PASS。
- 剩下的 90ms 拆开看是 `read 4ms + json_parse ~81ms`（640k 个数字 + 80k 个单位表），
  要再压得动 FastJsonParser 的数字快路径（`strtod`）—— 现在的量级已不是瓶颈，先记着不做。

**第五刀（2027-01-01，负结果：draw 段已到引擎地板，别再去砍节点数）**

先立规矩：`--agent-timeline` 的 `draw_us` 是**从 process_begin 累积的**（`agent_t_draw = ticks -
process_begin`），所以 **draw 相位 = draw_avg − loop_avg**，别把 loop 的那份重复算进去。

实测（2001 帧 × 40 单位，`ISO_AUDIO=0`，每档 2~3 次）：

| 配置 | frame_avg | loop_avg | draw 相位 |
|---|---|---|---|
| 压测基线 | 533–585（三次 561/585/560） | 216–239 | **313–337us** |
| 去掉棋盘 80 格（临时补丁，已还原） | 595 | 252 | 332us → **没变化** |
| 单位血条 bg/fg 隐藏（80 个 ColorRect，临时补丁，已还原） | 493–550 | 208–232 | ~277–307us（贴噪声边） |
| `nout`（0 单位，200 帧） | 380 | 141 | **222us** |

- 结论 1：**draw 相位有 ~222us 的地板**（640×360 Vulkan present + RenderingServer flush），
  与画出多少格/多少节点几乎无关 —— 砍节点数这条路到此为止（棋盘 80 格拆掉都没量出差别）。
- 结论 2：40 个单位只带来 ~100us（≈2.5us/单位，4 节点/单位 ≈ 0.6us/节点）；
  要再压得把「4 节点/单位」压到 2（血条 bg+fg 合一个 shader/自绘节点），收益 ~25us（4%）,
  而且要**逐字节同画面**才算数 → 性价比低，先不做。
- 结论 3：**run 间噪声 ±5%**（同配置 533→585），单次拿来下结论会骗自己（本轮就骗了一次：
  「去棋盘更慢」其实是噪声）。小于 5% 的效果必须 3 次取中位数。
- 启动侧的墙钟（`tiny_trace` 2 行也要 0.86s）：`--agent-op about` 0.126s、`--headless` 全程 0.265s、
  带窗口 0.86s → **~600ms 是 Vulkan/窗口初始化**，引擎固定成本；剩下能砍的只有
  `trace_parse 232ms`（7.4MB，FastJsonParser 已砍过一轮 546→232）。

**第四刀（2027-01-01）：`nodes`（ObjectDB 对象数）是压测里的隐藏成本——查到最后是音频 backlog**
- 症状：2001 帧 × 40 单位压测，`--agent-timeline` 的 `nodes` 从 **1962 涨到 3933**（≈ +1/帧），
  `draw_avg` 557us；改前一直以为是节点数，其实是**对象数**（`nodes = ObjectDB::get_object_count()`）。
- 定位手法（可复用）：拿 trace 逐字段做减法，看「哪一列变了才涨」——
  - 把 trace 的 `units` 清空 → 仍然涨（**不是单位/节点**）
  - 把 `player.x` 冻住 → 仍然涨（不是相机/玩家移动）
  - 把 `resource` 钉成 0 → **不涨了**（1630→1631）→ 锁定 `res > prev_res` 那条分支
  - 那条分支只做两件事：`_play_sfx(sfx_kill)` 和 `_emit_burst(...)`；
    `ISO_AUDIO=0` 一关音频 → **不涨**（1676→1625）→ 是 `sfx.play()` 的对象
- 结论：不是泄漏，是**快进压测时实时音频混音跟不上** —— `AudioStreamPlayback` 在
  `AudioServer::playback_list` 里排队，2001 帧在 ~1s 墙钟里跑完，音频只混了 ~90 个 chunk。
  真实游玩（实时）不会积；**压测/门禁不需要音频**。
- 处置：`~/iso_gen/godot/perf/bench.sh` 加 `export ISO_AUDIO=${ISO_AUDIO:-0}`（项目侧 `main.lua`
  本来就支持 `ISO_AUDIO=0`，一行都不用改）。**压测数字由此前的 565.8us 变为 533–541us**
  （`loop_avg` 235.7→216、`draw_avg` 557→525），`nodes` 全程持平。
- 教训：`nodes` 字段涨 = **对象数**涨，先按「每帧多一个对象」去查那个分支，不要先怪节点/渲染。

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
  - 拿不到 `.so` 时必须能回退：**判 `nat.available`**（false = 全桩表，每个包装函数返回 nil），
    原因在 `nat.err` —— 别判 `if nat then`（LuaJIT `require` 拿到 nil 会把 `package.loaded` 置 true，
    调用方拿到的是 boolean）；
  - 别把 `ffi.cast("T*", lua_string)` 的指针存起来（字符串被 GC 就是悬垂指针）——当场用完就丢。
- 判断要不要 C：先用 `luajit` 量一遍（现成：`~/iso_gen/godot/perf/simport.lua`，2000 tick：
  `step=1ms`、`state+encode=31ms`、`sha256=9ms`）——**41ms 的 sim 不值得重写**；要 C 的是
  「几十万次循环」那种（像素统计、上千单位的空间查询/寻路）。

### 12.4 已动手：编辑器 agent（`luajit tests/editor.lua`，2026-12-31 实测通过）

**做什么**：让 agent 像人一样操作 Godot 编辑器——开场景、看节点树、读/写节点属性（= Inspector）、
加/删节点（= 场景树）、存盘。一条命令 → 一行 JSON + 固定退出码：

```bash
luajit tests/editor.lua "open:res://main.tscn;tree;get::position;set::position=vec2:11,22;add::Node2D:AgentAdded;save:res://out_x.tscn"
# → EDITOR PASS pass=7 fail=0 ops=7（退出码 0）
```

**怎么通的路**（为什么它成立）：
- 入口：`godot --headless --path godot --editor --script res://tests/editor_agent.lua` —— `--script`
  给的 Lua 脚本（`--@base SceneTree`）**在编辑器进程里当主循环**：`main.cpp` 里 `editor` 分支仍会
  `memnew(EditorNode)` 挂到 `sml->get_root()`，而 `sml` 就是这个 Lua SceneTree。
- API：`gs.singleton("EditorInterface")` 直接拿到编辑器单例（`editor/register_editor_types.cpp`
  注册进 `Engine::Singleton`），于是 `open_scene_from_path` / `get_edited_scene_root` / `save_scene*`
  都能从 Lua 调；节点读写走已有的 `node.get/set` + `gs.new(Class)` 桥。
- **必须的引擎补丁**（`modules/luajit/lua_script.{h,cpp}`）：`is_tool()` 读源码里的 `--@tool` 注释，
  `can_instantiate()` 在 `Engine::is_editor_hint()` 且非 tool 时返回 false（与
  `GDScript::can_instantiate` 同义）。**不补会怎样**：编辑器打开 main.tscn 就把 main.lua 的
  `_ready` 跑起来 → `TRACE 未设置` → 游戏脚本 `quit(2)`，编辑器直接死（实测 rc=2）。
  编辑器 agent 脚本自己写 `--@tool`（+ `--@base SceneTree`）才允许在编辑器里实例化。
- 词表（`godot/tests/editor_agent.lua`，`;` 分隔，**按 verb 切不按 `:` 切**——值里有 `vec2:1,2`、`res://`）：
  `open:<path>` / `tree` / `get:<node path>:<prop>` / `set:<node path>:<prop>=<value>` /
  `add:<parent>:<Class>:<name>`（`add_child` + `set owner` 才写得进 .tscn）/
  `del:<node path>` / `save` / `save:<res path>`（另存）。node path 相对被编辑场景根，`""` 或 `"."` = 根。
  - **撤销栈**：`uset:<path>:<prop>=<value>` 与 `set` 同义但走 `EditorInterface.get_editor_undo_redo()`
    → `create_action("agent: set <prop>", MERGE_DISABLE, null, false, true)` + `add_do_property`
    + `add_undo_property(旧值)` + `commit_action(true)`；`undo` / `redo` 拿
    `get_editor_undo_redo().get_history_undo_redo(get_object_history_id(scene_root))` 的 `UndoRedo`
    调 `undo()/redo()`（**不是** manager 上的 undo——manager 没有 undo 方法）。
    实测 `uset position=vec2:3,4` → `undo` → `position=vec2:0,0` → `redo` → `vec2:3,4`。
  - **选中/检视**：`select:<path>` / `sel`（`get_selection().clear()+add_node()` / `get_selected_nodes()`）、
    `inspect:<path>`（`edit_node()`）。踩坑：`root.get_path_to(n)` 返回 **NodePath 标记表**（真值在 `.path`），
    直接 `tostring()` 会打出 `table: 0x…`；`sel` 里要 `np.path`。
  - **编辑器截图**：`shot:<abs png>` = 根视口 `get_texture().get_image().save_png()`。
    **要 DISPLAY**（`--headless` 下 `get_image()` 为 nil → 返回 `ok=false`，不算失败退出）；
    实测 `godot --path godot --editor --script res://tests/editor_agent.lua` 出 2560×1381 的编辑器窗口图
    （2D 视图空场景 —— 因为 main.lua 不是 tool，场景树里的节点都是运行时建的）。
- 输出：`ED {json}` 一行（`{ok, pass, fail, ops, results:[…]}`）+ 可选 `ED_OUT` 文件；
  `tests/editor.lua` 是 LuaJIT 包装（像 `tests/caps.lua` 那样跑 godot 并解析 `ED {...}`，用
  `sim/game/json.lua` 解码，**别用 loadstring 解 JSON**：JSON 的 `:` 不是 Lua 语法）。
- 副作用（已进 `.gitignore`）：编辑器跑一次会写 `godot/.godot/`、`*.uid`、`assets/*.png.import`；
  我们的运行时用 `Image.load(globalize_path)` 直读 PNG、不走 import 流水线，所以这些都不入库。
  **坑**：编辑器还会**重写 `godot/project.godot`**（把我们的注释换成它的模板头、并**删掉
  `display/window/stretch/mode="disabled"`** 这类它不认识的键）→ 跑完编辑器必须
  `git checkout godot/project.godot` 还原（或干脆让 project.godot 只留编辑器认识的键）。
- 判据：`tests/editor.lua` 的 ops 全 ok（`EDITOR PASS`）；改完引擎后 `gate demo2` 仍
  `ok=true ssim=0.9924 phash_hd=0`、`tests/assert.lua` ASSERT PASS（`can_instantiate` 只在 editor hint
  里收紧，运行时不受影响）。

### 12.5 素材链实测打通（Nano → 4×4 表 → C 切片 → 素材门禁，2026-12-31）

**走通的那条路（角色形象能锁住）**：SD 那条链锁不住形象（实测 prompt 写 chibi 银甲骑士，
出来的却是 toonyou 底模的动漫红白女 + 红色 blob 背景）→ 改成 **Nano 出 4×4 接触表**，
一次调用 16 帧、形象天然一致（同一张图内）。

| 步 | 命令 | 实测 |
|---|---|---|
| 1 Nano 出 4×4 表 | `tools/img_nano.sh "<重绘 4x4 表的 prompt>" --ref <SD 16 帧拼的表> --ref <单张角色图> --size 1:1 --res 4K --n 1 --out DIR --prefix knight_sheet` | 4096×4096 PNG、16 个走姿、同一角色、白底（`out/gen_test/nano_sheet4x4.png`）|
| 2 出 4K 表要的输入 | `godot --headless --path godot --script res://tests/thumbs.lua -- <dir> 16 out.png` | 16 帧 512→4×4 1280 网格（当 `--ref` 用）|
| 3 切片 | `luajit tests/slice.lua <sheet.png> --out DIR --name knight` | `SLICE OK … cell=96x160 scale=0.1529` |
| 4 素材门禁 | `luajit tests/slice.lua --check <dir>` | `SLICE CHECK PASS frames=16 opaque_min=37.8% motion=25.07` |

- **为什么切片要下沉 C**（`native/slice.c` + `godot/ffi_native.lua`，ABI 版本 1→2）：
  4096² 表 = 16M 像素，逐像素抠白底求包围盒/双线性缩放，Lua 要几秒、C 是 60ms 级。
  `game_slice_bbox`（白底判定 min(r,g,b)≥bg_thresh=238，16 级软过渡，返回包围盒+不透明像素数）
  与 `game_slice_frame`（**统一 scale** 缩进 96×160、脚底贴底、水平居中、alpha 加权双线性防白边）。
  两帧共用同一 scale → 走路不会一帧大一帧小（实测 16 帧 bbox 高 932~974 → 同一个 0.1529）。
- **素材门禁**（`godot/tests/asset_check.lua` + `tests/slice.lua --check`，判别器自证 = `asset_mutate.lua`）：
  判据 5 条 —— manifest 的 `frame_count`==帧数 / 每帧尺寸==cell / 非空白（不透明≥1%）/
  相邻帧有变化（平均差≥0.5）/ 脚底对齐（最低不透明行极差≤1px）。
  坏夹具实测：`blank:3` → 红在「第 3 帧是空白」，`freeze:4:3` → 红在「第 4→4 帧几乎没变化」，
  正常目录 → PASS。**这条补上了之前只有 `render_diag.sprites=4`（只证明加载了）的盲区。**
  一条命令自证：`luajit tests/slice.lua --selftest` → `SLICE SELFTEST PASS (3/3 夹具红在预期那条)`
  （好目录 PASS + `blank:3` 红在「第 3 帧是空白」+ `freeze:4:3` 红在「几乎没变化」）。
- **踩过的坑**：
  1. `Image.create_from_data(..., bytes)` 传 Lua 字符串会当 String（收到 0 字节）→ 必须 `gs.packed("bytes", bytes)`；
  2. manifest 里的 `file` 存 **basename**（不存绝对路径）——存绝对路径时，把素材目录拷一份再跑坏夹具，
     会按绝对路径改到**原目录**（实测把好的那套也弄坏了）；目录由调用方拼；
  3. 引擎里 `FileAccess.open` / `Image.load` 把相对路径按 `res://` 解析 → `tests/slice.lua` 里的目录一律先转绝对路径。
- 产物：`godot/assets/knight_walk16/`（16 帧 96×160 + manifest.json + `_sheet_4k.png`，16MB）。
  **已接进 `godot/main.lua`**（2026-12-31）：`load_frames("res://assets/knight_walk16/knight_%d.png", 16)`，
  拿不到（一帧都读不到）就**回退**老的 `res://assets/knight_walk_%d.png` 4 帧，并打
  `walk=knight_walk16|legacy4`（落在 `[godot] tick0..N steps=.. sprites=.. walk=..` 那行）。
  缺素材不崩，和 `ffi_native` 的回退纪律一致。
- **画面变了（所以 golden 重掷）**：角色从 4 帧换成 16 帧、且是 4K 重绘的骑士（描边更细、脸更清），
  `gate demo2` 用旧 golden 判 `SSIM=0.9738 < 0.98` → `visual` 红；`--bless` 后
  `ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`，motion
  `mean=1.228 peak=171 changed=0.0303`（旧 golden 是 mean=1.858/210/0.0347）。
  **为什么算合法重掷**：改的是素材本身（4 帧→16 帧 + 重绘），不是去凑渲染参数。
  回退路径实测（`mv` 走 knight_walk16/ 再跑 gate）：`sprites=4 walk=legacy4`，**能跑不崩**，
  但 golden 现在是 16 帧素材的，所以回退那条会 `SSIM=0.9771 < 0.98` 判 visual 红——
  回退的承诺是「缺素材不崩」，不是「仍匹配当前 golden」（要匹配旧图得同时回退 golden）。

### 12.6 素材生成「一条命令」+ meta.json（`tests/asset.lua`，2026-12-31 实测）

**之前的问题**：这条链在文档里是 4 条命令（`img_nano.sh` → 切片 → 门禁 → meta.json），
每步都要人记参数；meta.json 一直只写在文档里没做——重出一轮就不可比（不知是提示词变了还是参考图换了）。
现在收敛成一条：

```bash
luajit tests/asset.lua gen --name knight --prompt "<4x4 表重绘提示词>" \
    --ref out/gen_test/sd_sheet4x4.png --ref out/gen_test/nano_knight.png --res 4K \
    --cols 4 --rows 4 --cell 96x160 --out out/asset_knight
# → ASSET {"ok":true,"step":"done","name":"knight","dir":…,"gen_sec":34,"meta":…/meta.json}
luajit tests/asset.lua check <dir>     # 素材门禁（= tests/slice.lua --check）
luajit tests/asset.lua meta  <dir>     # 只看 meta.json
```
退出码：0 全绿 / 1 门禁红 / 2 用法错 / 3 出图失败 / 4 切片失败。

- **实测两次**：`--res 4K`（4096²，16 帧，scale=0.1529）与 `--res 1K`（1024²，scale=0.5854，
  生成 34s）**都过门禁**（1K 那次 `opaque_min=45.7% motion=17.17`）。**1K 就够用**——切到 96×160 时
  1K 表是放大 0.59×（源格 256px → 96px），4K 表缩小 0.15×；两者肉眼差别在游戏尺寸下几乎看不见，
  而 1K 图 1.2MB vs 4K 16MB。**默认该用 1K，4K 只在要更大显示尺寸时用。**
- **meta.json 记什么**（`tests/asset.lua` 写的，回源用）：prompt / model / resolution / size /
  refs[{path,sha256}]（**参考图 md5**，锁形象的那张换了立刻看得出来）/ sheet{path,bytes,sha256} /
  slice{cols,rows,cell,ok,gate_ok} / gen_sec / created_at。仓库里的成品
  `godot/assets/knight_walk16/meta.json` 已补齐（人工写的等价内容）。
- **已知小坑**：`img_nano.sh` 的产物目录里还留着 `.last_<ts>.json`（它自己的响应存档）；
  仓库成品那份 `_sheet_4k.png` 16MB —— 以后要走「1K 版」，4K 表可以不入库（git 会把仓库撑大）。

### 12.7 入库纪律：源表不入库（16MB → 332K）

`godot/assets/knight_walk16/` 一开始把 4K 源表 `_sheet_4k.png`（16MB）也放进来。
按 §12.6 实测「1K 就够用」→ 源表**不入库**，移去 `out/gen_test/nano_sheet4x4.png`（`out/` 已 gitignore），
`meta.json` 的 `sheet.path/sha256` 指向那里并注明「源表不入库，游戏只读 knight_0..15.png + manifest.json」。
入库的只有 16 帧 96×160 + `manifest.json` + `meta.json` = **332K**（原来 16MB，-98%）。
`luajit tests/slice.lua --check godot/assets/knight_walk16` 仍 PASS（门禁只看帧+manifest，不看源表）；
`gate demo2` 仍 `ssim=1.0000 phash_hd=0`。
**理由**：帧是从源表切出来的成品，源表只是回源证据（想重切才要）——回源证据放 `out/` 或外部，
仓库里只留在跑游戏要用的东西。

### 12.8 第二套动作（攻击）也跑通：素材链对「换动作」是可复用的（2026-12-31）

同一条命令，只换提示词：
```bash
luajit tests/asset.lua gen --name knight_atk --res 1K \
    --ref out/gen_test/nano_sheet4x4.png --out out/asset_knight_atk \
    --prompt "…同角色… 16 帧挥剑：1-4 举剑过顶 / 5-8 劈下 / 9-12 收势 / 13-16 回站…"
# → ASSET {"ok":true,"step":"done","gen_sec":58,…}   SLICE CHECK PASS frames=16 opaque_min=15.5% motion=22.90
```
- 实测 58s、1K 表、16 帧、**同一角色（`--ref` 传上一套的 4×4 表）**，白底，挥剑序列连贯（举→劈→收→回站）。
- `opaque_min=15.5%`（举剑那几帧人变小/剑变细）——门禁下限 1%，仍 PASS。
- **门禁补了中位数**（2026-12-31 随后加）：`asset_check.lua` 现在算每帧不透明占比的**中位数** `opaque_median`，
  判据「中位 < 10% → 红（整张表都是空的/白底没抠掉）」。理由是**最小值只会被单帧拉低、抓不到「整表空」**；
  输出行变成 `SLICE CHECK PASS frames=16 cell=96x160 opaque_med=41.8% opaque_min=37.8% motion=25.07`（走路那套）
  与 `opaque_med=18.3% opaque_min=15.5% motion=22.90`（挥剑那套）。中位数把「正常但细」和「整表没内容」分开了。
- **成品已入库**：`godot/assets/knight_attack16/`（16 帧 96×160 + manifest + meta，200K）——
  之前只在 `out/asset_knight_atk/`（`out/` 被 gitignore），清一次 out 就没了；现在和走路那套同样规格。
  `luajit tests/slice.lua --check godot/assets/knight_attack16` → `SLICE CHECK PASS frames=16 cell=96x160
  opaque_med=18.3% opaque_min=15.5% motion=22.90`。
- **还没接进 `main.lua`**：`sim_state.units` 里没有攻击相位字段（只有 hp/id/kind/lane/max/side/x/y）。
  触发口径要等设计决定（§12.10：trace 已透出 `ev`，投影层可按它驱动纯表现量，但「什么时候算在挥剑」
  是设计决定）。**别在投影层自己编玩法规则**（§2）——所以停在这里。

### 12.9 caps 探针的 flaky 一颗（`physics_area2d`，2026-12-31 修）

**现象**：`luajit tests/caps.lua` 连跑 4 次里 1 次 `CAPS pass=24 fail=1`，
失败项 `physics_area2d: Area2D 重叠 body 数 = 0`。
**根因**：探针 `wait(4)` 等的是 **process 帧**（`coroutine.yield()` 回 `_process`），
而 `Area2D.get_overlapping_bodies()` 的重叠列表在**物理步**里刷新——两者不同步，时机不对就拿到 0。
**修法**：改成**轮询**（最多 60 帧，拿到 >0 就 break），仍是「真找到重叠才算过」，并把等待帧数写进 detail。
连跑 4 次 `pass=25 fail=0 na=2`。
**教训**：`caps.lua` 的判据是要当「换版本第一件事」用的，**flaky 的判据等于没有判据**——
遇到 `fail=1` 先怀疑探针自己的等待方式（process 帧 vs physics 帧），别急着怀疑引擎。

### 12.10 trace 透出每 tick 的事件（`ev`，2026-12-31；不改哈希、不改玩法）

**为什么**：攻击动画要接进 `main.lua` 时卡在「攻击相位从哪来」——`sim_state.units` 只有
`{hp,id,kind,lane,max,side,x,y}`，`events` 又没进 trace，投影层看不到「哪一 tick 发生了什么」，
只能自己编规则（违反 AGENTS.md §2）。先做**零风险那一半**：把 sim 的事件时间线透进 trace。

`sim/run.lua` 的 `emit_trace` 现在多写一个字段 `ev`（自上一行以来新增的事件，每条自带 `t`/`e`/`id`）：

```json
{"tick":6,"sim_state":{…},"sim_hash":"…","ev":[{"e":"pick","id":-1,"t":5}]}
```

- **哈希不含它**：`M:hash()` 只覆盖 `json.encode(self:state())`（`sim.lua`），所以 `sim_hash` 与
  门禁结果逐位不变——`gate demo2` 仍 `ok=true ssim=1.0000 phash_hd=0 motion mean=1.228 peak=171`
  （与加 `ev` 前同一行数字）。
- **`t` 才是发生时刻**：`pick`/`ult` 这类动作在 flush 之前发生（`g:act` 之后不立刻 emit），
  所以它出现在**下一行** trace 里，但 `ev[].t` 记的是真正那个 tick（如 tick 6 那行里的 `t:5`）。
  消费方**一律按 `t` 取，别看行号**。
- **下一步（留给决定）**：攻击动画的相位要么给 sim 加「单位正在攻击」的概念（改 `state` → 改 `sim_hash`
  → 全套 golden 重掷），要么由投影层按 `ev`（`pick/ult/whirl/kill`）驱动的**纯表现量**触发
  （不动哈希，但「什么时候算挥剑」是个设计决定）。**在决定之前不许在投影层自编规则。**

### 12.11 lite 工具也覆盖素材链（`helper/iso_game.lua`：asset/slice/assetcheck）

之前 `iso_game` 只有 gate/sim/selftest/play/shot/diff/movie/caps —— 素材链的入口仍是「去敲 shell」。
补三个 action，agent 一次调用就拿三元组：

| action | 参数 | 实测返回 |
|---|---|---|
| `assetcheck` | `dir` | `{"ok":true,"exit_code":0,"report":"SLICE CHECK PASS frames=16 cell=96x160 opaque_med=41.8% …"}` |
| `slice` | `sheet` `name` `out` `cell` `cols` `rows` | `{"ok":true,"exit_code":0,"slice":"SLICE OK … scale=0.3750","gate":"SLICE CHECK PASS … opaque_med=18.3% …"}` |
| `asset` | `name` `prompt` `refs` `res` `out` | 出表→切片→门禁→meta.json，返回 `ASSET {ok,step,dir,sheet,gen_sec,meta}` |

`asset` 缺 `prompt` 时返回 `{"ok":false,"step":"usage"}`（不许静默出图）。

### 12.12 本轮（素材链）收工回归总表（2026-12-31，全绿）

| 判据 | 命令 | 结果 |
|---|---|---|
| 八层门禁 | `luajit tests/gate.lua --script "right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120" --name demo2` | `ok=true` `ssim=1.0000 phash_hd=0 roi_hud=1.0 roi_board=1.0`，motion `mean=1.228 peak=171` |
| 判别器自证 | `luajit tests/selftest.lua` | 6/6 坏夹具红在预期层，`SELFTEST PASS` |
| 引擎能力探针 | `luajit tests/caps.lua` | `pass=25 fail=0 na=2 total=27`（修掉 `physics_area2d` 的 flaky 后 4 连跑稳定，§12.9） |
| 互动模式 | `luajit tests/live.lua out/live17` | `ok=true`，`hash==replay_hash`（新素材下仍成立） |
| 录像 | `luajit tests/movie.lua "right:30;wait:30" out/mov16 6` | `THUMBS OK frames=61` |
| 素材门禁 | `luajit tests/slice.lua --check godot/assets/knight_walk16` | `SLICE CHECK PASS frames=16 cell=96x160 opaque_med=41.8% opaque_min=37.8% motion=25.07` |
| 素材门禁自证 | `luajit tests/slice.lua --selftest` | `SLICE SELFTEST PASS (3/3)` |
| 编辑器 agent | `luajit tests/editor.lua "open:res://main.tscn;tree"` | `EDITOR PASS pass=2 fail=0` |

**本轮交付清单（未提交）**：`godot/main.lua`（16 帧素材 + 回退 4 帧，日志带 `walk=`）、
`native/slice.c` + `native/{build.sh,pixdiff.c}`（ABI 2）、`godot/ffi_native.lua`（slice_bbox/slice_frame）、
`godot/tests/{slice,asset_check,asset_mutate}.lua`、`tests/{slice,asset}.lua`、
`godot/assets/knight_walk16/`（332K）、`sim/run.lua`（trace 带 `ev`，§12.10）、
`godot/tests/caps.lua`（physics_area2d 轮询）、`helper/iso_game.lua`（asset/slice/assetcheck）、
`test/golden/demo2.png`（因换素材重掷）、文档（AGENTS/README/design §12.5–12.12）。

**两件等用户拍板的**：① 攻击动画接进 `main.lua` 的触发口径（sim 加字段 vs 投影层按 `ev` 驱动表现量）；
② 是否提交（用户说 push 才提交）。

### 12.13 `asset.lua install`：切片成品装进游戏目录（2026-12-31；把两次手工 cp 收成一条命令）

**为什么**：切片产物先落 `out/`（被 gitignore）。把它装进 `godot/assets/<…>/` 这一步我之前是
**手工 cp 16 张 png + cp manifest.json + 用 python 手写 meta.json**——干了两次，第二次还得手抄门禁那行字符串。
按 AGENTS §8「一条命令 → 一行 JSON」的要求，这步本该是命令。

```bash
luajit tests/asset.lua install out/asset_knight_atk --dest godot/assets/knight_attack16
# ASSET {"ok":true,"step":"install","frames":16,"dir":"…/knight_attack16",
#         "gate":"SLICE CHECK PASS frames=16 cell=96x160 opaque_med=18.3% opaque_min=15.5% motion=22.90"}
```

- **做什么**：拷 `manifest.frames` 里的每一帧（缺帧就红）→ 拷 `manifest.json` → 从源 `meta.json`
  继承 prompt/model/resolution/refs/sheet → **对目标目录立刻跑素材门禁并把结果写进 meta.gate**。
- **`--dest` 必须显式给**（不给就 usage 红）：manifest 的 `name` 是**动作名**（`knight` / `knight_atk`），
  目录名是**角色+动作+帧数**（`knight_walk16` / `knight_attack16`）——两者不是一回事，猜必错（第一版我按
  `man.name .. "16"` 猜，走路那套会落成 `godot/assets/knight16`，是错的，改成必填）。
- **实测**：`install out/asset_knight_atk --dest godot/assets/knight_attack16` → ok、16 帧 md5 与手工那批逐个相同、
  门禁 PASS（`opaque_med=18.3%`），meta 的 `sheet.path/bytes/sha256` 指向 `out/`（源表不入库，§12.7）。
- **它不负责**「接进 `main.lua`」（meta 里留 `wired_into_game:false`，接不接是设计决定，§12.8）。

### 12.14 挥剑总算接进画面了：走「投影层按 trace 的 `ev` 驱动纯表现量」那条路（2026-12-31）

§12.8 卡住的问题（攻击相位从哪来）选了**不改 sim_hash 的那条**：`sim/run.lua` 已经把事件按 `ev` 透进
trace（§12.10），投影层照它播挥剑帧即可。**sim 一行没动 → sim_hash / 门禁数字一位没变。**

怎么做的（`godot/main.lua`）：
- 开局加载 `res://assets/knight_attack16/knight_atk_%d.png` 16 帧 → `atk_frames`（`SpriteFrames`，`loop=false`）；
  **加载不到就 `atk_frames=nil`，整段挥剑逻辑跳过**（回退 = 只有圆点，不崩；实测把目录改名后仍 `play` 成功）。
- 读 trace 时把 `ev[].e` 按 **`ev[].t`** 归到 `evs_at[tick]`（不是按行号——§12.10 那个坑）。
- 每帧投影：`st.tick` 往前数 16 tick 内有 `ult`/`whirl` → 那 16 tick 播 `slash_spr`，帧号 = `st.tick - start`；
  同时**把蓝圆点 `visible=false`**（否则圆环盖在骑士脸上，看不清；挥剑结束再 `visible=true`）。
- `render_diag` 多两个探针：`nslash`（放了几次挥剑）、`atkframes`（加载到几帧）——**不是哈希的一部分**。

实测：`gate demo2` → `ok=true ssim=1.0000 phash_hd=0 roi 全 1.0`、`motion mean=1.228 peak=171`（与改前同）；
`gate_final.json` 的 `render_diag`：`nslash=2 atkframes=16`（脚本里两次 `ult`）；
`tests/movie.lua "wait:60;pick;ult;wait:14"` 的 `thumbs.png` 能看到最后两格是骑士挥剑帧。
单帧特写：`luajit tests/play.lua "wait:60;pick;ult;wait:6;shot:swing.png" out/swingprobe2`。

**为什么是「纯表现量」而不是给 sim 加字段**：加字段要改 `sim_state` → 改 `sim_hash` → 全套 golden 重掷，
而挥剑纯属表现（不影响任何玩法判定）。**注意纪律**：这里没有发明任何规则——「谁在挥剑」完全由
sim 已有的 `ult`/`whirl` 事件决定，投影层只负责「放哪 16 帧」。

### 12.15 方案：关键帧 → 动态（Godot 原生三条路，2026-12-31 探查）

**问题**：Nano 出 16 帧帧表一次 34–58s、要人看图、换动作就重出；能不能「一张关键帧图 → 任意动态」？
**探查结论（`ClassDB.class_exists` 实测）**：Godot 不会「生成新像素」（没有位图补齐/AI 出图），但
**能把关键帧图变形/拼出动作**——三条路：

| 路 | 类（实测存在） | 插值什么 | 成本 |
|---|---|---|---|
| **A 帧动画**（现状） | `SpriteFrames` `AnimatedSprite2D` | 播 16 张 png | 每动作要重出图（34–58s） |
| **B 骨骼 cutout** | `Skeleton2D` `Bone2D` `Polygon2D` `SkeletonModificationStack2D` | **部件多边形按骨重绘** | 一次性拆件绑骨，之后任意动作参数化 |
| **C 属性关键帧** | `AnimationPlayer` `AnimationTree` `Tween` | position/rotation/scale/modulate | 零成本，但不改形状（只整体平移旋转） |

`Polygon2D` 实测属性/方法（决定能不能纯脚本建 rig）：`skeleton` `bones` `polygon` `polygons` `texture` `uv`
+ 方法 `add_bone` `set_bone_path` `set_bone_weights` `get_bone_weights` —— **全在 ClassDB 里，不用改引擎**。
（`BoneAttachment2D` 在 4.8 **不存在**，别写进去。）

**方案（主线：主角走骨骼，杂兵走帧动画）**：

1. **拆件**：Nano 出一张「拆解图」（prompt 要求：同一角色拆成 头/躯干/上臂/前臂/大腿/小腿/武器，白底、部件间留白）。
   不改现有 `slice.lua`——拆件图按连通域/网格切，一个部件一张 png。
2. **绑骨**：`rig/rig.json` 手写/程序写一份人形骨架描述（7 根骨：root→hip→torso→head、torso→arm_l→arm_r、
   hip→leg_l→leg_r），每根骨 rest transform + 每个部件→哪根骨、100% 权重（**第一版不做权重渐变**，关节撕裂交给
   部件重叠几像素遮掉）。
3. **搭节点**（`godot/main.lua`，纯脚本、无需编辑器）：`Skeleton2D` + `Bone2D` 树 + 每部件一个
   `Polygon2D`（texture=部件 png、polygon=矩形四角、`skeleton` 指 Skeleton2D 路径、`bones` 列表、权重全 1）。
4. **动作 = 纯数据**：`rig/actions/<动作>.json`，每根骨在 16 tick 的 rotation 曲线（走路=sin、挥剑=0→-90°→0）。
   投影层**按 tick 直接设 `bone.rotation`**（不 `play()`、不读 delta）→ 和现有 L2 规则一致，确定性可保。
5. **门禁**：`render_diag` 加探针 `nrig`（rig 节点数）/ `nrigbone`（骨数）；素材门禁复用 6 条 + 「每部件都被某根骨驱动」。

**与帧动画的分工**（别一刀切）：
- **主角**（1 个角色、动作多：走/挥/受击/死亡）→ 骨骼 = 一次拆件换任意动作，省 Nano 时间；
- **40 个杂兵**（同屏、只走路）→ 帧动画：每个单位一个 `AnimatedSprite2D` 复用同一批帧，最简单、最省节点；
- 整体位移/缩放/淡出（镜头推近、死亡淡出）→ **C 路 `AnimationPlayer`**（现成，不用骨骼）。

**先做的实验（30 分钟，判定要不要投）**：拿 `knight_attack16/knight_atk_0.png` 手工切 3 块（躯干/腿/剑）
→ 3 根 `Bone2D` → 按 tick 扫 rotation → 截 4 帧拼 `thumbs`。
**判据**：能一眼看出在挥剑 → 做完整 7 骨 rig 与动作 json；看不出/拼装感太重 → 停，继续帧动画。产物 `out/rig_probe/`。

**风险**（先验再信）：`gs.new("Polygon2D")` + `set_bone_weights`（收 Array/PackedFloat）在我们 Lua 桥上
类型转换未必通——第一步就先新探针验证建不出则改 Lua 桥。

#### 12.15.1 cutout rig 探针实测（2026-12-31，`godot/tests/rig_probe.lua`）

拿新出的拆件图（`out/rig_probe/nano/nano_20261231_230248_1.png`，2752×1536，六块白底零件）跑通了第一步：

1. **切件不用手工**：白底不是前景 → 4 邻域连通域（在 1/4 缩图上做，全分辨率 8.4M 像素太慢）
   → 正好 **6 个连通域**，面积 7782–13540（1/4 尺度），bbox 直接当部件框。白底抠透明用
   `alpha = clip((255 - min(r,g,b))/60, 0, 1)`（和 `native/slice.c` 的白底阈值同一思路）。
2. **不用 Skeleton2D + 权重，骨节点套娃就够**：`Bone2D` 当普通 `Node2D` 用（`position`/`rotation`/
   `rest`），每个部件 = 该骨的一个子 `Polygon2D`（硬绑定）。`gs.new("Bone2D")`/`gs.new("Polygon2D")`
   在 Lua 桥上建得出来，`pg.polygon = gs.packed("vector2", …)` / `pg.uv = gs.packed("vector2", …)` 也通
   —— **§12.15 里「风险」那条（Lua 桥类型转换）实测没问题**。
3. **踩到的坑（唯一一个，但会让人白调半天）**：`Polygon2D.uv` 是**纹理像素坐标**，不是 0..1 归一化！
   写成 `(0,0),(1,0),(1,1),(0,1)` → 整块只采到左上 1 个像素（画出来是一块半透明底色，看着像“没加载”）。
   正确是 `(0,0),(tw,0),(tw,th),(0,th)`。
4. **姿势 = 纯数据**：三行表（每根骨一个 rotation）→ 3 张图 `out/rig_probe/frames/pose_{0_idle,1_swing1,2_swing2}.png`，
   `sheet.png` 并排看：手臂确实抬起来了（swing2 上举 1.35rad），头/躯干跟着转身。**能看出在动** → 判据通过。
5. **还没做的（下一步）**：关节位置是手填的比例（`PIVOT_FRAC`，走的是「部件哪一点接骨」），现在
   头盔与躯干之间、腿与躯干之间**有缝**（比例没量准）；正式做要把**每块的关节点从图上量**（或让 Nano
   出图时按「拼装图」画，关节点直接可读）。另外还差：两腿两臂都要用（现在只摆了 5 块里的 5 个 polygon，
   `arm_a` 没用上，6 块里少 1 块）。
6. **确定性**：按 tick 直接设 `bone.rotation`，不 `play()`、不读 delta → 与现有 L2 规则一致
   （同脚本同画面）。

#### 12.15.2 16 tick 完整挥剑 rig（2026-12-31，`godot/tests/rig_probe.lua` 已能跑完整一段）

`RIG_PARTS=out/rig_probe/parts RIG_OUT=out/rig_probe/swing16 godot --path godot --script res://tests/rig_probe.lua`
→ `RIG rig h=120px torso=27x43` + `RIG saved 16 frames` → `out/rig_probe/swing16/t00..t15.png`（拼图 `sheet.png`）。

- **关节位置从部件尺寸算**（不手填比例）：髋=root 原点、腿顶=髋、躯干底=髋、躯干顶=颈、肩在躯干上部
  （`torso_h*0.74`）→ 比上一版手填的比例接得齐多了（头盔坐得住、腿接得上）。
- **动作 = 纯数据**：`pose_at(t)` 一个函数出 6 根骨的 rotation（`arm_near = -2.15*sin + 0.25*(1-cos)`，
  抬臂→劈下→收；torso/head/腿跟着小幅度反相）；**按 tick 直接设 `bone.rotation`**，不 `play()`、不读 delta。
- **六块全用上了**（`leg_a`/`leg_b`/`torso`/`arm_b`/`helmet`/`arm_a`），叠放顺序由 `ORDER` 表定。
- **还差的**：① 拐点在「肩」的手感（现在整条臂刚性转，肘不弯——要弯得把前臂拆成单独一块，拆件图里
  两臂是「上臂+前臂」画在一起的）；② 比例偏小（S=0.0625 → 整身 120px，游戏里单位是 32×53，`S` 调大即可）；
  ③ 还没接进 `main.lua`（现在只在探针里）。**结论：这条线能走**，但要不要拿它替帧动画是另一个决定。

#### 12.15.3 「人看不见 / 右臂是空的」两条实测修复（2026-12-31）

用户看 demo 的两条反馈都指向同一处：**rig 摆得不对**，不是素材问题。

1. **「没有人」= 比例太小**：原来 `S=0.0625` → 整身只有 120px（画面高 360 的 1/3），缩略图里
   几乎看不见。改成按画面反算：`FIT=true` → `S=(H*0.84)/(torso.th+head.th+leg.th)=0.1578`，
   整身 302px；**髋的位置也要跟着算**：`root.position.y = H*0.96 - leg_h`（腿从髋往下长，
   髋不提上去脚就插到画面外）。
2. **「右手臂是空的」= 肩没接上躯干的洞**：`torso.png` 左下角有一块**近黑的圆孔**（装甲肩洞，
   量出来占 `x 0.050..0.291 / y 0.126..0.358`，质心 `(0.167, 0.243)`）。原来肩挂在
   `torso_w*0.26 / torso_h*0.72` 的猜位置上 → 肩球和洞错开，看着像一只空袖子。
   正确做法：**肩骨放在洞的质心**（`sock = (0.167-0.5)*torso_w, (0.243-1)*torso_h`），
   **arm 的枢轴 = 肩球圆心**（`arm_a {0.50,0.15}` / `arm_b {0.15,0.44}`）→ 转多少度球都在洞里；
   **叠放顺序**把近臂放最后画（盖住洞）、远臂在躯干前先画。
3. 量法（可复用）：部件 PNG 里 `alpha>200 且 max(r,g,b)<55` 的像素做连通域 → 最大 blob 的 bbox/质心
   就是「洞/孔」这类关节窝的位置。别用眼睛估比例，估不准。

#### 12.15.4 Gemini 问来的「披甲角色骨骼动画」标准做法（2026-12-31）

问 google AI（gemini.google.com/app）：「Godot 4.8 里用 Skeleton2D/Bone2D 做披甲骑士 cutout，肩洞错位
+ 肘不能弯怎么解」。结论（按它的原话整理）：

1. **拆件粒度 11–14 块，不是 6 块**——按**渲染层级**拆，不按解剖凑：
   头/躯干组（helmet、torso 完整轮廓）、每臂 3 块（`upper_arm` 上臂甲 / `elbow_joint` 肘球 /
   `forearm` 前臂+手）、每腿 3 块（`thigh` / `knee_joint` 膝球 / `shin_foot`）。
   **上臂/前臂必须分开**（现在两臂画一张图 → 刚性甩，肘不弯就是这个原因）。
2. **关节重叠量**：关节处留 **15%–25% 部件宽**（或 8–24px 出血）；**旋转轴心放关节几何中心**，
   不是部件边缘（我们 12.15.3 把肩轴放肩球圆心，对上了）。
3. **硬绑定 vs 权重**：**板甲一律单骨硬绑定**（多骨各拉 0.5 会把铠甲变橡皮泥，丢铁感）；
   只有披风/腰带/内衬/锁子甲边缘用网格权重或 shader。`Skeleton2D + Polygon2D` 的写法：
   `polygon.skeleton = NodePath("../Skeleton2D")`，编辑器 UV 面板先画网格再刷权重（硬绑定权重=1.0）。
4. **肩洞错位治本：躯干底图不要挖空圆洞**——画**完整胸甲轮廓**；肩甲片独立挂肩骨，抬臂 >60° 时
   用 `AnimationPlayer` 换 `z_index`（或换节点顺序）让肩甲盖住胸甲边缘，放下时让胸甲压肩甲后缘。
   另一招：**端帽片（end-cap）** 上臂末端/前臂起点各多留一截圆弧并加密顶点；**双层叠片**（关节下垫
   一层深色内衬/锁子甲）→ 即使露 1–2px 也像甲缝阴影，不像穿帮。
5. **姿态护栏**：单骨极限角设上限；大动作（高举斩击）直接**换拆件变体**（另一套侧视肩甲贴图 /
   `anim_flip` 镜像），比硬掰一张图稳。
6. **不用纯骨骼时**：**混合方案最省事又好看**——骨骼只管大位移与关键姿态（`AnimationPlayer` 调
   `rotation/position/scale/z_index` 关键帧），披风/发带用 shader 正弦或少量权重，
   打击感/闪白/高光全放 CanvasItem shader；纯关键帧补间 + 顿帧对硬边板甲往往比生硬插值好看。
   全网格蒙皮（Spine 式）对板甲**最不省事**（修权重成本 > 多拆 4–6 块）。

#### 12.15.5 v2 十二块拆件 rig（2026-01-01，按 §12.15.4 重做，`godot/tests/rig_probe12.lua`）

按 Gemini 的标准做法把「6 块 → 12 块」重出图 + 重搭，**两个老毛病都治好了**：

- **出图**：`./tools/img_nano.sh "<12 块零件清单 prompt>" --ref out/rig_probe/nano/nano_20261231_230248_1.png
  --size 1:1 --res 1K --out $PWD/out/rig_probe/v2/nano --prefix parts12`（34s，1024²）。
  拆件：`helmet / torso / upper_a(upper_b) / forearm_a(forearm_b) / thigh_a(thigh_b) / shin_a(shin_b)
  / shoulder_cap / belt_skirt` —— **上臂与前臂分开**、**独立肩甲片**、**腰带甲裙单独一块**。
  连通域切块：1024² 上 12 个连通域（DS=2，面积阈 300），bbox 排序即上面 12 个名字。
- **弯肘能做了**：`u_near`（上臂）→ 子骨 `f_near`（前臂），`f_near.rotation = -1.25*e` 单独转
  → 前臂在肘那里折起来（t05–t09 能看到），不再整条铁臂刚性甩。
- **「右臂空袖子」治好了**：`shoulder_cap` 独立挂 `cap` 骨、**放在躯干洞的实测中心**
  （v2 的 `torso.png` 洞：`x 0.057..0.318 / y 0.187..0.530`，质心 `(0.184, 0.359)`；
  torso 宽高比 0.835 → 相对髋 `(-0.264T, -0.641T)`），尺寸 `0.42T`（≥ 洞的 0.343T 才能盖满）；
  `cap.rotation = -0.55*s` 跟着抬臂走。**肩球 + 肩甲片双层把洞盖死**。
- **新的坑（`z_index`，必须记）**：`add_part` 都在所有骨建完后执行 → 多边形全成了各骨的「最后子节点」，
  **绘制顺序和 RIG 表无关** → 躯干把肩甲片/近臂盖住（看着像「肩甲没画出来」）。修法：在建 polygon 时
  `pg.z_index = seq`（seq = RIG 表下标），**别指望节点树顺序当叠放顺序**。
- **整身尺度**：`T = H*0.84 / 2.90`（torso 1.0 + helmet 0.76 + thigh 0.52 + shin 0.62），
  `root.y = H*0.96 - leg_h`（脚踩地）。T=104px、整身 302px。
- 产物：`out/rig_probe/v2/swing16/{t00..t15.png, demo_sheet.png, demo.gif}`。
- 仍待做：肘/膝球（现在靠图上自带的重叠，没有独立 `elbow_joint`）、抬臂>60° 的 `z_index` 切换
  （现在固定顺序 + 肩甲片够大就盖住了）、接进 `main.lua`。

#### 12.15.6 结论：骨骼 cutout 这条线**停掉**，帧动画仍是主线（2026-01-01，用户判定）

用户看完 v2/v3 两版 cutout rig 的 demo 后的判定：**「反而是老方法出动态 gif 流畅」** ——
Nano 16 帧表 → 切片 → `AnimatedSprite2D` 播 16 帧（`knight_walk16` / `knight_attack16`）那条老路
的动作是**整身画的**，帧间连续、有重心与惯性；cutout 摆出来的是一堆零件的角度插值，再对的秤也僵。

**为什么 cutout 在这套素材上不成立（实测，不是没调好）：**
1. **拆件图是「按整身站姿」画的**，AI 不会给关节处留 15–25% 出血、也不会把肘/膝拆成
   独立的球 → 大角度旋转必露缝（§12.15.4 的 Gemini 建议要的是「为骨骼专门画的拆件图」）。
2. 每块零件是**侧面固定朝向**，转一下光/描边方向就反了，看着假。
3. 关节链只能「整块刚性转」，没有权重变形 → 披甲角色的重量感全丢（板甲本来也不该用蒙皮）。
4. 调参成本极高：v2→v3 为「比例不对」改了 **7 轮**（头浮空、腿瘦 1/3、前臂横画要 rot 90、
   `z_index` 叠放、部件宽高比…），每轮都要渲染 16 帧 + 人眼比对。**收益 < 成本**。

**决定**：帧动画（`nano 4x4 → slice → asset_check → AnimatedSprite2D`）是**唯一主线**，
骨骼 cutout 不接进游戏；`godot/tests/rig_probe*.lua` 只作技术存档（证明过 Bone2D+Polygon2D 在
Lua 桥上能跑、按 tick 设 rotation 是确定性的），**别再往它上面投时间**。

**帧动画的下一步（要做动作就照这个）**：新动作 = `./tools/img_nano.sh "<动作 4x4 帧表 prompt>"
--ref <锁形象的参考表> --res 1K` → `luajit tests/asset.lua install <dir> --dest godot/assets/<名>16`
→ 投影层按 trace 的 `ev` 播（§12.14 挥剑就是这么接的）。一次 34–58s 拿 16 帧真动作，比调 rig 划算。

#### 12.15.7 「AI 出动态素材」的 5 条路线（2026-01-01 问 Google AI/Gemini）

用户问：AI 生成动态素材有哪些方法。Gemini 给的 5 条 + 工具 + 一致性技巧：

| 路线 | 工具 | 流程 | 一致性技巧 |
|---|---|---|---|
| **① 图像模型出 4x4 帧表**（我们在用） | ComfyUI / Midjourney / Easy-Peasy.AI | 角色立绘或提示词 → 4x4 网格序列图 → 按格裁切 + 去底 + 打包图集 | **锁死参考图 + 固定种子**；图内画对齐标尺或按主体重心归一化裁切 |
| ② 视频模型出动画 → 转精灵表 | Kling / Runway / 豆包 + Sprite Smithy / TexturePacker | **纯色或绿幕底**生成循环动作视频 → 抽帧 → 抠像去边 → 拼表 | **首尾帧传同一张立绘**控循环；**低运动幅度 + 同机位**提示词防漂移 |
| ③ 骨骼 cutout | Spine / Live2D / Rive + AI 部件拆解（ComfyUI 分层 / SAM） | 先出分层四肢+头贴图 → 绑骨骼权重 → 曲线或动作迁移 | 把原画锚点拆成独立图层、**冻结关节遮挡边缘**（= 我们踩过的：AI 拆件不留出血） |
| ④ 帧插值（关键帧补间） | RIFE / Flowframes / ComfyUI 补帧节点 | 先定少量关键帧（起跳/最高/落地）→ 插值补中间帧 → 抽帧对齐 | **只对同轮廓关键帧补帧**；高速挥砍/特效低插值权重防重影 |
| ⑤ 3D 渲染转 2D | Blender（Toon/NPR 着色器）+ Tripo / Meshy（AI 建模） | 低模 + **正交相机** + 赛璐珞/像素着色器 → 渲多向序列帧导图集 | 固定焦距 / 光源方向 / 轮廓线宽，靠几何体天然消除跨帧抖动 |

**对本项目的取舍**：主线仍走 ①（已跑通、34–58s/16 帧）。要加「新动作类型」时可试 ② ——
**首尾帧同立绘 + 绿幕底 + 低运动幅度** 是循环的关键（帧表要 16 帧，视频抽帧后还要
`slice.lua --check` 过素材门禁）；④ 只适合「已有少量关键帧想补顺滑」；③ 已实测否决（§12.15.6）；
⑤ 是「角色要 360° 多朝向」时才划算的重投资。

#### 12.15.8 路线②试跑：seedance 视频 → 精灵表（2026-01-01，跑通了）

按 §12.15.7 的路线②真跑了一个新动作「格挡」：**结果能用，且动作是真动作（有重心位移 + 冲击星）**，
16 帧 96×96。**整条链一条命令都不用改代码，纯 curl/ffmpeg/python**：

1. **关键帧（绿幕底）**——还是 `tools/img_nano.sh`，只是 prompt 加「纯绿色背景 #00FF00」：
   ```
   ./tools/img_nano.sh "……侧面朝右站立，纯绿色背景（#00FF00 绿幕），双手在身前握剑横举格挡姿势，
     脚踩地，粗黑描边卡通，角色居中全身入画、占画面高 70%，只有骑士一个" \
     --ref godot/assets/knight_walk16/knight_0.png --size 1:1 --res 1K --out $PWD/out/vid_block/nano --prefix block_idle
   ```
   → `out/vid_block/idle_ref.png`（1024²，绿幕铺满，一键出对的姿势）。
2. **拿图 URL**：nano 的产物存在 apimart 上，**任务 JSON 里就有公网 URL** ——
   `jq -r '.data.result.images[0].url[0]' out/vid_block/nano/.last_<ts>.json`。
3. **视频生成**（apimart `/v1/videos/generations`，模型 **`seedance-2.0-fast`**，4s / 1:1）：
   ```json
   {"model":"seedance-2.0-fast","image_urls":["<上一步那张图的 URL>"],
    "prompt":"... holding a sword in a guard stance on pure green screen ... He blocks: a heavy blow pushes his sword back, leans backward then returns to guard. Static camera, no zoom, same size and position ...",
    "duration":4,"aspect_ratio":"1:1"}
   ```
   轮询 `GET /v1/tasks/<task_id>` → `data.status=completed` → `.data.result.videos[0].url[0]` → 下载 mp4。
   **坑**：`image_urls` **只认 http/https（或 asset://），data: base64 直接 400**
   （"Only http/https URLs or asset:// private asset URLs are supported"）→ 必须走 nano 任务 JSON 里的 URL。
   这次 ~140s 出片（estimated_time 100s），花费 3.424 credits（≈¥0.34/条，`cost:0.3424`）。
4. **抽帧 + 抠幕 + 打包**（`ffmpeg -vf fps=8` 取 32 帧 → 隔一取 16）：
   - 绿幕抠像：`key = G - max(R,B)`；`alpha = clip((40 - key)/40, 0, 1)`；
     **去绿边** `G = min(G, max(R,B)+20)`（不做这步描边一圈绿）。
   - 固定窗口裁切（相机静止 → 别按并集 bbox 裁，会把剑甩出框的帧拉进来）→ 96×96 格 → 4×4 表。
5. **实测结论**：
   - ✅ **动作比 rig 那种角度插值自然得多**（真人真帧），有踢地/后仰/回位；一次就出了「格挡 + 冲击星」。
   - ⚠️ **剑会出框**（帧 bbox `x0 0..112 / y0 0..56`：挥手时剑尖/剑身被画框切掉）→ prompt 要
     「角色小一点、留出挥剑空间」或出 16:9 再裁。
   - ⚠️ **特效会被烤进帧里**（中间的黄色冲击星是模型自己加的）——想要干净动作要在 prompt 里
     明说「no effects, no impact flash, no text」，或者接受它当 VFX。
   - ⚠️ **格子是正方形 96×96**，和现有 `knight_walk16` 的 `96×160` 不一致 → 接进游戏前要统一 cell
     （或者按各自动作单独建 SpriteFrames，不改 cell 也能用）。
   - ⚠️ 帧数/时长固定（4s≈24fps≈97 帧），要 16 帧就 `fps=8` 再隔一取；循环要看动作本身是不是闭环
     （这次是「格挡→被打退→回位」，首尾帧姿态一致，能循环）。
   产物：`out/vid_block/{idle_ref.png, block.mp4, frames/f*.png, block16.png, block.gif}`。

#### 12.15.9 路线②「格挡」素材已入库：`godot/assets/knight_block16`（2026-01-01，用户验过「效果可以」）

**结果**：16 帧 96×96，`SLICE CHECK PASS frames=16 cell=96x96 opaque_med=34.1% opaque_min=27.0% motion=22.35`
（`luajit tests/slice.lua --check godot/assets/knight_block16`）。**还没接进投影层**（sim 没有「格挡」事件，
硬接就要改玩法 → 违反 §2/§9「不许改玩法」；等有对应 `ev` 再接）。

**从视频到过门禁的完整做法（踩了两个坑，记下来）**：
1. 抽**全片 97 帧**（`ffmpeg -i block.mp4 out/vid_block/all/a%03d.png`，24fps），**不要按 fps=8 固定采样**——
   固定采样会取到动作首尾的「静止站姿」帧，门禁的 `motion >= 0.5`（相邻帧平均差）直接红 4 项。
2. 抠绿幕 key：`key = G - max(R,B)`；`alpha = clip((40-key)/40, 0, 1)`；**去绿边** `G = min(G, max(R,B)+20)`。
3. **脚底对齐**：量每帧 alpha>8 的最低行，竖直平移到统一基线（`base=951`，留 8px 底边），
   再缩到 96×96 → 门禁的「脚底极差 ≤ 1px」过。
4. **挑 16 帧要挑动作段**：相邻帧平均差剖面显示动作在 **第 16..74 帧**（前后各 ~16 帧是静止站姿）；
   `picks = linspace(16, 74, 16) = [16,20,24,28,31,35,39,43,47,51,55,59,62,66,70,74]`，
   相邻差最小 1.61 → 门禁 motion 层绿。
5. `luajit tests/asset.lua install out/asset_knight_block --dest godot/assets/knight_block16` → 过门禁并落 meta.json
   （meta 里记了 seedance 的 task_id/seed/credits/picks/抠像参数，可回源）。

**已知瑕疵（可接受，用户已验）**：剑尖/冲击星有几帧被画框切掉（视频原画面就切了）；cell 是 96×96
（不是 `knight_walk16`/`knight_attack16` 的 96×160）→ 接进投影层时要按动作单独建 SpriteFrames 并按 96 缩放。

#### 12.15.10 路线②脚本化：`tools/vid2sprite.lua` + `native/vidsprite.c`（2026-01-01）

**纯数值活在 C，入口是 LuaJIT**（和 `slice.c` 同一条路，项目里不再用 Python 做素材热计算：
一帧 960² = 0.9M 像素、97 帧逐像素抠幕/缩放/帧差，Python+Pillow 要 10.6s，C 内核 2.6s）：

```bash
luajit tools/vid2sprite.lua out/vid_block/block.mp4 --out out/asset_knight_block \
    [--name knight_blk] [--frames 16] [--cell 96x96] [--min-diff 0.6] \
    [--seg-thresh 1.0] [--pad 8] [--install godot/assets/knight_block16]
```
输出一行 JSON：`VID2SPRITE {"ok":true,"dir":…,"frames":16,"segment":[17,62],"picks":[…],
"min_adj_diff":5.58,"keyed":true,"gate":"SLICE CHECK PASS …"}`（退出码 0/1/2/3）。

**分工**：
- `tools/vid2sprite.lua`：参数解析、`ffmpeg` 抽全帧（`<out>/all/a%04d.png`）、调 C 内核、
  写 `meta.json`（要 `os.time()`，C 里不许读时间）、跑 `tests/slice.lua --check`、
  `--install` 再跑 `tests/asset.lua install --dest`；
- `native/vidsprite.c` → `game_vid2sprite(frames_dir, out_dir, name, want, cw, ch, cols, rows,
  min_diff, seg_thresh, pad, out_i, out_d)`（FFI 声明在 `godot/ffi_native.lua`，ABI 现为 **3**）：
  读全帧 PNG（系统 **libpng** 简化 API `png_image`，链接加 `-lpng -lz`）→ 四角判绿幕
  （`g-max(r,b) > 30` 才抠）→ 抠幕 `alpha=clip((40-(G-max(R,B)))/40,0,1)` + 去绿边
  `G=min(G,max(R,B)+20)` → box 平均缩到 cell（**alpha 预乘**，别让描边渗色）→ 脚底行
  竖直平移到统一基线（`max(foot)+pad*cw/sh`）→ 相邻帧差剖面（`cell_diff` = 整格 RGBA 平均绝对差，
  RGBA 四通道都算，和 Python 版的 `|a-b|.mean()` 不是一回事，数值会小些但判据一致）→ 取最长
  连段（`>= seg_thresh`，≤3 帧空洞并入）→ 段内等距挑 N 帧，相邻差 `< min_diff` 就 ±1..5 挪到第一个
  达标帧 → 写 `<name>_k.png` / `sheet.png`（cols×rows 预览）/ `manifest.json`。
- 数值纪律：不开 `-ffast-math`、不 `rand`、不读时间 → 同输入逐字节同输出。

**为什么不是「fps=8 固定采样」**：固定采样抽到动作首尾的静止站姿帧 → 门禁 `motion >= 0.5` 红。
必须按帧差剖面找动作段再挑帧。**权重系数**：`vidsprite` 的 alpha 用 box 平均后乘到四通道，
`min_adj_diff` 因此比 Pillow/LANCZOS 版小（5.58 vs 6.72），`opaque_med` 32.5% vs 32.7%——两版
目视一致（`out/asset_blk2/preview.png`），门禁都 PASS。

**以后加新动作就三步**：`img_nano.sh` 出绿幕关键帧 → apimart `videos/generations` 出 mp4 →
`luajit tools/vid2sprite.lua <mp4> --out out/asset_<名字> --install godot/assets/<名字>16`。

#### 12.15.11~12.15.13 路线① 2.5D 视差（已删除，2027-01-01）

单图 + 深度图做 UV 横移的视差（含 16 帧深度 atlas 逐帧切）—— 用户判定「很假」，
**代码/资产/文档已全部删掉**（`tools/depthmap.lua`、`depth_infer.py`、`godot/tests/parallax_probe.lua`、
`mk_depth_atlas.lua`、`godot/assets/knight_walk16/depth*`、`main.lua` 的 `PARALLAX_SHADER`）。
为什么不可能成：深度只是单视角距离场，横移只会「纸片拉歪」，长不出侧脸/背面。
**别再回头试深度横移**（要假转身只有一条路：AI 视频转视角，见 §12.15.17）。

#### 12.15.14 apimart API 客户端（LuaJIT FFI + libcurl，2027-01-01）

**做了什么**：把原来靠 `curl` + `jq` 拼字符串的 `tools/img_nano.sh` 换成**纯 Lua 客户端**
`tools/apimart.lua`（`ffi.load("libcurl.so.4")` + `curl_easy_setopt/perform/slist`，
JSON 用仓库自带 `sim/game/json.lua`，base64 参考图自己写），一条命令走完 提交 → 轮询 → 下载：

```bash
luajit tools/apimart.lua balance                # 余额
luajit tools/apimart.lua task <task_id>         # 任务详情
luajit tools/apimart.lua get  /balance          # 任意 GET  /v1<path>
luajit tools/apimart.lua post /path '<json>'    # 任意 POST /v1<path>（@file 也行）
luajit tools/apimart.lua image --prompt "…" [--ref a.png…] [--model …] [--size 1:1] [--res 1K] [--n 1] [--out DIR] [--prefix N]
luajit tools/apimart.lua video --prompt "…" --model seedance-2.0-fast [--image URL…] [--duration 4] [--aspect 1:1] [--out DIR]
```
接口地址（docs.apimart.ai/en 查的）：`POST /v1/images/generations` / `POST /v1/videos/generations`
提交 → `data[0].task_id`；`GET /v1/tasks/<id>` 轮询到 `data.status=completed` →
`data.result.images[].url[]` 或 `data.result.videos[].url[]` 下载。鉴权 `Authorization: Bearer <APIMART_API_KEY>`
（key 从环境变量或 `~/.env` 自动读）。`tests/asset.lua gen` 默认改走它，`ASSET_NANO_SH=tools/img_nano.sh` 回退老 sh。

**实测**：
- `luajit tools/apimart.lua balance` → `{"remain_balance":-1,"success":true,"unlimited_quota":true,"used_credits":41.7}`
- `image --prompt "…黑猫图标…" --out out/apimart_test` → 任务 pending→completed 一次通过，落 1024² PNG
  （task cost 0.0305 credits）；带 `--ref`（base64 data URL）再出一张也通过。
- `luajit tests/asset.lua gen --name cattest --prompt "<4x4 表>" --res 1K` →
  `ASSET {"ok":true,"step":"done","gen_sec":19,"sheet":"out/asset_cattest/nano/cattest_…png"}`（19s）。

**坑（必读）**：`curl_easy_setopt` 是 **C 可变参**函数，LuaJIT 传数字默认按 `double`（C 可变参的默认提升）→
被 `va_arg(long)` 读成垃圾。表现：`POSTFIELDSIZE` 传成 0 → 服务端 `unexpected end of JSON input`（400），
`curl_easy_perform` 返回 `rc=nil`（`ffi.cdef` 里把 `CURLcode` 写成 `void` 就看不到返回码 —— 要写 `int`）。
**数值参数一律 `ffi.cast("long", v)`，字符串 `ffi.cast("const char *", s)`**，写两个小包装 `set_long/set_ptr`。

#### 12.15.15 出图模型性价比 A/B（2027-01-01，apimart）

**问题**：`tests/asset.lua gen` 写死 `gemini-nano-banana-2.1`，而它是 **token 计费**
（实测一张 1024² 4x4 表 `credits_cost=0.305`，按张计费的 `-ext` 系列只要 0.08–0.12）。
**同一提示词 + 同一 `--ref`（`out/gen_test/nano_knight.png`）** 跑 6 个模型，判据两条：
`slice --check` 过不过（素材门禁）+ 实际扣费（`GET /v1/usage?group_by=model`）。

| 模型 | 价(credits/张) | gen_sec | 素材门禁 | 备注 |
|---|---|---|---|---|
| `gemini-nano-banana-2.1`（原用） | **0.305**（token） | 20 | PASS | 12 次共 5.01 credits |
| `gemini-nano-banana-2.1-ext` | 0.12 | 42 | PASS | 同代按张版 |
| `nano-banana-3-ext` | 0.12 | 39 | PASS | 新一代 |
| `nano-banana-2-lite-ext` | 0.08 | 33 | PASS | **最便宜且过门禁**（lite，只 1K；cells 明显小一圈） |
| `gpt-image-2-ext` | 0.085 | 47 | PASS | 最慢，风格偏欧美硬线 |
| `muse-image-2-ext` | 0.048 | 25 | PASS | 最便宜，画风/比例略有差异 |

**结论**：**默认换成 `-ext` 按张版**（0.08–0.12 vs 0.305，省 60–85%），质量门禁全过。
要画质稳（和我们现有 knight 素材同风格）用 `nano-banana-3-ext` / `gemini-nano-banana-2.1-ext`；
要极致省钱用 `nano-banana-2-lite-ext`（0.08）——但 lite 出的角色在单元格里偏小，
`slice` 的 `scale` 会自动放大补回来，不影响门禁。`tests/asset.lua` 加 `--model` 透传
（之前写了 `--model` 参数却没传给出图命令，是 bug —— 已修，见 §12.15.14）。

**踩坑**：计费页 slug 是 `gemini-nano-banana-2-1-ext`（连字符），**API 认的是带点的
`gemini-nano-banana-2.1-ext`** —— 用 slug 提交直接 400 `model_not_found`。
查价：`curl -sS https://apimart.ai/zh/pricing?type=image`（`id="pricing-<slug>"` 分块，
第一列「当前价格」才是你要付的档）；查实际扣费：`GET /v1/usage?group_by=model`。

**落地（同日）**：`tests/asset.lua` / `tools/apimart.lua image` 的默认模型已改成 `nano-banana-3-ext`
（`ASSET_MODEL` 环境变量或 `--model` 可覆盖）；实测不传 `--model` 跑 `tests/asset.lua gen` →
`meta.model="nano-banana-3-ext"`、`slice.gate_ok=true`、gen_sec=32。

#### 12.15.16 路线② 多视角关键帧「假转身」（已删除，2027-01-01）

5 档视角关键帧（0°/22°/34°/67°/90°）+ 切视角 —— 用户判定「效果不行 / 像幻灯片」（档位之间跳变）。
**代码/资产/文档已全部删掉**（`godot/tests/turn_probe.lua`、`godot/assets/knight_walk16_22|_34|_67|_front`、
`main.lua` 的 `ISO_TURN` / `TURN_PLAN` / `turn_views`）。

#### 12.15.17 路线③ AI 视频转视角「假转身」（2027-01-01，最终版）

**用户判据**：5 档多视角关键帧（§12.15.16，已删除）「效果不行」——档位之间跳变、像幻灯片。
**换路线**：**图生视频（seedance-2.0-fast）生成一段真实的转身视频 → 抽 16 帧 → 抠绿幕 → 精灵表**。
这条路是唯一「真的把身体转过去」的：中间角度是模型逐帧插值出来的，不是硬切。

**一条链（4 步，都有命令）**：
1. **先出一张「能当视频首帧」的参考图**（关键！）：`luajit tools/apimart.lua image --prompt "<…纯亮绿幕 #00FF00 背景、封闭银盔+大蓝羽、蓝银板甲、棕色皮靴、大头小身、侧身朝右…>" --ref godot/assets/knight_walk16/knight_0.png --size 1:1 --res 1K --n 1 --out out/vid_turn/idle --prefix knidle`
   → 得到绿幕静态图 + 它的公网 URL（`tools/apimart.lua task <id>` 里取 `result.images[0].url[0]`）。
2. **图生视频**：`luajit tools/apimart.lua video --model seedance-2.0-fast --prompt "<…从纯侧身慢慢转 90° 面向镜头、站稳、静态机位、绿幕保持均匀…>" --image <图 URL> --duration 4 --aspect 1:1 --out out/vid_turn --prefix turn2`
   （3.424 credits / 4s；`curl rc=35` 是偶发 SSL 断开，重跑一次即可）
3. **视频 → 精灵表**：`luajit tools/vid2sprite.lua out/vid_turn/turn2_*.mp4 --out out/asset_turn2 --name kntturn --frames 16 --cell 96x160 --cols 4 --rows 4`
   → `VID2SPRITE {"ok":true,"gate":"SLICE CHECK PASS frames=16 cell=96x160 opaque_med=25.4% opaque_min=24.3% motion=3.53","segment":[0,96]}`
4. **入库**：`luajit tests/asset.lua install out/asset_turn2 --dest godot/assets/knight_turn16`

**为什么第一次视频失败了**（要避的坑）：第一次直接用**文本 prompt**（没给 `--image`）出视频，模型自己画了一个「银头盔+金属靴」的骑士 —— 和我们素材（蓝羽+棕靴+大头）完全不是同一个角色。
**必须先有正确的静态参考图、再用 `--image` 图生视频**（图生视频锁得住形象；文生视频锁不住）。

**用户判定（2027-01-01）**：路线①/②「效果不行 / 很假」，**路线③「这个就好多了」→ 后续要假转身就只走这条**（别再回头试 keyframe 或深度横移）。

**产物**：`out/asset_turn2/{kntturn_0..15.png, sheet.png, manifest.json, meta.json, turn16.gif, preview.png}`
入库 `godot/assets/knight_turn16/`（96×160 × 16 帧，`turn16.gif` 已发微信）。
**已接投影层（2027-01-01）**：朝向翻转 → 播一次 `knight_turn16` 16 tick 再切回走路帧，见 §12.16。

#### 12.15.18 路线③b 360° 转身 + 大尺寸（2027-01-01）

**用户要求**：「图片弄大点 转360度」→ 同一条图生视频链，只改 prompt/时长/cell。

| 项 | 90° 版（§12.15.17） | **360° 版（本节）** |
|---|---|---|
| 视频 prompt | 「从纯侧身转 90° 面向镜头」 | 「原地**匀速转一整圈 360°**：侧→正→背→另一侧→回侧」 |
| `--duration` | 4s | **8s**（6.848 credits，实测 193 帧 @24fps） |
| 抽帧 | vid2sprite 自动分段 | 见下「静止段」 |
| 帧数 × cell | 16 × 96×160 | **24 × 240×400**（2.5× 大） |
| 入库 | `godot/assets/knight_turn16` | `godot/assets/knight_turn360`（`knt360_%d.png`） |
| 门禁 | PASS motion=3.53 | PASS `opaque_med=23.8% motion=10.36` |

**一条链（可直接复现）**：
1. 出绿幕参考图（同 §12.15.17，图可复用 `out/vid_turn/idle/...jpg` 的 URL）
2. `luajit tools/apimart.lua video --model seedance-2.0-fast --prompt "<360° 匀速转一整圈…>" --image <URL> --duration 8 --aspect 1:1 --out out/vid_turn360 --prefix turn360`
3. `ffmpeg -i <mp4> -vf fps=12 out/vid_turn360/frames/f%03d.png`（8s → 97 帧）
4. **等距挑 24 帧再喂 vid2sprite**（为什么：① 自动分段 `pick_segment` 会把最长「有差」段当动作段，这里头尾各有静止站姿帧，
   挑出来段是 `[27,119]`，24 帧时首尾仍含静止帧；② **帧数太多会被门禁判死**：试过 32 帧 → `SLICE CHECK FAIL 5 项
   （相邻帧几乎没变化 平均差 0.2~0.4 < 0.5）`，因为 360° 匀速转一圈分 32 份时相邻角度只差 11°，像素差不够）。
   实测做法：按**帧差剖面**（相邻帧灰度平均差）找静止段，取转动段 `[12,90]`，等距挑 24 帧放进 `pick24/pNNN.png`，
   再 `luajit tools/vid2sprite.lua out/vid_turn360/pick24 --out out/asset_turn360c --name knt360 --frames 24 --cell 240x400 --cols 6 --rows 4 --seg-thresh 0.0`
   （`--seg-thresh 0.0` 让「全都是动作段」，picks = 0..23 原样按顺序用）。
5. `luajit tests/asset.lua install out/asset_turn360c --dest godot/assets/knight_turn360`

**为什么 240×400 而不是 96×160**：原视频是 960×960，角色 bbox 约 486×853 → cell 取 240×400 正好装得下
（比例 0.6），`opaque_med` 23.8% 不因缩放糊；96×160 会把 960 的画面缩到 1/10 丢细节。

**产物**：`out/asset_turn360c/{knt360_0..23.png, sheet.png, manifest.json, meta.json, turn360.gif, preview.png, big.png}`；
gif 已发微信（`turn360.gif`，24 帧 12fps，约 440KB）。**未接投影层**（同上：可做转身触发）。

#### 12.15.19 一条命令：正面图 → 360° 转身展示图（角色展示用）

**需求**：「给已经生成好的正面图出 3D 转动图，角色展示用」——照片/立绘 → 原地转一圈的展示 gif。

**一条命令**：
```bash
luajit tools/turn360.lua out/asset_kntest/xxx.png --name knight --style cartoon
# 真人照片：luajit tools/turn360.lua ~/photo.jpg --name person --style photo
```
输出一行 `TURN360 {"ok":true,"name":…,"gif":…,"mp4":…,"credits":6.848,"sq":…,"url":…}`，
退出码 0/1/2。产物 `<out>/<name>_turn360.gif`（`--gif-width 400` 默认）+ `<out>/<name>_*.mp4`。

**五步（都在 tool 里，别再手工拼）**：
1. **prep**：贴到 1024² 纯色方图、人物居中占 70%。有 alpha 直接用；不透明图自动 `rembg` 抠一次。
   底色默认 `--bg gray`（210,210,215，实测最稳）；`--bg auto` = 挑「离角色颜色最远」的候选底
   （银甲骑士会挑洋红 —— 对比最强但不好看，展示用还是 gray）。`--bg green|dark|r,g,b` 可指定。
2. **upload**：`curl -F reqtype=fileupload https://catbox.moe/user/api.php` → `https://files.catbox.moe/…png`。
   **apimart 的 video `image_urls` 只认 http/https（`data:…;base64` 一律 400）**，所以必须走公网图床；
   上传结果缓存在 `<out>/url.txt`，同一个 sq.png 不重复上传（`--dry` 只做到这一步就返回）。
3. **video**：`apimart /videos/generations`，`model=seedance-2.0-fast`，`--image <URL>` **图生视频**
   （纯文生视频锁不住形象，见 §12.15.17 的坑）。prompt 固定模板：原地匀速转 360°（正→右→背→左→正）、
   脚不动、静态机位无缩放、背景保持均匀 + 按 `--style` 追加 `2D cartoon …` 或 `Photorealistic …`。
   8s = 6.848 credits ≈ ¥4.57（4s 4.524→ 见 §12.15.17 的按秒线性）。
4. **gif**：`ffmpeg -vf "fps=12,scale=400:-1"` 抽帧 → `palettegen max_colors=200` 合成 gif。
5. 打印 `TURN360 {…}` 一行 JSON（含 credits）。

**实测（两次，都成）**：
- 真人照片（跑步照，先去底/去水印）→ `out/vid_person/turn360.gif`（400 宽 97 帧 3.9MB）
- 卡通骑士正面帧 `knight_walk16_front/kntfr_0.png --style cartoon` → `out/turn360_knifront/knifront_turn360.gif`
  （横幅 1024²、`bg=magenta` 那次是 auto；逐帧 `thumbs.png` 确认 正→侧→背→侧→正 一圈连贯、形象不飘）

**背景色是怎么来的（用户问「为什么有背景色」）**：图生视频出的 mp4 **没有 alpha 通道**，
背景就是 prep 贴上去那块纯色（默认 gray）——所以 gif 一开始带底色。想要透明底得自己抠：
`tools/turn360.lua` 第 4b 步已补 —— 取抽帧首图四角的**中位色当键色**（实测骑士那版 `EC61C6`）→
`ffmpeg -vf "fps,scale,chromakey=0x<key>:0.13:0.06,format=rgba"` → PIL 二值 alpha(>110) → 透明 gif
（`<name>_turn360_alpha.gif`，disposal=2 + transparency=0）。**别用 prep 的 bg 值当键色**：
视频模型会轻微改色（送进去的 magenta 是 (255,0,255)，回来是 EC61C6），必须探首帧实际颜色。
`--from-mp4 <已有 mp4>` = 跳过 prep/upload/video、只重出 gif（credits=0），调 gif 参数/复现不花钱。

**第 5 步：sprites —— 视频 → 24 帧精灵表（vid2sprite + 素材门禁 + 入库，一条命令打通）**
```bash
luajit tools/turn360.lua <正面图> --name kn360 --install godot/assets/knight_turn360
# 只重算素材不花钱：--from-mp4 <已有 mp4>（credits=0）；关掉：--no-sprites；定制：--frames 24 --cell 280x356
```
做什么（都在 turn360 内，`--frames/--cell/--install` 参数控制）：
1. 全尺寸 `fps=12` 抽帧 → 探首帧四角中位色当键色 → 逐帧软键成 RGBA
   （**为什么 turn360 要自己抠**：视频模型出的是带**纯色底的不透明 mp4**，直接喂 vid2sprite 时
   `corners_are_green()` 判 `keyed=false` → 画面带底）
2. **帧差剖面取「转动段」再等距挑 N 帧**（97 帧全用太密，门禁 `motion>=0.5` 会红；实测 24 帧刚好）
3. 对挑中的帧取 **union bbox** → `cell = bbox * 0.5`（向下取偶；`--cell` 可覆盖）→ `cols/rows` 按 cell 长宽比算
4. 调 `tools/vid2sprite.lua <pick> --frames N --cell WxH --cols --rows --seg-thresh 0.0 [--install dest]`
   （frames 是我们挑好的，所以 seg-thresh 0.0 = 全段照用）→ 素材门禁 → `tests/asset.lua install`
5. 一行 JSON 里 `sprites` 字段带 `dir/gate/frames/cell/segment/bbox/key/cmd`

**实测（`--from-mp4` 复用骑士那条视频，零成本）**：
`SLICE CHECK PASS frames=24 cell=280x356 opaque_med=18.0% opaque_min=16.5% motion=7.91`，
入库冒烟 `godot/assets/kn360_test`（manifest 24 帧 6×4 格）→ 已删。等价于 §12.15.18 手工那套。

**默认档已改成省钱档（2027-01-01，用户「ok」）**：`--model` 默认 `seedance-1-0-pro-fast`、
`--vres` 默认 `480p`（8s ≈ 0.70 credits ≈ **¥0.47**）。想要好画质显式给
`--model seedance-2.0-fast --vres 720p`（8s ≈ 6.85 credits ≈ ¥4.57，贵 10 倍）。
输出 JSON 里新增 `model`/`vres` 两个字段，一眼确认这次花了哪一档的钱。

**降本：`--vres 480p` + `--model seedance-1-0-pro-fast`（2027-01-01 实测）**
单价（apimart 模型页「规格价格」表，1 credit=$0.1≈¥0.668；pricing 列表首行的 $/秒 只是最低档）：
seedance-2.0-fast 480P 0.3984、**720P 0.856**（默认档，8s=6.848 credits≈¥4.57，就是之前的数）；
**seedance-1-0-pro-fast 480P 0.088、720P 0.2** → 8s 480P = **0.704 credits ≈ ¥0.47**（1/10 价）。
实测：`luajit tools/turn360.lua <图> --name kn480 --style cartoon --model seedance-1-0-pro-fast --vres 480p`
→ 640×640/193 帧 mp4，gate `SLICE CHECK PASS frames=24 cell=206x232 opaque_med=16.5% motion=13.95`（PASS）。
**结论：480P 够用**（最终 cell 才 206×232，源 640×640 富余）。`--vres` 经 `tools/apimart.lua video --vres` 的
`body.resolution` 传下去（不传=模型默认 720P）。
**踩到的两个坑**：(a) catbox 主站会 502 → 退 litterbox（`-F time=1h`，1h 有效）；(b) **灰底不能用 ffmpeg chromakey**——
银甲和灰底只差一点点，similarity 会把角色也扣掉（480P 版透明 gif 只剩几点碎渣），透明 gif 必须走和 sprites 同一套
软键 `alpha=clamp((|rgb-key|_1-60)/110,0,1)`（已改 turn360 的 4b 步）。

**同一路线也能出走路/跑步/攻击/待机：`--motion`（2027-01-01 用户「走路移动也可以改成这个路线」）**
`luajit tools/turn360.lua <正面图> --motion walk --duration 4 --frames 16 --install godot/assets/knight_walk16x`
同一条链（图生视频 → 软键 → 挑帧 → vid2sprite → 门禁 → 入库），只换两样：
1. **提示词模板** `MOTIONS`：`turn360`（默认，原地转 360°）/ `walk` / `run` / `attack` / `idle`
2. **挑帧模式**：`loop=true`（walk/run/idle）不再按「活动段等距」抽，而是
   **找最像的一对首尾帧当循环边界**（跨度 ≥ nfr 帧，用 64×64 灰度图 L1 比），
   在 [i,j] 里等距取 N 帧 → 循环首尾接得上；`loop=false`（turn360/attack）仍按活动段等距。
实测（seedance-1-0-pro-fast 480p，duration 4，frames 16）：
`SLICE CHECK PASS frames=16 cell=168x228 opaque_med=18.1% opaque_min=17.6% motion=9.59`，
sheet 16 帧是标准走路循环（`out/walk_kn/asset_knwalk/sheet.png`，侧身朝右、腿交替）。
4s 480P ≈ 0.35 credits ≈ ¥0.23（比 8s 转身还便宜一半）。
**坑（同一个又踩一次）**：`mo`（MOTIONS 查表结果）必须**声明在 `--from-mp4` 那个 if/else 分支之外**，
放分支里 `--from-mp4` 时是 nil → 挑帧那句 `mo.loop` 直接 `attempt to index local 'mo'`。
（和之前 `local py` 同一个教训：**分支内的 local 出了分支就没了**。）
**成本/速度取舍（用户：本地跑便宜但慢）**：本地路线（切片/门禁/入库/FFI）已全在 C + 本机，
慢的是**云视频生成那 40~60s 排队**（不是本机算力）；480P 便宜档已把单价压到 ¥0.23~0.47/条，
真瓶颈是「等生成」。要再快只能并行提交多条任务（apimart 并发上限随等级），不在本轮做。

**定论（2027-01-01，用户「这个就是转身的解决方案」）**：**假转身 / 朝向的唯一方案 = `tools/turn360.lua`**，
即「正面图 → 图生视频转 360° → 24 帧精灵表（素材门禁 PASS）→ 入库」这一条命令。
不再回头做路线①（深度图横移）、路线②（3~5 档关键帧）、也不再手工拼 vid2sprite 的步骤。
需要朝向素材：`luajit tools/turn360.lua <正面图> --name <名> [--style cartoon|photo] --install godot/assets/<名>360`。

**边界**：这是**展示用** 2D 视频/gif/精灵表，不是真 3D mesh（要 mesh 走 TripoSR 那条，未验）。
产出的 24 帧精灵表可当游戏素材（1 帧 = 一个 15°/30° 朝向，投影层按朝向切帧）。

### 12.16 转身素材接进投影层：按位移判翻转 → 播一次 16 tick「转身」（2027-01-01）

**背景**：§12.15.17 的 `knight_turn16`（16 帧 96×160，AI 视频转视角抽帧）入库后一直没接进 `godot/main.lua`
（原文写着「下一步（未接投影层）」）。这轮把它接上，**纯投影、不含任何玩法规则**。

**做法（`godot/main.lua` `sync_view` 单位投影那一段，+41 行）**：
- 触发条件**沿用已有的朝向判据**（不新增规则）：`sx < last.sx` → `flip_h = true`，face 从 false 变 true
  的那一刻 = 「转向」；`prev_face == nil`（单位刚出现那帧）**不播**转身，避免新单位一出场就转一圈。
- 相位只用 `tick`：`last.turn_t = tick`，`ph = tick - turn_t`，`ph < 16` 用 `turn_frames` 且 `frame = ph`；
  `ph >= 16` 切回 `frames_res` 走路帧 + 原来的 scale/position。**帧号 = 纯 tick 的函数**（确定性不变）。
- 换帧集时必须写回 `scale/position`（转身素材 cell 96×160、bbox 142、脚底 77 → `TURN_SCALE=96/142`），
  并 `last.fr = nil` 强制重写一次 frame（否则脏值缓存会把旧帧号当成已写过）。
- **素材缺失（`turn_loaded ~= 16`）→ `turn_frames == nil` → 整段跳过**，退回「直接 flip_h」的老行为。
- 代价：翻转发生的那一帧多 3 次跨桥写（scale/position/frames）+ 帧号写；不翻转的帧**零新增开销**。

**判据（可复现）**：
1. **合成 trace**（`~/iso_gen/godot/perf/mkturn.lua`：unit 1 先向右走 20 tick 再向左走 20 tick，
   翻转点 = tick 20）：`turn_trace.jsonl` 60 行 + `turn_plan.json` 在 tick 22 / 45 各截一张。
2. 跑法：`TRACE=…/turn_trace.jsonl PLAN=…/turn_plan.json OUT=… ISO_AUDIO=0 godot --path godot --fixed-fps 60 --agent-deterministic`
   → 两帧 png 出来；**看帧号**（临时 print，已还原）：tick 20 → fr 0，21 → 1，… 35 → 15，**36 → 回到走路帧 4**。
3. **看图**：tick 22 的角色是**正面朝向镜头**（转身中第 2 帧，不是侧身走路帧）；tick 45 已回到走路帧。
4. 门禁：`gate --name demo2` → **`ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`**
   （demo2 的单位只往一个方向走、不触发翻转 → 画面逐字节未变，golden 不用 --bless）；
   `tests/selftest.lua` → PASS。

**坑**：
- plan.json 里步进字段是 **`"tick"`**，不是 `"t"`（写 `t` → `math.floor(s.tick)` 拿到 nil →
  `_ready` 抛错 → `AGENT_FAIL gate=log exit=16`，之后 `_process` 每帧 index nil）。
- 调试 print 插在 `local fr_use = fr` 之后、`if last.turning` **之前**会打印出走路帧号（看着像「帧没变」），
  要放在那段 if 之后再印。

### 12.17 引擎 fork 源码备份（2027-01-01）

`~/iso_gen/godot/godot-4.8-stable`（本项目 fork 的引擎源码）**不是 git 仓库** → 引擎侧的 C++ 改动
（`modules/luajit/`、`main/main.cpp`）此前一直只在本地。现做一份干净的源码包随 game 仓库入库：

- **文件**：`backup/godot-4.8-stable-fork-src-20270101.tar.zst`（**35.9MB**，sha256 同目录 `.sha256`）
- **打包**：`tar --exclude=bin --exclude='*.gen.cpp' --exclude='*.gen.h' --exclude=doc/translations -C . godot-4.8-stable PACK_INFO.txt | zstd -19`
  - 排掉 `bin/`（构建产物 914MB + 二进制 155MB）、`*.gen.cpp/*.gen.h`（scons 会重新生成：
    `doc_translations.gen.cpp` 126MB、`icudata.gen.h` 17MB）、`doc/translations/*.po`
  - **保留** thirdparty、doc/classes → 拿回来就能重建（含 `PACK_INFO.txt`：基座版本/改动清单/重建命令/验收判据）
- **解包**：`zstd -dc backup/godot-4.8-stable-fork-src-20270101.tar.zst | tar -x -C ~/iso_gen/godot/`
- **大小对照**（实测，tar 从父目录打、exclude 用相对名）：全量除 bin 144MB(gz) / 再除生成物 85MB /
  再除 doc 51MB / 再除 thirdparty 26MB / zstd -19 后 35.9MB（本包）；只我们的改动 76KB。
- **为什么放仓库**：fork 的改动此前无法随 push 上 GitHub；35.9MB < GitHub 单文件 50MB 警告线。
- **坑**：`.gitignore` 里有 `*.tar.gz`（会被忽略，要 `git add -f`）——本包用 `.tar.zst` 不受影响；
  tar 的 `--exclude` 要写相对名（`bin`），写 `./godot-4.8-stable/bin` 不生效（第一次打包就这么错了，见 §12.1 第五刀附近）。

### 12.18 借 0 A.D./Spring 的 lockstep 校验和：replay 逐 tick 比、红了指到 tick+字段（2027-01-01）

**借什么**：0 A.D./Spring 的 lockstep 每回合（turn）记一个 checksum，两端比对 → 不同步立刻知道「第几回合」。
我们原来 `--replay` 只比**末态** `sim_hash`（`REPLAY FAIL h1=… h2=…`），一个 bug 追不到是哪一 tick 开始分的。

**改法**（`sim/run.lua`，纯 Lua，不动玩法/不动 sim_hash/画面逐字节不变）：
- `--replay` 时主跑每 tick 记一个**便宜的 32 位校验和**（FNV-1a，直接读 `g.player/units/bases/…`，
  不建表、不 `json.encode`、不 sha256），tick0 记 index 1。
- 重放每 tick 比一次；不等 → 只在失败路径上把「正确那一路」重建到该 tick（`g3`），
  `first_diff(g3:state(), g2:state())` 报**哪个字段**，并同时给两侧 sha256：

```
REPLAY FAIL tick=1 field=player.x csum1=922328720 csum2=-1513254528 h1=08ebaa… h2=10ddb3…
REPLAY OK ticks=2000 h=8dfe3b12…      ← 通过时的行也多了 ticks=（原来只有 h=）
```
- `tests/gate.lua`：**退出码 11 + stderr 里有 `REPLAY FAIL`** → 归因 `replay`（原来会被 sim 层的
  「sim 退出码 11」吃掉，报成 `sim`）；replay 层的 note 直接带那行 `REPLAY FAIL`（tick+field）。
- 新坏输入夹具 **nondet**（`tests/selftest.lua` 第 7 个）：`gate --bad nondet` 给 L0 命令加
  `SIM_BAD_REPLAY=1` → `sim/run.lua` 把输入日志第一条按键的 `d` 翻一下（模拟「输入日志记错/丢事件」）
  → 必须红在 `replay` 层（rc=11）。**判别器自证 6 → 7 个夹具**。

**量了再改（2000 tick `wait:2000 --replay`，3 轮取中）**：

| 做法 | 耗时 | 相对 |
|---|---|---|
| 原来（只比末态 hash） | **3.5 ms** | 1× |
| 朴素：每 tick `g:hash()`（全量 state+encode+sha256） | 318 ms | **90×** ← 砍掉 |
| 现在：每 tick FNV-1a 32bit 直接读数 | **6.0 ms** | 1.7× |

- 结论：**逐 tick 校验不要用全量哈希**（Lua 里 state 建表 + json.encode 才是成本），
  32 位 FNV 读数是 1.7× 就够定位；sha256 只在失败路径算一次。
- 回归：`selftest` 7/7 全红在预期层（`nondet → replay rc=11`）；
  `gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`；
  `luajit sim/run.lua --script "right:30;pick;wait:60" --replay --json` → `REPLAY OK ticks=90 h=881ce3e6…`。
- 坑：改 `sim/run.lua` 时别用「从某行截到文件尾整段替换」（我第一次就这么写，把文件尾的
  `if o.json then print(g:state_json()) end` 一起吃掉了 → gate 报 `sim --json 输出不是合法 JSON`，
  7 个夹具全红在 sim 层）。

### 12.19 借 Bevy/Flecs 的 snapshot/restore：时间旅行 + 从任意 tick 分叉（2027-01-01）

**借什么**：Bevy/Flecs 的 snapshot 思路 —— 整局状态是数据，随时能拍下来、恢复回去、从那儿分叉。
我们原来只能「从头跑脚本」，想试「第 2000 tick 换个走位会怎样」得把前面 2000 tick 重跑一遍。

**改法**（纯 Lua，不动玩法 / 不改 `sim_hash` / 画面逐字节不变）：
- `sim/game/sim.lua`：`g:snapshot()` → 纯数据表（tick/keys/player/units/nid/resource/wave/over/winner/
  selected/bases/ult_cd/whirl_cd，**不含** events/log，那两个不是状态）；`sim.restore(snap)` → 新的 g
  （**深拷贝**，不改原快照，所以同一快照能分叉多次）。
- `sim/game/json.lua` 新增 `M.encode_exact(v)`：数值用 `%.17g`（其余同 canonical）。
- `sim/run.lua` 两个开关：`--snap-out P`（跑完拍快照写盘）、`--from-snap P`（从快照接着跑）。

**踩到的坑（这条最重要）：canonical `json.encode` 会把数值钉到 4 位小数**
（`num()` 里 `math.floor(|v|*10000+0.5)/10000`，为了让哈希幂等）——拿它存快照，
斜着走时 `x/y` 是 `math.sqrt` 出来的无理数 → 恢复后被四舍五入 → **restore 出来的局立刻走偏**。
所以快照必须走 `encode_exact`（`%` 17 位有效数字）。
判别器自证把这条也写成了断言（`tests/snapshot.lua` 的 D）：
「全精度快照恢复后 40 tick 斜走 sim_hash 全等」+「canonical 快照**确实**会走偏」——两条同时成立。

**判据**：`luajit tests/snapshot.lua` → `SNAP OK ticks=200 snap_at=80 snap_bytes=229 branches=2`
（A 恢复→继续跑 120 tick 逐 tick sim_hash 全等 / B JSON 往返字节不变 / C 深拷贝+分叉独立 / D 精度）。
CLI 等价：`--script "right:60;wait:2040"` 与 `"right:60;wait:1940" --snap-out` 之后
`--script "wait:100" --from-snap` 的 `sim_hash` **同一个**（`19409b57…`，实测）。

**量了再说（诚实）**：这刀**不是性能优化**。2000 tick 全跑 2.7~3.1ms vs 从快照跑 100 tick 1.7~2.0ms
——差的那 1ms 基本是 luajit 进程启动，纯 sim 本来就快到没意义（AGENTS §3 已证：sim 2000 tick=1ms）。
它的收益是**能力**：不必重跑前缀就能分叉/时间旅行，给「agent 自己试探不同走位」开了口子。

**回归**：`tests/selftest.lua` → 7/7 PASS；`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0
roi_hud=1.0000 roi_board=1.0000`（玩法/哈希没动）；`tests/snapshot.lua` → 6 条断言全绿 rc=0。

### 12.20 借 Shards/Artificer 的 world-as-text：棋盘画成 ASCII，agent 直接读世界（2027-01-01）

**借什么**：Shards 的卖点是「world as text, typed actions」，Artificer 是「structured inspection」——
agent 不该为了知道「我站哪、怪在哪」去解一段 JSON，直接把世界画给它看。

**改法**（`sim/run.lua`，纯输出层，**不参与哈希、不改玩法**）：
- `--text`：跑完把棋盘画成 ASCII；
- `--text-every N`：每 N tick 画一张（看走势，不只看末态）。
- 图例：`@`=player、`*`=selected（选中目标覆盖在单位上）、`e`=满血、`E`=受伤、`x`=残血（hp≤max/2）、
  `.`=空；抬头一行给 tick/hp/res/wave/基地血/单位数，末尾说明坐标方向。

```
-- tick 120 [final] -- hp=100 res=0 wave=1 base(L/R)=100/100 units=3
|.......@.*|
|.........e|
|.........e|
```
- 判据：`--text` 与不带 `--text` 的 `sim_hash` **完全相同**（`abd4f5e9…` 实测）；
  `sim/run.lua --script "right:120;pick;ult;wait:60" --text --text-every 60` 出 3 张图。
- **坑**：`maybe_text()` 在 `emit_trace()` 旁边（文件前部），`draw_text` 定义在 `run_steps()` 之前
  → 报 `attempt to call global 'draw_text' (a nil value)`。Lua 要**先 `local draw_text` 前置声明**，
  再在后面 `draw_text = function(tag)` 赋值（不是 `local function`）。

**回归**：`selftest` 7/7 PASS；`tests/snapshot.lua` SNAP OK；`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`。

### 12.21 借 Craft/Artificer 的「校验器即门禁」：确定性静态审查 `tests/lint.lua`（2027-01-01）

**借什么**：Craft 的卖点是「场景/行为/资源全 schema 校验，agent 写的数据才可靠」；Artificer 是
「scripted verification，无 GUI 步骤」。我们的「确定性不可让」（AGENTS §0 铁律 4）一直是**靠约定守的**
—— 约定会被忘。把「真值层禁止哪些写法」做成一条命令，agent 改完 sim 先跑它（毫秒级），
比跑完整条门禁便宜。

**改法**（`tests/lint.lua`，静态扫 `sim/game/*.lua`，一行 JSON + 固定退出码）：
| 规则 | 级别 | 为什么 |
|---|---|---|
| `random`（`math.random*`） | **fail** | 真值层随机必须由 tick+seed 派生（同 seed → 同 sim_hash） |
| `time`（`os.time/os.clock/os.date`） | **fail** | 时间不是输入，读它 = 每次跑不一样 |
| `pairs-order`（`in pairs(`） | warn | Lua 遍历序不保证；要影响结果就得先排序或用 ipairs |
| `global-write`（顶格 `x = ...`） | warn | 写全局会跨脚本串味 |

- 行内豁免：`-- lint:allow <rule>`（理由写在注释里，只对那一行生效）——现有 2 处
  `pairs(self.keys)`（encode 会把键排序，顺序无关）已显式豁免 → 现在 **`LINT PASS fails=0 warns=0`**。
- 自证：`luajit tests/lint.lua --selftest` → 3 个坏样本（random/time/pairs）**全被抓** +
  干净样本**不误报** → `LINT SELFTEST PASS`（判别器自身就是被测试对象，同 §5 夹具思路）。
- 判据：`luajit tests/lint.lua --json` → `{"ok":true,"fails":0,"warns":0,"findings":[]}`，exit 0；
  有 fail 时 exit 1（warn 不挡）。

**坑（第一版就踩了）**：规则写成 `pairs%(` 会把 **`ipairs(` 一起匹配**（"ipairs" 里含 "pairs"）→
127 条 warn 全在喊狼来了；改成 `in%s+pairs%s*(` 才对。同理 `^%s*[%w_%.]*%s*=` 把表构造器的字段
（`tick = 0,`）也当全局赋值 → 必须**顶格**（`^[%a_][%w_]*%s*=[^=]`）。
**教训**：判别器写完必须先跑自证 + 在自己仓库上跑一遍看噪声——只喊狼的 lint 会被无视。

**回归**：`lint` PASS；`lint --selftest` PASS；`tests/snapshot.lua` SNAP OK；
`tests/selftest.lua` 7/7 PASS；`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`（画面/哈希零变动）。

### 12.22 补齐「无显示」洞：引擎自己找 xvfb（`platform/linuxbsd/godot_linuxbsd.cpp`，2027-01-01）

**洞是什么**：`--agent-op shot/play/movie/caps` 和 `--write-movie` 要真像素 → 要显示驱动。
机器上没有 `DISPLAY`/`WAYLAND_DISPLAY` 时引擎直接 `ERR_PRINT("Unable to create DisplayServer, all
display drivers failed")` + 退出码 2；之前的答案是「调用方记得 `xvfb-run -a`」。**无人值守不该靠记**。

**改法**（只在 `platform/linuxbsd/godot_linuxbsd.cpp` 的 `main()` 最前面加一个 re-exec）：
- 判据 3 条同时成立才动手：**没有** `DISPLAY`/`WAYLAND_DISPLAY`、**不是** `--headless`、op 需要像素
  （`--agent-op shot|play|movie|caps`，或显式 `--write-movie`，**或环境里有 `TRACE`**——那是项目的
  投影跑：`tests/gate.lua` / `tests/play.lua` / `tests/movie.lua` / 引擎 `--agent-op` fall-through
  都靠 `TRACE/PLAN/OUT` 认人，它要渲染+截图；**或环境里有 `ISO_LIVE`**——互动模式
  `tests/live.lua` 要截图，同样认这个环境变量）。`sim|diff|about|thumbs` 与 `--headless`
  **一律不动**（dummy 渲染器，本来就不要像素）。
  **第二刀（同一文件，2027-01-01 补）**：只按 op 判会漏掉「项目自己起的投影跑」——
  `env -u DISPLAY luajit tests/gate.lua --name demo2` 当时红在 log 层（`X11 Display is not available`
  → `Can't connect to a Wayland display`）。加上 `getenv("TRACE")` 这条判据后：整条门禁、
  7 个 selftest 夹具、`tests/play.lua`、`tests/movie.lua` 在**没有任何 DISPLAY 的机器上全部跑通**。
- 做的是 `execvp("xvfb-run", {"xvfb-run","-a", <自己>, <原样 argv…>})`；用环境变量
  `ISO_XVFB_WRAPPED=1` 防递归；`/usr/bin/xvfb-run` 不存在就原样继续（让原来的错误路径说话）。
- 补丁存档 `~/iso_gen/godot/patches/0003-auto-xvfb.patch`；增量编 12.8s
  （scons -j6 …，只重编那一个 .cpp + 链接）。

**判据（实测）**：
| 命令 | 结果 |
|---|---|
| `env -u DISPLAY -u WAYLAND_DISPLAY godot --path godot --agent-op shot --agent-script "wait:20" --agent-out DIR` | **rc=0**，`a.png` 333KB、`trace.jsonl`、`plan.json`（改前 rc=2，只有报错没有图） |
| 同上 `--agent-op movie --agent-script "wait:10"` | **rc=0**，64 个 `frame*.png` |
| `env -u DISPLAY -u WAYLAND_DISPLAY godot --headless --path godot --agent-op about` | rc=0，`AGENT_ABOUT {…}`（不走 xvfb） |
| `--headless --write-movie <dir>/frame.png --quit-after 10` | 不崩（`MovieWriter: headless display has no viewport texture - frame capture skipped` 一次），**目录必须已存在** |
| `luajit tests/gate.lua --name demo2` | `ok=true ssim=1.0000 phash_hd=0 roi_hud=1.0000 roi_board=1.0000`（真 DISPLAY 路径没变） |
| **`env -u DISPLAY -u WAYLAND_DISPLAY luajit tests/gate.lua --name demo2`** | **`ok=true ssim=1.0000 phash_hd=0`（加 TRACE 判据前是 `log` 层红）** |
| 同上 `luajit tests/selftest.lua` | **7/7 全红在预期层（PASS）** |
| 同上 `tests/play.lua "wait:60" out/x` / `tests/movie.lua "wait:10" out/y 6` | 有 trace/plan/log；movie 出 11 帧 + `thumbs.png`（3×2） |
| 同上 `luajit tests/live.lua out/live` | **`ok=true`**，`hash == replay_hash`（`9dcafaa3…`），`shot=true`，tick=278 |
| **xvfb 路径 vs 真 DISPLAY 路径同一张图** | `PIXDIFF {"changed_frac":0,"mean":0,"peak":0,"ssim":1,"phash_a":"809251b5b2363693","phash_b":"809251b5b2363693","roi":{"board":{"ssim":1},"hud":{"ssim":1}}}` —— **逐像素相同** |

**诚实**：这不是 offscreen Vulkan（那要写一个不建窗口的 DisplayServer，还没做）。它补的是
「**引擎自己能起显示**」这条：一台没有 X 的机器上 `godot --agent-op shot` 直接可用。

**xyfb 不是降级路径（实测）**：同一脚本 `wait:40` 在真 `DISPLAY=:0` 与 `env -u DISPLAY`（走
auto-xvfb）各截一张 `a.png`，`--agent-op diff` 比对 → `changed_frac=0 mean=0 peak=0 ssim=1`
`phash_a == phash_b == 809251b5b2363693`，`roi.board.ssim=1 roi.hud.ssim=1`。**逐像素相同** ——
所以自动 re-exec 到 xvfb 不会让门禁/截图结果变样（否则「无 DISPLAY 也能跑」就成了另一个画面）。
**顺手发现的另一个洞（未修）**：`--write-movie` 给的**目录不存在**时两种模式都 **signal 11**
（`out/hl_mv.log` 里的 backtrace，有 DISPLAY 也一样；目录建好就正常）——是 `MovieWriter` 开文件
没查失败，跟 headless 无关，属于另一个小 bug。

### 12.23 顺手补的洞：`--write-movie` 输出目录不存在 → signal 11（2027-01-01）

**根因**（`servers/movie_writer/movie_writer.cpp` `MovieWriter::begin`）：
`Ref<DirAccess> dir = DirAccess::open(path);` 目录不存在时返回**空 Ref**，下一行
`dir->get_space_left()` 直接空指针解引用 → 段错误（跟 headless 无关，有 DISPLAY 一样崩）。

**改法**（`patches/0004-movie-missing-dir-guard.patch`，4 行）：`dir.is_null()` 时 `WARN_PRINT` 一次
（「cannot open output directory … recording will likely fail」），跳过空间检查，让后面的
`write_begin()` 自己报错。判据：`--headless --write-movie <不存在的目录>/frame.png --quit-after 10`
→ 改前 **rc=134 核心转储**，改后 **rc=2（干净退出）+ 一行可归因 WARNING**；
有 DISPLAY 走同一路径一样 rc=2。增量编 13.3s。
回归：`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`；`tests/lint.lua` → `LINT PASS`。

### 12.24 补齐「跨架构/跨构建的 sim_hash」：可移植性判据 `tests/portable.lua` + lint 的 libm 规则（2027-01-01）

0 A.D./Photon Quantum 走定点；我们走 **double**。走 double 不是「碰运气」，得能说出**为什么它稳**：

- **稳的部分**：`sim/game/sim.lua` 只用 `+ - * /` 和 `math.sqrt`（全文件扫过，`math.` 只出现在
  `math.huge`（比较上界，不参与算术）和 `math.sqrt`（IEEE 754 **正确舍入**：同一输入在任何
  平台/编译器/libm 版本都同一个结果）。
- **会漂的部分**：`sin/cos/tan/exp/log/pow/atan…`（libm 只保证 1 ulp 以内，跨版本/架构会差）；
  真值层**一个都没用**——这条从此由 lint 的 `libm` 规则守住（fail 级，判别器自证第 4 个坏样本）。
- **余量**：canonical `json.encode` 把数值钉到 4 位小数（`num()`），实测 1e-16 级 ulp 漂移
  encode 出来**一模一样** —— 这层钉位把 ulp 级差异吃掉，但**不是保证**（是余量，不是证明）。

**判据**（`luajit tests/portable.lua` → `PORTABLE OK sim_hash=2a67594b8f20`，exit 0）：
| 断言 | 结果 |
|---|---|
| A 同一脚本 JIT 与解释器 `-joff` 的 `sim_hash` | 相同（`2a67594b8f20…`） |
| A 同上 `-O0`（关掉优化） | 相同 |
| B 真值层不含 libm 富函数 | 0 命中 |
| C 1e-16 级漂移不改 encode 输出 | 成立 |
| **D 真跨架构：aarch64 vs x86_64 sim_hash** | **相同（`2a67594b8f20…`，第 5 条断言）** |

**D 怎么做的（2027-01-01，这一条把「跨架构未验证」从缺口里划掉）**：
```
cd ~/iso_gen && cp -r /opt/LuaJIT luajit-arm64 && cd luajit-arm64
make clean                                  # 关键：/opt/LuaJIT 里可能有 x86 的 .o，不清会 "file in wrong format"
make HOST_CC=gcc CC=aarch64-linux-gnu-gcc TARGET_SYS=Linux TARGET_FLAGS="-march=armv8-a" \
     TARGET_LDFLAGS="-static" BUILDMODE=static -j6
qemu-aarch64-static ~/iso_gen/luajit-arm64/src/luajit ~/Desktop/game/sim/run.lua --script "<demo2>" --json
```
实测：ARM 版是 **LuaJIT 2.1.1780076327**（宿主是 2.1.1796874287 —— **跨架构 + 跨版本**），
`sim_hash = 2a67594b8f20a89a10f3e4207345293f08ad0b1a884bca89b2037cb1106be9a9`，与 x86_64 **逐位相同**。
`tests/portable.lua` 的 D 断言自动找 `qemu-aarch64-static` + `~/iso_gen/luajit-arm64/src/luajit`
（`ISO_LUAJIT_ARM64` 可覆盖），找不到就记 na（不红）。

**坑（又是判别器自己的坑）**：lint 第一版把 libm 规则写成 `math%.sin|math%.cos|…` ——
**Lua 模式没有「或」，`|` 是字面量** → 一条都不中（selftest 的 4 号坏样本当场抓到）。
改成「先 `math%.([%a_][%w_]*)` 抓名字，再查 `names` 表」。**教训同 §12.21**：
判别器写完先跑自证，别信「看着像」。

**回归**：`lint` PASS（fails=0 warns=0）、`lint --selftest` 4/4 全抓 + 干净不误报、
`portable` PORTABLE OK（A/B/C/D 四条）、`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`（没动玩法/哈希）。

**补记（2027-01-01 同日晚）：这一条现在有真跨架构证据了** —— 见上面 D 断言：
aarch64（qemu + 交叉编的 ARM LuaJIT，版本都不同）跑同一个 demo2 脚本，`sim_hash` 与 x86_64 逐位相同。
「走 double 稳不稳」从「论证」变成了「**同一条断言 + 实测**」。

### 12.25 补齐「agent 契约」的最后一处漏：未知 `--agent-op` 不再静默成功（2027-01-01）

**洞**：`godot --headless --path godot --agent-op nosuchop` 以前**静默走正常启动** →
`rc=0` + 一行 `ERROR: TRACE 未设置`。agent 读 `rc=0` 会当成成功（「假绿」正是 §8.3 第 5 条点名的坑）。

**改法**（`main/main.cpp` 的 F8 块开头，19 行补丁 `patches/0005-unknown-op-guard.patch`）：
`--agent-op` 非空且不在 `gate|sim|diff|shot|play|movie|thumbs|caps|about` 里 →
打 `AGENT_FAIL {"gate":"api","exit_code":17,"note":"unknown --agent-op '<x>' (known: …)"}` 并 `_exit(17)`
（与其它 agent 失败路径同一个 api=17 形状，agent 不用学第二种错误格式）。

**判据**：`--agent-op nosuchop` → **rc=17** + 那一行 AGENT_FAIL（改前 rc=0）；`--agent-op about` 仍秒回
`AGENT_ABOUT {…}`；`gate --name demo2` → `ok=true ssim=1.0000 phash_hd=0`。增量编 13.2s。

**这批补齐的账**（主表 4 个洞全关 + 顺手 3 个 bug + 2 处连带补齐）：
| 洞 | 状态 |
|---|---|
| 无显示时 shot/movie 出不了帧 | ✅ §12.22 引擎自己 re-exec `xvfb-run`（判据：无 DISPLAY + 非 headless + op 要像素 / `TRACE` / `ISO_LIVE`） |
| 同上，**项目自己起的投影跑**（gate/play/movie）与**互动模式**（live） | ✅ 补 `getenv("TRACE")` 与 `getenv("ISO_LIVE")` 两条判据后：`env -u DISPLAY` 下 gate `ok=true`、selftest 7/7、movie 出帧、live `ok=true hash==replay_hash` |
| `--write-movie` 目录不存在 signal 11 | ✅ §12.23 空 Ref 检查（rc 134 → 2） |
| 跨架构 sim_hash 说不清为什么稳 | ✅ §12.24 portable A/B/C + lint libm 规则 |
| **跨架构实测** | ✅ §12.24 D 断言：aarch64（qemu + 交叉编 ARM LuaJIT，版本都不同）`sim_hash` 与 x86_64 **逐位相同** |
| agent 契约的假绿（未知 op rc=0） | ✅ §12.25 `--agent-op nosuchop` → rc=17 + AGENT_FAIL |
| 英文契约 | ✅ `AGENTS.en.md`（退出码字典 / `--agent-op` 全表 / 命令 / 确定性规则） |
| offscreen Vulkan（真 headless 出帧） | ⬜ 未做（要写不建窗口的 DisplayServer，量大；auto-xvfb 已覆盖「无 DISPLAY 也能出帧」的实际需求） |
| 3D 能力面 / 导出打包 | ⬜ 未做（3D 刻意不做：2D 真值层要确定；导出打包是另一个问题，本机也没装 export templates） |

### 12.26 补齐「一条命令跑完回归」：`tests/all.lua`（2027-01-01）

**洞**：§8 的规矩是「一条命令 → 一行 JSON + 固定退出码」，但回归散在 5 个脚本里
（`lint` / `lint --selftest` / `portable` / `snapshot` / `selftest` / `gate`），无人值守时
得记着按顺序敲哪几条 —— 少敲一条就是「假绿」。

**做法**：`luajit tests/all.lua [--fast] [--script S] [--name demo2]`，串起 6 个 stage，
每条只汇总成一行 JSON：`{ok, failed_stage, exit_code, mode, stages[], summary}`。
**退出码沿用 §8.2 字典，不自创**：lint/portable/snapshot 红 → **11**（replay：确定性破了）；
selftest 红 → **17**（api：判别器自己坏了，门禁不可信）；gate 红 → gate 自己的 exit_code。

**判据（实测）**：
| 命令 | 结果 |
|---|---|
| `luajit tests/all.lua`（full，无 DISPLAY 也行） | `{"exit_code":0,"mode":"full","ok":true,"summary":"lint:ok lint_selftest:ok portable:ok snapshot:ok selftest:ok gate:ok"}` |
| `luajit tests/all.lua --fast`（毫秒级四条，不起引擎） | 同上四条 ok，`exit_code:0` |
| 坏输入（临时挪走 `tests/snapshot.lua`）| **`{"exit_code":11,"failed_stage":"snapshot","ok":false,"summary":"lint:ok lint_selftest:ok portable:ok snapshot:FAIL(rc=1)"}`** —— 子进程 rc 是 1，对外报的是字典里的 11（判据归项目、字典归引擎） |

**坑**：`os.clock()` 只算**本进程** CPU 时间 → 给子进程计时恒为 0（第一版 `ms` 字段全是 0，
是假数字，已删）；`json.encode` 把 nil 字段整个丢掉（`failed_stage` 只在失败时出现，读的人要
按 «有则读» 而不是 «必有»）。

### 12.27 素材尺度不再写死：从帧图的 alpha 包围盒现算（2027-01-01）

**问题**：`godot/main.lua` 里角色缩放/脚底锚点是一组**写死的数字**：
`WALK_BBOX_H=167`（knwalkgif16 的角色高）、`WALK_FEET_DY=87`、`TURN_BBOX_H=142`、`TURN_FEET_DY=77`、
挥剑的 `WALK_VIS_H/142.0`。换一套素材（cell 96×160 → 154×232 → 240×400、角色高 167 → 143）
就得回来手改这些常量，改漏一个角色就虚胖或飘起来 —— **素材链是自动的，接进投影层却被写死卡住**，
这正是「换素材 = 只换文件、不动渲染代码」目标的最后一块硬骨头。

**为什么不读 manifest**：`godot/assets/*/manifest.json` 的 `frames[].bbox` **单位不统一** ——
`knwalkgif16` 是 cell 坐标（y 37..203，cell 154×232），`knight_walk16` 是**源表坐标**
（y 73..1005，源表 4096²），`knight_attack16` 也是源表坐标（y 18..1020）。
按 manifest 算会三种素材三套口径。**图里的 alpha 包围盒才是唯一真值**。

**做法**（`godot/main.lua`，纯投影层，不改 sim）：
- `new_meas() / feed_meas(m, img)`：每加载一帧，`img.get_used_rect()`（Rect2i，alpha>0 的包围盒，
  cell 坐标）+ `img.get_size()`（cell 尺寸）→ 累计**并集** `y0=min(y)`、`y1=max(y+h)`、`cell_h`。
- `meas_scale(m, visible_h, fb_bbox_h, fb_feet_dy)`：
  `scale = WALK_VIS_H / (y1-y0)`（最高的那帧 = 96px）、`feet_dy = y1 - cell_h/2`
  （脚底相对 cell 中心的下落量，替换原先手填的 87 / 77）。
- 走路加载（knwalkgif16 → knight_walk16 → legacy4 三级回退）、转身、挥剑三条路径各带一个 meas，
  量完就 `WALK_SCALE, WALK_FEET_DY = meas_scale(...)`；**量不到（pcall 失败/帧全透明）→ 退回原来的兜底常量**。
- 挥剑 `slash_spr.scale` 改用量出来的 `ATK_SCALE`（以前是 `WALK_VIS_H/142.0`）。
- 启动多打一行 `[godot] metrics …`（walk/turn bbox_h、scale、feet_dy），换素材对不对一眼可见：
  `metrics walk: bbox_h=170.0 scale=0.56471 feet_dy=89.0 | turn: bbox_h=145.0 scale=0.66207 feet_dy=79.0 | atk: scale=1.05495`

**实测数字（阈值/实测值，注意与手填的差）**：
| 组 | 手填 | alpha 并集量出来 |
|---|---|---|
| knwalkgif16 | 167 / 87 | **170 / 89** |
| knight_turn16 | 142 / 77 | **145 / 79** |
| knight_attack16 | 142（借用） | **91**（挥剑那 16 帧角色只有 88~91px 高 → scale 1.055） |

量出来的比手填略大（170 vs 167）是因为 alpha 包围盒含抗锯齿边缘像素 —— 那是「图上真实存在的像素」。

**判据**：`luajit tests/all.lua` 全绿（lint / lint --selftest / portable / snapshot / selftest / gate 六条 ok）；
`gate --name demo2` → `ok=true`、`ssim=0.9944 phash_hd=1 roi_hud=1.0000 roi_board=0.9937`
（比例微调 170 vs 167 → 画面差 1 个 phash 位，仍在容差内，不用 --bless）；
看图：`out/slashchk/a.png` 挥剑帧的角色与邻居走路角色同高、脚底同线（atk scale 1.055 生效）。

### 12.28 offscreen Vulkan（headless 真出帧）：已落地（2027-01-01）

**问题**：`--headless` 走 `DisplayServerHeadless`，`create_func` 无条件 `RasterizerDummy::make_current()`，
`get_rendering_drivers_func()` 只列 `{"dummy"}` → 哪怕显式给 `--rendering-driver vulkan` 也不出帧
（日志里 `RendererDummy… leaked` 就是它）。没有显示器时过去只能靠 `0003-auto-xvfb.patch` 自己 re-exec 进 xvfb。

**查过的两条路**：
- `VK_EXT_headless_surface`（**不可用**）：loader 列了该扩展，`vkCreateHeadlessSurfaceEXT` 在 NVIDIA RTX 3080
  返回 VK_SUCCESS，但紧接着 `vkGetPhysicalDeviceSurfaceCapabilitiesKHR/FormatsKHR` **驱动里 SIGSEGV**
  （裸 Vulkan 探针复现；同探针 lavapipe 正常）。不是 Godot 的问题，不能用。
- **不要 surface 的 RenderingDevice（采用）**：`RenderingDevice::initialize(ctx, INVALID_WINDOW_ID)` 这条路
  `main_surface == 0` 时本来就能跑（frame_count=1、设备选择 `present_supported || main_surface == 0`、
  队列选无 surface 的重载），只需解三个卡点。

**改法**（补丁 `~/iso_gen/godot/patches/0006-offscreen-vulkan-headless.patch`，200 行，5 个文件）：
1. `servers/display/display_server_headless.{h,cpp}`：`get_rendering_drivers_func()` 增 `"vulkan"`；
   `create_func` 在 **`--rendering-driver vulkan` 且来源是命令行**（`RENDERING_SOURCE_COMMANDLINE`）时，
   建 `RenderingContextDriverVulkan` + `RenderingDevice::initialize(ctx, INVALID_WINDOW_ID, /*force_main_instance*/true)`
   + `RendererCompositorRD::make_current()`；失败则 WARN 并回落 dummy。析构里 `memdelete` 设备/上下文
   （顺序同 DisplayServerX11：**不要**自己先调 `finalize()`，析构会再调一次 → SIGABRT）。
   `window_can_draw/can_any_window_draw` 返回 `rendering_device != nullptr`（让渲染循环真跑）。
   另外把 `p_resolution` 写进 `size`（headless 过去恒 64x64 → 离屏帧只有 64x64）。
2. `servers/rendering/rendering_device.{h,cpp}`：`initialize(..., bool p_force_main_instance = false)`，
   `is_main_instance` 不再等同于「有窗口」（否则 headless 设备不算主实例：header/pipeline cache 不生效，
   且 `submit()/sync()` 的 main-instance 守卫会拦）；`screen_prepare_for_drawing` 无 swapchain 时静默
   返回 `ERR_CANT_CREATE`（`blit_render_targets_to_screen` 已有「窗口最小化」早退，不再每帧刷 ERROR）。
3. `servers/display/display_server.cpp`：删掉 `can_create_rendering_device()` 里 `name == "headless" → false`
   的硬编码短路（下面本来就会看有没有真设备）。

**已规避但没走的路：** 新增 DisplayServerOffscreen 类（照 headless 抄一份）——不需要，直接复用 DisplayServerHeadless
+ 条件分支即可，少 200 行重复代码。

**判据**（`luajit tests/offscreen.lua`，已进 `tests/all.lua` 的 offscreen stage）：
```
luajit tests/offscreen.lua
→ {"ok":true,"status":"ok","exit_code":0,
   "offscreen_sha":"c4d4549bfa04cf6477f8fa697a5cfc037115071c102e097846262454af1fa796",
   "display_sha":"c4d4549bfa04cf6477f8fa697a5cfc037115071c102e097846262454af1fa796",
   "note":"offscreen Vulkan 与显示驱动逐字节相同"}
```
即 `env -u DISPLAY -u WAYLAND_DISPLAY godot --headless --rendering-driver vulkan --path godot --agent-op shot --agent-script "right:20"`
出的 `a.png` 与 xvfb 路径的 `a.png` **逐字节相同**（640x360，333436 字节）。无 GPU/Vulkan 时该 stage 记 `na`、exit 0。

**注意 / 后悔药**：
- 只有**显式** `--rendering-driver vulkan` 才走 offscreen；plain `--headless` 仍是 dummy（不悄悄起 GPU 设备，
  老命令行行为不变）。
- 退出时仍有 `ParticlesShaderRD never freed` / `RID leaked` 的 ERROR/WARNING（资源在渲染器收尾阶段释放顺序问题，
  不是这次引入的；rc 仍 0，`tests/all.lua` 全绿）。
- 截图路径没变：`main.lua` 用 `get_viewport().get_texture().get_image()`（RD 渲染目标），与 swapchain 无关。
- 回退：不给 `--rendering-driver vulkan` 或换回 dummy 即回到旧行为；auto-xvfb 补丁保持不动（真显示路径照旧）。

**验证命令汇总**：
```bash
# offscreen 真出帧（无 DISPLAY）
env -u DISPLAY -u WAYLAND_DISPLAY ~/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64 \
  --headless --rendering-driver vulkan --path godot --agent-op shot --agent-script "right:20" --agent-out ~/iso_gen/offshot
luajit tests/offscreen.lua        # 两条路 sha256 相同 → ok
luajit tests/all.lua              # 7 stage 全绿（lint/lint_selftest/portable/snapshot/selftest/offscreen/gate）
```
### 12.29 世界模型 → 直接渲染（`world/*.json` + `godot/world.lua`）：已落地（2027-01-01）

**要解决什么**：以前「看到一个画面」必须先把那一局 sim 跑出来（trace.jsonl → `godot/main.lua` 投影）。
于是「渲染一个世界」和「玩法」绑死了：想画一张图，得先有一局游戏。现在拆开——

- **世界模型** = 一份纯数据（`world/demo_world.json`，schema `world/v1`）：`size / clear_color / camera /
  background / grid / sprites[] / dots[] / lights[] / hud`。**里面没有任何玩法字段**（没有 tick、没有
  sim_state、没有血量规则），因为它根本不进 sim。
- **渲染器** = `godot/world.lua`（配 `godot/world.tscn`）：读 `ISO_WORLD=<world.json>` → 建真节点 → 出图。
  不读 trace、不跑 sim、`main.lua` 一行没改。

**层映射**（与 `main.lua` 共用同一套「素材度量」：scale/feet_dy 从帧图 alpha 包围盒现算，不读 manifest）：

| 世界模型字段 | 真节点 |
|---|---|
| `background` | `Sprite2D`（`res://assets/<name>/<file>`，等比铺满，`z=-1`） |
| `grid` | `TileMapLayer` + 程序化 `TileSetAtlasSource`（格子底色/线色/行列/原点） |
| `sprites[]` | `AnimatedSprite2D`（`SpriteFrames` + `frame` 直接给 + `flip/tint/z`） |
| `dots[]` | `Sprite2D` + 程序化圆片 `ImageTexture`（`radius/color`） |
| `lights[]` | `PointLight2D` + `GradientTexture2D` 径向（`energy/scale/color`） |
| `hud` | `CanvasLayer` + `ColorRect` + `Label` |
| `camera` | `Camera2D`（`position/zoom`） |

**环境变量**：`ISO_WORLD=<abs json>`（必填）、`WORLD_SHOT=<abs png>`（第 `capture.frame` 帧后截图退出）、
`WORLD_DUMP=<abs json>`（落节点计数/相机，判据用）。素材缺失 → 跳过该图层（不崩）；拿不到 Image API → 兜底常量。

**判据**（`luajit tests/world.lua`，已进 `tests/all.lua` 的 world stage）：
```
luajit tests/world.lua
→ {"ok":true,"status":"ok","exit_code":0,"identical":true,
   "counts":{"bg":1,"grid":1,"sprites":3,"dots":2,"lights":1,"hud":1,"frames":32},
   "sha_a":"b99768681768ef135cce97fed8637dc3e26fb331a7f7a74e3429083947aebd6f",
   "sha_b":"<同上>",
   "note":"同一份世界模型两次渲染逐字节相同（世界 → 画面 是纯函数）"}
```
即同一份 `world.json` 两次 offscreen Vulkan 出图**逐字节相同**（画面是世界的纯函数）；改一个字段
（例：`sprites[0].frame` 3→8）→ sha 变成 `aaeec2d4…`（证明确实由世界模型决定，不是缓存）。
没有 Vulkan/GPU → 记 `na`、exit 0（不假装绿，也不误报红）。退出码沿用 §8.2（画面不同 = 18）。

**两条路的边界（别搞混）**：`main.lua` 那条仍是「玩法 + 投影」（有 trace/tick/事件）；
`world.lua` 这条是「纯世界描述 → 画面」，可以做关卡预览、素材验证、UI 稿、agent 画示意图——
**它不做玩法模拟**，要动起来还是走 sim + `main.lua`。

**世界模型的图也能由图片模型出（2027-01-01，`tests/worldgen.lua`）**——
世界模型里的 `background`（或任意 `sprites[i]`）可以带一个 `gen` 块：
`{"prompt": "…", "model": "nano-banana-3-ext", "res": "1K", "size": "16:9"}`。
`luajit tests/worldgen.lua` 一条命令：读 `world/gen_world.json` → 找到带 `gen` 的素材 →
缺图才调 `tools/apimart.lua image`（0.12 credits/张）→ 落 `godot/assets/<name>/gen.jpg` + `gen_meta.json`
（溯源 prompt/model/res/size/sha256）→ 再调 `tests/world.lua` 渲染出图。输出一行 JSON
`{ok, generated[], cached[], render{counts,sha,identical}, shot}`。

三条实测坑（都在这里面吃过了）：
- **图片模型吐的是 JPEG**（`gen_bg_20270101_191635_1.jpg`，1344x756）。**按真实扩展名存**——
  JPEG 存成 `gen.png` 会让 Godot 的 `Image.load` 按扩展名挑 loader → 加载失败，`world.lua` 的
  `bg` 计数变 0（画面没背景，其余节点全在，很容易误读成「世界模型写错了」）。
  `godot/world.lua` 现在也做了兜底：按 `file` 找不到就同名试 `.png/.jpg/.jpeg`。
- **缓存键 = prompt|model|res|size|refs 的 sha256**（存在 `gen_meta.json` 的 `key`）：
  没变 → 直接用现成图（`cached[]`，不花 credits）；改了 prompt 才重出（`generated[]`）。
- **不进 `tests/all.lua`**：出图花钱，回归链里放它会无人值守时烧 credits（`tests/world.lua` 才是纯渲染判据，不花钱）。

判据（实测）：
```
luajit tests/worldgen.lua
→ {"ok":true,"gen_count":1,"cached":[{"name":"gen_battlefield","sha256":"67474297…"}],
   "render":{"counts":{"bg":1,"grid":1,"sprites":2,"dots":1,"lights":1,"hud":1,"frames":16},
             "identical":true,"sha":"58a87717…c240c"},
   "shot":"out/worldgen/world/a/a.png","exit_code":0}
```
第一次跑 `generated[1]` 有值（真出图，0.12 credits），第二次跑 `cached[1]`（0 花费），
两次 `render.identical=true`。图见 `out/worldgen/world/a/a.png`（新生成的战场地面 + 两个骑士 + 格子 + HUD）。

**本地出图（免费）已接上，API 只作后备（2027-01-01）**——
用户指出本机已有 `/opt/static_comfyui`（Static ComfyUI + stable-diffusion.cpp）：
`/opt/static_comfyui/cpp/sd/build/img_hires`（Z-Image diffuser + Qwen3-4B LLM 编码器 + ae.safetensors VAE）。
实测 640×360 / 8 步 / cfg 1.0 → **11–15s 一张**（RTX 3080），零 credits。

`tests/worldgen.lua` 现在按 `gen.engine` 分派：`"local"` / `"api"`，不写则
**本地可达就本地、否则 apimart**（`local_available()` 看 `img_hires` 与 diffusion gguf 在不在）。
缓存键第一段就是 engine（换引擎不会误用旧图）。`world/*.json` 不用改（`gen` 块照旧）。

三个实测坑（都是硬错误，不记就会再踩）：
- **必须给 `GGML_BACKEND_PATH=/opt/sd/build-dl/bin/libggml-cuda.so` +
  `LD_LIBRARY_PATH=/opt/sd/build-dl/bin:/opt/static_comfyui/cpp/sd/build`**，否则 ggml 动态后端
  找不到 CUDA 插件 → `No devices found!` + `failed to initialize diffusion backend`（0.15s 就失败）。
- **必须给 `--no-quality-prefix`**：`img_hires.cpp:562` 默认把
  `masterpiece, …, professional portrait, medium shot, realistic skin texture` 拼到提示词前面，
  于是「俯视战场」会画成一张**人脸大特写**（实测过，一眼就是它）。另外 `--no-quality-prefix`
  是**旗标**（不带值），写成 `"--no-quality-prefix \"prompt\""` 会被当成一个 prompt 字面量 → 跑成
  打印 usage 并 rc=1（第二次踩）。
- img1.sh 默认的 `z_image_turbo-Q5_K_M.gguf` 本机没有，实际在的是 `z_image_turbo-Q8_K_M.gguf`。

判据：
```
luajit tests/worldgen.lua            # 第一次 generated（engine=local，~11s，0 credits）
→ {"ok":true,"generated":[{"engine":"local","sha256":"61e5776b…"}],
   "render":{"counts":{"bg":1,…,"sprites":2},"identical":true,"sha":"401e09b9…"}}
luajit tests/worldgen.lua            # 第二次 cached（0 花费）
→ {"ok":true,"cached":[{"sha256":"61e5776b…"}],"generated":[]}
luajit tests/world.lua               # 纯渲染判据仍全绿（sha b9976868…，与是否出图无关）
```
质量上本地 Z-Image 8 步不如 apimart 的 nano-banana（地面纹理更糊、道具靠边），但**免费 + 离线 + 11s**
够用来做占位/迭代；要高质量再 `gen.engine="api"` 显式走付费。

### 12.30 分块世界 + 视锥流式 + LOD（回答「WebGL 世界探索游戏怎么渲染这么多场景」的落地片）（2027-01-02）

`world/*.json` 新增 `chunks` 段（`seed` / `size` / `view_radius` / `near` / `mid`），
`godot/world.lua` 第 8 节落地：**世界按 `size` px 切块，内容只由 `(seed, cx, cy)` 的纯函数生成**
（`lcg` 线性同余，无 random / 无时间 → 同世界逐字节可复现），**只有相机 `view_radius` 圈内的
chunk 才建节点**，距离决定三档 LOD：

| 档 | 距离 | 表现 |
|---|---|---|
| near | `d <= near` | 地形贴图 + 每个道具一个 `Sprite2D`（可挂逻辑/动画） |
| mid | `d <= mid` | 地形 + 道具烘进同一张贴图（整块 1 个节点） |
| far | 其余 | 只有地形平均色（8×8 贴图） |

于是**活着的 chunk 恒等于 `(2*view_radius+1)^2`，节点/道具数不随世界总尺寸涨**——
这就是「提前把世界规划好（seed 纯函数）+ 运行时滑窗动态分布（active set + LOD）」那两条
在真实引擎里的样子。相机每帧 `chunk.update()`，chunk 坐标没变就早退（dirty 判断），
出视野的 `remove_child + queue_free`。

`WORLD_CAM="x,y"` 环境变量可覆盖相机位置（流式判据用，不必改 json）。

判据（一条命令一行 JSON + 固定退出码，已挂进 `tests/all.lua` 的 full 模式）：
```
luajit tests/worldstream.lua
→ {"ok":true,"chunks_a":25,"chunks_b":25,"props_a":41,"props_b":41,
   "same_cam_identical":true,"diff_cam_differs":true,
   "sha_a1":"fc61033f…","sha_b1":"a9e12b85…","exit_code":0}
```
三条判据：① 同相机两次渲染逐字节相同（sha 相等）；② 相机挪到 3328,3328（chunk 13,13，
完全不同的区域）后**活着的 chunk 数不变**（25=5×5）、道具数不变（41）；③ 两个位置画面不同
（流式真换了内容，不是一张背景糊弄）。无 Vulkan → `na` + exit 0。

`luajit tests/world.lua`（demo_world.json，无 chunks 段）仍全绿，sha `b9976868…` 不变。

### 12.31 3D 世界（俯角透视 + 立体道具 + 分块流式 LOD）（2027-01-02）

用户指出「现在的游戏世界是平面、没有角度、不是立体的」→ 新增 **`godot/world3d.lua`**
（+ `godot/world3d.tscn`，`ISO_WORLD3D=<world.json>`），与 2D 的 `world.lua` 并存不替换：

- **Camera3D 透视 + 俯角**（`camera.pitch_deg` 55°、`fov` 42°、`distance` 460），
  配置在 `world/stream3d_world.json`：`camera.target/distance/pitch_deg/fov/sun_*`
- **真光照**：`DirectionalLight3D`（`shadow_enabled=true`）+ `WorldEnvironment`
  （`background_mode=1` 纯色、`ambient_light_source=2` 环境光，背光面不发黑）
- **立体道具**（按 chunk seed 生成的 3 类）：`SphereMesh` 石块 / `BoxMesh` 石柱 /
  `CylinderMesh` 树干 + `SphereMesh` 树冠；`StandardMaterial3D` 上色（`solid_mat` 缓存同色材质）
- **角色仍是真帧图**：`Sprite3D` + `billboard=1`（公告板）站在 3D 世界里，
  `visible_h` 按贴图高度换算 scale（和 2D 版同一套「画面里多高」语义）
- **分块流式 + 三档 LOD** 与 §12.30 同构：chunk 内容只由 `(seed,cx,cy)` 的 lcg 纯函数决定；
  只有相机注视点 `view_radius` 圈内的 chunk 建节点（活着的 chunk 恒 25=5×5）；
  `near` 全道具立体 + 64² 地形贴图，`mid` 隔一个留一个 + 32²，`far` 只 8² 平均色地形。
  相机每帧 `chunk_update()`，chunk 坐标没变就早退。
- 环境变量 `WORLD_CAM="x,z"` 覆盖注视点（流式判据用，不必改 json）

判据（已挂进 `tests/all.lua` full 模式）：
```
luajit tests/world3d.lua
→ {"ok":true,"chunks_a":25,"chunks_b":25,"pitch_deg":55,"is_3d":true,
   "same_cam_identical":true,"diff_cam_differs":true,"exit_code":0}
```
四条判据：① 同相机两次渲染逐字节相同；② 注视点挪到 (3840,3840)（chunk 15,15）后
**活着的 chunk 数不变**；③ 两位置画面不同；④ `pitch_deg` 在 (10,89) 之间 = 真有俯角不是平面。

**注意**：`godot/main.lua` 的玩法投影仍是 2D（那条跟 sim 绑着，改它要另开一刀，别顺手混进来）。

#### 12.31.1 小兵走起来 + 用 360° 转身素材（2027-01-02）

用户问「小兵不走吗」→ `world3d.lua` 的精灵加了 `apply_sprite_tick(frames_drawn)`：
- 帧动画：`fps` 决定；`world/frame` 是起始帧
- 走动：`walk_speed` px/s 沿 `(walk_dx, walk_dz)` **三角波往返**（`walk_range` 为半程），
  纯 tick 函数（不读 delta、不用 random）→ 同帧数同画面，`tests/world3d.lua` 仍逐字节可复现

用户又问「不是有 360 度旋转素材？」→ 用 **`godot/assets/knight_turn360`**（`knt360_0..23.png`
24 帧，见 §12.15.18）替换 walk16：json 里加 `"turn360": true`，此时
**帧号 = 朝向角**而不是时间：`heading_frame(deg, n)` = `round(deg / (360/n)) % n`，
`deg = math.deg(math.atan2(hz, hx))`（走动方向 `(dx,dz)`；返程时 `(dx,dz)` 取反 → 自动转身 180°）；
`face_deg` 给了就用固定朝向。素材朝向映射：**0=+X(右) 6=面向镜头(+Z) 12=-X 18=背向(-Z)**。

实测（`out/demo3d/t360_a.png` / `t360_b.png`，间隔 1.5s）：四个骑士各自朝向不同、返程时转过身，
位置也在变。`tests/world3d.lua` 仍全绿。

#### 12.31.2 「先转身，再走路」（2027-01-02）

用户纠正：「应该是转动后 走路」——原来 turn360 精灵是**散步方向直接定帧**（一路朝一侧、返程瞬间翻 180°），
转过身是瞬时的、看不出「转」。改成四段循环（纯 tick 函数，`t = tick/60`）：

| 阶段 | 时长 | 朝向 heading | 位置 |
|---|---|---|---|
| 原地转 1 | `tt = 180/TURN_RATE`（0.6s） | `h1-180` → `h1` 线性 | 不动 |
| 走过去 | `wt = range/speed` | `h1` | `0 → range` |
| 原地转 2 | `tt` | `h1` → `h1+180` | 停住 |
| 走回来 | `wt` | `h1+180` | `range → 0` |

`h1 = deg(atan2(dz, dx))` 是目标方向；`TURN_RATE = 300 deg/s`（24 帧素材每帧 15° → 每 ~50ms 换一帧，
看起来就是原地转圈）。turn360 精灵现在**帧号只由 heading 决定**，转身阶段位置不动、走路阶段朝向不变。
`phase` 字段让每只错开起始相位（不一起转），仍然是 `t + phase` 的纯函数 → 确定性不变。

实测：`out/demo3d/kseq.png` 是同一位置连续 6 帧裁切（隔 0.22s），能看到朝向在换、人往右走出画面。
`luajit tests/world3d.lua` 全绿（两次渲染逐字节相同）。

#### 12.31.3 转身用转身帧、走路用走路帧（素材不齐 ≠ 没有走路帧）（2027-01-02）

用户：「你就是转动一下然后就移动它了，根本没有走路，是素材不齐？」
**不是素材不齐，是我上一版取错了帧集**：turn360 那 24 帧是**原地转身**（站姿、脚不动，
只是朝向在变），拿它当走路帧 → 移动时脚是死的，看着就是「平移」。真正的走路循环是
`godot/assets/knight_walk16`（16 帧 96×160，腿在交替迈步，面朝 +X 侧视）。

于是 `world3d.lua` 的混合模式（json 同时给 `pattern`=走路帧集 和 `turn_pattern`=转身帧集）：
- **转身阶段**（原地、位置不变）→ 用 `turn_pattern` 的帧，帧号由 heading 决定（`heading_frame`）
- **走路阶段**（位置变化）→ 用 `pattern` 的帧，**按时间帧播**（`frame0 + floor(t*fps)`），
  并按朝向左右镜像：`flip_h = cos(heading) < 0`（walk16 只画了面朝 +X 的侧视）
- 两套素材尺寸不同（240×400 vs 96×160）→ 换贴图时按 `visible_h` **重算 scale**（`set_sprite_tex`），
  等高不跳变
- `turn360` 老开关还在（只有一套 turn360 帧时按 heading 取帧），但 demo 已改成混合模式

判据仍 `luajit tests/world3d.lua` 全绿（sha 更新）。实测截图 `out/demo3d/mseq.png`（隔 0.18s，腿在迈）
与 `nseq.png`（隔 0.42s，转身帧 → 走路帧 → 走出画面）。

#### 12.31.4 小兵巡逻：平滑转身 + 位移驱动走路帧（2027-01-02）

用户：「最基本的 小兵在地图里走来走去 看上去自然 流畅 可以转向 走路」。
换成**路点巡逻状态机**（json 里小兵给 `patrol: {radius, points, speed, turn_rate, seed, heading}`）：

- 路点：`make_patrol(seed, x, z, radius, count)` 用 lcg 在出生点周围撒 `points` 个点（纯函数，同 seed 同轨迹）
- 状态机每 tick 固定 `dt=1/60`（纯 tick 函数 → 同帧数同画面）：
  - `|wrap180(want - heading)| > 3°` → **原地转身**：`heading += clamp(diff, ±turn_rate*dt)`，位置不动；
    帧用 `turn360` 转身帧集按 `heading` 取帧（看不见脚动但朝向在转，符合「原地转身」）
  - 否则 → **迈步走**：位置沿 headed 方向前移 `speed*dt`；走路帧由**累计位移**推进
    `f = floor(trav / stride * (n*0.5)) % n`（walk16 的 16 帧 = 2 个完整步态 → 一步 8 帧，脚不滑）
  - 到点（<0.5px）→ `wp = wp % n + 1`
- 朝向角约定：0=+X(右)、90=+Z(朝镜头)、180=-X、270=-Z(背向)；走路帧按 `cos(heading)<0` 做 `flip_h`
- 老的单线往返模式保留（兼容没写 `patrol` 的 world json）

坑：`make_patrol` 是 `local function`，定义必须放在 `_ready`（调用它的 build_world）**之前** ——
Lua 的函数值在词法位置才绑定，写在后面就是 `attempt to call global 'make_patrol' (a nil value)`
（实测：报错被 gate 的 log 层抓到 exit 16）。已挪到 `lcg` 后面。

实测：`out/demo3d/pseq.png`（4s 内 8 帧，隔 0.5s）四只小兵各自沿不同方向走动、到点转身再走。
`luajit tests/world3d.lua` 全绿（sha 变，因为初始帧变了）。

#### 12.31.5 3D 角色方案文档（2027-01-02）

小兵「自然流畅走来走去」的长期主线与保底路线单独成文：**`3d_route.md`**
（本地 image→3D Hunyuan3D-2.1 → Blender → Godot toon 着色器 为主线；
8 方向 2D sprite 为保底，只差右前/右后 2 套）。含本机环境实测
（GPU 必须用 `/data/venv/bin/python`，系统 python3 是 CPU-only）、
候选模型对比表、逐步命令与「生成后看一眼网格，不行立刻切 B」的判断点。

#### 12.31.6 3D 角色管线跑通：shape → paint → 绑骨 → toon 进 world3d（2027-01-02）

`3d_route.md` 的路线 A 全链走通，细节与命令见 `3d_route.md` §8–§13（那里是操作手册，这里只存结论与坑）。

**产物链**（都在 `out/3d/`，只有最后一步入库）：
立绘 → `knight_raw.glb`(428k 面) → Blender 减面 12k 面 `knight_dec.glb` →
paint `knight_tex_m4.obj`(2048² PBR) → 绑骨 14 骨 + `walk` 1s/24fps `knight_walk_m4.glb` →
`godot/assets/knight3d/knight_walk.glb` → `world3d.lua` 的 `s.glb` 分支。

**三条值得记的判据/坑**

1. **`parent_set(type='ARMATURE_AUTO')` 对扫描网格会静默失败**：只打一行 bone heat warning，
   op 仍返回 `FINISHED`，但 `vertex_groups` 为 0 → 导出的 glb 里**动画在动、网格不动**。
   判据是「帧间顶点最大位移 > 0」；解 = 解析权重（按 bbox 的 z 分段 smoothstep + `|x|` 判手臂）。
2. **paint 串色靠「多参考图」压，不是靠堆分辨率/视图数**（四档实测，`3d_route.md` §11）：
   8 视图与 6 视图产出 md5 完全相同（view selection 挑同一批视角）；768 分辨率与 10 视图在 21GB 卡上
   崩 `NVML_SUCCESS == ... nvmlInit_v2_() INTERNAL ASSERT FAILED at CUDACachingAllocator.cpp`；
   **512 + 4 张参考图（turn360 的 0/90/180/270）串色基本消失，且耗时不变**。
3. **骨骼动画必须确定性地摆**：靠 delta 自动播会让 `tests/world3d.lua` 的 `same_cam_identical` 变红；
   → `ap.play(anim)` + `ap.pause()`，之后每 tick `ap.seek(位移推进 % len, true)`。
   同理 glb 必须 `godot --headless --path godot --import` 一次才 `gs.load` 得到，
   且模型默认朝 +Z（`rotation_y = 90 - heading`）。

**toon/cel 落地**（`godot/world3d.lua`）：`TOON_SHADER`（spatial / `unshaded, cull_back` /
fragment 自己算 banded lambert 三档 + rim，不写 `light()` 回调）+ `OUTLINE_SHADER`（`cull_front` +
`VERTEX += NORMAL*width`，作 `next_pass`）；`sun_dir` 由相机参数 `sun_pitch/sun_yaw` 算常量
（与 `DirectionalLight3D` 解耦）；`apply_toon()` 逐 surface 取 glb 的 `albedo_texture` 覆写。
world.json 里 `"toon": false` / `"outline": 0.01` 可覆盖。
着色器内**无 TIME / 无噪声 / 无随机** → `same_cam_identical` 仍 true。

**决定：不全切 glb**（`3d_route.md` §13）——5 只全换 glb 后（`out/3d/world_glb_all.json`），
在这个俯视相机（小兵屏上 ~30px 高）下 3D 版**不如帧动画好读**（盔缨从上看是一坨蓝、侧身分不清前后）。
`world/stream3d_world.json` 保持混用：**4 只 sprite 帧动画 + 1 只 glb 模型**。
3D 路线的画质天花板是 paint 贴图（碎块 UV 岛 + 512 上限），不是着色器/骨骼；要超过 sprite 得走
`design.md` §12.15 路线⑤（低模 + 正交相机 + 赛璐珞 → 渲多向帧图）。

**门禁**：`luajit tests/world3d.lua` → `ok=true`（`same_cam_identical=true`，sha 随贴图/着色器换过两版）；
`luajit tests/lint.lua` → `LINT PASS`；`luajit tests/all.lua` → **10 阶段全 ok**
（lint / lint_selftest / portable / snapshot / selftest / offscreen / world / worldstream / world3d / gate）。

**坑：Nano 的 4×4 表**不等分** → 等分硬切会把上一行的脚切进下一格顶部（2027-01-02 修）**。
现象：`knight_walk_front16` / `knight_walk_back16` / `knight_turn16` 第 4..15 帧**顶部 y=0 有棕色靴子残留**
（看着像「别的角色混进来了」）。根因是 `game_slice_bbox` 按 `sw/cols, sh/rows` 等分切格，
而 Nano 出的人物会越过 1/4 格线（实测 `out/mvfront2` 行带 = 26..268，等分线 256 → 上一行溢出 12px 的脚
落到下一格前 14 行）。
修法：`native/slice.c` 新增 `game_slice_cells`（ABI 3→4）——**按白色间隙找内容带**：先按行投影切
`rows` 条，每条再按列投影切 `cols` 列，每格 bbox 取带内实际非背景像素；带数 ≠ `cols*rows` 就返回 0，
`godot/tests/slice.lua` 回退老的等分网格（`slice_bbox`）。判据：重切后
`顶行 min ≥ 22`（`knight_walk16`）/ `≥5`（front）/ `≥0`（back，盔缨本来顶到边）/ `≥14`（turn16），
三个门禁全 PASS。**画面因此变了 → `gate --name demo2 --bless` 显式重掷 golden**（原因就是去掉了残留，
不是调渲染参数）。切完必看：`python3` 逐帧算 alpha 顶行，`min(tops)` 掉到 0 就说明还有上一行的东西溢进来。
