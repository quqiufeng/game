#!/usr/bin/env python3
"""depth_infer.py —— 单图深度估计（Depth Anything V2 Small），给路线① 2.5D 视差用。

只在「模型推理」这一层用 Python（torch/transformers 跑神经网络，C 里没法跑）；
像素统计/位移/门禁那些热计算仍走 native/*.c + LuaJIT FFI。

用法（由 tools/depthmap.lua 调，别直接用）：
  /data/venv/bin/python tools/depth_infer.py <in.png|dir> <out_dir> [model]
输出最后一行：DEPTH_INFER {"ok":true,"n":N,"model":…,"out_dir":…}
"""
import json
import os
import sys

def main():
    src, outd = sys.argv[1], sys.argv[2]
    model = sys.argv[3] if len(sys.argv) > 3 else "depth-anything/Depth-Anything-V2-Small-hf"
    os.makedirs(outd, exist_ok=True)
    import torch
    from PIL import Image
    from transformers import pipeline
    dev = 0 if torch.cuda.is_available() else -1
    pipe = pipeline("depth-estimation", model=model, device=dev)
    files = []
    if os.path.isdir(src):
        files = [os.path.join(src, f) for f in sorted(os.listdir(src)) if f.lower().endswith(".png")]
    else:
        files = [src]
    for p in files:
        im = Image.open(p).convert("RGB")
        r = pipe(im)
        d = r["depth"]                      # PIL 'L'，与输入同尺寸
        base = os.path.splitext(os.path.basename(p))[0]
        d.save(os.path.join(outd, base + "_depth.png"))
    print("DEPTH_INFER " + json.dumps(
        {"ok": True, "n": len(files), "model": model, "out_dir": outd, "dev": int(dev)}, ensure_ascii=False))

if __name__ == "__main__":
    main()
