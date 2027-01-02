#!/bin/sh
# 编 native/*.c → native/libgame_native.so（游戏热计算的 C 内核，Lua 侧走 FFI 调用）
#
# 用法：./native/build.sh          （增量：只重编改过的 .c 不必，直接全编，秒级）
#       ./native/build.sh clean
#
# 本机跑引擎（godot --path godot --script res://…）时，Lua 侧以
#   res://../native/libgame_native.so 加载（见 godot/ffi_native.lua）。
# 缺 .so 也没关系：ffi_native.lua 会 load 失败并让调用方回退纯 Lua。
set -e
cd "$(dirname "$0")"

OUT=libgame_native.so
SRC="pixdiff.c slice.c vidsprite.c normfront.c"

if [ "$1" = "clean" ]; then
	rm -f "$OUT"
	echo "cleaned $OUT"
	exit 0
fi

# -O2 但不开 -ffast-math：浮点顺序必须与纯 Lua 版一致（sim_hash / 像素对比要逐位对齐）
cc -O2 -fPIC -shared -Wall -Wextra -o "$OUT" $SRC -lm -lpng -lz
echo "built $(pwd)/$OUT"
