# AGENTS.md — ~/Desktop/game

**本文件是项目约束，不是教程**：每条都是实测验证过的性能优化最佳实践（2026-12-31），
动手改性能相关代码前**逐条遵守**。原理与完整数据见 `design.md` §12.1/§12.2/§12.3；
代码 > 本文档 > `design.md` 里的旧数字。

**项目定位**：AI-agent 优先的游戏开发项目 —— agent **写**代码、自己**玩**、自己**看**效果、自己**测**流程
（`design.md` §0.1 的四能力表；流程与判据见本文 §8）。人只给想法与审美。

## 0 铁律（改代码前先读）

1. **量了再改，改完再量**：没有前后数字的「优化」不算优化。基准夹具在 `~/iso_gen/godot/perf/`
   （不入库）：`mkstress.lua` 造 2001 行 × 40 单位 = 7.4MB 的合成 trace，
   `bench.sh <trace> <plan> <outdir> [label]` 跑引擎并打印 `frame_avg/p50/p90`、`loop_avg`、
   `draw_avg`、`nodes`、wall 并**把启动与帧时间分开**（`wall - frames_sum`）。
2. **量性能必须带 `--agent-deterministic`**（vsync 关、max_fps 固定）——否则 `frame_us` 量到的是
   present 等待的 16.6ms 噪声，所有对比都不可信。
3. **先猜再验是错的**：用 `--agent-timeline` 的 `loop_us/sync_us/draw_us` 定位相位，别整段盲改。
4. **确定性不可让**：任何优化都必须让「同脚本 → 同画面 / 同 `sim_hash`」。判据是门禁：
   `luajit tests/gate.lua --script "<script>" --name demo2` → `ok=true`，
   `ssim=0.9924 phash_hd=0 roi_hud=1.0000 roi_board=0.9914`（这是改前的基准值，改了必须还是它）。
5. **改完必跑**：`luajit tests/lint.lua`（确定性静态审查，毫秒级）+ `luajit tests/selftest.lua`（7 夹具）+ 上面的 gate。
   只改 Lua/文档不算「改 C」（改 `~/iso_gen/godot/...` 里的 module 才要增量编 12s）。
6. **不知道引擎 API / 要查引擎源码 → 先读 `GODOT_ARCH.md`，用 `lens` 命令查**，
   **不许用传统的 `grep` / `read` 去翻 `~/iso_gen/godot/godot-4.8-stable` 的源码**（见 §5.0）。
   `lens` 的索引已建好（`~/.local/share/lite/codesearch/godot-4.8-stable`），`grep/read` 是退路不是首选。
7. **本项目是 AI-agent 优先的游戏开发项目**：任何验证都必须是「一条命令 → 一行 JSON + 固定退出码」，
   做到 agent 无人值守就能自测、自归因（见 §8「全自动流程」）；**不许**依赖人肉看画面 / 口头结论。

## 1 性能瓶颈在哪（别再猜错）

| 层 | 每帧成本（2001 帧 × 40 单位压测） | 能不能砍 |
|---|---|---|
| 引擎 `SceneTree::process` + message flush | ~146us | 与本项目无关，别动 |
| **Lua ↔ bridge 的跨桥调用**（`Object::set`、属性 get、方法闭包） | 原本 ~200us + | **能砍，是主要着力点**（见 §2） |
| `RenderingServer::draw`（节点/命令 flush） | ~300us | 要砍得动节点数/合批 |
| Lua 表分配 | 可忽略 | **别碰**（见 §3） |
| 启动 trace 解析 | 7.4MB → 242ms（已用 C 解析器砍过） | 已优化 |

**结论一句话：瓶颈是「每次跨桥 + 每个 `Object::set`」，不是 Lua 分配。**

## 2 投影层（`godot/main.lua`）的硬约束

**投影层不写玩法规则**（唯一例外见 §2.7 互动模式：引擎里跑的是同一份 `sim/game/` 模块，不是重写规则）。

1. **值没变就不往引擎里写**：所有每帧投影字段都要有 dirty 判断
   （单位 `sx/sy/fr/fl/hw` 放 `unit_last[id]`，相机 `cam_last_ox/oy/zoom`，淡出 `fade_seeked`）。
   写引擎前先比本地缓存，字段没变就跳过——这一刀曾把 `sync_view` 49.5us → 35.7us。
2. **能批量就批量：走 `gs.bulk.*`，不要逐单位跨桥**。投影第 2 步的顺序固定为
   「**先纯 Lua 算完（含 dirty 判断）→ 再几次 `gs.bulk` 一次写完**」，
   Lua 侧用**复用缓冲**（`bp_nodes/bp_xy/bp_n`… 只覆写前 n 项，零分配）：
   - `gs.bulk.set_vec2(nodes, "position", xy, n)`（xy 平铺 `{x1,y1,…}`）
   - `gs.bulk.set_num(nodes, "frame", vals, n)`
   - `gs.bulk.set_shader(mats, "flash", vals, n)`
   这一刀是收益最大的一刀：`loop_us` 338 → 221us（-35%），`frame_us` 663 → 533us（-20%）。
3. **每帧不写「跟着父节点走」的东西**：一个单位 = 一个 `Node2D` 根（`_get_unit_node`），
   spr/bg/fg 挂其下、局部偏移建节点时固定 → 移动只写 **1 次** `root.position`（原来 3 次）。
4. **属性 get 也要省**：`spr.material` 原来是每单位每帧一次属性 get + 一次 `ObjBox` userdata 分配
   → 建节点时缓存进 `nd.mat`（`loop_us` 368 → 349us）。
5. **重绘/文本要 dirty**：`player_dot.queue_redraw()` / `hud_label.text` 只在值变时调
   （省掉每帧一次 `_draw` 与一次字符串构造/写入）。
6. **`gs.Vector2(...)` 每帧每单位分配一次就够**——批量接口吃平铺数字数组，不再逐个建 Vector2 表。
7. **互动模式（`ISO_LIVE=<dir>`）是唯一的「非 trace」入口，但分层不变**：引擎里的内嵌 LuaJIT
   **`require("sim")` 跑同一份 `sim/game/` 模块**（`package.path` 指 `res://../sim/game/`），
   外部进程（`luajit -e` / 任何 agent）把命令**追加**到 `<dir>/cmd`，引擎每帧只读新增字节 →
   推进 tick → 投影 → 把当帧真值原子写回 `<dir>/state.json`。**和真人玩没区别，手换成外部进程**。
   - 命令：`key <dir> <0|1>` / `act <pick|ult|whirl>` / `step N` / `shot <abs png>` / `log <abs json>` / `quit`
   - 纪律：不在投影层重写规则；确定性照旧——把 `input_log.json` 拿回纯 sim 重放，`sim_hash`
     必须与互动那局**完全相同**；判据 = `luajit tests/live.lua out/live` → `ok=true`。
   - `state.json` 是当帧真值；要等就轮询 `frame` 变大（不是「读缓存」）。

## 3 不要做的事（实测无收益，别重走）

- **`table.new` / `table.clear`（OpenResty 那套）**：它们本来就是 LuaJIT 内建
  （`require("table.new")` 直接可用，同一套 C 实现）。试过把热点全换成它（容器预分配、`alive`
  逐帧 clear、复用 Vector2 表）→ A/B 三轮 `frame_avg` 725us vs 683us（无收益，已还原）。
  **Lua 侧建表的成本不是问题，别在这花时间。**
- **bridge 方法闭包缓存**（`push_cached_method`）已实现但本负载 `loop_us` 持平——热点在属性写。
  留着给「每帧大量方法调用」的场景，**别指望它救帧时间**。
- **别把 sim 用 C 重写**：`luajit ~/iso_gen/godot/perf/simport.lua` 量出 2000 tick 里
  `step=1ms`、`state+encode=31ms`、`sha256=9ms`，合计 41ms —— 重写收益≈0。

## 4 「大量纯计算」下沉 C + FFI（`native/`）

**分工别搞反**：

| 热点 | 写在哪 | 为什么 |
|---|---|---|
| 每帧跨桥 / 写 Godot 对象 | fork 的 `modules/luajit/lua_bridge.cpp`（改完增量编 12s） | Godot 对象是引擎内 C++，**FFI 摸不到** |
| 纯数值计算（不碰对象：图像统计、空间查询、寻路、超长序列化） | 仓库根 `native/*.c` + `godot/ffi_native.lua` | 不必改引擎、不必重编 |

已落地范例：`native/pixdiff.c` + `native/build.sh` → `native/libgame_native.so`；
`godot/ffi_native.lua` 是**唯一的 `ffi.cdef`/`ffi.load` 点**（找库顺序 `res://../native/` →
`$GAME_NATIVE_LIB` → `./native/`），`abi` 版本不符返回 nil。

约束：

1. **可回退**：拿不到 `.so` / 没有 ffi / 符号缺 / ABI 不符时必须能回退纯 Lua —— 判据是
   **`nat.available`**（false = 所有包装函数是返回 nil 的桩），原因在 `nat.err` + 一行 stderr。
   **别写成 `if nat then`**：LuaJIT 的 `require` 在 loader 返回 nil 时把 `package.loaded` 置成
   `true`，于是 `nat` 是个 boolean、一调就 `attempt to index a boolean`（这是踩过的坑，
   所以 `ffi_native` 现在**永远返回表**，不返回 nil）。
2. **两条路结果必须逐字节相同**：C 的累加顺序照抄 Lua 版（行优先、double、不减顺序）；
   验证手法是「改前存一份输出、改后 diff」。已验：pixdiff 两对图 `PIXDIFF` 输出 diff 全等。
3. **C 里禁 `-ffast-math`、`rand()`、时间、全局可变状态**——`sim_hash`/golden 必须只随输入变。
4. **GC 安全**：`ffi.cast("T*", lua_string)` 的裸指针只当场用，**不许存起来**（字符串被 GC 就是悬垂）。
5. **判据**：几十万次循环才值得 C（像素统计、上千单位空间查询）。640×360 一对图的像素统计
   墙钟 0.353s → 0.167s（剩下全是引擎启动），这就是它该在 C 里的样子。

## 5 引擎分叉侧（`~/iso_gen/godot/godot-4.8-stable`）

### 5.0 查引擎 API / 源码：**先读 `GODOT_ARCH.md`，用 `lens`**（不是 grep/read）

```lua
-- 索引在 ~/.local/share/lite/codesearch/godot-4.8-stable，path 一律给仓库根
lens{ action="grep",   path=ROOT, pattern="某符号|某补丁" }          -- 找已知名字（1~2s 扫全仓）
lens{ action="locate", path=ROOT, query="不知道名字的语义描述" }     -- 语义找文件/符号
lens{ action="peek",   path=ROOT.."/某文件.cpp", line=147, lines=14 } -- 读上下文（path 要是文件）
lens{ action="context",path=ROOT, query="Object::set", depth=2 }     -- 调用链（仅上游符号有效）
```
（`ROOT=~/iso_gen/godot/godot-4.8-stable`；`GODOT_ARCH.md` 有完整的「问什么→哪条命令」表和三条坑）

- **不许**用 `bash grep` / `read` 去翻引擎源码——那是退路，只有 `lens` 明确查不到时才用。
- `modules/luajit` 不在 ctags 符号表里（`locate`/`context` 查不到 `LuaInstance::call_lua`）→
  我们自己的模块用 `lens{action="grep", path=ROOT.."/modules/luajit", pattern=…}` 或 `peek`（文本读）。
- `lens` 的行号是索引快照，改过 `modules/luajit/*.cpp` 后行号会漂 → 以 `peek` 读到的当前文件为准。
- 增量编（12s）：
  `cd ~/iso_gen/godot/godot-4.8-stable && ~/iso_gen/godot/.venv-scons/bin/scons -j6 platform=linuxbsd target=editor debug_symbols=no linker=mold accesskit=no c_compiler_launcher=ccache cpp_compiler_launcher=ccache progress=no`
- **改过 C 必须重编 + 起验证实例跑真回合**，再看门禁；别「只改 C 不重编就 reboot」。
- bridge 侧已做的优化（`modules/luajit/lua_bridge.cpp`）：
  `FastJsonParser`（`gs.json_parse` 直通，7.4MB 546→238ms）、`cached_sn`（Lua 字符串 → `StringName*`
  registry 缓存）、`gs.bulk.*`、`push_cached_method`。
- **踩过的坑**：`cached_sn` 的 cache-miss 分支 `rawset` 已吃掉 key+ud，只能 `lua_pop(L,1)`
  （多弹一个 → Lua 侧 `table index is nil`，`_process` 每帧静默失败，要靠 `xpcall`+traceback 才看得见）。
- 引擎侧三个 `--agent-*` 开关（`--agent-probe` / `--agent-timeline` / `--agent-deterministic`）
  的发射点/退出码坑见 `design.md` §12.1「三个坑」。

## 6 常用命令速查

```bash
# 压测（性能改动的唯一判据来源；产物放 ~/iso_gen/，别写 /tmp）
~/iso_gen/godot/perf/bench.sh ~/iso_gen/godot/perf/stress_trace.jsonl \
    ~/iso_gen/godot/perf/stress_plan.json ~/iso_gen/godot/perf/out_mylabel mylabel

# 门禁（画面/确定性）
luajit tests/gate.lua --script "right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120" --name demo2
luajit tests/lint.lua            # 确定性静态审查（真值层禁 random/time；改 sim 先跑这个，毫秒级）
luajit tests/lint.lua --selftest # lint 判别器自证（3 坏样本全抓 + 干净不误报）
luajit tests/snapshot.lua        # 快照/恢复判据（SNAP OK：恢复后逐 tick sim_hash 全等）
luajit tests/selftest.lua            # 7 个坏输入夹具
luajit tests/caps.lua                # 27 项引擎能力探针（要有 DISPLAY）

# 单进程性能量
luajit sim/run.lua --script "wait:2000" --trace-out /tmp/t.jsonl --plan-out /tmp/p.json --out /tmp/o
luajit ~/iso_gen/godot/perf/simport.lua     # sim 各段耗时

# 查引擎 API / 源码（不用 bash grep / read 翻引擎源码！）
# 见 GODOT_ARCH.md 与 §5.0：lens{action="grep|locate|peek|context", path=~/iso_gen/godot/godot-4.8-stable, …}

# 素材链一条命令：出 4x4 表（Nano）→ 切片（C 内核）→ 素材门禁 → meta.json
luajit tests/asset.lua gen --name knight --prompt "<4x4 重绘提示词>" --ref <png> --res 1K --out out/asset_knight
luajit tests/asset.lua install out/asset_knight --dest godot/assets/knight_walk16   # 成品装进游戏目录（--dest 必填）
luajit tests/asset.lua check out/asset_knight        # = tests/slice.lua --check
luajit tests/asset.lua meta  out/asset_knight        # 溯源：prompt / refs md5 / sheet md5

# 素材链分步：4x4 角色表 → 切片（C 内核）+ 素材门禁
luajit tests/slice.lua <sheet.png> --cols 4 --rows 4 --cell 96x160 --out out/sliced --name knight
luajit tests/slice.lua --check godot/assets/knight_walk16      # 素材门禁（空白帧/静止帧/脚底对齐）
luajit tests/slice.lua --selftest                              # 素材门禁判别器自证（好 PASS + 2 坏各自红）

# 编辑器 agent（无界面编辑器，模拟人操作：开场景/看树/改属性/加节点/存盘）
luajit tests/editor.lua "open:res://main.tscn;tree;get::position;set::position=vec2:11,22;save:res://out_x.tscn"
# 引擎侧：modules/luajit/lua_script.{h,cpp} 支持 --@tool（is_tool）与编辑器 hint 下的 can_instantiate 门禁；
#          编 Lua 脚本要跑在编辑器里 → 源码头写 `--@tool` + `--@base SceneTree`

# 互动模式（外部 luajit -e 像玩家一样操控真引擎里的一局）
luajit tests/live.lua out/live        # 端到端自测（含重放等价断言）
# 引擎侧 agent 开关（2027-01-01，F1/F2/F3）：
#   --agent-script "right:60;pick"        → gs.agent_script() 返回解析好的词表（C++ 解析）
#   --agent-state  <path>                 → 每帧调 Lua 的 _agent_state()，写 {"frame","tick","state"} JSONL
#   --agent-replay <trace> [--agent-range a:b] [--agent-loop] → gs.agent_replay()，区间回放/循环
#   --agent-op about → 一行 AGENT_ABOUT json（引擎自述 agent 能力，换版本第一件事）
#   --agent-op sim|diff|play|shot|movie|thumbs|caps [--agent-script S] [--agent-out DIR] [--agent-a A --agent-b B]
#                                        → 单进程跑完（shot/movie 要显示驱动；无 DISPLAY 时引擎自己 re-exec 到 xvfb-run，不用手包）
#   gs.agent_fail(gate, note) / gs.agent_exit_code(gate) → 引擎侧的归因通道 + §5 退出码字典（F4）
#   --agent-gate "<词表>" [--agent-name demo2] [--agent-out dir] → 引擎跑 tests/gate.lua，
#        打印一行三元组 JSON，退出码就是门禁退出码（F4/F8；Lua 报错也会打 AGENT_FAIL 行）
#   细节与坑见 design.md §12.1「F1/F2/F3 落地片」（Lua 走 lua_setfenv，_G 里没有全局）
# 手动：ISO_LIVE=$HOME/iso_gen/live1 godot --path godot &  然后
luajit -e 'local f=io.open(os.getenv("HOME").."/iso_gen/live1/cmd","a"); f:write("key right 1\n"); f:close()'

# 正面图 → 360° 转身展示图（角色展示：图生视频 + 自动抠底 + 上传图床 + 出 gif，一条命令）
luajit tools/turn360.lua <正面图.png|jpg> --name <名> [--style cartoon|photo] [--bg gray|auto] [--dry]
       [--install godot/assets/<名>360] [--frames 24] [--cell 280x356] [--from-mp4 <已有mp4>]
       [--model seedance-1-0-pro-fast] [--vres 480p]   # 默认=省钱档 8s≈¥0.47；720P 要显式 --vres 720p(¥4.57)
#   → TURN360 {"ok":true,"gif":…,"alpha_gif":…,"mp4":…,"sprites":{…,"gate":"SLICE CHECK PASS …"},"credits":…}
#   默认第 5 步走完 vid2sprite（24 帧）+ 素材门禁，--install 直接入库 → 正面图→可玩 360° 素材
#   --motion walk|run|attack|idle 同一条路线出别的动作（walk/run/idle 自动找循环首尾，4s 480P ≈¥0.23）
#   --from-mp4 = 复用已有 mp4 只重出 gif/素材（credits=0）
#   细节/坑（video 只认 http 图片 URL、必须 --image 图生视频锁形象）见 design.md §12.15.19

# 编 C 内核
./native/build.sh
```

- **产物别写 `/tmp`**（本项目规矩）：放大一点的产物用 `~/iso_gen/`；一次性小文件无妨。
- **没有 sh 包装**：`luajit` 是全局命令，入口一律在仓库根跑。
- **不 print key、不提交（commit/push 只在用户明说时）**。

## 7 改动收工清单（性能类 PR）

- [ ] `bench.sh` 前后各跑 2~3 次（run 间 ±5% 噪声，别拿一次当结论），把数字写进 `design.md` §12.1
- [ ] `gate --name demo2` → `ok=true` + `ssim=0.9924 phash_hd=0`（画面逐字节未变）
- [ ] `luajit tests/selftest.lua` → PASS；动引擎 C 的再跑 `luajit tests/caps.lua`（25/0/2）
- [ ] 回退路径还在（`ffi_native` 拿不到 → 纯 Lua；dirty 缓存失效 → 仍是正确画面）
- [ ] 结论（做了什么／为什么／反着改会踩什么）写进 `design.md`，不写行号、存坑不存过程

## 8 全自动流程：开发 → 测试 → UI 验证（**本项目是 AI-agent 优先的游戏开发项目**）

**定位**：这个项目写给 AI agent 用——每一步都必须**一条命令、一行 JSON、固定退出码**，
agent 无人值守就能跑完整条链并自己归因；**不许**依赖「人肉看画面 / 记状态 / 口头结论」。
判定器（门禁）本身就是被测试的对象：判别器要能证明它能抓住坏输入（`selftest.lua`）。

### 8.1 闭环（顺序固定，别一上来就起 Godot）

| 阶段 | 命令 | 判据（agent 读这个） | 成本 |
|---|---|---|---|
| **L0 纯 Lua Sim** | `luajit sim/run.lua --script "<词表>" --json` | `sim_hash` / 不变式；玩法逻辑错在这里就停 | 毫秒 |
| **八层门禁（主闸）** | `luajit tests/gate.lua --script "<词表>" --name demo2` | 一行 JSON：`ok` / `failed_gate` / `exit_code` / `note` | ~8s |
| 判别器自证 | `luajit tests/selftest.lua` | 7 个坏输入夹具**全红且红在预期那一层** | 数个门禁跑 |
| 探针 | `luajit tests/caps.lua [--json] [--only 名字]` | `pass=25 fail=0 na=2`（27 项真建节点真取像素） | 数十秒 |
| L2 投影落盘 | `luajit tests/play.lua "<词表>" <outdir> [name]` | `state.json` / `shots/*.png` / `log.txt` | ~10s |
| **UI 单帧截图** | `iso_game` 工具 `action="shot"`（或脚本里加 `shot:a.png`） | 返回 `shot` 的 png 路径 → 需要时 `read` 图 | |
| **UI 两图对比** | `iso_game action="diff" a=… b=…`（= `godot --headless --script res://tests/pixdiff.lua`） | `mean/peak/changed_frac/ssim/phash/roi` 六个数字 | ~0.2s |
| 逐帧录像 | `luajit tests/movie.lua "<词表>" <outdir> [nthumbs]` | `THUMBS OK frames=N` + `thumbs.png`（一次看整段动画） | |
| **互动模式（真人等价）** | `luajit tests/live.lua out/live`（或 `ISO_LIVE=<dir> godot --path godot` + `luajit -e` 发命令） | `{ok:true, hash==replay_hash}`：外部进程发 `key/act/shot/log/quit` → 引擎跑真回合 → 重放同 hash | ~6s |

**lite 环境里优先用 `iso_game` 工具**（`helper/iso_game.lua`）：`action=gate/sim/selftest/play/shot/diff/movie/caps/asset/slice/assetcheck`，
返回的就是 `{ok, failed_gate, exit_code, run_id, state, shots, summary, note, log_tail}` 三元组，
省一次 shell 输出解析；`--json` / 命令行版本是同一件事（同一个脚本，别写第二套）。

### 8.2 归因表（`failed_gate`，固定映射，不许自创）

| `failed_gate` | exit | 谁来背 |
|---|---|---|
| `null` | 0 | 全绿 |
| `sim` | 10 | 玩法逻辑错 → 改 `sim/game/` |
| `replay` | 11 | 不确定（随机/浮点/遍历序） |
| `align` | 12 | 两边 tick 不一致 → 查投影层有没有偷跑逻辑 |
| `state` | 13 | 状态不变式破 → 看 `state.json` |
| `frame` | 14 | 帧没到齐/事件窗口错 → 查卡死/await |
| `motion` | 15 | 画面静止/瞬移 → 查动画/VFX 是否真被调 |
| `log` | 16 | 报错被吞 → 读 `log_tail`（`SCRIPT ERROR` / `Lua Error` / `attempt to call/index nil`） |
| `api` | 17 | 用了不存在的引擎 API（静态扫 `godot/*.lua` 的 `Class.method`） |
| `visual` | 18 | 画面容差超阈（SSIM/pHash/ROI） |
| `timeout` | 124 | 硬超时（卡死） |
| `crash` | 134/139 | 引擎/FFI 级崩（SIGABRT/SIGSEGV） |

### 8.3 UI 验证的规矩（**数字优先，看图第二**）

1. **先看数字**：`diff` 的 `ssim/phash/roi_hud/roi_board`；超阈才去 `read` 图。
   默认档是容差（SSIM），**`--strict` 逐字节比对只在「画面必须逐字节不变」的改动里用**
   （性能/重构）——逐字节对正常迭代必然过脆，红了会诱使 agent 去调渲染参数凑字节。
2. **改视觉/动画就一定要看图**：`read` 单帧 `shot` png；整段动效用 `movie` 的 `thumbs.png`（网格）。
3. **golden 只许显式 `--bless`**，而且要在交付说明里写「画面为什么变了」；**不许**为了让门禁绿去手改 `test/golden/*.png`。
4. **UI 断言走确定性**：`GPUParticles2D.use_fixed_seed=true`、`AnimationPlayer` 只 `seek()+pause()` 不 `play()`、
   所有 L2 效果是 tick 的纯函数（不读 `delta`、不用随机）→ 同脚本同画面。
5. **「跑到了但报错被吞」是最常见的假绿**：`log` 层专职抓它；修完先跑 `gate --layers log` 快速确认。

### 8.4 全自动纪律

- **交付前必过**：`selftest`（判别器还灵）+ `gate --name demo2`（画面/确定性）+ 改 C 的再跑 `caps`、`bench.sh`。
- **每次 `gate` 都要解析 `ok`/`failed_gate`**，别只看退出码；失败直接按 §8.2 归因，不猜。
- **产物路径**：`out/run_*/`（每次 run 独立目录，带 `run_id`）；放大件/临时大文件用 `~/iso_gen/`，**别写 `/tmp`**。
- **脚本词表（§4.1）**：`right:N` / `wait:N` / `goto:X,Y` / `pick` / `ult` / `whirl` / `state:P` / `shot:P` / `quit`。
- **agent 不留口头结论**：跑完把判据与数字落进 `out/` 或 `design.md`，别只说「我跑过」。
- **无人值守（serve/wake）也一样**：全链路就是上面这些命令，不需要人点任何东西；
  失败时先看 `log_tail` 再看 `design.md` §5 的层说明，不要靠反复重跑来「碰运气」。

## 9 素材创作流程（4x4 表 → 切片 → 门禁 → 入库 → 接进投影层）

**三条线，别混**（谁的活写在第几节，动手前先对一下表）：
- **① 帧动画（主线，已在跑）**：Nano 出 4×4 帧表 → 切片 → 门禁 → 入库 → 投影层播 16 帧（本节）。
  **动作类 gif（走路 / 跳越 / 挥动 / 特效）走「图生视频」这一条**：正面图 → `tools/turn360.lua --motion walk|run|attack|idle|fx_*`
  → apimart 图生视频 → 抽 16 帧 + 素材门禁（见本节「动作素材…只有一条路」）。
- **② 3D 角色（已跑通 2027-01-02）**：Hunyuan3D shape → **Blender 减面/绑骨/蒙皮/动画/导出** →
  Hunyuan3D paint → `knight_walk.glb` → `world3d.lua` + toon/描边着色器。**分工表见 §9.2**。
- **③ 骨骼 cutout（探针已通，未接进游戏）**：Nano 出**拆件图**（同一角色摊开的六块零件）→ 连通域切块 →
  `Bone2D` 套娃 + 子 `Polygon2D` → 动作=纯数据 rotation。见 §9.1。

**一句话分工**（全局视角）：**Hunyuan3D = 造型+材质**（只出静态网格/贴图，没有骨骼）；
**Blender = 减面/骨骼/蒙皮/动作/导出/出预览**（批处理 `-b -P 脚本.py`，不 fork 源码）；
**Godot = 载入 + 着色 + 按 tick 摆姿势**（`world3d.lua`，不生成新像素）；
**Nano/apimart = 2D 帧表**（4×4 表 / 拆件图 / 360° 转身帧，也是 3D 的参考图来源）。

**分工表（2D 帧动画这条线的角色）**：

| 部分 | 谁的活 | 作用 |
|---|---|---|
| 出图 | **apimart/Nano**（`tools/apimart.lua`，FFI+libcurl） | 文字+参考图 → 4×4 帧表 png（1024²，34–58s，0.12 credits/张） |
| 切片 | **`tests/slice.lua` + `native/slice.c`**（ABI=3，libpng） | 白底抠透明 + 包围盒 + 统一缩放 + alpha 双线性 → 16 张 cell（96×160）；C 是因为 16M 像素在 Lua 要几秒 |
| 门禁 | **`godot/tests/asset_check.lua`** | 6 条几何/统计判据（帧数/尺寸/不透明≥1%/中位≥10%/帧差≥0.5/脚底对齐）；**不校验语义** |
| 看语义 | **agent 的 `read` 看图** | 「同角色/帧序/动作对不对」只有眼睛能判，省不得 |
| 入库 | **`tests/asset.lua install --dest`** | 只把帧 + `manifest.json` + `meta.json` 装进 `godot/assets/<角色><动作>16` |
| 播 | **`godot/main.lua`**（2D 投影层） | 按 tick 取帧（`floor(tick/n*16)%16`），`AnimatedSprite2D.play()+pause()` 不靠 delta |

**顺序固定**，每步一条命令、一行 JSON；细节与实测数字见 `design.md` §12.5–12.15。

| 步 | 命令 | 判据（agent 读这个） |
|---|---|---|
| **1 出表** | `luajit tests/asset.lua gen --name <N> --prompt "<4x4 重绘提示词>" --ref <锁形象参考图> --res 1K --out out/asset_<N>`（出图客户端**已迁进仓库**：`tools/apimart.lua`（**LuaJIT FFI + libcurl**，提交/轮询/下载一条命令；`tests/asset.lua` 默认走它，`ASSET_NANO_SH=tools/img_nano.sh` 可回退老 sh；**默认模型 `nano-banana-3-ext`**（按张计费 0.12 credits/张，比 token 计费的 `gemini-nano-banana-2.1` 实测 0.305 省 60%，A/B 见 design.md §12.15.15，`--model`/`ASSET_MODEL` 可覆盖）；密钥 `~/.env: APIMART_API_KEY`；也可 `luajit tools/apimart.lua image --prompt "…" --ref …` 单独出图；**`--out` 必须给绝对路径**，它原样打印路径，相对路径会让 `asset.lua` 认不出产物） | `ASSET {"ok":true,"step":"done","gen_sec":…,"sheet":…}`（34–58s，1024²） |
| **2 看图** | `read` 那张 sheet png（或 `tests/movie.lua` 的 `thumbs.png`） | **门禁不看语义**：同角色、帧序、动作对不对只有眼睛能判——必做，不能省 |
| **3 门禁** | `luajit tests/slice.lua --check <dir>` | `SLICE CHECK PASS frames=16 cell=96x160 opaque_med=…% opaque_min=…% motion=…` |
| **4 入库** | `luajit tests/asset.lua install <srcdir> --dest godot/assets/<角色><动作>16` | `ASSET {"ok":true,"step":"install","frames":16,"gate":"SLICE CHECK PASS …"}` |
| **5 接投影层** | `godot/main.lua` 里加载帧 + 一个探针 | `gate demo2` → `ok=true` 且数字不变（见下「纪律」） |

**每条规则都有实测代价，别反着改**：

- **`--res 1K` 默认够用**：1K 表切片后过门禁，游戏尺寸与 4K 肉眼无差；4K 表 16MB 纯撑仓库。
- **`--ref` 必须传**（同一张 4×4 表）：`ref` 缺 → 每次换形象；传了才能「换动作不换角色」（走路→挥剑就是这么锁住的）。
  SD/AnimateDiff 那条链锁不住形象（出的是 toon 风动漫女），只用来定姿势骨架。
- **成品入库、源表不入库**：入库只有帧 + `manifest.json` + `meta.json`（`godot/assets/knight_walk16` 332K、
  `knight_attack16` 204K）；4K/1K 源表留在 `out/`（已 gitignore），`meta.sheet.path` 指向它做回源证据。
- **`install --dest` 必填**：`manifest.name` 是**动作名**（`knight` / `knight_atk`），目录名是
  **角色+动作+帧数**（`knight_walk16` / `knight_attack16`）——不是一回事，猜必错。
- **素材门禁 6 条判据**（`godot/tests/asset_check.lua`）：帧数 / 每帧尺寸==cell / 每帧不透明≥1% /
  **中位**不透明≥10%（最小值只会被单帧拉低，抓不到「整表空」）/ 相邻帧平均差≥0.5 / 脚底最低不透明行极差≤1px。
  判别器自证：`luajit tests/slice.lua --selftest` → `SLICE SELFTEST PASS (3/3 夹具红在预期那条)`。
- **门禁全是几何/统计，不校验语义**（已知盲区）：换 16 个不同角色也能 PASS。所以第 2 步看图不能省。
  已量过、**还没进门禁**的候选判据：**帧序光滑性**＝「相邻帧平均差 / 随机帧对平均差」，实测正常 0.64–0.94、
  打乱帧序 1.08 → 阈值 ≤1.0 能抓住「帧序乱了」（配一个 `shuffle` 坏夹具即可自证）。同角色一致性还没判据。
> **路线②（AI 视频 → 精灵表）**：`luajit tools/vid2sprite.lua <video.mp4|frames_dir> --out out/asset_<名>
> [--frames 16 --cell 96x96 --min-diff 0.6 --install godot/assets/<名>16]` → 一行
> `VID2SPRITE {"ok":true,…,"gate":"SLICE CHECK PASS …"}`。纯数值活在 `native/vidsprite.c`
> （libpng，ABI=3），Lua 只做参数/ffmpeg/meta.json/调门禁。**别再用 Python 做素材热计算**。

- **切片走 C**（`native/slice.c` + `godot/ffi_native.lua`，ABI=3）：白底抠透明 + 包围盒 + 统一缩放 + alpha 加权双线性；
  4096²=16M 像素在 Lua 要几秒。`./native/build.sh` 重编（链接 `-lm -lpng -lz`）。
- **仓库根的 16 个 GIF 只是参照语料**（512×512×16 帧、**没有 alpha**，白底烤进图里）：抽帧对比可以
  （PIL `im.seek(i)` 拼 4×4 表，或按「不是白底」取前景算 IoU），但新素材是 Nano 重出的**新形象**，
  GIF 不能当 golden。

**接进投影层的纪律**（第 5 步，最容易犯错的地方）：

1. **缺素材不许崩**：`knight_walk16` 读不到回退老的 4 帧；`knight_attack16` 读不到整段挥剑跳过（只画圆点）。
2. **不许改玩法**：`sim_state` 没有「单位正在攻击」这种相位，就**不要给 sim 加字段**（加字段 → 改 `sim_hash`
   → 全套 golden 重掷）。用 `sim/run.lua` 透出的 trace `ev`（`ult`/`whirl`/`kill`，**按 `ev.t` 归位、别看行号**）
   驱动**纯表现量**——挥剑就是这么接的（`design.md` §12.14）。
3. 探针写进 `render_diag`（如 `nslash` / `atkframes`），**不参与哈希**，用来给门禁断言。
4. 换素材若画面真的变了：`gate --name demo2 --bless` 显式重掷 golden，并在交付说明里写「画面为什么变了」；
   **不许**为了让门禁绿去手改 `test/golden/*.png`。

**lite 工具**：`iso_game{action="asset"|"slice"|"assetcheck"}` 是同一件事的 lite 入口（一行 JSON 返回）。

**动作素材（走路 / 跳越 / 挥动 / 特效）gif 只有一条路：图生视频（2027-01-02 用户定，别绕本地 SD）**：

```bash
# ① 角色正面图（nano 出；--ref 锁形象，同一张角色参考图）
luajit tools/apimart.lua image --prompt "<chibi 角色, …正面站立, 白底, 平涂粗描边>" \
    --ref <角色参考图.jpg> --size 1:1 --res 1K --out $PWD/out/<name>/nano --prefix <name>
# ② 正面图 → 图生视频（apimart seedance-1-0-pro-fast 480p，≈0.35 credits）→ 抽 16 帧 + 素材门禁
luajit tools/turn360.lua out/<name>/nano/<图.jpg> --name <name> --motion walk \
    --duration 4 --vres 480p --frames 16 --cell 280x420 --gif-width 900 --out out/<name>_walk
```

- `--motion` 模板：`walk` / `run` / `attack` / `idle`（角色）；`fx_explosion` / `fx_fireworks`（特效）。
- 动作幅度要更大 → `--prompt-extra "<一句话>"`（例 `"Exaggerated BIG strides: …"`），别改 motion 逻辑。
- **判据** = turn360 末尾 JSON 的 `sprites.gate`：`SLICE CHECK PASS frames=16 cell=280x420 opaque_med=… motion=…`；
  `motion` / `min_adj_diff` 变大即步幅更大（实测默认 8.01/4.3 → 大步伐 9.57/7.4）。产出 `out/<name>_walk/asset_<name>/`。
- 展示用 gif 从 `asset_<name>/<name>_*.png` 切：**先算 16 帧 alpha 的 union bbox（+6% pad）裁切，再 LANCZOS 放大 3×**
  贴浅灰底 `(222,222,228)`、`duration=125 loop=0 disposal=2` → 角色占 60% 宽 / 86% 高。
  **别用固定画布**（560×840 那版人只占 35% 宽，用户原话「谁看得见」）。
- 要看云端视频本体（证明视频本身没问题）：`ffmpeg -v error -y -i <mp4> -vf "fps=12,scale=720:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse" out.gif`
  → `wechat sendfile`（640²×97 帧 4s → 720²×49 帧，≈4.9MB）。
- **别绕本地 SD（`~/iso_flutter/dw_anim.sh`，AnimateDiff + OpenPose + walkRL LORA）**：它锁不住角色形象
  （prompt 写女维京出红发红衣女孩），还得再搭一遍「4×4 接触表 → nano 4K 重绘」；实测云端图生视频
  出的动作/步幅本身就够好（**用户 2027-01-02 认可「对啊 这就是好的啊」**），绕那条 = 白花 79s + 0.18 credits。

**假转身只有一条路：AI 视频转视角（用户认可的最终版）：路线③ AI 视频转视角** —— nano 出绿幕参考图 → `--image` 图生视频(seedance-2.0-fast)
→ `tools/vid2sprite.lua` 抽帧抠幕 → `install`；**360° 大尺寸版**见 design.md §12.15.18
（8s 视频、`fps=12` 抽 97 帧、按帧差剖面取转动段等距挑 24 帧、cell 240x400，`knight_turn360/knt360_%d.png`）。

#### 9.0 五向素材（向左 / 向右 / 向上 / 向下 / 360°）——**定稿流程（2027-01-02 用户认可「这个可以了」）**

一个角色要能在世界里朝任意方向走，一共 **4 套帧集**（左右共用一个，另一向 flip_h 镜像）：

| 需求 | `--motion` | 模型/档位 | 产物目录（入库） | 现状 |
|---|---|---|---|---|
| **向右走**（侧面，朝 +X） | `walk` | `seedance-1-0-pro-fast` **480p 默认档就够** | `godot/assets/<名>_walk16` | ✅ `vkgirl_walk16`（`vkgirl2_%d.png` 16 帧 280×420） |
| **向左走** | 同上，**引擎 `flip_h` 镜像**（不另出图） | — | — | ✅ 同一套 |
| **向上走**（走离镜头，屏幕上方） | `walk_back` | 默认档够 | `godot/assets/<名>_walk_back16` | ✅ `vkgirl_walk_back16`（`vkgbk_%d.png`） |
| **向下走**（朝镜头走来，屏幕下方） | `walk_front` | **必须 `--model seedance-2.0-fast --vres 720p`** + `--prompt-extra` | `godot/assets/<名>_walk_front16` | ✅ `vkgirl_walk_front16`（`vkgfr3_%d.png`） |
| **360° 原地转身** | `turn360` | `seedance-2.0-fast`（默认 8s） | `godot/assets/<名>_turn360`（**24 帧 240×400**） | ✅ `vkgirl_turn360`（`vkgt360_%d.png`） |

```bash
IMG=out/<name>/nano/<正面图>.jpg      # ① 先 nano 出正面立绘（--ref 锁形象，见上）

# ② 侧面走（左右共用；flip_h 得向左）
luajit tools/turn360.lua $IMG --name <p> --motion walk --duration 4 --vres 480p \
    --frames 16 --cell 280x420 --gif-width 900 --out out/<name>_walk

# ③ 背向走（向上）
luajit tools/turn360.lua $IMG --name <p>b --motion walk_back --duration 4 --vres 480p \
    --frames 16 --cell 280x420 --gif-width 900 --out out/<name>_walk_back

# ④ 正面走（向下）——**唯一必须上 2.0-fast 720p 的一向**，prompt 要明写「两臂前后交换」
luajit tools/turn360.lua $IMG --name <p>f --motion walk_front --model seedance-2.0-fast --vres 720p --duration 4 \
    --prompt-extra "Strong readable walk cycle: the LEFT and RIGHT arm clearly swap front and back each step - one arm swings forward across the hip while the other swings back behind the body, elbows slightly bent, hands well away from the torso, and the two arms are in opposite phases in every frame; the legs alternate with big clear strides, one knee lifting while the other leg is planted. Arms and legs move in opposite pairs (left arm with right leg). Keep the same character, same costume, same proportions, same white background, centered, full body visible with head and boots inside the frame." \
    --frames 16 --cell 280x420 --gif-width 900 --out out/<name>_walk_front

# ⑤ 360° 转身（8s → fps=12 抽 97 帧 → 帧差剖面取转动段等距挑 24 帧，cell 240x400）
luajit tools/turn360.lua $IMG --name <p>t --motion turn360 --duration 8 --frames 24 --cell 240x400 \
    --gif-width 700 --out out/<name>_turn360
```

**为什么正面走要换模型（实测，别再走回头路）**：默认 `seedance-1-0-pro-fast` 480p 出「朝镜头走」时
**只有身体在抖、手臂轮廓不动**（量过：上半身相邻帧差 32.8 但轮廓不变；骑士 `knight_walk_front16` 同样）。
换 `seedance-2.0-fast` 720p + 上面那段 `--prompt-extra`（≈3.4 credits）才得到「前一臂弯到胸前、后一臂向后甩」。
判据：`sprites.min_adj_diff` 3.91、`SLICE CHECK PASS frames=16 cell=280x420 motion=9.22`。

**归一化（必须）**：图生视频给的 16 帧人物大小/站位每帧漂（h 294→305），**入库前统一尺度**：

```bash
luajit tests/asset.lua install out/<name>_walk_front/asset_<pf> --dest godot/assets/<名>_walk_front16   # 先装
luajit tools/norm_front.lua godot/assets/<名>_walk_front16 <prefix>   # 再归一化（C 内核 native/normfront.c）
# → {"k":0.9419,"n":16,"h_min":294,"h_max":305,"foot_min":371,"foot_max":371}
luajit tests/asset.lua check godot/assets/<名>_walk_front16   # SLICE CHECK PASS frames=16 cell=280x420 motion=8.36
```

- **归一化走 C + FFI（不写 Python）**：`native/normfront.c` 的 `game_norm_scan`（读 PNG 求 alpha 包围盒）
  与 `game_norm_frame`（裁包围盒 → Lanczos-3 缩放 → 水平居中、脚底贴 371 行 → 写 PNG），
  经 `godot/ffi_native.lua` 的 `norm_scan` / `norm_frame` 调；`./native/build.sh` 增量重编（链接 `-lpng -lz -lm`）。
  16 帧全流程 0.2s。`tools/norm_front.lua <dir> <prefix> [--cw 280 --ch 420 --target-h 300 --foot 371]`
  一个人写 manifest，退出码 0/2/3。**项目里不再有 Python 脚本**（`git ls-files '*.py'` 为空）。

**世界接线（`godot/world3d.lua` 认这 4 个字段，缺哪个就回退上一级）**：

```json
{ "id":"vkgirl", "asset":"vkgirl_walk16", "pattern":"res://assets/vkgirl_walk16/vkgirl2_%d.png", "count":16,
  "front_pattern":"res://assets/vkgirl_walk_front16/vkgfr3_%d.png", "front_count":16,
  "back_pattern":"res://assets/vkgirl_walk_back16/vkgbk_%d.png", "back_count":16,
  "turn_pattern":"res://assets/vkgirl_turn360/vkgt360_%d.png", "turn_count":24 }
```

- 判据：`luajit tests/world3d.lua` → `ok=true` + `same_cam_identical=true`（同相机逐字节相同）。
- **成本**：三向走各 4s（480p ≈0.35 credits / 720p ≈3.4 credits）+ 转身 8s ≈0.7 credits，一个角色全套 ≈5 credits。
- **图床坑**（turn360 第 2 步要公网 URL，apimart `--image` 只吃 http/https，base64 会 400）：
  **优先 raw.githubusercontent** —— 图放 `world/refs/sq_<sha8>.png`（内容寻址，sha8 = sq.png 的 sha256 前 8 位），
  直链 `https://raw.githubusercontent.com/quqiufeng/game/main/world/refs/sq_<sha8>.png`（实测 200 +
  `content-type: image/png`，永不过期、零上传；代价 = 图得 commit+push）。仓库是 public，**不用开 GitHub Pages**
  （Pages 现在也没开，且部署 30~60s 延迟，对「出图前取一次图」没收益）。
  兜底才是 **`envs.sh`**（`curl -s -F file=@sq.png https://envs.sh` → 一行直链，但响应带 `x-expires` → 会过期）。
  已挂的别再指望：catbox / litterbox（2027-01-02 空回包）、`0x0.st`（关停上传）、`tmpfiles`（`/dl/` 302 回 HTML →
  apimart 报 `Unsupported media format`）。
- **被用户否掉的两条（别重走，资产已删，别照抄旧笔记去找）**：① **Hunyuan3D 3D 角色**
  （女维京那份 `godot/assets/vkgirl3d/` 已删；用户「比刚才丑多了」：paint 的 512 贴图糊 + 俯视小尺寸下不好读。
  同管线出的 `knight3d`、`viking3d` 还留在仓库里）；② **2D cutout 骨架**（`out/vkgirl_rig/` 六块拆件程序转骨头，
  用户「丑啊」：正面透视一压就是纸片人，摆臂像开合跳）。**正面走只有图生视频这一条路**。

**特效素材（爆炸/烟花，2027-01-01 落地）**：同一条件链多两个 motion 模板 ——
`luajit tools/turn360.lua --motion fx_explosion|fx_fireworks --name fxult --out out/fx_ult --duration 4 --frames 16 --cell 128x128`
→ `install --dest godot/assets/fx_ult16`。要点：① fx 走**黑底**（`mo.bg="black"`；黑底上软键退化成「亮度即 alpha」，
发光特效才抠得干净），prep 给 `FX` 占位纯色图、不上参考图；② 素材门禁要豁免两条角色判据（脚底对齐 / 每帧不透明≥1%，
爆炸尾帧会散光）→ manifest 里写 `"kind":"fx"`（`vid2sprite --kind fx`），`asset_check.lua` 见 kind=fx 跳过这两条；
③ 投影层 `godot/main.lua` 的 `boom_spr` 只认 trace `ev` 里的 **"ult"**（whirl 只有挥剑），帧 = `st_tick - start`，
探针 `nboom`/`fxframes`（不参与哈希）；缺素材整段跳过、回退粒子 burst。
已知瑕疵：视频模型会在火球下画一条「地面反光」横带，抠不干净（在深色棋盘上能看到一条矩形亮带）。

### 9.1 第二条线：骨骼 cutout（关键帧 → 任意动作，探针已跑通 16 tick 挥剑）

**为什么**：帧动画每换一个动作就要 Nano 出 16 帧（34–58s + 人眼看图）；骨骼这条**一次拆件、动作变数据**。
Godot **不会生成新像素**（没有位图补间/AI 出图），但能把关键帧图**变形**（三条路：帧动画 / 骨骼 cutout /
`AnimationPlayer` 属性插值；`design.md` §12.15）。

```bash
# 1) 出拆件图（白底、部件间留白；--ref 锁同一角色）
./tools/img_nano.sh "把<角色>拆成可动画的部件图：白底，分开摆放 6 块独立零件（头盔/躯干/左臂/右臂/左腿/右腿），
                     侧面朝右站立姿势，画风同参考图，粗黑描边" --ref <角色图> --size 1:1 --res 1K --out out/rig_probe/nano
# 2) 切块：白底不是前景 → 1/4 缩图上做 4 邻域连通域（正好 6 个），bbox 当部件框；
#    抠透明 alpha = clip((255 - min(r,g,b))/60, 0, 1)（全分辨率逐像素 BFS 太慢，别干）
# 3) rig 探针（已有脚本）：
RIG_PARTS=out/rig_probe/parts RIG_OUT=out/rig_probe/swing16 \
  $HOME/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64 \
  --path godot --script res://tests/rig_probe.lua
# → RIG rig h=120px torso=27x43 / RIG saved 16 frames → out/rig_probe/swing16/t00..t15.png
```

**纪律（踩过的坑，别反着改）**：

1. **不用 `Skeleton2D` + 权重**：`gs.new("Bone2D")` 当普通 `Node2D` 用（`position`/`rotation`/`rest`）套一
   棵骨树，每个部件 = 该骨的一个子 `Polygon2D`（硬绑定）。Lua 桥上建得出来、`gs.packed("vector2",…)` 赋
   `polygon`/`uv` 也通（§12.15 里「Lua 桥转换风险」已实测排除）。
2. **`Polygon2D.uv` 是纹理像素坐标，不是 0..1**——写 `(0,0),(1,0),(1,1),(0,1)` 只采到左上 1 个像素，
   画出来一片半透明底色，看着像「图没加载」（这个坑会白调半天）。
3. **关节位置从部件尺寸算**（髋=root 原点 / 腿顶=髋 / 躯干底=髋 / 躯干顶=颈 / 肩在 `torso_h*0.74`），
   别手填比例——手填的接不齐（头盔浮空、腿断开）。
4. **动作 = 纯数据**（`pose_at(t)` 每骨一个 rotation），**按 tick 直接设 `bone.rotation`**，不 `play()`、
   不读 delta → 与 L2「效果是 tick 的纯函数」一致。
5. **脚本首行必须 `--@base SceneTree`**，否则引擎报「doesn't inherit from SceneTree or MainLoop」。
6. **拆件图要求「上臂+前臂分开」才会弯肘**：现在两臂画在一张图里 → 整条臂刚性转，挥手感迟钝。

**还没做**（要接进游戏先补这些）：`S` 按游戏单位尺寸（32×53）调；肘/膝拆分件；动作曲线改成
`rig/actions/*.json`；接进 `godot/main.lua` + `render_diag` 探针（`nrig`/`nrigbone`）；门禁判别器自证。
**目前只在探针里，游戏仍走帧动画。**

### 9.2 第三条线：3D 角色管线（已跑通 2027-01-02，`3d_route.md` §8–§13）

**先看分工表再动手**（谁的活别抢，抢了就是白花几十分钟）：

| 环节 | 谁干 | 作用 / 产物 | 反着改会踩什么 |
|---|---|---|---|
| **出形** | **Hunyuan3D-2.1 shape**（`out/3d/hy3d_shape.py`，`/data/venv/bin/python` + CUDA） | 立绘 → 三角网格 `knight_raw.glb`（428k 面）。**只会出静态网格，没有骨骼** | 必须 `torch.set_default_dtype(torch.float16)`（fp32 14.8G+7.4G → 23G 内存 OOM）；输入图要 512 白底全身立绘（4×4 帧表不行） |
| **减面** | **Blender** `-b -P out/3d/bl_dec.py`（Decimate） | 428k → **12k 面 / 0.9MB** | 不减面 = 仓库炸 + 引擎顶着百万面；预览用 `BLENDER_WORKBENCH`（`-b` 下 EEVEE 每张 50s） |
| **上色** | **Hunyuan3D-2.1 paint**（`hy3d_paint.py`） | 网格 + 参考图 → PBR 贴图 2048² + `knight_tex_m4.obj` | **压串色唯一靠多参考图**（6 视图/512/4 张 turn360 帧）；8 视图 md5 与 6 视图相同；768 与 10 视图在 21GB 卡上炸 `NVML_SUCCESS == … CUDACachingAllocator.cpp`；参考图**别 convert('RGB')**（丢 alpha 白底变黑）；上游 bug 已修（传 list 时 `image_prompt` 未赋值） |
| **绑骨 + 动画 + 导出** | **Blender** `-b -P out/3d/bl_rig.py` | 14 骨 Armature + **解析权重**蒙皮 + `walk` 1s/24fps 关键帧 + glTF 导出 `knight_walk_m4.glb` | **`parent_set(type='ARMATURE_AUTO')` 静默失败**（bone heat 无解仍返回 FINISHED，`vertex_groups`=0 → 动画在动网格不动，判据=帧间顶点最大位移）；Blender 5.x `Action` 无 `.fcurves`（slotted actions） |
| **出预览/验收** | **Blender** WORKBENCH 渲四视图 + 走路 4 帧 | `tex_sheet_m4.png` / `walk_sheet_m4.png`——**门禁不看语义，只有眼睛能判造型/步态** | 省了这步 = 交付一个「颜色对但串色/姿势怪」的资产 |
| **入库** | 拷 `godot/assets/knight3d/knight_walk.glb` + **`godot --headless --path godot --import`** | 生成 `.import` + 拆出贴图；`gs.load` 才拿得到 PackedScene | **不 `--import` → `gs.load` 返回 nil**（`No loader found for resource`）；`--import` 会在 `godot/assets/**` 生成上百个 `.import`（`.gitignore` 已 `*.import` + `!godot/assets/knight3d/*.import`） |
| **进游戏（3D）** | **`godot/world3d.lua`** 的 `if s.glb then` 分支 | `gs.load`→`instantiate()`→`apply_toon()`→按 `visible_h/2` 缩放→patrol 巡走 | 骨骼动画**不能靠 delta 自动播**（`same_cam_identical` 变红）→ `ap.play(anim)+ap.pause()` 后每 tick `ap.seek(位移推进 % len, true)`；模型默认朝 **+Z** → `rotation_y = 90 - heading` |

**渲染侧分工（toon 那两步）**：
- **`TOON_SHADER`**（`world3d.lua`，spatial / `unshaded, cull_back`）：`fragment()` 自己算 banded lambert 三档 + rim，
  **不写 `light()` 回调** → 与引擎光照状态解耦；`sun_dir` 由相机参数 `sun_pitch/sun_yaw` 算**常量**
  （不从 `DirectionalLight3D` 读）；着色器里**无 TIME / 无噪声 / 无随机**（确定性）。
- **`OUTLINE_SHADER`**（`cull_front` + `VERTEX += NORMAL*width`，`width` 默认 0.022）：作 `next_pass` 挂在 toon 材质上；
  world.json 里 `"toon": false` / `"outline": 0.01` 可覆盖。
- `apply_toon()`：递归找 `MeshInstance3D`（glb 网格在 `<Name>/Rig/knight`，按 `__class` 判类型），
  逐 surface 取导入后的 `StandardMaterial3D.albedo_texture` 覆写 `ShaderMaterial`。

**决定：世界保持混用（4 sprite + 1 glb），不全切 3D**：俯视相机下小兵在屏上约 30px 高时，
3D 版**不如帧动画好读**（盔缨从上看是一坨蓝、侧身分不清前后）。3D 路线的画质天花板是 paint 贴图
（碎块 UV 岛 + 512 分辨率上限），不是着色器/骨骼。要走「3D 更像手绘」→ `design.md` §12.15 路线⑤
（低模 + 正交相机 + 赛璐珞 → 渲多向帧图）。

**第二个角色（维京，2027-01-02）= 同一条链复跑**：`3d_route.md` §14。两条「换角色就会撞」的新规矩：
1. **绑骨参数要按体型量**：`bl_rig.py` 的手臂/腿骨阈值是骑士的（|x| 0.125–0.185、腿 0.115）；
   维京 |x| 到 0.53 → 用 `out/3d/bl_rig2.py`（8 个体型常量走 argv）先跑 `bkinspect3.py` 量每段 z 的 x 区间再填。
2. **「到处走」用 `patrol.area=[x0,z0,x1,z1]`**（世界坐标矩形，`make_patrol` 第 6 参）；
   `patrol.radius` 只是绕出生点的环，不叫到处走。3D 模型的**旋转**是白送的（`rotation_y = 90 - heading`，任意角度）。

**判据**：`luajit tests/world3d.lua` → `ok=true`（`same_cam_identical=true`）+
`luajit tests/lint.lua` → `LINT PASS` + `luajit tests/all.lua`（10 阶段全 ok，含 world3d/gate）。
`world/stream3d_world.json` 现在是 6 只：4 sprite + `knight3d` + `viking3d`（维京全图游走）。
**产物别入库**：中间件全在 `out/3d/`（gitignore），入库只有 `godot/assets/knight3d/`（glb + 贴图 + 3 个 `.import`）。
