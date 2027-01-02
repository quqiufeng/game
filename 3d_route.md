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

## 8 首轮实测记录（2027-01-02，shape 阶段跑通）

**结果**：`out/3d/knight_front_512.png`（turn360 第 6 帧裁到 512 白底）→ Hunyuan3D-2.1 shape →
`out/3d/knight_raw.glb`（428,652 面 / 7.7MB）→ Blender 减面 `out/3d/knight_dec.glb`（12,000 面 / 0.9MB）。
四视图 `out/3d/dec_sheet.png`：**四肢没有粘连、头盔/盔缨/靴子都成形，正面/侧面/背面都认得出是那个骑士**
（比预期好；盔缨偏大、还没上贴图）。

**跑法（可复现）**

```bash
# 权重 + 代码（都在 /data/models）
/data/venv/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('tencent/Hunyuan3D-2.1', local_dir='/data/models/hunyuan3d-2.1')"   # 14GB
curl -sL https://codeload.github.com/Tencent-Hunyuan/Hunyuan3D-2.1/tar.gz/refs/heads/main -o /data/models/hy3d_code.tar.gz   # 154MB
tar -xzf /data/models/hy3d_code.tar.gz -C /data/models && mv /data/models/Hunyuan3D-2.1-main /data/models/hunyuan3d-2.1-code
# 依赖装到独立目录（不动 /data/venv 核心版本）
/data/venv/bin/pip install --no-deps --target /data/models/hunyuan3d-2.1-code/pylibs \
    transformers==4.46.0 tokenizers==0.20.3 huggingface-hub==0.30.2 diffusers==0.30.0 \
    trimesh==4.4.7 pygltflib xatlas safetensors==0.4.4 pymeshlab==2023.12.post3
# shape（脚本 out/3d/hy3d_shape.py，自带 torch.set_default_dtype(torch.float16)）
cd /data/models/hunyuan3d-2.1-code/hy3dshape && PYTHONPATH=/data/models/hunyuan3d-2.1-code/pylibs \
    /data/venv/bin/python ~/Desktop/game/out/3d/hy3d_shape.py <输入png> <输出glb>
# Blender 减面 + 4 视图（out/3d/bl_dec.py）
~/iso_gen/blender/blender -b --factory-startup -noaudio --python-exit-code 1 -P out/3d/bl_dec.py -- <in.glb> <out.glb> <outdir>
```

**踩过的坑（都实测过）**

1. **OOM 杀进程**（23GB 内存，6 核）：`torch.load(ckpt, map_location='cpu')` 载入 7.4GB fp16 ckpt，
   但 `instantiate_from_config` 默认 fp32 建模型 → 14.8GB + 7.4GB = 22GB → OOM kill。
   **解**：脚本开头 `torch.set_default_dtype(torch.float16)`（模型实例化即 fp16，峰值 ~15GB）；load 33s，50 步采样 92s，总共 ~2min。
2. **`pymeshlab==2022.2.post3` 已从 PyPI 消失**（可用版本 2023.12+）→ 装 `2023.12.post3` 即可，postprocessors 用它没问题。
3. **`hy3dshape` 不在 sys.path**（只在 repo 的 `hy3dshape/` 子目录）→ 脚本里 `sys.path.insert(0, repo+'/hy3dshape')`；
   `hy3dshape` 的 `__init__` 会 import `pymeshlab`/`trimesh` → 都在 pylibs 里。
4. **Blender `-b` 下 EEVEE 极慢**（428k 面每张 ~50s，走软件 GL，还越跑越没动静）→
   改用 **`BLENDER_WORKBENCH`**（`scene.display.shading.light='STUDIO'`）减面后 4 视图共 10.6s。
5. Blender 5.3 **没有** `BLENDER_EEVEE_NEXT` 这个名字（就是 `BLENDER_EEVEE`）→ 写错报 `enum not found`。
6. `torchvision` 的 image 扩展告警（`undefined symbol: parseSchemaOrNameERKSsb`）可以忽略：rembg 走 PIL，不碰它。

**下一步**：paint 阶段（`hy3dpaint`，出 PBR 贴图）→ Blender 绑骨 + 走路循环 → 接 world3d。

## 9 paint 阶段跑通（2027-01-02）

**结果**：`out/3d/knight_dec.glb`（12k 面）→ `out/3d/knight_tex.obj` + `knight_tex.jpg`（2048²）
+ `knight_tex_metallic.jpg` + `knight_tex_roughness.jpg`。四视图 `out/3d/tex_sheet.png`：
颜色对上了（白甲 / 蓝盔缨 / 棕靴），但**串色明显**（蓝色溢到腿上、胸口白甲带蓝污），
纹理是碎块 UV 岛（xatlas 展开 + 6 视图烘焙的正常样子）。耗时分两段：
**模型加载 679s**（13s 读权重 + 666s 读 dino/初始化，显存 21GB 的 3080 一路在换页），
**实际烘焙只 61s**。

**跑法**

```bash
# 一次性准备
curl -sL -o hy3dpaint/ckpt/RealESRGAN_x4plus.pth \
     https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth
PYTHON=/data/venv/bin/python bash hy3dpaint/DifferentiableRenderer/compile_mesh_painter.sh   # 编 .so
/data/venv/bin/pip install --no-build-isolation --no-deps --target pylibs ./hy3dpaint/custom_rasterizer  # CUDAExtension，~90s
/data/venv/bin/pip install --no-deps --target pylibs realesrgan==0.3.0 basicsr==1.4.2 \
     pytorch-lightning==1.9.5 lightning-utilities==0.11.9 torchmetrics==1.4.3
# 跑（out/3d/hy3d_paint.py）
PYTHONPATH=/data/models/hunyuan3d-2.1-code/pylibs /data/venv/bin/python out/3d/hy3d_paint.py <mesh.glb> <png> <out.obj> 6 512
```

**坑**

1. `huggingface_hub.snapshot_download(repo_id='/data/models/...')` **不认本地路径**（`HFValidationError`）→
   脚本里把 `huggingface_hub.snapshot_download` 拦成「命中 `tencent/Hunyuan3D-2.1` 就返回本地目录」。
2. `basicsr==1.4.2` 还在 import `torchvision.transforms.functional_tensor`（torchvision 0.17 已删）→
   改 `pylibs/basicsr/data/degradations.py` 一行：`functional_tensor` → `functional`。
3. paint 需要 `pytorch_lightning`（unet/model.py 顶部 import）+ `custom_rasterizer_kernel` CUDA 扩展。
4. `save_glb=False` 走原生 OBJ 输出，**绕开 bpy 依赖**（require_bpy 只有 OBJ→GLB 才要）；
   `use_remesh=False` 跳过 pymeshlab 重网格（12k 面已经够用）。
5. `output_mesh_path` 给 `.obj`，贴图同目录同名 `.jpg/.mtl` 一起落盘。

## 10 绑骨 + 走路循环 + 进 world3d（2027-01-02）

**产物**：`out/3d/bl_rig.py`（一次跑完）→ `out/3d/knight_walk.glb`（5.7MB，14 骨 + `walk` 动作 1s/24fps）
→ 拷成 `godot/assets/knight3d/knight_walk.glb`（+ `--import` 生成 3 个 `.import` 与拆出的 jpg/png）。
预览 `out/3d/walk_sheet.png`（4 帧 3/4 侧视）：迈步、摆臂、重心起伏都成立，步幅收到 ±18°（先 26° 太大像跨栏）。

**踩过的坑**

1. **`parent_set(type='ARMATURE_AUTO')` 静默失败**：扫描网格走 bone heat 求解，
   只打印 `Warning: Bone Heat Weighting: failed to find solution for one or more bones`，op 照样返回 `FINISHED`，
   结果 `len(mesh.vertex_groups)==0` → 导出的 glb 里**动画在动、网格不动**（`maxdisp 1->7 = 0.0000`）。
   **判据**：`VGROUPS` 为 0 就是没蒙上；要量「帧间顶点最大位移 > 0」。
   **解**：`bl_rig.py` 里用**解析权重**（按网格实际 bbox 的 z 分段 smoothstep + |x|>0.125 判手臂），
   归一化后最小总权重 1.000、零权重顶点 0 个。可复现、不依赖求解器。
2. Blender 5.x **`Action` 没有 `.fcurves`**（slotted actions）→ 逐条设插值会 `AttributeError`；默认就是 BEZIER，别碰。
3. **glb 必须 `--import` 才能 `gs.load`**：未导入时 `gs.load("res://...glb")` 返回 nil（`No loader found for resource`），
   跑 `godot --headless --path godot --import` 一次即可。
4. **骨骼动画不能靠 delta 自动播**（同 tick 画面会漂）：`ap.play(anim)` + `ap.pause()`，
   之后每 tick `ap.seek(trav/(stride*2) % len, true)` 手工摆姿势 → `tests/world3d.lua` 的 `same_cam_identical` 回到 true。
5. world3d 里 GLB 模型的朝向：模型默认朝 **+Z**（Blender 前向 -Y，glTF yup 导出后变 +Z）→
   `rotation_degrees = (0, 90 - heading, 0)`（和 sprite 的 90°=+Z 约定对齐）；朝向改变后重新 seek 姿势。

**world3d.lua 新增**：`if s.glb then` 分支（`gs.load(s.glb)` → `instantiate()` → 找 `AnimationPlayer` →
`visible_h/2.0` 缩放）；patrol 挂载抽成 `attach_patrol(rec, s, px, pz, i)` 给 sprite 和模型共用；
tick 里 `if s.model then` 只写 `position`/`rotation_degrees` + seek，不走换贴图。
`world/stream3d_world.json` 加了第 5 只 `knight3d`（glb 版，其余 4 只仍是 sprite 帧动画）——
`luajit tests/world3d.lua` → `ok=true`（`chunks 25=25`，同相机逐字节相同），`tests/lint.lua` → `LINT PASS`。
截图 `out/3d/demo/a.png`：**3D 模型和 sprite 小兵同场**。

**两版对比（实话）**：在这个相机距离（小兵在屏上约 30px 高）下，**sprite 帧动画版反而更好看**——
3D 版是 12k 面 + 2048² 碎块 UV 贴图（paint 串色），而且不是公告板，从俯视角度看盔缨像一坨蓝。
3D 版的价值只在**能转任意角度 + 一套资产多视角复用**（不用出 4 向帧集）；近景截图 `out/3d/close2/a.png` 才显出造型。

## 11 压串色：多参考图是唯一有效的一刀（2027-01-02）

**试过全部四档**（同一 mesh `knight_dec.glb`）：

| 配置 | 结果 | 耗时 |
|---|---|---|
| 6 视图 / 512 / 1 张正面图 | 串色明显（蓝溢到腿） | load 33s + 61.3s |
| 8 视图 / 512 | **md5 与 6 视图完全相同**（view selection 权重挑出同一批 6 个视角） | 33s + 63.8s |
| 6 视图 / 768 | `RuntimeError: NVML_SUCCESS == ... nvmlInit_v2_() INTERNAL ASSERT FAILED at CUDACachingAllocator.cpp:983`（21GB 显存装不下，崩在 unet 上采样） | 崩 |
| 10 视图 / 768 | 同上 NVML assert | 崩 |
| **6 视图 / 512 / 4 张参考图**（turn360 的 0°/90°/180°/270°） | **串色基本消失**：白甲干净、蓝只在盔缨/关节、棕靴分明 | 37s + 61.9s |

**结论**：分辨率往上堆（768）在这张 21GB 卡上装不下，视图数往上堆（10）也一样；
**唯一便宜的收益是把多视角参考图塞进 `image_path`（list）**——`pipeline` 本来就在吃 list，
`image_style` 每张都会喂给 multiview diffusion 当条件；价格不变（62s）。

**顺带修的坑**

- **上游 bug**：`textureGenPipeline.py` 的 `if not isinstance(image_prompt, List): ... else: image_prompt = image_path`
  —— 传 list 时 `image_prompt` 从未赋值 → `UnboundLocalError: cannot access local variable 'image_prompt'`。
  已在 `/data/models/hunyuan3d-2.1-code/hy3dpaint/textureGenPipeline.py` 改成 `image_prompt = list(image_path)`。
- 参考图**别先转 RGB**（原 `hy3d_paint.py` 里我 `convert('RGB')` 会丢掉 alpha 让白底变黑）→
  直接传原 RGBA，pipeline 自己 `paste(mask=alpha)` 到白底。实测 `knt360_*.png` 是 240×400 RGBA。

**产物 / 落库**
- `out/3d/knight_tex_m4.obj`（+ `_m4.jpg` 2048² / metallic / roughness），`out/3d/tex_sheet_m4.png`（四视图）
- 重绑骨：`out/3d/knight_walk_m4.glb`（7.1MB）→ 覆盖 `godot/assets/knight3d/knight_walk.glb`
  → `godot --headless --path godot --import`（会顺带拆出新贴图 `knight_walk_knight_tex_m4.jpg`；
  旧的一份 `knight_tex*.jpg/png` 记得删，不然 `.import` 和资源都留着）
- `luajit tests/world3d.lua` → `ok=true`（`sha_a1=81289a7b…` 与上版不同，因为贴图换了）
- 截图 `out/3d/demo2/a.png`

## 12 toon / cel 着色器 + 描边（§4.5 那一条，2027-01-02）

`godot/world3d.lua` 里新增两段 `Shader`（`gs.new("Shader")` → `code = 字符串`，同 `main.lua` 的 FLASH_SHADER 写法）：

- `TOON_SHADER`：`shader_type spatial; render_mode unshaded, cull_back;`
  自己在 `fragment()` 里算 **banded lambert**（`ndl>0.55 → 1.0`、`>0.05 → 0.68`、否则 `0.48`）+ rim（`pow(1-dot(n,v),3)`），
  不写 `light()` 回调 → 不依赖引擎光照状态，结果只由 `sun_dir` 常量决定。
- `OUTLINE_SHADER`：`render_mode unshaded, cull_front;` + `VERTEX += NORMAL * width`（width=0.022 模型空间单位），
  作为 `next_pass` 挂在 toon 材质上。
- `sun_dir` **从相机参数算**（`cs.sun_pitch/sun_yaw`）：朝光源 = `(cos p·sin y, −sin p, cos p·cos y)`；
  不是从 `DirectionalLight3D` 读 → 与光节点解耦、仍是常量。
- `apply_toon(inst, sun, opts)`：递归找 `MeshInstance3D`（glb 网格挂在 `<Name>/Rig/knight` 下，`__class` 判类型），
  对每个 surface 拿 `mesh.surface_get_material(j)`（实测 glb 导入后是 `StandardMaterial3D`，`albedo_texture` = 2048 贴图）
  建 `ShaderMaterial` 塞 `albedo_texture` + `sun_dir`，`mi.set_surface_override_material(j, mat)`。
- world.json 里 `"toon": false` 可关（回退默认 PBR 材质，兼容/对照用）。

**实测**（`out/3d/cmp_toon.png` 左=关 右=开，同一相机）：
toon 版**白甲更亮更干净、蓝缨饱和、轮廓一圈深色描边**；关掉那版被引擎 PBR 光压成灰蓝（太阳方向与材质法线不合）。
近景 `out/3d/toon/close.png` 也是偏亮白（不是过曝，`amb*0.55 + sun*lit` 上限 ≈ 0.55+1.0）。

**纪律**：`luajit tests/world3d.lua` → `ok=true`（`same_cam_identical=true`，`sha_a1=3c60b262…` 换色后新值），
`luajit tests/lint.lua` → `LINT PASS`。着色器里**无 TIME、无噪声、无随机**，所以同 tick 逐字节相同。

**还剩的差距**（没做）：`Sprite3D` 那 4 只仍是公告板帧动画（sprite 与模型混用是过渡态）；
描边在 30px 小尺寸下糊成一条暗边（宽度要按屏上尺寸调，现在写死 0.022）。

## 13 全 glb 化 + 描边宽度（2027-01-02）

**全 5 只换成 glb**（`out/3d/world_glb_all.json`，把 sprite 的 `pattern/count/turn_*/front_*/back_*` 删掉、
加 `glb`+`anim`+`face_deg`）→ 截图 `out/3d/allglb/a.png`：
**5 只骑士都能走能转，但在这个俯视距离（屏上约 30px 高）下不如帧动画好读**——
3D 版的盔缨从上方看是一坨蓝、侧身时轮廓分不清前后；sprite 版是画好的侧视帧，一眼认得出朝向。
**结论：`world/stream3d_world.json` 保持混用（4 sprite + 1 glb）**，别急着全切。

**描边宽度三档对比**（`out/3d/cmp_outline.png`：0.022 / 0.010 / 0.006，同一相机）：
这个尺寸下三档几乎看不出差别（都只有 1~2 px），0.022 只在近景（`toon/close.png`）显出来。
→ **默认保持 0.022**，per-sprite 可用 `"outline": 0.01` 覆盖（`apply_toon` 里读 `opts.outline`）。

**这一步留下的唯一真实缺口**：3D 路线的画质天花板是 **paint 阶段的贴图**（碎块 UV 岛 + 512 分辨率上限；
768 显存在 21GB 卡上装不下，见 §11），不是着色器也不是骨骼。
若要让 3D 版在游戏距离上超过 sprite，要么换更大显存跑 768 贴图，要么走 `design.md` §12.15 路线⑤
（低模 + 正交相机 + 赛璐珞 → 渲多向帧图，回到帧动画但美术可控）。

## 14 第二个角色：维京战士（2027-01-02，全链复跑）

**需求**：再来一个小兵（维京战士），走路 + 旋转都要有，能在游戏世界里到处走。

**一条链走完（约 12 分钟，含 2 次出图 API）**

| 步 | 命令/产物 | 说明 |
|---|---|---|
| 参考立绘 | `viking_walk_big_512.gif` 抽帧 → `out/3d/vk/ref0.png`（仓库根 16 个 gif 里就有现成维京） | 库里的参照语料（纯白底 512） |
| 正面图 | `luajit tools/apimart.lua image --prompt "<正面站立，白底>" --ref out/3d/vk/ref0.png --out $PWD/out/3d/vk/nano` → `vkfront_view.png` | 0.12 credits；**必须是正面站直**（3D 建模要正视图，走路帧不行） |
| 360° 转身 | `luajit tools/turn360.lua out/3d/vk/vkfront_view.png --name viking --out out/3d/vk/t360` | 0.70 credits；顺便得 24 帧转身图（也是 paint 的 4 张参考图来源） |
| shape | `hy3d_shape.py vkfront_view.png viking_raw.glb`（546k 面 / 9.8MB，92s） | 同骑士 |
| 减面 | `bl_dec.py` → `viking_dec.glb` 12k 面 | 四视图 `out/3d/vk/dec_sheet.png`：**维京脸/胡子/角盔/毛边靴都成形** |
| paint | `hy3d_paint.py viking_dec.glb "p000,p009,p015,p018" viking_tex.obj 6 512` | 4 张 turn360 帧当参考；四视图 `out/3d/vk/tex_sheet.png`：金发黄胡子、棕皮甲、白毛边、银角盔——**几乎不串色** |
| 绑骨 | `bl_rig2.py`（见下）→ `viking_walk.glb` | 14 骨 + walk 1s；四帧 `out/3d/vk/walk_sheet.png` 步态成立 |
| 入库 | `cp → godot/assets/viking3d/viking_walk.glb` + `godot --headless --path godot --import` | 拆出 `viking_walk_viking_tex.jpg` + 粗糙度图 |
| 进世界 | `world/stream3d_world.json` 加 `viking3d`（`patrol.area` 全图游走） | 截图 `out/3d/vk/world/vk4.png`、`seq3.png`、`far4.png` |

**踩到的两个新坑（都是「换个角色就会撞」的）**

1. **`bl_rig.py` 的权重阈值是骑士的体型**（`|x|∈[0.125,0.185]` 判手臂，腿骨 x=0.115）。
   维京的 |x| 到 **0.53**（壮、手臂贴着身）→ 直接沿用会把手臂算成躯干。
   **解**：`out/3d/bl_rig2.py` 把 8 个体型常量变成 argv（`AX AR ARML ARMH ZARML ZARMH ZSHL ZSHH`）；
   维京传 `0.21 0.30 0.27 0.38 -0.42 -0.30 0.52 0.62`（用 `bkinspect3.py` 量每段 z 的 x 区间定的：
   z -1..-0.8 腿 x±0.28、躯干 |x|≤0.33、手臂 |x| 0.27..0.54）。
   判据仍是 `WEIGHT_TOTAL min 1.000 max 1.000 zero_verts 0`。**换角色先跑 `bkinspect3.py` 量一遍再填参数**。
2. **`patrol.radius` 是绕出生点的环**（`make_patrol` 用半径 `radius*(0.45..1)` 撒点）→ 只能在小圈里转，
   不叫「到处走」。**新增 `patrol.area=[x0,z0,x1,z1]`（世界坐标矩形）**：路点在整个矩形里均匀撒（`make_patrol` 第 6 参 `area`），
   `attach_patrol` 见 `area` 就传它。维京用 `area:[150,150,1130,1130]`（覆盖 5×5 chunk 的整张图）+ `points:8`；
   截图 `out/3d/vk/world/far4.png`（4 个时刻，维京横穿地图）、`seq3.png`（近景 4 帧位移）。
   **旋转**是 3D 模型白送的：`rotation_y = 90 - heading`，任意角度都行（不用 8 方向 sprite 那套）。

**判据**：`luajit tests/world3d.lua` → `ok=true`（`same_cam_identical=true`，sha `de680ca7…`）；
`luajit tests/lint.lua` → `LINT PASS`；`luajit tests/all.lua` → 10 阶段全 ok。
**角色对照**：骑士 = 4 只 sprite + 1 只 glb（混用），维京 = 1 只 glb（全图游走）——
`world/stream3d_world.json` 现在 6 只：4 sprite + `knight3d` + `viking3d`。
