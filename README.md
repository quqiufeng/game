# game

AI agent 友好的游戏开发 / 测试 / UI 测试流程 —— 设计文档 + 动画素材参考。

## 内容

| 文件 | 说明 |
|---|---|
| [`design.md`](design.md) | **主文档**：LuaJIT FFI + Lua 逻辑层，Godot 4.8 官方二进制做渲染/输入/出帧；四条选型路线、会话契约、七层门禁、崩溃隔离、里程碑 M0–M6、素材生成链路 |
| `*.gif` | 动画素材生成链路的**实测产物**（16 帧 / 512×512，4×4 接触表）：knight（骑士）、viking（维京）、diffwalk（动作幅度） |
| `gd_a.png` / `gd_mov5.png` | Godot 4.8 探针截图（headless 断言 + 输入注入 + 视口截图 实测） |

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
