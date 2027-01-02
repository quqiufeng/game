# game

AI agent 友好的游戏开发 / 测试 / UI 测试流程 —— 设计文档 + 动画素材参考。

> **一种全新的游戏开发模式**：agent 能**写**游戏代码（纯 Lua，毫秒级 sim）→ 自己**玩**（脚本词表驱动真引擎跑真回合）
> → 自己**看**效果（先读 `ssim/phash/roi` 数字，超阈才看图）→ 自己**测**流程（八层门禁 + 一行 JSON 归因 + 判别器自证）。
> 人只给想法与审美；每条能力都是一条命令、一行 JSON、固定退出码，无人值守也能跑（详见 `design.md` §0.1、`AGENTS.md` §8）。

## 内容

| 文件 | 说明 |
|---|---|
| [`AGENTS.en.md`](AGENTS.en.md) | **英文 agent 契约（外部 agent 的最小入口）**：退出码字典（`failed_gate` → 10…18/124/134）· `--agent-op` 全表 · 常用命令 · 脚本词表 · 确定性规则（lint/libm/portable） |
| [`AGENTS.md`](AGENTS.md) | **项目约束（AI-agent 优先；性能最佳实践，实测验证过的）**：§0 铁律（量法/门禁判据/lens 查引擎）· §2 投影层 dirty+`gs.bulk` · §4 `native/` C+FFI · §5 fork 引擎 · **§8 全自动开发→测试→UI 验证流程**（一条命令一行 JSON、归因表、UI 数字优先）。**动手前先读它** |
| [`design.md`](design.md) | **主文档**：LuaJIT FFI + Lua 逻辑层，Godot 4.8 官方二进制做渲染/输入/出帧；四条选型路线、会话契约、七层门禁、崩溃隔离、里程碑 M0–M6、素材生成链路 |
| `*.gif` | 动画素材生成链路的**实测产物**（16 帧 / 512×512，4×4 接触表）：knight（骑士）、viking（维京）、diffwalk（动作幅度） |
| [`3d_route.md`](3d_route.md) | **3D 角色方案（「最佳效果」路线，已跑通 2027-01-02）**：本地 image→3D（Hunyuan3D-2.1 shape+paint on `/data/venv` 的 CUDA）→ Blender 减面/绑骨/走路循环 → `godot/assets/knight3d/knight_walk.glb` → Godot toon 着色器 + 描边（`world3d.lua` 的 `s.glb` 分支）；保底 = 2D 8 方向 sprite。含本机环境实测、模型对比、决策记录、§8–§13 实测记录（坑 + 判据） |
| [`GODOT_ARCH.md`](GODOT_ARCH.md) | **引擎速查（结合 `lens` 命令）**：索引在 `~/.local/share/lite/codesearch/godot-4.8-stable`；想问什么→敲哪条 lens（locate/grep/peek/context）；我们改过哪几个文件；引擎骨架谁调谁；坑（path 必须给仓库根、`modules/luajit` 不在 ctags 符号表里） |
| `gd_a.png` / `gd_mov5.png` | Godot 4.8 探针截图（headless 断言 + 输入注入 + 视口截图 实测） |

## 已实现（M0–M6，design.md §8）

| 命令 | 作用 |
|---|---|
| `luajit sim/run.lua --script "right:30;pick;ult;wait:60" --json --replay` | **玩法真值（Lua Sim）**（毫秒级）：确定性哈希 / 回放自检 |
| `luajit tests/play.lua "<script>" out/play` | **引擎渲染层**（分叉 Godot 4.8 + 内嵌 LuaJIT `godot/main.lua`）：吃 Lua Sim 的 trace/plan 投影落 state/PNG |
| `luajit tests/gate.lua --script "<script>" [--layers …] [--name G] [--strict] [--bless]` | **八层门禁**：一行 JSON 三元组 `ok/failed_gate/exit_code/run_id/state/shots/summary/note/log_tail`，退出码见 §5 映射（sim 10 / replay 11 / align 12 / state 13 / frame 14 / motion 15 / log 16 / api 17 / visual 18） |
| `luajit tests/all.lua [--fast]` | **回归总入口**：一条命令跑 lint + lint --selftest + portable + snapshot（+ selftest、gate）→ 一行 JSON `{ok,failed_stage,exit_code,stages,summary}`，退出码沿用 §8.2 字典 |
| `luajit tests/selftest.lua` | **判别器自证**：6 个坏输入夹具必须全红（吞错/冻结/坐标漂/贴图缺/帧不足/哈希不等） |
| `luajit tests/movie.lua "<script>" out/movie 12` | **M6**：`--write-movie` 逐帧 + 缩略图网格 `thumbs.png` |
| `luajit tests/caps.lua [--json] [--only 名字]` | **引擎能力探针**（27 项真跑，要有 DISPLAY）：shader/2D 光照遮挡/Camera2D/音频总线/物理/寻路/GUI/i18n/网络…；`pass=25 fail=0 na=2`（na=本机缺设备：TTS 无 speech-dispatcher、无 MIDI） |
| `luajit tests/asset.lua gen --name N --prompt "…" --ref <png> --res 1K` | **素材**：出 4×4 角色表（Nano）→ 切片 → 素材门禁 → `meta.json`（溯源：prompt/refs/sheet sha256） |
| `luajit tests/asset.lua install <srcdir> --dest godot/assets/<d>` | 切片成品装进游戏目录（拷帧 + manifest + 继承 meta + **立刻对目标跑素材门禁**）；`--dest` 必填（动作名≠目录名） |
| `luajit tools/apimart.lua {image\|video\|task\|get\|post\|balance}` | **apimart.ai API 客户端**（LuaJIT FFI + libcurl，纯 Lua 不 fork curl/jq）：`image --prompt … [--ref png…] [--size] [--res] [--n] [--out]` 出图、`video --prompt … --model seedance-2.0-fast [--image URL]` 出视频、`task <id>` 查任务、`balance` 查余额。**API 文档：https://docs.apimart.ai/cn**（英文版 `/en`），密钥 `~/.env: APIMART_API_KEY` |
| `luajit tests/slice.lua <sheet.png> … / --check <dir>` | **切片 + 素材门禁**：白底抠透明/统一缩放/脚底对齐；门禁 5 条判据（帧数·尺寸·非空白·相邻帧有变化·脚底对齐），坏夹具自证 `godot/tests/asset_mutate.lua` |
| `luajit tools/turn360.lua <正面图>` | **一张正面图 → 360° 转身展示图**（角色展示用）：自动抠底/贴方底 → catbox 图床 → 图生视频(seedance-2.0-fast) → 抽帧出 gif；一行 `TURN360{ok,gif,mp4,credits}`（design.md §12.15.19） |
| `luajit tools/turn360.lua --motion fx_explosion` | **特效素材（爆炸/烟花）**：黑底 + `--kind fx`（`asset_check` 豁免脚底对齐/逐帧不透明）+ 入库 `godot/assets/fx_ult16`；投影层 `boom_spr` 由 trace 的 `ult` 事件驱动（探针 `nboom`） |
| `luajit tests/editor.lua "<ops>"` | 编辑器 agent（无界面编辑器：开场景/看树/改属性/存盘） |
| `luajit tests/live.lua out/live` | 互动模式端到端自测（外部进程发 `key/act/shot` → 引擎跑真回合 → 回放同 hash） |
| `helper/iso_game.lua` | **M5**：lite 工具封装（`iso_game{action=gate\|sim\|selftest\|play\|shot\|diff\|movie}`）拿到三元组；`shot` 出单帧 png，`diff` 给两图的 mean/peak/changed_frac/ssim/phash/roi |

产物统一落 `out/run_<run_id>/`（`gate_final.json`/`gate_last.json`/`gate_a.png`/`gate_b.png`/`trace.jsonl`/`plan.json`/`log.txt`），只保留最近 10 次。

目录：`sim/game/`（config/sim/json/sha256 纯 Lua 唯一真相）· `sim/run.lua`（Sim 入口）· `godot/`（**main.lua** 薄投影 + player_dot.lua + tests/{assert,pixdiff,api_check,thumbs,caps}.lua 探针）· `tests/{gate,play,movie,selftest,caps,asset,slice,editor,live}.lua` · `test/golden/`。**仓库里已无 `.gd` 文件**（GDScript 全退场）

**引擎在哪**：渲染跑**自编的分叉二进制** `~/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64`（源码 `~/iso_gen/godot/godot-4.8-stable`，多了一个 `modules/luajit`）；官方二进制 `~/godot/Godot_v4.8-stable_linux.x86_64` 仍在盘上做对照。**游戏的 L2 脚本是 LuaJIT，不是 GDScript**（见下）。

**大量纯计算下沉 C（`native/`）**：`./native/build.sh` → `native/libgame_native.so`，Lua 侧经 `godot/ffi_native.lua`（唯一 `ffi.cdef`/`ffi.load` 点）调用；拿不到 `.so` 就回退纯 Lua（`pcall(require,"ffi_native")` → nil）。分工：**碰 Godot 对象的热点归 fork 的 bridge**（FFI 摸不到引擎 C++ 对象），**纯数值计算归 `native/*.c`**。已落地 `native/pixdiff.c`（pixdiff 的像素统计，640×360 一对图 0.353s → 0.167s，输出逐字节相同）
与 `native/slice.c`（精灵表切片：白底抠透明+包围盒+统一缩放+alpha 加权双线性，4096² 表 16M 像素在 Lua 要几秒、C 里 60ms 级；`ffi_native` ABI=2）。C 里不许 `-ffast-math` / `rand` / 时间（确定性）。

**LuaJIT 内嵌（`modules/luajit`，ScriptLanguage）**：分叉引擎里注册了 `LuaLanguage`（`get_extension()="lua"`），所以
`.tscn` 里 `script = ExtResource("main.lua")` 直接就能挂 Lua；`_ready/_process/_physics_process/_notification/_draw`
按引擎虚函数派发；脚本里 `self` 就是挂它的节点，`self.position` / `self.add_child(...)` 这类直接读写引擎属性/方法。
桥接 API（`lua_bridge.cpp`，Lua 侧全局 `gs`）：

| 写法 | 作用 |
|---|---|
| `gs.new("Node2D", {position=...})` | `ClassDB::instantiate` 造节点/资源 |
| `gs.static("Image","create",w,h,false,5)` | 调静态方法（`Image.create` 这类） |
| `gs.singleton("OS")` | 拿引擎单例（OS / ProjectSettings / RenderingServer…） |
| `gs.load("res://x.lua")` | 取资源（挂子节点脚本） |
| `gs.connect(obj,"sig",fn)` | Lua 函数当 Callable 接信号 |
| `gs.json_parse/json_stringify` | trace/state 的 JSON（空数组、`null`（`NULL` 哨兵）都原样往返） |
| `gs.Vector2/Vector3/Vector2i/Color/NodePath` | 值类型（tagged table） |
| `gs.bytes_from_string(s)` / `gs.packed("bytes", s)` | 原始字节 → `PackedByteArray`（程序生成 PCM / `Image.create_from_data`——**给 Lua 字符串会被当 String，收到 0 字节**） |

重编：`cd ~/iso_gen/godot/godot-4.8-stable && scons -j6 platform=linuxbsd target=editor debug_symbols=no linker=mold accesskit=no`（改模块 12s）。
`godot/tests/*.lua` 全是 Lua 探针（pixdiff/api_check/thumbs/caps/assert），**已无 `.gd`**；GDScript 从仓库退场（引擎仍支持，但我们不用）。

**没有 sh 包装**：`luajit` 是全局命令，入口就是 `luajit tests/gate.lua …` / `luajit tests/selftest.lua` / `luajit tests/play.lua …` / `luajit tests/movie.lua …` / `luajit sim/run.lua …`，一律在仓库根跑（`gate.lua` 会把 ROOT 算成绝对路径，因为 RUN 目录要传给 Godot）。

**投影层用的是引擎真节点**（不是一块 immediate-mode 画布），但状态仍 100 来自 Lua Sim 的 trace：

| 引擎能力 | 用在哪 |
|---|---|
| `TileMapLayer` + `TileSet` + `TileSetAtlasSource` | 棋盘格（程序生成 40×40 格砖） |
| `AnimatedSprite2D` + `SpriteFrames` | 单位（`pause()` 掉自身计时，帧号由 Lua Sim 的 tick 推 → 确定性） |
| `ColorRect`（Control） | 血条 |
| `PointLight2D` + `GradientTexture2D` | 玩家光晕（2D 光照） |
| `GPUParticles2D` + `ParticleProcessMaterial` | 技能/击杀爆点（`use_fixed_seed=true`，可复现；`render_diag.nparts/npops` 计数） |
| `AudioStreamPlayer` + `AudioStreamWAV` | 刷波/击杀音（程序生成 PCM；`ISO_AUDIO=0` 可关） |
| `CanvasLayer` + `Label` | HUD |
| `AnimatedSprite2D`（第二套 16 帧挥剑素材） | 玩家挥剑：trace 的 `ev`（`ult`/`whirl`，按 `ev.t`）驱动，纯表现量、不改 `sim_hash`；`render_diag.nslash/nframes` 可查 |

`godot/player_dot.lua` 是玩家圆点+选中环的子节点（父节点的 `_draw` 会被 TileMapLayer 盖住）。

## 引擎特性 / 核心 API 清单（Godot 4.8 实测）

来源：`luajit tests/caps.lua`（`godot/tests/caps.lua`，27 项**真建节点真取像素**，不是 ClassDB 静态查表；
需要 DISPLAY，`--headless` 取不到像素）。当前 `pass=25 fail=0 na=2 total=27`。
**加新能力前先照这张表点菜**：表里 `可用未用` 的行都已经在这台机器上跑通过，直接写进 `godot/main.lua` 即可。

### A. 已在投影层（`godot/main.lua`）用着

| 能力 | 核心 API（类.方法/属性） | 用在哪 |
|---|---|---|
| 棋盘 | `TileMapLayer` + `TileSet` + `TileSetAtlasSource` | 棋盘格（程序生成 40×40 格砖） |
| 单位贴图 | `AnimatedSprite2D` + `SpriteFrames`，`sprite_frames.set_animation_speed` / `sprite.pause()` | `pause()` 掉自身计时，帧号由 Lua Sim 的 tick 推 → 确定性 |
| 血条 | `ColorRect`（`Control`），`color` / `size` / `position` | 单位血条 |
| 2D 光照 | `PointLight2D`（`texture` / `texture_scale` / `energy` / `color`）+ `GradientTexture2D`（`FILL_RADIAL`） | 玩家光晕 |
| 粒子 | `GPUParticles2D` + `ParticleProcessMaterial`，`use_fixed_seed=true` / `seed` | 技能/击杀爆点（`render_diag.nparts/npops` 计数） |
| 音效 | `AudioStreamPlayer` + `AudioStreamWAV`（`FORMAT_16_BITS` / `mix_rate` / `data`） | 刷波/击杀音，程序生成 PCM（`ISO_AUDIO=0` 关） |
| HUD | `CanvasLayer` + `Label` | 结算/血量文字 |
| 出帧 | `FileAccess` / `Image.save_png` / `DirAccess`；`--fixed-fps 60` | trace 读入、`shot:` 落盘 |
| Shader 受击闪白 | `Shader.new().code`（`uniform float flash`）+ `ShaderMaterial.set_shader_parameter` | 单位 hp 掉就闪，`tick` 衰减 6 tick（`render_diag.nflash`） |
| 2D 相机 | `Camera2D.position` / `.zoom` / `.offset` / `.make_current()` | 受击/击杀抖动（`cam.shake`）+ 缩放脉冲（`cam.zoom`），都是 `tick` 的纯函数 |
| 关键帧淡出 | `AnimationPlayer.add_animation_library` + `Animation.track_insert_key`（`Overlay:modulate:a`）+ `play/pause/seek` | 击杀全屏闪白淡出 15 tick（`render_diag.nfade`） |

### B. 实测可用、投影层还没用（照着写就行）

| 分区 | 能力 | 核心 API | 探针 |
|---|---|---|---|
| Shader | 屏幕纹理回读（泛光/扭曲/色差） | `uniform sampler2D scr : hint_screen_texture` + `BackBufferCopy.copy_mode = COPY_MODE_VIEWPORT` | `shader_screen_texture_backbuffer` |
| 2D 光照 | 法线/遮挡 2D 阴影（SDF） | `CanvasModulate.color` + `PointLight2D.shadow_enabled` + `LightOccluder2D.occluder = OccluderPolygon2D.polygon` | `light2d_occluder_shadow` |
| 粒子 | 便宜粒子（要少依赖 GPU 时） | `CPUParticles2D.amount` / `one_shot` / `explosiveness` / `emitting` | `cpuparticles2d` |
| 2D 工具 | 视差滚动 | `Parallax2D.scroll_offset` / `.scroll_scale` / `.repeat_size` | `parallax2d` |
| 2D 图形 | 线/多边形 | `Line2D.points` / `.width` / `.default_color`；`Polygon2D.polygon` / `.color` | `line2d_polygon2d` |
| 动效 | 补间（HUD 弹跳、血条滑动、淡入） | `create_tween().tween_property(node, "position", v, sec)` / `tween_property` | `tween` |
| 2D 工具 | 曲线路径跟随 | `Path2D.curve = Curve2D`（`add_point`）+ `PathFollow2D.progress` | `path2d_pathfollow` |
| 音频 | 总线 + 混响/滤镜 | `AudioServer.add_bus()` / `set_bus_name` / `add_bus_effect(idx, AudioEffectReverb.new())` / `set_bus_volume_db` | `audio_bus_effect` |
| 音频 | 2D 定位音 | `AudioStreamPlayer2D.stream` / `.position` / `.play()` | `audio_player2d` |
| 音频 | 随机化取样（音高/音量抖动） | `AudioStreamRandomizer.add_stream(-1, wav)` / `.random_pitch` / `.random_volume_offset_db` | `audio_randomizer` |
| 音频 | 实时波形（合成器/自定义生成） | `AudioStreamGenerator` + `AudioStreamGeneratorPlayback.push_frame(Vector2)` | `audio_generator` |
| 音频 | 多声部叠加 | `AudioStreamPlayer.max_polyphony = 4` | `audio_polyphony` |
| GUI | 按钮/容器/主题 | `CanvasLayer` + `VBoxContainer` + `Button`（`pressed.connect` / `grab_focus`）+ `Theme.set_font_size("font_size","Button",n)` | `gui_control_theme_button` |
| i18n | 多语言 | `Translation.new()`（`add_message`）+ `TranslationServer.add_translation` / `set_locale` / `translate` | `i18n_translation` |
| 字体 | 中文显示 | `SystemFont.new().font_names = ["Noto Sans CJK SC", "WenQuanYi Micro Hei", "sans-serif"]` + `add_theme_font_override("font", sf)`（**`ThemeDB.fallback_font` 不含 CJK**） | `font_cjk` |
| 物理 | 区域重叠触发 | `Area2D` + `CollisionShape2D`（`RectangleShape2D`）+ `get_overlapping_bodies()` | `physics_area2d` |
| 物理 | 角色移动 | `CharacterBody2D.velocity` + `move_and_slide()`（每个 `physics_frame`） | `physics_characterbody2d` |
| 寻路 | 网格寻路（**要等地图同步**） | `NavigationRegion2D.navigation_polygon = NavigationPolygon`（`vertices` + `add_polygon`）→ 等 ~4 个 `physics_frame` → `NavigationServer2D.map_force_update(map)` → `map_get_path(map, a, b, true)` | `navigation_path` |
| 网络 | UDP 回环 / 联机 | `PacketPeerUDP.bind` / `set_dest_address` / `put_packet` / `get_available_packet_count` / `get_packet` | `net_udp_loopback` |
| 渲染 | 2D 泛光（HDR2D） | `Environment.glow_enabled` / `glow_bloom` / `glow_intensity` + `background_mode = BG_CANVAS`，**HDR2D 要在工程设置 `rendering/viewport/hdr_2d=true`**（运行期 `viewport.use_hdr_2d` 只对 `SubViewport` 生效） | `worldenv_glow` |
| 渲染 | 抗锯齿 | `Viewport.msaa_2d = Viewport.MSAA_2X` | `msaa_2d` |

### C. 本机不可用（`na`，引擎有 API，缺系统件；不算引擎不支持）

| 探针 | 核心 API | 为什么 na |
|---|---|---|
| `tts_voices` | `DisplayServer.tts_get_voices()` / `tts_speak()` | 本机没装 speech-dispatcher（`synth is null`，voices=0） |
| `midi_inputs` | `OS.get_connected_midi_inputs()` | 本机没接 MIDI 设备（返回 `[]`） |

### D. 写投影层（`godot/main.lua`）时的硬约束（踩过的坑）

- **主视口的 `use_hdr_2d` 运行期改不动**：要在 `project.godot` 写 `rendering/viewport/hdr_2d=true`；要临时验就开 `SubViewport`（`use_hdr_2d=true` + `render_target_update_mode = UPDATE_ALWAYS`）。
- **`get_root().size` 在 `_initialize` 时是 (100,100)**，要等首帧后再取窗口尺寸。
- **`--write-movie` + `--headless` 崩（signal 11）**：出帧必须走真显示（`DISPLAY=:0`）。
- **状态只许来自 trace**：物理/寻路这类会把逻辑挪进引擎的 API（`Area2D`/`CharacterBody2D`/`NavigationServer2D`）只准做**表现**，不许参与 sim 判定，否则 `align` 层哈希对不上。

## 设计骨架（详见 design.md）

- **一条命令跑完**「断言 → 回放 → 截图 → 看图 → 改」，每次调用返回三元组：**状态 JSON + 图片路径 + 日志尾**，退出码即判据（0 绿 / 非 0 红 + `failed_gate` 归因）。
- **选型（四选一）**：**D 为主** —— 纯 Lua Sim 跑 headless 断言/回放（毫秒级）+ Godot 4.8 分叉二进制（内嵌 LuaJIT ScriptLanguage，`modules/luajit`）的 **Lua 薄渲染层**（探针也全是 `.lua`，仓库已无 `.gd`）；A（godot-cpp 薄 C ABI 桥）备用；C（luajit 直驱 libgodot.so + dlsym C++ mangled 符号）只做探针；B（lua-gdextension）不做主力。
- **门禁七层**：sim 断言 / 回放一致性 / 日志 / 帧到齐+事件窗口 / 动效阈值 / 状态不变式 / 视觉容差（SSIM+pHash+ROI，替代逐字节 golden）。
- **崩溃隔离**：每次调用独立子进程 + 硬超时（断言 15s / 截帧 60s / movie 120s）+ `setsid` 杀进程组。

## 素材生成链路（design.md §10 / §12.5–12.7，2026-12-31 实测）

**一条命令**（出 4×4 角色表 → 切片 → 素材门禁 → 写 meta.json）：

```bash
luajit tests/asset.lua gen --name knight --prompt "<4x4 表重绘提示词>" \
    --ref <姿势/形象参考图.png> --res 1K --out out/asset_knight
luajit tests/asset.lua check out/asset_knight     # 素材门禁（= tests/slice.lua --check）
luajit tests/asset.lua meta  out/asset_knight     # 溯源：prompt / refs sha256 / sheet sha256
```

| 步 | 干什么 | 实测 |
|---|---|---|
| 1 出表 | `luajit tools/apimart.lua image --prompt "<prompt>" --ref <png>… --size 1:1 --res 1K --n 1`（FFI+libcurl；老 `tools/img_nano.sh` 可回退 `ASSET_NANO_SH=`；**默认模型 `nano-banana-3-ext` 0.12 credits/张**，`--model` 可换，A/B 见 design.md §12.15.15） | 32–42s，1024²，16 个走姿**同一角色** |
| 2 切片 | `luajit tests/slice.lua <sheet.png> [--cell 96x160 --pad 4 --bg 238 --out DIR --name N]` | `SLICE OK … scale=0.5854`（白底抠透明、统一缩放、脚底对齐、水平居中） |
| 3 门禁 | `luajit tests/slice.lua --check <dir>` | `SLICE CHECK PASS frames=16 opaque_min=45.7% motion=17.17` |
| 4 回源 | `out/…/meta.json` | prompt / model / refs{sha256} / sheet{sha256} / slice 参数 |

要点（每条都是实测结论，别反着改）：
- **默认用 `--res 1K`**：1K 表切片后过门禁，游戏尺寸下与 4K 肉眼无差；4K 表 16MB 纯撑仓库。
- **源表不入库**：入库只有 16 帧 96×160 + `manifest.json` + `meta.json`（`godot/assets/knight_walk16/`，332K）。
- **切片下沉 C**（`native/slice.c` + `godot/ffi_native.lua`，ABI=2）：4096²=16M 像素逐像素抠底在 Lua 要几秒。
- **素材门禁** 5 条判据（帧数 / 尺寸==cell / 非空白≥1% / 相邻帧平均差≥0.5 / 脚底最低不透明行极差≤1px），
  判别器自证 `godot/tests/asset_mutate.lua -- <dir> blank:3|freeze:4:3`（各自红在预期那条）。
- **SD/AnimateDiff 那条链锁不住角色形象**（prompt 点 chibi 骑士，出的是 toonyou 底模动漫女 + 红 blob）；
  要锁形象只有 Nano `--ref` 一条路（本机缺 IP-Adapter 权重，未验）。SD 只用来出**姿势骨架**。
- **轻微运动**（呼吸 / 水面 / 旗帜）另有路子：关键帧 → 图生视频（不接 ControlNet）。

两条顺序**别搞反**：受控动作（走 / 攻击 / 大招）= 动画定姿势 → 4×4 接触表 → 出图锁形象 → 切片；
轻微运动 = 关键帧 → 图生视频。本仓库成品见 `godot/assets/knight_walk16/`（游戏在读）。

### 出图 / 出视频 API（apimart.ai，LuaJIT FFI + libcurl）

客户端 `tools/apimart.lua`（`ffi.load("libcurl.so.4")`，JSON 用 `sim/game/json.lua`，参考图 base64 自己编，
不 fork `curl`/`jq`）。接口地址 → **中文文档 https://docs.apimart.ai/cn**（英文 https://docs.apimart.ai/en），
基址 `https://api.apimart.ai/v1`，鉴权 `Authorization: Bearer <APIMART_API_KEY>`（`~/.env`）。

| 用途 | 调用 |
|---|---|
| 出图（Nano Banana） | `POST /v1/images/generations` → `data[0].task_id` |
| 出视频（seedance 等） | `POST /v1/videos/generations` → `data[0].task_id` |
| 轮询任务 | `GET /v1/tasks/<task_id>` → `data.status=completed` → `result.images[].url[]` / `result.videos[].url[]` |
| 余额 | `GET /v1/balance` |

```bash
luajit tools/apimart.lua image --prompt "…" --ref a.png --size 1:1 --res 1K --out "$PWD/out/x"
luajit tools/apimart.lua video --prompt "…" --model seedance-2.0-fast --image <url> --out "$PWD/out/x"
luajit tools/apimart.lua task <task_id>     # 任务详情（含产物 URL）
luajit tools/apimart.lua balance
```
要点：`video` 的 `image_urls` **只认 http/https（或 asset://），data: base64 直接 400**；
数值参数要 `ffi.cast("long", v)`（`curl_easy_setopt` 是可变参，LuaJIT 传数字默认 double → 读成垃圾）。
详见 design.md §12.15.14。

## 注意

- `.gitignore` 排掉了 lite 运行态文件（`mem.*`、`mem_raw.log`、`events.jsonl`、`recall_log.jsonl`），不是项目内容。
- 本机推仓库直接走 SSH：`git@github.com:quqiufeng/game.git`。
