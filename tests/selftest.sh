#!/bin/sh
# 判别器自证（design.md §5 坏输入夹具）：6 个夹具必须全红，且红在预期那一层。
# 用法：tests/selftest.sh          （全绿 → exit 0；有夹具没抓住 → exit 1）
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="right:30;pick;wait:60"
FAILED=0

check() { # $1=夹具名 $2=期望 failed_gate $3=layers
  OUT=$("$ROOT/bin/gate.sh" --script "$SCRIPT" --layers "$3" --bad "$1" 2>&1)
  RC=$?
  GATE=$(printf '%s' "$OUT" | sed -n 's/.*"failed_gate":"\([a-z]*\)".*/\1/p')
  if [ "$RC" = "0" ] || [ "$GATE" != "$2" ]; then
    echo "  FAIL 夹具 $1 没被抓住（rc=$RC failed_gate=$GATE 期望=$2）"
    FAILED=1
  else
    echo "  ok   $1 → $GATE (rc=$RC)"
  fi
}

echo "== 坏输入夹具自证（6 个必须全红）=="
# ① 吞错日志（exit 0 但日志里有 SCRIPT ERROR）→ 层 3 log
check swallow_log log "sim,replay,log"
# ② 冻结帧（两张图全同）→ 层 5 motion
check freeze motion "sim,replay,log,frame,motion"
# ③ 单位坐标偏移（state 里 x 漂 5）→ 层 6 state
check coord state "sim,replay,log,frame,motion,state"
# ④ 贴图缺失（sprites=0）→ 层 7 align
check sprites align "sim,replay,log,frame,motion,state,align"
# ⑤ 帧数不足（要求 220 帧只到 110）→ 层 4 frame
check short_frames frame "sim,replay,log,frame"
# ⑥ 两边哈希不等（改了 Godot state 一个字段）→ 层 7 align（跳过层 6 的哈希自洽检查，专验对齐层）
check hash align "sim,replay,log,frame,motion,align"

if [ "$FAILED" = "0" ]; then echo "SELFTEST PASS"; else echo "SELFTEST FAIL"; fi
exit $FAILED
