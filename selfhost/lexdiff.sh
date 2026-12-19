#!/bin/sh
# 词法对拍：pcc（C 版）和 pccp（P 版）对同一批文件打出的 token 必须一字不差
# 用法: sh selfhost/lexdiff.sh [文件...]      不给参数就扫全仓库的 .p
set -u
cd "$(dirname "$0")/.." || exit 1

PCC=./pcc
PCCP=./pccp
TMP=${TMPDIR:-/tmp}/lexdiff.$$

[ -x "$PCC" ] || { echo "先 make" >&2; exit 1; }
if [ ! -x "$PCCP" ]; then
    "$PCC" -o "$PCCP" selfhost/pcc.p || exit 1
fi

if [ $# -eq 0 ]; then
    set -- selfhost/pcc.p tests/cases/*.p tests/errors/*.p examples/*.p stdlib/*.p
fi

ok=0
bad=0
for f in "$@"; do
    "$PCC"  --dump-tokens "$f" > "$TMP.a" 2>&1
    "$PCCP" --dump-tokens "$f" > "$TMP.b" 2>&1
    if cmp -s "$TMP.a" "$TMP.b"; then
        ok=$((ok + 1))
    else
        bad=$((bad + 1))
        echo "== 不一致: $f"
        diff "$TMP.a" "$TMP.b" | head -8
    fi
done
rm -f "$TMP.a" "$TMP.b"

echo "token 完全一致 $ok 个，有差异 $bad 个"
[ "$bad" -eq 0 ]
