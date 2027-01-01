# 游戏引擎代码级架构与技术实现

> 对象：`~/iso_gen/godot/godot-4.8-stable`（Godot 4.8.stable **custom_build**，二进制
> `bin/godot.linuxbsd.editor.x86_64`）。**它不是 git 仓库**，我们的分叉改动以
> `~/iso_gen/godot/patches/0001..0006` 存档，改法 = 改源码 + 补 diff。
> 文中行号是 2027-01-01 用 `lens` 实测的读数；改过引擎源码后会漂，**以 `lens peek` 读到的当前文件为准**。

---

## 0. 怎么用这份文档

- 只想改玩法/性能 → 直接看 §9（投影层）和 `AGENTS.md` §1–§4，不必读引擎。
- 要改引擎 C（`modules/luajit`、`servers/…`）→ 读 §2（启动/每帧）、§3（core 对象模型）、§7（我们的模块）、§8（补丁表）。
- 要找具体符号 → 用 §11 的 `lens` 手册，别用 `grep`/`read` 翻源码（`AGENTS.md` §5.0）。

---

## 1. 总览：五层 + 两个入口

```
platform/   入口 main() / OS 实现（X11、Wayland、headless）        ← 我们的 auto-xvfb 在这里
  │
main/       Main：CLI 解析 → setup → setup2 → start → 每帧 iteration → cleanup
  │
  ├ core/   对象模型 Object/GDCLASS/ClassDB，Variant，StringName，RID，memnew/memdelete，
  │         MessageQueue，线程池，文件/序列化/加密/输入                          「地基」
  ├ servers/ 纯服务层：RenderingServer / RenderingDevice / DisplayServer / Audio / Physics /
  │         Navigation / Text(TextServer) / XR / MovieWriter。统一 Object 子类 + RID 句柄
  ├ scene/  场景树 SceneTree(MainLoop) / Node / 资源 ResourceLoader / 2D / 3D / GUI / 动画
  ├ modules/ 可选模块（60 个 config.py）：gdscript、**我们的 luajit**、tilemap、gltf、jolt_physics…
  └ drivers/ 底层后端：vulkan / gl_context / gles3 / metal / d3d12 / alsa / pulseaudio / png
```

两条事实决定了整个架构：

1. **服务层不暴露裸指针，只给 `RID`**（`core/templates/rid.h`）。渲染/物理对象在引擎里是「句柄 + 后端
   owner 表」，所以场景节点与服务器对象是两张表、两套生命周期。
2. **脚本层是插拔的**：`ScriptLanguage`/`Script`/`ScriptInstance`（`core/object/script_language.h`）
   三个接口把「类 ↔ 脚本语言」接起来。GDScript 和我们的 Lua 走的是同一条路，不是特例。

---

## 2. 启动与每帧（真实调用链，带行号）

### 2.1 启动

```
main()                              platform/linuxbsd/godot_linuxbsd.cpp:135
  └ lite_maybe_reexec_under_xvfb()  ← 我们加的 auto-xvfb（patch 0003，无 DISPLAY 且 op 要像素时自 re-exec）
  └ Main::setup(argc, argv, false)  main/main.cpp:1035   参数解析、OS 初始化、注册 core types
  └ Main::setup2()                  main/main.cpp:3339   servers 初始化、渲染后端选择、模块初始化
  └ OS_LinuxBSD::run()              platform/linuxbsd/os_linuxbsd.cpp:979
       ├ main_loop->initialize()    SceneTree::initialize   scene/main/scene_tree.cpp:587
       ├ while (!exit):
       │    DisplayServer::process_events()          ← 输入/窗口事件（主线程）
       │    Main::iteration()                        main/main.cpp:5370
       └ main_loop->finalize() + cleanup()           main/main.cpp:5707
```

`--agent-*` 那批开关（`--agent-script / --agent-state / --agent-replay / --agent-op / --agent-gate`）
就是在 `Main::setup/setup2` 里解析、在 `Main::iteration` 里调用 Lua 侧 `_agent_state()` 的。

### 2.2 每帧：`Main::iteration`（main.cpp:5370）

`lens context Main::iteration depth=1` 实测 **242 callees / 60 unique**，主干是：

```
MainTimerSync::advance()                        → 决定本帧 process_step / physics_steps（固定步长 + 平滑）
while (physics_steps--):
    main_loop->physics_process(physics_step)     → SceneTree::physics_process（_physics_process 组、物理步）
main_loop->process(step)                         → SceneTree::process  scene_tree.cpp:689（_process 组、定时器、删队列）
RenderingServer::sync()                          main.cpp:5530
RenderingServer::draw(wants_present, step)        main.cpp:5547 / 5551
    └ RenderingServerDefault::draw                servers/rendering/rendering_server_default.cpp:445
         ├ create_thread ? command_queue.push(this, &_draw, …)   ← 有渲染线程就入队
         └ 否则直接 _draw()                                        .cpp:76
              └ RSG::viewport->draw_viewports()                    → RendererCompositor（RD / GL）
OS::add_frame_delay(...)                          main.cpp:5669（限帧/节能）
MessageQueue::flush() / Input::flush_buffered_events()              ← call_deferred 在这一类点才真执行
movie_writer->add_frame(...)                                        ← --write-movie 逐帧落盘
```

要点：
- **`SceneTree::process` 签名是 `bool SceneTree::process(double p_time)`**（继承 `MainLoop::process`），
  它与 `physics_process(double)` 一起构成 `MainLoop` 接口——`Main::iteration` 只认这个接口，
  所以「换一个主循环对象」是引擎允许的（`set_main_loop`）。
- `RenderingServer::sync()` 与 `draw()` 是两个不同步点：`sync` 把主线程改过的变换/属性同步给渲染，
  `draw` 负责提交并（可选）present。**量帧时间必须带 `--agent-deterministic`**，否则 `draw` 里的
  present 等待会把 16.6ms 噪声量进 `frame_us`（`AGENTS.md` §0.2）。

### 2.3 线程模型

- `RenderingServerDefault`（`rendering_server_default.h:47`）持 `CommandQueueMT command_queue`（`:80`）。
  `create_thread` 在 `rendering_server_default.cpp` 里有 8 处判断（`RenderingServerDefault(bool p_create_thread)`
  在 `:470`），真开线程时 `_thread_loop()`（`:417`）循环 `WorkerThreadPool::yield()` + `command_queue.flush_all()`。
- **跨线程调用统一走「同线程直调 / 异线程入队」**：见 `call_on_render_thread`
  （`rendering_server_default.h:1228`）——服务线程上先 `command_queue.flush_if_pending()` 再 `call()`。
- 物理也一样：`PhysicsServer3DWrapMT` / `PhysicsServer2DWrapMT` 用同一个 `create_thread` 模板
  （`servers/physics_3d/physics_server_3d_wrap_mt.*`，`servers/server_wrap_mt_common.h` 的 `FUNC0R/FUNCR` 宏）。
- 结论：**渲染/物理服务的所有 API 都假定可能不在主线程**，所以你每帧的跨桥写（`gs.bulk.*`）
  本质是往 `CommandQueueMT` 里塞命令——这就是「跨桥 = 每帧主要成本」的结构原因。

---

## 3. core/ —— 对象模型（改引擎前必须先懂这一块）

### 3.1 Object 与反射

- `class Object`：`core/object/object.h:351`；全局对象注册表 `ObjectDB`：`object.h:882`
  （`ObjectDB::get_instance(ObjectID)`，`is_instance_valid()` 的来源）。
- **`GDCLASS(Base, Parent)`**（`object.h:245`）生成 `_class_name() / is_class() / get_class_static() /
  get_base_class_static() / cast_to()`——引擎的类型系统不靠 RTTI，全靠这个宏。
- **`ClassDB`**（`core/object/class_db.cpp`）：`add_class / bind_method / bind_property / register_class`。
  方法表用 `MethodBind`（`core/object/method_bind*.h`）做「名字 → C++ 函数」调用桩，
  所以 `Object::call("method_name")` 能按字符串调任意绑定方法（脚本层就靠它）。
- 类型注册三处入口：`register_core_types()`（`core/register_core_types.cpp:135`）、
  `register_server_types()`（`servers/register_server_types.cpp:156`）、
  `register_scene_types()`（`scene/register_scene_types.cpp:397`）。我们的 `LuaScript` 在
  `modules/luajit/register_types.cpp` 里注册。

### 3.2 `Object::set` 的派发顺序（性能关键，core/object/object.cpp:198）

```
1. script_instance->set(name, value)     ← 脚本语言接管（GDScript/Lua 的导出属性走这里）
2. _extension->set(...)                  ← GDExtension
3. set_native(...)                       ← C++ 绑定属性
4. script / metadata/* 特殊名
```

**这就是为什么投影层要 dirty 判断**：任何一次 `set` 都可能落进第 1 步（跨桥 + 脚本回调），
不是「写个字段」那么便宜。

### 3.3 内存、句柄、字符串

- `core/os/memory.h`：`DefaultAllocator`、`memnew(T)`、`memdelete(T)`（`_predelete` / `_postinitialize`）。
- `RefCounted`（`core/object/ref_counted.h:36`）+ `Ref<T>`：资源（`Resource`）家族用它做引用计数。
- `RID`：服务对象句柄（RenderingServer 创建的东西都是 RID）；`StringName`：intern 字符串，
  比较就是整数比较（`core/string/string_name.h`），所以引擎内部处处用 `SNAME("name")` 常量。
- `MessageQueue`（`core/object/message_queue.h`）：`call_deferred` / `emit_signal` 异线程都进队列，
  在 `Main::iteration` 的 flush 点才真执行 —— 「延迟一帧」的语义来源。

### 3.4 Variant（脚本与引擎之间的类型总线）

`core/variant/variant.h:97` `enum Type`：NIL/BOOL/INT/FLOAT/STRING/VECTOR2/VECTOR2I/RECT2/VECTOR3/
TRANSFORM2D/COLOR/STRING_NAME/NODE_PATH/RID/OBJECT/CALLABLE/SIGNAL/DICTIONARY/ARRAY/PACKED_*…
实现拆在 `variant.cpp`（~3.6k 行）、`variant_call.cpp`（~3.2k 行，方法调用）、`variant_op.cpp`、
`variant_utility.cpp`。**Lua ↔ 引擎的每个值都要过一次 Variant**，所以 `gs.bulk.*` 才要「一次调用写 n 个」。

### 3.5 我们的 Lua 对象桥（modules/luajit/lua_bridge.cpp，约 56KB）

往 Lua 全局写一张 `gs` 表，内部直接 `Object::call/set/get`：

| 类别 | 接口 |
|---|---|
| 跨桥入口 | `gs.new / gs.call / gs.set / gs.get / gs.singleton / gs.static / gs.load` |
| 值构造 | `gs.vector2 / vector3 / vector2i / color / packed / const / rect2i / nodepath / tostring / error / connect` |
| **批量写（最重要）** | `gs.bulk.set_vec2(nodes, "position", flat_xy, n)` / `gs.bulk.set_num(nodes, "frame", vals, n)` / `gs.bulk.set_shader(mats, "flash", vals, n)` |
| JSON | `gs.json_parse`（C 侧 `FastJsonParser`，7.4MB 546→238ms）、`gs.json_stringify` |
| agent 通道 | `gs.agent_script / agent_replay / agent_fail / agent_exit_code` |

内部缓存两处：`cached_sn`（Lua 字符串 → `StringName*` 常驻表）、`push_cached_method`（方法闭包缓存）。
**踩过的坑**：`cached_sn` 的 cache-miss 分支 `rawset` 已经吃掉 key+ud，只能 `lua_pop(L,1)`；
多弹一个 → Lua 侧 `table index is nil` → `_process` 每帧静默失败（要 `xpcall`+traceback 才看得见）。

---

## 4. servers/ —— 服务层

| Server | 文件 | 要点 |
|---|---|---|
| `RenderingServer` | `servers/rendering/rendering_server.cpp` | 纯虚基类，全 RID；`sync()` / `draw(present, step)` 是帧同步点 |
| `RenderingServerDefault` | `rendering_server_default.{h,cpp}` | 真实现：`CommandQueueMT` + 可选渲染线程（§2.3）；`_draw` 在 `.cpp:76` |
| `RenderingDevice` | `servers/rendering/rendering_device.cpp`（~10.5k 行） | 现代渲染抽象（Vulkan/Metal/D3D12 共用）；`initialize()` 在 `:8595`，我们把「必须是主实例」改成参数 `p_force_main_instance` |
| `RenderingDeviceDriver` | `rendering_device_driver.h` + `drivers/vulkan/…_vulkan.cpp` | RD 的「驱动」后端接口 |
| `RendererCompositor` | `renderer_compositor.cpp` / `renderer_rd/renderer_compositor_rd.*` | 三种渲染方案 `forward_plus` / `mobile` / `gl_compatibility`（`main/main.cpp` 选） |
| `RendererSceneCull` `RendererCanvasCull` `RendererViewport` | `renderer_scene_cull.cpp` / `renderer_canvas_cull.cpp` / `renderer_viewport.cpp` | 剔除、2D 画布、视口；`RSG::viewport->draw_viewports()` 从这进 |
| `DisplayServer` | `display_server.cpp` / `display_server_headless.*` / `platform/linuxbsd/x11/*` | 窗口与输入；驱动注册表在 `display_server.cpp:67`（**headless 在最后**，所以显式 `--display-driver headless` 才能避开 X11）；`:2194 can_create_rendering_device()` |
| 其它 | `audio/ physics_2d/ physics_3d/ navigation_2d/ navigation_3d/ text/ xr/ camera/ movie_writer/` | 同样 Object 子类 + RID |

**我们的无窗口渲染**（patch 0006）：`display_server_headless.cpp:45 create_func` 里，若命令行显式给了
`--rendering-driver vulkan`，就建 `RenderingContextDriverVulkan` + `RenderingDevice::initialize(ctx,
INVALID_WINDOW_ID, true)` + `RendererCompositorRD::make_current()`。**不走 `VK_EXT_headless_surface`**
（NVIDIA 上建完 surface 查 capabilities 直接段错误 139）。不显式给 driver 时仍是老的 dummy renderer。

---

## 5. scene/ —— 场景层

- **`SceneTree : public MainLoop`**（`scene/main/scene_tree.h:92`）：主循环对象本身。
  `initialize()` `scene_tree.cpp:587`、`process(double)` `:689`（定时器 → `_process` 组 → `_physics_process` 组 →
  节点删除队列 → 音视频脉冲），`Main::start`（`main/main.cpp:4453`）里 `memnew(SceneTree)` 并 `set_main_loop()`。
- **`Node`**（`scene/main/node.h:54`）：树 + 生命周期通知（`NOTIFICATION_READY/PROCESS/…`）+ 组 + 信号。
  `_process` / `_physics_process` 由 SceneTree 按组驱动，**不是每个节点都轮询**。
- 资源系统 `scene/resources/`：`Resource`（`RefCounted`）→ `PackedScene` / `Texture2D` / `SpriteFrames` /
  `TileSet` / `AudioStreamWAV`…；`ResourceLoader` 按扩展名分派加载器（`res://` 走二进制资源，`.lua` 走 `LuaLanguage`）。
- 子系统：`scene/2d/`（含 `TileMapLayer`、`GPUParticles2D`——`use_fixed_seed` 这类确定性开关在
  `scene/2d/{cpu,gpu}_particles_2d.cpp` / `scene/3d/…` 里）、`scene/3d/`、`scene/gui/`、
  `scene/animation/`、`scene/audio/`、`scene/theme/`。
- 脚本桥：`Object::set_script()` → `Script`（`core/object/script_language.h`）→ `ScriptInstance`。
  我们的 `LuaScript` 决定基类：`--@base SceneTree` → `SceneTree`，否则 `Node`
  （`modules/luajit/lua_script.h`）；`--@tool` → `is_tool()`（编辑器 hint 下才可实例化）。

---

## 6. modules/ —— 模块与脚本语言

- 模块自述在 `modules/<name>/config.py`（`can_build()` / `configure()` / `get_doc_classes()`），
  编译时汇总成 `modules_enabled.gen.h` 的 `MODULE_*_ENABLED`；运行时由
  `modules/<name>/register_types.cpp` 的 `initialize_module()` 做 `ClassDB::register_class` /
  `ScriptServer::register_language`。共 66 个模块目录 / 60 个 `config.py`。
- **gdscript**（~52.6k 行，最大的模块）：`gdscript_tokenizer` → `gdscript_parser` →
  `gdscript_analyzer`（静态类型/警告）→ `gdscript_compiler` + `gdscript_byte_codegen`（字节码）→
  `gdscript_function.cpp`（VM 执行）+ `gdscript_cache`（跨进程缓存）。
- **luajit（我们写的，~2.8k 行）**：

| 文件 | 职责 |
|---|---|
| `lua_language.{h,cpp}` | `LuaLanguage : ScriptLanguage`，持全局 `lua_State *L`；`init()/finish()`；profiler 桩全是 no-op |
| `lua_script.{h,cpp}` | `LuaScript : Script`：源文本 + 函数表 + `--@tool` / `--@base` 两个魔法注释 |
| `lua_instance.cpp` | `LuaInstance : ScriptInstance`：`_init/_ready/_process/_notification` 都经 `call_lua(name,args,argc,ret,err)`（`:141`）转进 Lua |
| `lua_bridge.{h,cpp}` | `gs.*` 桥 + agent 通道（§3.5） |
| `SCsub` | 静态链 `/usr/local/lib/libluajit-5.1.a`，头 `CPPPATH=/usr/local/include/luajit-2.1` |

> **坑**：`modules/luajit` 不在 ctags 符号表里 → `lens locate/context` 查不到它，只能用
> `lens grep path=<…/modules/luajit>` 或 `peek` 读文本。

---

## 7. drivers/ 与 platform/

- `drivers/vulkan/`：`rendering_context_driver_vulkan.cpp`（实例/队列/表面）、
  `rendering_device_driver_vulkan.cpp`（RD 后端）。另有 `gl_context/`、`gles3/`、`egl/`、`metal/`、`d3d12/`；
  音频 `alsa/`、`pulseaudio/`；图像 `png/`；崩溃栈 `backtrace/`。
- `platform/linuxbsd/godot_linuxbsd.cpp:135 main()`：解析参数 → `Main::setup/setup2` → OS → `OS_LinuxBSD::run()`。
  **我们在 `main()` 开头插了 `lite_maybe_reexec_under_xvfb()`**（patch 0003：无 DISPLAY 且 op 需要像素
  就用 `xvfb-run -a` 自 re-exec，`ISO_XVFB_WRAPPED` 防环；实测与真 DISPLAY 逐像素相同）。
- `platform/linuxbsd/os_linuxbsd.cpp:979 OS_LinuxBSD::run()`：`main_loop->initialize()` → 事件+iteration 循环 →
  `finalize()`；`:1328 register_x11_driver()`、`:1332 register_wayland_driver()`。
- `platform/linuxbsd/x11/`：`display_server_x11.cpp` / `godot_x11.cpp`（窗口、输入、GL/Vulkan surface）。

---

## 8. 我们的分叉改动（`~/iso_gen/godot/patches/`）

| patch | 行数 | 做了什么 / 为什么 |
|---|---:|---|
| `0001-agent-flags.patch` | 162 | `--agent-probe` / `--agent-timeline` / `--agent-deterministic`（关 vsync、固定 max_fps） |
| `0002-movie-headless-guard.patch` | 31 | `--write-movie` + headless 会 signal 11 → 守卫 |
| `0003-auto-xvfb.patch` | 83 | 无 DISPLAY 且 op 需要像素 → 自动 `xvfb-run -a` re-exec |
| `0004-movie-missing-dir-guard.patch` | 17 | 输出目录不存在会 signal 11 → 守卫 |
| `0005-unknown-op-guard.patch` | 19 | 未知 `--agent-op` 静默假绿 → 报错 rc=17 |
| `0006-offscreen-vulkan-headless.patch` | ~9.4KB | headless 也能走 RenderingDevice/Vulkan（§4），供 `tests/offscreen.lua` |

另有 `main/main.cpp` 内的 agent 开关：`--agent-script`（C++ 解析词表 → `gs.agent_script()`）、
`--agent-state <path>`（每帧调 Lua 的 `_agent_state()` 写 JSONL）、`--agent-replay <trace>`（区间回放）、
`--agent-op`、`--agent-gate`（跑 `tests/gate.lua`，退出码即门禁退出码）。
细节与坑见 `design.md` §12.1 与 `GODOT_ARCH.md`。

**改 C 的固定流程**：改源码 → 增量编（~13s）→ 起实例跑真回合 → 门禁 → 重建 lens 索引（§11.3）。

```bash
cd ~/iso_gen/godot/godot-4.8-stable && \
~/iso_gen/godot/.venv-scons/bin/scons -j6 platform=linuxbsd target=editor \
  debug_symbols=no linker=mold accesskit=no \
  c_compiler_launcher=ccache cpp_compiler_launcher=ccache progress=no
```

---

## 9. 游戏项目这一侧怎么坐在引擎上

```
sim/game/       纯 Lua 确定性规则（配置/JSON/sha256/sim）→ sim/run.lua 出 trace.jsonl    ← L0，毫秒级
godot/main.lua  「无状态投影器」：只读 trace，按 tick 投影成真节点
                （TileMapLayer / AnimatedSprite2D / ColorRect / PointLight2D / GPUParticles2D(use_fixed_seed)
                  / AudioStreamPlayer / CanvasLayer+Label / Shader / Camera2D / AnimationPlayer）
                —— 不写玩法规则；dirty 判断 + gs.bulk.* 批量写
godot/ffi_native.lua   唯一的 ffi.cdef / ffi.load 点（res://../native → $GAME_NATIVE_LIB → ./native/）
native/*.c       纯计算下沉 C：pixdiff.c / slice.c / vidsprite.c（必须可回退、两路逐字节相同）
互动模式         ISO_LIVE=<dir>：引擎内嵌 LuaJIT require("sim") 跑同一份 sim/game/，
                外部进程追加 <dir>/cmd → 每帧写 state.json（与真人玩等价）
tests/           gate.lua(八层门禁) / all.lua(回归总入口) / lint / snapshot / selftest / caps / live /
                 play / movie / slice / asset / offscreen / portable
```

三条实测结论（详见 `AGENTS.md` §1–§4 与 `design.md` §12.1）：
- 瓶颈是「每次跨桥 + 每个 `Object::set`」（§3.2/§2.3），所以优化手段是 dirty 缓存 + `gs.bulk.*`。
- Lua 侧建表 / `table.new` **无收益**，别碰；把 sim 用 C 重写也**无收益**（2000 tick 合计 41ms）。
- 确定性：`sim/game/*.lua` 只用 `+ - * / sqrt`，禁 `math.random*` / 时间 / libm 富函数，`pairs` 要排序或 `ipairs`。

---

## 10. 确定性 & 验证链路

- 静态审查 `luajit tests/lint.lua`（毫秒级）；回归总入口 `luajit tests/all.lua [--fast]`。
- 八层门禁 `luajit tests/gate.lua --script "<词表>" --name demo2` → 一行 JSON
  `{ok, failed_gate, exit_code, run_id, …}`，退出码字典
  `10 sim / 11 replay / 12 align / 13 state / 14 frame / 15 motion / 16 log / 17 api / 18 visual / 124 timeout / 134 crash`。
- 性能量必须带 `--agent-deterministic`，夹具 `~/iso_gen/godot/perf/bench.sh`；产物别写 `/tmp`（用 `~/iso_gen/`）。

---

## 11. 查代码手册（lens，索引 `~/.local/share/lite/codesearch/godot-4.8-stable`）

### 11.1 四条命令怎么选

```lua
lens{action="search",  query="自然语言或符号", path=ROOT}          -- 语义+词法融合；中文也能用（实测命中过我们的补丁）
lens{action="symbol",  query="Class::method",  path=ROOT}          -- 精确符号，最快，带片段
lens{action="peek",    path=ROOT.."/某文件.cpp", line=445, lines=25} -- 读上下文（path 必须是文件）
lens{action="context", query="某个函数", path=ROOT, depth=2}        -- 调用链（callees/callers）
lens{action="grep",    pattern="正则", path=ROOT.."/servers/rendering"} -- 类 grep，但**必须限定子目录**
```

实测耗时：`symbol/peek/exact` 毫秒级；`grep` 限定 416 个文件 **105ms**，全仓 17.6k 文件 **4.1s**（差 40 倍）；
`search` 冷启动（每进程首次载 hnsw 343MB + ONNX）约 440ms，之后 **46ms**。冷启动**不优化**（已定）。

### 11.2 三条边界（踩过才知道）

1. **`dataflow` 只报赋值/定义点**：查 `create_thread` 回「13 occ / 4 funcs」，而实际有约 28 处
   （光 `rendering_server_default.cpp` 就 8 处 `if (create_thread)`）。要「谁用了」→ 用 `grep`。
2. **`grep` 一定给 `path=<子目录>`**，否则全仓 4 秒起。
3. **单行截断 200 字符**（输出尾部会标 `(long lines cut at 200 chars)`）：看长签名/长 `ERR_FAIL_COND_MSG`
   用 `peek` 或 `read` 原文。

### 11.3 索引会 stale（改过引擎源码后）

判据（一条命令）：

```bash
grep -c p_force_main_instance ~/.local/share/lite/codesearch/godot-4.8-stable/chunks_text.txt   # → 0 即 stale
```

重建：`LITE_ROOT=$HOME/.local/share/lite setsid nohup luajit ~/iso_gen/cs_rebuild.lua > ~/iso_gen/cs_rebuild.out 2>&1 &`
（6 个阶段，向量的阶段约 8 分钟，日志尾部 `ALL STAGES OK` 才算完）。
另：改过 `~/.local/share/lite/build/liblite_codesearch.so` 后，**长驻 lite 主进程仍映射旧 inode**——
判据 `grep -m1 liblite_codesearch /proc/<main pid>/maps | awk '{print $5}'` 与
`stat -c %i ~/.local/share/lite/build/liblite_codesearch.so` 一致才算生效，不一致就重启一次 lite。

---

## 12. 最短读代码路径

1. 启动：`platform/linuxbsd/godot_linuxbsd.cpp:135 main()` → `main/main.cpp:1035/3339/4453` → `os_linuxbsd.cpp:979 run()`。
2. 每帧：`main/main.cpp:5370 Main::iteration` → `scene/main/scene_tree.cpp:689 SceneTree::process`
   → `servers/rendering/rendering_server_default.cpp:445 draw` → `:76 _draw`。
3. 对象：`core/object/object.h:351 Object` / `:245 GDCLASS` / `:882 ObjectDB` → `object.cpp:198 Object::set`
   → `core/variant/variant.h:97 enum Type`。
4. 渲染：`rendering_server_default.h:47/80` → `rendering_device.cpp:8595 initialize` →
   `drivers/vulkan/rendering_device_driver_vulkan.cpp`。
5. 显示：`servers/display/display_server.cpp:67`（驱动表）/`:2194 can_create_rendering_device` →
   `display_server_headless.cpp:45 create_func`（我们的 offscreen Vulkan）。
6. 我们：`modules/luajit/lua_bridge.cpp`（`gs.*`）+ `lua_instance.cpp:141 call_lua`；
   游戏侧 `godot/main.lua` + `sim/game/`。
