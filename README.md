# game

AI agent 友好的游戏开发 / 测试 / UI 测试流程 —— 设计文档 + 动画素材参考。

## 内容

| 文件 | 说明 |
|---|---|
| [`design.md`](design.md) | **主文档**：LuaJIT FFI + Lua 逻辑层，Godot 4.8 官方二进制做渲染/输入/出帧；四条选型路线、会话契约、七层门禁、崩溃隔离、里程碑 M0–M6、素材生成链路 |
| `*.gif` | 动画素材生成链路的**实测产物**（16 帧 / 512×512，4×4 接触表）：knight（骑士）、viking（维京）、diffwalk（动作幅度） |
| `gd_a.png` / `gd_mov5.png` | Godot 4.8 探针截图（headless 断言 + 输入注入 + 视口截图 实测） |

## 已实现（M0–M6，design.md §8）

| 命令 | 作用 |
|---|---|
| `luajit sim/run.lua --script "right:30;pick;ult;wait:60" --json --replay` | **L0 纯 Lua Sim**（毫秒级）：确定性哈希 / 回放自检 |
| `luajit tests/play.lua "<script>" out/play` | **L2 Godot 4.8 渲染层**：吃 L0 的 trace/plan 投影落 state/PNG |
| `luajit tests/gate.lua --script "<script>" [--layers …] [--name G] [--strict] [--bless]` | **八层门禁**：一行 JSON 三元组 `ok/failed_gate/exit_code/run_id/state/shots/summary/note/log_tail`，退出码见 §5 映射（sim 10 / replay 11 / align 12 / state 13 / frame 14 / motion 15 / log 16 / api 17 / visual 18） |
| `luajit tests/selftest.lua` | **判别器自证**：6 个坏输入夹具必须全红（吞错/冻结/坐标漂/贴图缺/帧不足/哈希不等） |
| `luajit tests/movie.lua "<script>" out/movie 12` | **M6**：`--write-movie` 逐帧 + 缩略图网格 `thumbs.png` |
| `helper/iso_game.lua` | **M5**：lite 工具封装（`iso_game{action=gate\|sim\|selftest\|play\|shot\|diff\|movie}`）拿到三元组；`shot` 出单帧 png，`diff` 给两图的 mean/peak/changed_frac/ssim/phash/roi |

产物统一落 `out/run_<run_id>/`（`gate_final.json`/`gate_last.json`/`gate_a.png`/`gate_b.png`/`trace.jsonl`/`plan.json`/`log.txt`），只保留最近 10 次。

目录：`sim/game/`（config/sim/json/sha256 纯 Lua 唯一真相）· `sim/run.lua`（L0 入口）· `godot/`（main.gd 薄投影 + tests/{assert,pixdiff,api_check,thumbs}.gd）· `tests/{gate,play,movie,selftest}.lua` · `test/golden/`。

**没有 sh 包装**：`luajit` 是全局命令，入口就是 `luajit tests/gate.lua …` / `luajit tests/selftest.lua` / `luajit tests/play.lua …` / `luajit tests/movie.lua …` / `luajit sim/run.lua …`，一律在仓库根跑（`gate.lua` 会把 ROOT 算成绝对路径，因为 RUN 目录要传给 Godot）。

**L2 用的是引擎真节点**（不是一块 immediate-mode 画布），但状态仍 100% 来自 L0 的 trace：

| 引擎能力 | 用在哪 |
|---|---|
| `TileMapLayer` + `TileSet` + `TileSetAtlasSource` | 棋盘格（程序生成 40×40 格砖） |
| `AnimatedSprite2D` + `SpriteFrames` | 单位（`pause()` 掉自身计时，帧号由 L0 的 tick 推 → 确定性） |
| `ColorRect`（Control） | 血条 |
| `PointLight2D` + `GradientTexture2D` | 玩家光晕（2D 光照） |
| `GPUParticles2D` + `ParticleProcessMaterial` | 技能/击杀爆点（`use_fixed_seed=true`，可复现；`render_diag.nparts/npops` 计数） |
| `AudioStreamPlayer` + `AudioStreamWAV` | 刷波/击杀音（程序生成 PCM；`ISO_AUDIO=0` 可关） |
| `CanvasLayer` + `Label` | HUD |

`godot/player_dot.gd` 是玩家圆点+选中环的子节点（父节点的 `_draw` 会被 TileMapLayer 盖住）。

## 设计骨架（详见 design.md）

- **一条命令跑完**「断言 → 回放 → 截图 → 看图 → 改」，每次调用返回三元组：**状态 JSON + 图片路径 + 日志尾**，退出码即判据（0 绿 / 非 0 红 + `failed_gate` 归因）。
- **选型（四选一）**：**D 为主** —— 纯 Lua Sim 跑 headless 断言/回放（毫秒级）+ Godot 4.8 官方二进制 GDScript 薄渲染层；A（godot-cpp 薄 C ABI 桥）备用；C（luajit 直驱 libgodot.so + dlsym C++ mangled 符号）只做探针；B（lua-gdextension）不做主力。
- **门禁七层**：sim 断言 / 回放一致性 / 日志 / 帧到齐+事件窗口 / 动效阈值 / 状态不变式 / 视觉容差（SSIM+pHash+ROI，替代逐字节 golden）。
- **崩溃隔离**：每次调用独立子进程 + 硬超时（断言 15s / 截帧 60s / movie 120s）+ `setsid` 杀进程组。

## 素材生成链路（design.md §10）

```
关键帧：bin/img_nano.sh "<prompt>" --ref <角色参考图> --size 1:1 --res 4K   # Google AI (Nano Banana)
动态：  dw_anim.sh  → /opt/static_comfyui/anim.sh                          # SD + AnimateDiff + OpenPose ControlNet + LoRA
后处理：cutout → split_grid(4×4) → align_head → pack_sprites(atlas) → frames_to_gif   # StaticPy ELF
```

两条顺序**别搞反**：
- **受控动作**（走 / 攻击 / 大招）：动画模型先定动作帧 → 4×4 接触表 → Google AI 用该姿势表 `--ref` 一次重绘整张高清精灵图；
- **轻微运动**（呼吸 / 水面 / 旗帜）：关键帧 Google AI 出图 → `sd-cli -M vid_gen` 图生视频（不接 ControlNet）。

本仓库的 GIF 就是这条链路的产物：`knight_big.gif`、`knight_small_left.gif`、`viking_walk_*.gif`、`diffwalk_arm2_*.gif`（全部 512×512 / 16 帧）。
规格核对：`identify -format "%wx%h %n帧" <file>.gif`。

## 注意

- `.gitignore` 排掉了 lite 运行态文件（`mem.*`、`mem_raw.log`、`events.jsonl`、`recall_log.jsonl`），不是项目内容。
- 本机推仓库直接走 SSH：`git@github.com:quqiufeng/game.git`。
