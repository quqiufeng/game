# GODOT_ARCH.md — 引擎速查（结合 `lens` 命令）

**这份文档回答「想问引擎的某件事 → 该敲哪条命令」**，不是引擎教材。
源码在 `~/iso_gen/godot/godot-4.8-stable`（我们的分叉），已经建过 lens 索引；
性能相关的结论与约束看 `AGENTS.md`，数据看 `design.md` §12.1。

---

## 0 索引在哪、怎么带参数（**必须带仓库根路径**）

```
索引目录：~/.local/share/lite/codesearch/godot-4.8-stable
      （chunks_text / chunks_meta / word_freq / call_graph.bin / dataflow.bin
        + code_local_godot-4.8-stable.jina.{idx,bin,bin.hnsw} 向量索引）
项目名由目录名推出 = godot-4.8-stable
```

```lua
-- 全部 action 都要带 path=<仓库根>（不要带子目录！）
lens{ action="locate", path=HOME.."/iso_gen/godot/godot-4.8-stable", query="SceneTree process 场景树主循环" }
```

**坑（实测踩过）**：

| 现象 | 原因 | 解法 |
|---|---|---|
| `no index at .../codesearch/luajit` | `path` 给了 `.../godot-4.8-stable/modules/luajit`，lens 按目录名当 project 去找 | `path` 一律给仓库根；要过滤子目录用 `action=grep path=<子目录>` |
| `action=peek` 报 `Is a directory` | peek 的 `path` 要**文件**（配合 `line=`） | `path=<某个 .cpp>` + `line=147` |
| `action=context` 报 `symbol not found: call_lua / LuaInstance::call_lua` | **`modules/luajit` 不在 ctags 符号表里**（索引是在写这个模块之前/之外建的） | 我们自己的模块用 `action=grep` / `action=peek`（走文本，不走符号表） |

---

## 1 「我要问什么」→ 命令

| 你的问题 | 用哪个 action | 例 |
|---|---|---|
| 某个概念/机制**在哪个文件**（记不住符号名） | `locate`（语义+词频+向量） | `query="消息队列 flush 帧末派发"` |
| 某个符号的定义在哪里 | `locate` + `type="symbol"` | `query="Object::set"` |
| 在某个目录里**正则找**（改名、找调用点、找我们的补丁） | `grep`（最快，1~2s 扫完分叉全仓 17k 文件） | `pattern="agent_timeline\|agent_probe"` |
| 读某个函数上下文（带行号、带「下一行」提示） | `peek` | `path=<file> line=147 lines=14` |
| 沿着某符号看调用链（上下 depth 层） | `context` | `query="Object::set" depth=2`（**只对 ctags 索引过的符号有效**） |
| 要带源码全文（一次给一段） | `peek` 或 `grep max_chars=…` | 见 §4 现成配方 |

**优先级建议**：`grep`（找已知名字/我们自己的补丁）→ `locate`（不知道名字的语义找）→
`peek`（读全文）→ `context`（看调用链，仅上游核心符号可靠）。
一次 `grep` 带正则比逐文件 `read` 便宜得多；输出被截断就调高 `max_chars` / `max_results`。

---

## 2 我们改在哪（分叉清单，先看这些，别重复改）

| 位置 | 是什么 | 已验证的入口 |
|---|---|---|
| `main/main.cpp` | 三个 `--agent-*` 开关 | `static String agent_probe_out;` / `agent_timeline_out;` / `static bool agent_deterministic`（~282–287 行） |
| `modules/luajit/lua_language.cpp` | `LuaLanguage : ScriptLanguage`，`get_extension()="lua"` | `register_types.cpp` 注册 |
| `modules/luajit/lua_script.cpp` | `LuaScript : Script`（`.lua` 资源） | 挂 `.tscn` 的 `script=` |
| `modules/luajit/lua_instance.cpp` | `LuaInstance : ScriptInstance`，虚函数转发 `_ready/_process`… | `ERR_PRINT("lua: …")` 在 147 行 |
| `modules/luajit/lua_format.cpp` | `ResourceFormatLoader`（`main.lua` / `player_dot.lua` 走它） | |
| `modules/luajit/lua_bridge.cpp` | **全部 bridge**：`gs` 表 + 对象 userdata + 批量通道 | 见下表 |
| `modules/luajit/SCsub`、`config.py` | 构建（`libluajit-5.1.a` 绝对路径要用 `File(...)`） | |

`lua_bridge.cpp` 里的函数（`grep` 一次拿全）：

| 名字 | 作用 |
|---|---|
| `gs_new` / `gs_call` / `gs_set` / `gs_get` / `gs_static` / `gs_singleton` / `gs_load` | `gs.*` 基础 |
| `gs_vector2/color/vector3/vector2i/rect2i/nodepath` | 值类型（`__t` 标记表） |
| `gs_packed` / `gs_const` / `gs_bytes_from_string` | PackedArray / 枚举常量 / 原始字节 |
| **`gs_bulk_set_vec2` / `gs_bulk_set_num` / `gs_bulk_set_shader`** | **批量通道（性能主力，`gs.bulk.*`）** |
| `gs_json_parse` / `gs_json_stringify` | JSON（`FastJsonParser` 直通） |
| `cached_sn` / `push_cached_method` / `push_method_closure` / `register_lib` | StringName 缓存、方法闭包、注册 |

---

## 3 引擎骨架（只记「谁调谁」，够定位就行）

```
main/main.cpp  Main::setup / setup2 / start(主循环)
   └─ SceneTree::process(delta)          scene/main/scene_tree.cpp:689   ← 每帧：Lua _process 在这里被调
        ├─ 节点 _process / _physics_process / 物理 tick
        └─ CallQueue::flush()             core/object/message_queue.cpp:224  ← 帧末派发（queue_free/信号在这落地）
   └─ RenderingServerDefault::draw()     servers/rendering/rendering_server_default.cpp:445   ← 命令 flush（我们量的 draw 段）
```

属性写入这条路（**性能的核心**）：

```
Lua  obj.position = v          (lua_bridge.cpp: obj_newindex)
  └─ cached_sn(L,2) → StringName*
  └─ Object::set(name, value)   core/object/object.cpp:198
       └─ 原生属性 → 虚函数 _set() / ClassDB::set_property(class_db.cpp:1435)
```
**这就是 `AGENTS.md` §1「瓶颈是每次跨桥 + 每个 `Object::set`」的代码出处**；
要根治就得减少调用次数（`gs.bulk.*` 就是这么来的），不是优化单次调用。

其余常用锚点（都能 `locate` 到）：

| 想看 | 搜索词 |
|---|---|
| 脚本语言注册 / 脚本实例接口 | `ScriptLanguage` `ScriptInstance` `ScriptServer`（`core/object/script_instance.h:38`） |
| 节点生命周期 | `Node::_notification` `NOTIFICATION_READY/PROCESS` |
| 渲染命令 | `RenderingServer` `canvas_item_*`（`servers/rendering/`） |
| 资源加载 | `ResourceLoader` `ResourceFormatLoader` |
| 输入 | `Input::parse_input_event`（`core/input/input.cpp`） |
| 场景树 | `SceneTree::process` `process_timers` `process_tweens` |

---

## 4 现成配方（复制就能跑，均实测过）

```lua
-- ① 我们的补丁在哪（最快：文本 grep，1~2 秒扫全仓 17k 文件）
lens{ action="grep", path="<root>", pattern="agent_timeline|agent_probe|agent_deterministic", max_chars=2000 }

-- ② 我们的模块里找函数（modules/luajit 不在 ctags 索引里 → 用 grep）
lens{ action="grep", path="<root>/modules/luajit", pattern="push_cached_method|cached_sn|gs_bulk_set_vec2" }

-- ③ 读一段带行号的源码（peek 的 path 要文件）
lens{ action="peek", path="<root>/modules/luajit/lua_instance.cpp", line=147, lines=14 }

-- ④ 语义找：不知道名字是什么
lens{ action="locate", path="<root>", query="属性设置 set_object_and_property" }

-- ⑤ 上游核心符号的调用链
lens{ action="context", path="<root>", query="Object::set", depth=2 }
```

`<root>` = `~/iso_gen/godot/godot-4.8-stable`。

---

## 5 什么时候不该用 lens

- **就一个已知文件名的一两行** → 直接 `bash grep -n` 更快（不用进向量检索）。
- **要看「我们项目」的代码**（`godot/main.lua`、`sim/`、`tests/`）→ 直接用编辑器的 `read` / `grep`，
  这里的索引是**引擎源码**的，跟本项目无关。
- **索引是快照**：改过 `modules/luajit/*.cpp` 后，`locate` 的行号可能过期（文件重排过）。
  以 `grep`/`peek` 读到的当前文件为准；`context` 的 call_graph 更旧（不含我们的补丁）。
