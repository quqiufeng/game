#!/bin/sh
# L2 Godot 渲染层入口：bin/play.sh <script> [outdir] [name]
#   先跑 L0 生成 trace/plan，再跑 Godot 投影落 state/shot。
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT=${1:?script}
OUT=${2:-$ROOT/out/play}
NAME=${3:-a}
GODOT=${ISO_GODOT:-$HOME/godot/Godot_v4.8-stable_linux.x86_64}
mkdir -p "$OUT"
cd "$ROOT"
luajit sim/run.lua --script "$SCRIPT" --trace-out "$OUT/trace.jsonl" --plan-out "$OUT/plan.json" --out "$OUT"
TRACE="$OUT/trace.jsonl" PLAN="$OUT/plan.json" OUT="$OUT" \
  "$GODOT" --path "$ROOT/godot" --fixed-fps 60 2>&1 | tee "$OUT/log.txt" | tail -5
