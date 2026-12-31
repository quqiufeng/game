#!/bin/sh
# L0 纯 Lua Sim 入口：bin/sim.sh --script "right:30;pick;ult" [--json] [--replay] [--trace-out P] [--plan-out P] [--out DIR]
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" && exec luajit sim/run.lua "$@"
