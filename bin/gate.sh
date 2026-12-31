#!/bin/sh
# 八层门禁入口：bin/gate.sh --script "..." [--layers ...] [--name G] [--strict] [--bless] [--bad FIXTURE]
ROOT=$(cd "$(dirname "$0")/.." && pwd)
exec luajit "$ROOT/tests/gate.lua" "$@"
