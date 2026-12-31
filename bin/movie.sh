#!/bin/sh
# M6：逐帧录像 + 缩略图网格：bin/movie.sh <script> [outdir] [nthumbs]
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT=${1:?script}
OUT=$(cd "$ROOT" && mkdir -p "${2:-out/movie}" && cd "${2:-out/movie}" && pwd)
N=${3:-12}
GODOT=${ISO_GODOT:-$HOME/godot/Godot_v4.8-stable_linux.x86_64}
cd "$ROOT"
rm -f "$OUT"/frame*.png
luajit sim/run.lua --script "$SCRIPT" --trace-out "$OUT/trace.jsonl" --plan-out "$OUT/plan.json" --out "$OUT"
TRACE="$OUT/trace.jsonl" PLAN="$OUT/plan.json" OUT="$OUT" \
  "$GODOT" --path "$ROOT/godot" --fixed-fps 60 --write-movie "$OUT/frame.png" > "$OUT/log.txt" 2>&1
tail -3 "$OUT/log.txt"
"$GODOT" --headless --path "$ROOT/godot" --script res://tests/thumbs.gd -- "$OUT" "$N" 2>&1 | grep -E 'THUMBS'
