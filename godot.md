# 游戏引擎代码级架构与技术实现报告

> 对象：`~/iso_gen/godot/godot-4.8-stable`（Godot 4.8.stable **custom_build.6b1d9928d**，
> 二进制 `bin/godot.linuxbsd.editor.x86_64`，156MB；**不是 git 仓库**，分叉改动以
> `~/iso_gen/godot/patches/0001..0006` 存档）。
> 本文只写「代码在哪、怎么跑通、为什么这么分层」，所有行号均为 2027-01-01 实测读数
> （改过 `modules/luajit/*.cpp` 后会漂，以 `lens peek` 当前文件为准）。

---

## 0. 一句话总览

Godot 是一个 **C++ 分层引擎**：

```
platform/(入口: main()) ─▶ main/ (Main::setup/setup2/start → Main::iteration 每帧)
        │
        ├─▶ core/    对象模型 (Object/GDCLASS/ClassDB/Variant/StringName/RefCounted)
        │            内存 (memnew/memdelete) + MessageQueue + 线程池 + 文件/序列化
        ├─▶ servers/ 纯「服务」层：RenderingServer / RenderingDevice / DisplayServer /
        │            Audio / Physics / Navigation / Text / XR（全部继承 Object，RID 句柄）
        ├─▶ scene/   场景树：SceneTree(MainLoop) / Node / 资源 / GUI / 2D / 3D / 动画
        ├─▶ modules/ 可选模块（60+）：脚本语言 gdscript / 我们的 luajit / physics / gltf…
        └─▶ drivers/ 底层驱动：vulkan / gl_context / alsa / pulseaudio / png…
```

**每帧的真实调用链**（实测行号）：

```
main()                                     platform/linuxbsd/godot_linuxbsd.cpp:135
  └ lite_maybe_reexec_under_xvfb()         ← 我们加的 auto-xvfb（patch 0003）
os::run()                                  platform/linuxbsd/os_linuxbsd.cpp:979
  ├ main_loop->initialize()                SceneTree::initialize  scene/main/scene_tree.cpp:587
  └ while(!exit): DisplayServer::process_events()
       └ Main::iteration()                 main/main.cpp:5370
            ├ 物理步循环 main_loop->physics_process(physics_step)
            ├ main_loop->process(step)     SceneTree::process  scene/main/scene_tree.cpp:689
            ├ RenderingServer::sync()      main.cpp:5530
            ├ RenderingServer::draw(wants_present, step)   main.cpp:5547/5551
            │    └ RenderingServerDefault::draw → _draw → RSG::viewport->draw_viewports()
            │         servers/rendering/rendering_server_default.cpp:76/445
            └ OS::add_frame_delay(...)     main.cpp:5669
```

---

## 1. 目录与代码规模（cpp+h，不含 thirdparty）

| 目录 | 文件数 | 行数 | 磁盘 | 职责 |
|---|---:|---:|---:|---|
| `core/` | 436 | 196,278 | 9.9M | 对象模型、Variant、容器、字符串、IO、OS 抽象、脚本接口 |
| `servers/` | 491 | 211,164 | 14M | 渲染/显示/音频/物理/导航/文本/XR 服务 |
| `scene/` | 692 | 333,712 | 15M | Node/SceneTree/资源/2D/3D/GUI/动画 |
| `modules/` | 998 | 360,794 | 29M | 模块（gdscript、luajit、tilemap、gltf、physics、mono…） |
| `drivers/` | 181 | 96,940 | 6.1M | vulkan/gl_context/egl/gles3/metal/d3d12/alsa/pulseaudio/png |
| `platform/` | 328 | 122,461 | 13M | 平台入口（linuxbsd 的 main()/OS 实现/X11/Wayland） |
| `main/` | 10 | 8,500 | 448K | 引擎主流程 `Main`（5894 行 main.cpp）+ 启动 |
| `editor/` | 646 | 1,836,771 | 212M | 编辑器（**去掉 `.gen.*` 生成文件后仅 320,832 行**；`doc_translations.gen.cpp` 单文件 115 万行） |
| `thirdparty/` | — | — | 154M | 第三方库（freetype/harfbuzz/icu/jolt/glslang/basisu…） |
| `bin/` | — | — | 1.1G | 产物（156MB 二进制 + 中间件） |

`modules/` 行数前几：**gdscript 52,596**、openxr 38,948、visual_shader 33,999、tilemap 31,168、
godot_physics_3d 20,559、gltf 19,976、jolt_physics 18,356、mono 17,703、godot_physics_2d 11,246、
navigation_3d 10,921、text_server_adv 10,567、**luajit 2,826**（我们的模块）。共 66 个模块目录 / 60 个 `config.py`。

---

## 2. 构建系统

- 入口 `SConstruct`（根），模块子构建在 `modules/SCsub`，生成 `modules_enabled.gen.h`
  （`MODULE_*_ENABLED` 宏，运行时靠它判断模块在不在）。
- 每个模块 `modules/<name>/config.py`：`can_build()` / `configure()` 决定是否编译、加什么源文件和依赖
  （`modules/luajit/config.py` 里 `get_doc_classes() → ["LuaScript"]`）。
- 平台 flags 在 `platform/linuxbsd/detect.py`（`lto`、`linker`、`use_llvm` 等）。
- **增量编译命令（~12–13s）**：

```bash
cd ~/iso_gen/godot/godot-4.8-stable && \
~/iso_gen/godot/.venv-scons/bin/scons -j6 platform=linuxbsd target=editor \
  debug_symbols=no linker=mold accesskit=no \
  c_compiler_launcher=ccache cpp_compiler_launcher=ccache progress=no
```

- 铁律：**改过 C 必须重编 + 起实例跑真回合再看门禁**；不要「只改 C 不重编就 reboot」。

---

## 3. core/ —— 对象模型与基础设施

### 3.1 Object 与类体系

- `class Object`：`core/object/object.h:351`；全局对象表 `ObjectDB`：`object.h:882`（`ObjectDB::get_instance(ObjectID)`）。
- **`GDCLASS(Base, Parent)` 宏**（`object.h:245`）生成：`_class_name()`、`is_class()`、`get_class_static()`、
  `get_base_class_static()`、`cast_to()` → 引擎自带的类反射全靠它。
- **`ClassDB`**（`core/object/class_db.cpp`，2145 行）：`add_class` / `bind_method` / `bind_property` /
  `register_class`（`GDREGISTER_CLASS`）。`MethodBind` 负责「名字 → C++ 函数」的调用桩
  （`core/object/method_bind.cpp` / `method_bind_common.h`），`bind_method` 生成 `ClassDB::bind_method(D_METHOD("x"), &Class::x)`。
- 类型注册入口：
  - `register_core_types()` → `core/register_core_types.cpp:135`
  - `register_server_types()` → `servers/register_server_types.cpp:156`
  - `register_scene_types()` → `scene/register_scene_types.cpp:397`
- **`Object::set(name, value)`**（`core/object/object.cpp:198`）的派发顺序是性能关键：
  1. `script_instance->set(...)`（脚本语言接管，Lua/GDScript 属性都走这）
  2. `_extension->set(...)`（GDExtension）
  3. `set_native(...)`（绑定属性）
  4. `script` / `metadata/*` 特殊名
  → 我们 `godot/main.lua` 的脏判断缓存就是为了**别进这条链**（跨桥 + `Object::set` 是瓶颈）。

### 3.2 内存与引用

- `core/os/memory.h`：`DefaultAllocator`(:101)、`memnew(T)`(:150)、`memdelete(T)`(:160)（`T::_predelete` / `_postinitialize`）。
- `RefCounted`：`core/object/ref_counted.h:36`（`Ref<T>` 引用计数，Resource 家族都继承它）。
- `RID`（`core/templates/rid.h`）：服务层对象句柄——**Servers 不暴露裸指针，只给 RID**（`RenderingServer::mesh_create()` 之类）。
- `StringName`（`core/string/string_name.h`）：常驻 intern 字符串（比较是整数比较）。
- `MessageQueue`（`core/object/message_queue.h:41` `CallQueue`，`:150` `MessageQueue`）：`call_deferred` 的队列，
  帧末/`flush()` 时才真正调（`Main::iteration` 里有 flush 点）。

### 3.3 Variant（脚本与引擎的类型总线）

`core/variant/variant.h:97` `enum Type`：NIL / BOOL / INT / FLOAT / STRING / VECTOR2 / VECTOR2I / RECT2 /
VECTOR3 / TRANSFORM2D / COLOR / STRING_NAME / NODE_PATH / RID / OBJECT / CALLABLE / SIGNAL / DICTIONARY /
ARRAY / PACKED_* / …；实现拆成 `variant.cpp`（3616 行）、`variant_call.cpp`（3181 行，方法调用）、
`variant_op.cpp`、`variant_utility.cpp`。`Object*` → 引擎值、Lua → Variant 的转换都在这一层。

### 3.4 我们的 Lua 模块用的对象桥

`modules/luajit/lua_bridge.cpp`（55,859B）把 `gs` 表写进 Lua 全局，裸 LUA API 直接调 `Object::call/set/get`：
`gs.new / gs.call / gs.set / gs.get`（跨桥入口）、`gs.vector2 / gs.color / gs.vector3 / gs.vector2i /
gs.packed / gs.const / gs.rect2i / gs.nodepath`（值构造）、**`gs.bulk.set_vec2 / set_num / set_shader`**
（一次 C++ 循环写 n 个对象，省掉逐单位跨桥）、`gs.json_parse`（`FastJsonParser`，7.4MB 546→238ms）、
`gs.json_stringify / gs.singleton / gs.load / gs.static / gs.bytes_from_string / gs.error / gs.connect /
gs.tostring`，以及 agent 通道 `gs.agent_script / gs.agent_replay / gs.agent_fail / gs.agent_exit_code`。
内部缓存：`cached_sn`（Lua 字符串 → `StringName*` registry）、`push_cached_method`（方法闭包缓存）。
**坑**：`cached_sn` 的 cache-miss 分支 `rawset` 已吃掉 key+ud，只能 `lua_pop(L,1)`（多弹一个 → Lua 侧
`table index is nil`，`_process` 每帧静默失败，要靠 `xpcall`+traceback 才看得见）。

---

## 4. servers/ —— 服务层

| Server | 关键文件 | 要点 |
|---|---|---|
| RenderingServer | `servers/rendering/rendering_server.cpp` (3851) / `.h` | 纯虚基类，`RID` 句柄；`sync()` / `draw(present, step)` 是帧同步点 |
| RenderingServerDefault | `rendering_server_default.h:47` / `.cpp` | 真正的实现：`CommandQueueMT command_queue`(:80) + 可选渲染线程（`create_thread`，`:470` ctor；`_thread_loop` `.cpp:417`） |
| RenderingDevice | `servers/rendering/rendering_device.cpp` (10,572) | 现代渲染抽象（Vulkan/Metal/D3D12 共用）；`initialize` 在 `:8595`（我们加了 `p_force_main_instance`） |
| RenderingDeviceDriver | `rendering_device_driver.h` + `drivers/vulkan/rendering_device_driver_vulkan.cpp` | RD 的后端接口（「驱动」层） |
| RendererCompositor | `renderer_compositor.cpp` / `renderer_rd/renderer_compositor_rd.*` | 渲染方法：`forward_plus` / `mobile` / `gl_compatibility`（`main/main.cpp:2661/2668/2678`） |
| RendererSceneCull / CanvasCull / Viewport | `renderer_scene_cull.cpp` / `renderer_canvas_cull.cpp` / `renderer_viewport.cpp` | 场景剔除、2D 画布、视口；`RSG::viewport->draw_viewports()` 从这里进 |
| DisplayServer | `display_server.cpp` (2291) / `display_server_headless.*` / `platform/linuxbsd/x11/*` | 窗口/输入。`:67` 驱动注册表（**headless 在末尾**），`:2047 register_create_function`，`:2194 can_create_rendering_device()` |
| 其他 | `audio/` `physics_2d/` `physics_3d/` `navigation_2d/` `navigation_3d/` `text/` `xr/` `camera/` `debugger/` `movie_writer/` | 都是 `Object` 子类 + RID |

- 线程化服务用 `servers/server_wrap_mt_common.h` 的宏（`FUNC0R` 等）：跨线程时 `command_queue.push_and_ret`，
  同线程直接调用。
- 我们的无窗口渲染：`display_server_headless.cpp:45 create_func`（headless 时若命令行显式 `--rendering-driver vulkan`，
  走 `RenderingContextDriverVulkan` + `RenderingDevice::initialize(INVALID_WINDOW_ID)` + `RendererCompositorRD::make_current()`，
  patch 0006）。**不走 `VK_EXT_headless_surface`**（NVIDIA 上查 capabilities 直接段错误 139）。

---

## 5. scene/ —— 场景层

- **`SceneTree : public MainLoop`**（`scene/main/scene_tree.h:92`）：主循环对象。`initialize()` `scene_tree.cpp:587`、
  `process(double)` `:689`（每帧：定时器/`_process` 组/`_physics_process` 组/节点删队列/音视频帧脉冲）、ctor `:2077`。
  `main/main.cpp:4453 Main::start` 里 `memnew(SceneTree)` 并 `set_main_loop()`。
- **`Node`**（`scene/main/node.h:54`，`node.cpp` 4312 行）：树结构 + 生命周期通知（`NOTIFICATION_READY/PROCESS/…`）+
  属性/组/信号。`_process`/`_physics_process` 由 SceneTree 按组驱动。
- 资源系统 `scene/resources/`：`Resource`（`RefCounted`）→ `PackedScene` / `Texture2D` / `SpriteFrames` /
  `TileSet` / `AudioStreamWAV`…；`ResourceLoader` 按扩展名找加载器（`res://` → 二进制资源；`.lua` 走 `LuaLanguage`）。
- 子系统：`scene/2d/`、`scene/3d/`、`scene/gui/`、`scene/animation/`、`scene/audio/`、`scene/theme/`。
- 脚本桥：`Object::set_script()` → `Script`（`core/object/script_language.h`）→ `ScriptInstance`；
  我们的 `LuaScript` 决定基类：`--@base SceneTree` → `SceneTree`，否则 `Node`（`modules/luajit/lua_script.h:24`），
  `--@tool` → `is_tool()`（编辑器里可实例化）。

---

## 6. modules/ —— 模块与脚本语言层

- 模块靠 `config.py` 自述；编译产物注册在 `register_types.cpp`（`initialize_module` → `ClassDB::register_class` / `ScriptServer::register_language`）。
- **gdscript**（52.6k 行）：`gdscript_analyzer.cpp`（静态分析）→ `gdscript_compiler.cpp` / `gdscript_byte_codegen.cpp`
  （字节码）→ `gdscript_function.cpp`（VM 执行）；`gdscript_tokenizer`/`gdscript_parser`/`gdscript_cache`。
- **luajit（我们写的模块，2826 行）**：
  - `lua_language.cpp/h`：`LuaLanguage : ScriptLanguage`，持有全局 `lua_State *L`；`init()/finish()`；无调试器、无 profiling 桩（覆盖为 no-op）。
  - `lua_script.cpp/h`：`LuaScript : Script`，源文本 + 函数表；`--@tool` / `--@base SceneTree` 两个魔法注释。
  - `lua_instance.cpp`：`LuaInstance : ScriptInstance`，`_init`/`_ready`/`_process`/`_notification` 都经
    `call_lua(name, args, argc, ret, err)`（`lua_instance.cpp:141`）转发进 Lua。
  - `lua_bridge.cpp`：`gs.*` 桥（见 §3.4）+ agent 通道。
  - `SCsub` 静态链 `/usr/local/lib/libluajit-5.1.a`，头 `CPPPATH=["/usr/local/include/luajit-2.1"]`。
  - 注意：**`modules/luajit` 不在 ctags 符号表里**，`lens locate/context` 查不到，要用 `lens grep` 或 `peek` 读文本。

---

## 7. drivers/ 与 platform/ —— 驱动与平台入口

- `drivers/vulkan/`：`rendering_context_driver_vulkan.cpp`（上下文/实例）、`rendering_device_driver_vulkan.cpp`（RD 后端）。
- `drivers/gl_context/`、`drivers/gles3/`、`drivers/egl/`、`drivers/metal/`、`drivers/d3d12/`（渲染后端）；
  `alsa/`、`pulseaudio/`（音频）；`png/`（图像）；`backtrace/`（崩溃栈）。
- `platform/linuxbsd/godot_linuxbsd.cpp:135 main()`：解析参数 → `Main::setup` → 起 OS → `OS_LinuxBSD::run()`；
  **我们在 `main()` 开头插 `lite_maybe_reexec_under_xvfb()`**（无 DISPLAY 且该 op 需要像素时用
  `xvfb-run -a` 自 re-exec，`ISO_XVFB_WRAPPED` 防环）。
- `platform/linuxbsd/os_linuxbsd.cpp:979 OS_LinuxBSD::run()`：`main_loop->initialize()` → 循环
  `DisplayServer::process_events()` + `Main::iteration()` → `finalize()`；`:1328 register_x11_driver()`、`:1332 register_wayland_driver()`。
- `platform/linuxbsd/x11/`：`display_server_x11.cpp` / `godot_x11.cpp`（窗口、输入、GL/Vulkan surface）。

---

## 8. 我们的分叉改动（`~/iso_gen/godot/patches/`）

| patch | 行数 | 做了什么 / 为什么 |
|---|---:|---|
| `0001-agent-flags.patch` | 162 | `--agent-probe` / `--agent-timeline` / `--agent-deterministic`（关 vsync、固定 max_fps）——量性能必须带它，否则 `frame_us` 量到 present 等待的 16.6ms 噪声 |
| `0002-movie-headless-guard.patch` | 31 | `--write-movie` + headless 会 signal 11 → 加守卫 |
| `0003-auto-xvfb.patch` | 83 | 无 DISPLAY 且 op 需要像素（shot/play/movie/caps/TRACE/ISO_LIVE）→ 自动 `xvfb-run -a` re-exec；与真 DISPLAY 逐像素相同 |
| `0004-movie-missing-dir-guard.patch` | 17 | 输出目录不存在 signal 11 → 守卫 |
| `0005-unknown-op-guard.patch` | 19 | 未知 `--agent-op` 静默假绿 → 报错 rc=17 |
| `0006-offscreen-vulkan-headless.patch` | 200 | headless 也能走 RenderingDevice/Vulkan（`DisplayServerHeadless::create_func` + `RenderingDevice::initialize(..., p_force_main_instance)` + `RendererCompositorRD::make_current()`），供 `tests/offscreen.lua` 判据 |

引擎里另有 `main.cpp` 内的 agent 侧开关与 `main/main.cpp` 的 `--agent-script / --agent-state / --agent-replay /
--agent-op / --agent-gate`（细节见 `design.md` §12.1「F1/F2/F3 落地片」与 `GODOT_ARCH.md`）。
Lua 走 `lua_setfenv`（`_G` 里没有全局 `_agent_state` 之类的名字，别在 `_G` 找）。

---

## 9. 游戏项目这一侧怎么坐在引擎上

```
sim/game/        纯 Lua 确定性规则（config 38 / json 194 / sha256 74 / sim 249 行）
                 → sim/run.lua 出 trace.jsonl（每 tick 一行 sim_state）—— L0，毫秒级
godot/main.lua   1227 行「无状态投影器」：只读 trace，按 tick 投影成 Godot 真节点
                 （TileMapLayer / AnimatedSprite2D / ColorRect / PointLight2D /
                   GPUParticles2D(use_fixed_seed) / AudioStreamPlayer / CanvasLayer+Label /
                   Shader / Camera2D / AnimationPlayer）
                 —— 不写玩法规则；每帧 dirty 判断 + gs.bulk.* 批量写（跨桥是瓶颈）
godot/ffi_native.lua  唯一的 ffi.cdef/ffi.load 点（res://../native → $GAME_NATIVE_LIB → ./native/）
native/*.c       纯计算下沉：pixdiff.c 105 / slice.c 134 / vidsprite.c 448 行
互动模式         ISO_LIVE=<dir>：引擎内嵌 LuaJIT require("sim") 跑同一份 sim/game/，
                 外部 luajit -e 追加 <dir>/cmd → 每帧写 state.json（与真人在玩等价）
tests/           gate.lua(558, 八层门禁) / all.lua(96 回归总入口) / selftest / snapshot /
                 lint / portable / caps / live / play / movie / slice / asset / offscreen
```

要点（实测，见 `AGENTS.md` §1–§4）：
- 瓶颈是「每次跨桥 + 每个 `Object::set`」：`gs.bulk.*` + dirty 缓存把 `loop_us 338→221us`。
- **Lua 侧建表/`table.new` 无收益，别碰**；**别把 sim 用 C 重写**（2000 tick 合计 41ms）。
- 纯数值计算下沉 `native/*.c` + FFI，且必须可回退（拿不到 `.so` → 纯 Lua）、两路结果逐字节相同。

---

## 10. 确定性 & 验证链路

- 确定性铁律：`sim/game/*.lua` 只用 `+ - * / sqrt`；禁 `math.random*` / `os.time|clock|date` / libm 富函数；
  `pairs` 需排序或 `ipairs`。静态审查 `luajit tests/lint.lua`（毫秒级）。
- 八层门禁 `luajit tests/gate.lua --script "<词表>" --name demo2` → 一行 JSON
  `{ok, failed_gate, exit_code, run_id, …}`；退出码字典 `10 sim / 11 replay / 12 align / 13 state / 14 frame /
  15 motion / 16 log / 17 api / 18 visual / 124 timeout / 134 crash`。
- 回归总入口 `luajit tests/all.lua [--fast]`（lint / lint --selftest / portable / snapshot / selftest / gate）。
- 性能量必须 `--agent-deterministic`，夹具 `~/iso_gen/godot/perf/bench.sh`；产物别写 `/tmp`。
- 查引擎源码：先读 `GODOT_ARCH.md`，用 `lens`（索引 `~/.local/share/lite/codesearch/godot-4.8-stable`）。
  **改过引擎源码后必须重建索引**，否则旧索引查不到新符号（`grep -c p_force_main_instance .../chunks_text.txt`
  → 0 即 stale；重建 `LITE_ROOT=$HOME/.local/share/lite setsid nohup luajit ~/iso_gen/cs_rebuild.lua …`）。

---

## 11. 读代码的最短路径（给下一次会话）

1. 启动：`platform/linuxbsd/godot_linuxbsd.cpp:135` → `main/main.cpp:1035/3339/4453` → `os_linuxbsd.cpp:979`。
2. 每帧：`main/main.cpp:5370 Main::iteration` → `scene/main/scene_tree.cpp:689` → `rendering_server_default.cpp:445/76`。
3. 对象：`core/object/object.h:351/245/882` → `class_db.cpp` → `variant.h:97`。
4. 渲染：`rendering_server_default.h:47/80` → `rendering_device.cpp:8595` → `drivers/vulkan/rendering_device_driver_vulkan.cpp`。
5. 我们：`modules/luajit/lua_bridge.cpp`（`gs.*`）+ `lua_instance.cpp:141`；游戏侧 `godot/main.lua` + `sim/game/`。
