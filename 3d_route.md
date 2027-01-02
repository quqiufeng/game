# 3D 角色方案（「最佳效果」路线）

> 目标：让 `godot/world3d.lua` 里的小兵在 3D 地图上**自然、流畅地走来走去并能任意转向**。
> 现状是 2D 帧动画 sprite（`Sprite3D` 公告板），每加一个朝向就要 AI 重出 16 帧。
> 本文记录 2027-01-02 定下的方案、依据（本机实测 + Google AI/Gemini 咨询）与落地步骤。
> 相关：`design.md` §12.31（3D 世界/巡逻）、§12.15（素材链）、§9（素材创作流程）。

## 0 一句话结论

| 路线 | 内容 | 效果上限 | 成本 | 定位 |
|---|---|---|---|---|
| **A（主线）** | 本地 image→3D（Hunyuan3D-2.1）→ Blender 修模/绑骨/走路循环 → Godot 3D + toon 着色器 | **最高**（真旋转、真阴影、光照统一，任意动作任角度） | 高（装 Blender、下 15GB 权重、人工修模/绑骨） | 长期主线 |
| **B（保底）** | 继续 2D 帧动画，补齐 8 方向 sprite（只差右前/右后 2 套，左前/左后 `flip_h` 复用） | 中（保住手绘笔触，但俯角下有「贴纸漂浮」） | 低（2 次出图 ≈ 2 分钟） | Demo 保底，随时切回 |

**Gemini 的建议与本机事实一致**：demo 阶段 ROI 最高是 B；「最佳效果」是 A 的 **3D 低模 + toon/cel 着色器**。
方案 = **以 A 为主线做一次冒烟验证，B 同时可用作退路**。

## 1 为什么不能「nano 出图 → 一键 3D」

- **Blender 自己不具备 image→3D**：它是建模/DCC 软件，只能当参考图人工（或脚本）建低模。
- **本地开源 image→3D 能生成静态网格，但没有任何管线能一键出「带骨骼 + 走路动画的 glb」**：
  自动绑骨（UniRig / RigAnything / SkinTokens 路线）只是半自动起手式，
  短四肢 chibi、盾牌披风仍要进 Blender 查穿模、修权重、做循环。
- **chibi 骑士的已知雷区**（大头盔 + 短四肢 + 粗描边）：
  - 手臂/腿间距小 → 生成网格容易把胳膊**焊在躯干上**，刷权重极痛
  - 2D 粗描边会被当成几何凹槽或烘进贴图 → 转视角出现断线/脏边
  - 背面是「脑补」的，多半要手修

## 2 候选模型对比（2025–2026，本地可跑）

| 模型 | HF 权重 | 显存 | 特点 | 判断 |
|---|---|---|---|---|
| **Hunyuan3D-2.1** | `tencent/Hunyuan3D-2.1` ≈14.9GB（dit-v2-1 7.4GB + paintpbr-v2-1 2.7GB + vae 0.66GB） | 分阶段跑，20GB 够 | 双阶段（shape + PBR texture），几何/材质上限最高；`license:other` | **主线选它** |
| Hunyuan3D-2.0 | `tencent/Hunyuan3D-2` | 更省 | RGB 纹理，生态成熟；纹理一致性略逊 | 备选 |
| TRELLIS | — | 可跑 | 结构化 3D 表征，速度/细节均衡；导出游戏资产仍需减面重拓扑 | 看形状参考 |
| TripoSR / SF3D | ~1.5GB / ~6GB | 很小 | 前馈式秒出；**几何糊、遮挡面乱脑补** | **最不适合绑骨，不选** |

> 别选 TripoSR/SF3D 走主线：快是快，但出来的 chibi 胳膊腿粘连、背面崩，返工比补 sprite 还贵。

## 3 本机环境（2027-01-02 实测）

| 项 | 值 | 怎么验的 |
|---|---|---|
| GPU | RTX 3080，19.6GB 总 / 19.0GB 空闲 | `/data/venv/bin/python -c "import torch;f,t=torch.cuda.mem_get_info();print(f/2**30,t/2**30)"` |
| CUDA python | **`/data/venv/bin/python`**（torch 2.6.0+cu126，`cuda.is_available()=True`） | 同上 |
| 系统 `python3` / `/data/venv-aux` | **CPU-only**（torch 2.12.0+cpu）→ 别用它们判断 GPU | `python3 -c "import torch;print(torch.cuda.is_available())"` → `False` |
| `nvidia-smi` | 报 `Failed to initialize NVML: Driver/library version mismatch`（NVML 595.112 vs 内核 595.112.07），**但 CUDA 照常工作**，torch 只打一条 `UserWarning: Can't initialize NVML` | 直接跑上面那行验证 |
| 已装（/data/venv） | diffusers 0.38、transformers 5.19、huggingface_hub 2.2、rembg 2.0.100、scipy | `/data/venv/bin/pip list` |
| 未装 | trimesh / open3d / pymeshlab / pytorch3d / bpy；**Blender 未装** | `which blender` 空 |
| 网络 | huggingface.co 可达（HTTP 200）、pypi 可达、download.blender.org 可达（release 到 5.3） | `curl -sI` |
| 磁盘 | 531GB 空闲 | `df -h /home` |

## 4 落地步骤（主线 A）

### 4.1 装 Blender（官方 tar.xz，不碰系统 python）

```bash
mkdir -p ~/iso_gen/blender && cd ~/iso_gen/blender
curl -LO https://download.blender.org/release/Blender5.3/blender-5.3.0-linux-x64.tar.xz   # 版本按实际目录改
tar -xf blender-5.3.0-linux-x64.tar.xz --strip-components=1
~/iso_gen/blender/blender --version
# 批处理入口（无界面）：~/iso_gen/blender/blender -b -P script.py
```

**不需要改 Blender 源码**（和 Godot fork 是两回事）：它官方就给完整 Python API
（`bpy` / `bpy.ops` / `bmesh` / `mathutils`）与无界面批处理。标准调用形态：

```bash
~/iso_gen/blender/blender -b --factory-startup -noaudio --python-exit-code 1 \
    -P tools/bl_xxx.py -- spec.json
```

- `-b`（background）不启 GUI，脚本跑完就退（启动 1~2s，不用常驻服务）
- `--factory-startup` 不加载用户偏好/插件（GPU 设备要脚本里显式启用）
- **`--python-exit-code 1` 必给**：Blender 默认脚本异常也返回 0 → 假绿
- `--` 之后的才是脚本参数（`sys.argv`）

**接入做成包装层，不改源码**（按 `AGENTS.md`「一条命令 → 一行 JSON + 固定退出码」）：
`tools/blender.lua`（或 `helper/`）读 spec.json → 拼 argv → 收 stdout →
打一行 `BLENDER {"ok":true,…}`，退出码 0/1/2（没装 blender 报明确失败）。
确定性来自**场景全由脚本 + JSON 建**（仓库不放 `.blend` 二进制）+ **固定版本** + `--factory-startup`。

注意：Blender 自带 Python **不是** `/data/venv`，pip 要装它自己的解释器
（`blender --command python -m pip install …`）；`-b` 下 Cycles CPU 稳，Eevee 要 GPU 上下文。
真的需要改源码只有三种情况（本项目都不沾）：加 Blender 没有的功能、改它的内嵌 C 库、
把它当库链进别的程序。

### 4.2 准备输入图（nano 的正面全身立绘）

- 从现有 `out/asset_kntest/nano/kn_test_20261231_221049_1.png`（4×4 表）切一张**纯正面全身**，
  或重出一张单图：`luajit tests/asset.lua gen --name knight_front ... --res 1K`
- 要求：**白底或透明、角色全身、居中、512×512**（image→3D 的输入规范，别喂 4×4 表）

### 4.3 本地生成 3D（Hunyuan3D-2.1，`/data/venv`）

```bash
# 权重（≈15GB，首次下；HF 可达）
/data/venv/bin/python - <<'PY'
from huggingface_hub import snapshot_download
snapshot_download("tencent/Hunyuan3D-2.1", local_dir="/data/models/hunyuan3d-2.1")
PY
# 依赖（按官方 repo 装；建议单独 venv 或 pip --user，别污染 /data/venv 的核心版本）
#  shape 阶段 → 出白模 glb；paint 阶段 → 出 PBR 贴图 glb（分阶段跑，20GB 显存更稳）
```

- 输出：`out/3d/knight/raw.glb`（+ 预览图）
- **判断点（关键）**：看一眼网格
  - 胳膊/腿是否粘连、头盔轮廓是否可辨、背面是否崩坏
  - 若粘连严重/修模 > 半天 → **立刻切回路线 B**（不硬啃）

### 4.4 Blender 修模 + 绑骨 + 走路循环

1. 导入 `raw.glb` → 减面（Decimate / QuadriFlow 重拓扑到 ~3–6k 面）
2. 绑 8 根骨：root / hips / spine / head / upper·lower arm ×2 / leg ×2（chibi 短四肢可省关节）
3. 做走路循环：照 `godot/assets/knight_walk16` 的步态节奏（16 帧 = 2 个完整步态，见 §12.31.4）
4. 导出：`knight.glb`（带骨骼动画 `walk`、`idle`；Godot 4 直接拖入即用）

### 4.5 接进 Godot 4

- `godot/world3d.lua`：`Sprite3D` 换成 `Node3D` + `MeshInstance3D` + toon/cel 着色器 + 描边
- 小兵朝向改成 `look_at` 或 `rotation.y = heading`（现在是公告板 + 帧集，见 §12.31.4 的 `pick_walk_set`）
- 好处：**任意朝向免费**，8/16 方向 sprite 素材链可以不再扩
- 判据：`luajit tests/world3d.lua` 仍 `ok=true`；视觉用 `import -window <wid>` 截图对比

## 5 保底路线 B（8 方向 sprite，约 2 分钟）

已有 3 套 16 帧 96×160 走路素材（`godot/assets/`）：

| 方向 | 素材 | 来源 |
|---|---|---|
| 侧面 +X | `knight_walk16/knight_%d.png` | 原有 |
| 侧面 -X | 同上 + `flip_h` | 镜像复用 |
| 正面 +Z | `knight_walk_front16/kntfr_%d.png` | 已有（`out/mvfront`） |
| 背面 -Z | `knight_walk_back16/kntbk_%d.png` | 2027-01-02 出（`out/mvback`，57s） |

**还差 2 套斜角**（右前、右后；左前/左后 `flip_h` 复用 → 8 方向）：

```bash
# 复制 out/mv_prompt_front.txt / mv_prompt_back.txt 改视角描述，然后：
luajit tests/asset.lua gen --name kntfr2 --prompt "$(cat out/mv_prompt_frontright.txt)" \
    --ref out/asset_kntest/nano/kn_test_20261231_221049_1.png --res 1K --out $PWD/out/mvfr --cell 96x160
luajit tests/asset.lua install out/mvfr --dest godot/assets/knight_walk_frontright16
```

`world3d.lua` 的 `pick_walk_set(s, heading, f)` 现在按 heading 量化到最近 90°；
加斜角后改成 8 档（每 45°）即可。

## 6 决策记录（别再走回头路）

- **不做**：fork/改 Blender 源码换 agent 支持 —— 它已有 Python API + `-b -P` 批处理，
  改源码毫无必要；适配写在包装层（spec.json → argv → 一行 JSON + 退出码）。
- **不做**：把 4×4 帧表直接喂 image→3D（输入规范要单张全身立绘）。
- **不做**：只靠 TripoSR/SF3D 出网格就上线（拓扑糊、chibi 粘连，绑骨成本 > 收益）。
- **不做**：为「能转向」先啃完整 3D 管线再验证 —— 先做一次冒烟（4.3 的判断点），不行就 8 方向 sprite。
- **保留**：2D 多方向 sprite 这条链（`tests/asset.lua` + `pick_walk_set`）不退场，
  路线 A 走通后也只是「换掉精灵渲染」而不是删掉素材链。
- **风格预期**：走 A 后画面从「手绘立绘」变成「3D 卡通」，要调色阶/描边（toon 着色器 + outline 通道）；
  若要保住现有手绘笔触，走 `design.md` §12.15 路线⑤：Blender 低模 + 正交相机 + 赛璐珞着色器 → 渲染多向帧图。

## 7 参考

- `design.md` §12.31（3D 世界与巡逻）、§12.31.3（转身帧 vs 走路帧）、§12.15（素材链路线①~⑤）
- `godot/world3d.lua`（`pick_walk_set` / `apply_sprite_tick` / `make_patrol`）
- `tests/asset.lua`（出图 → 切片 → 门禁 → 入库一条命令）
- 咨询来源：Google AI（Gemini，2027-01-02）；HF `tencent/Hunyuan3D-2.1` 权重清单（实测 API 返回 14.9GB）
