#!/bin/sh
# 生成 C 对拍：pcc -c 和 pccp -c 的 stdout 必须逐字节一样
#   sh selfhost/cdiff.sh            跑 examples + tests/cases + selfhost/pcc.p
# 前提：先 ./pcc -o pccp selfhost/pcc.p
cd "$(dirname "$0")/.." || exit 1
[ -x ./pcc ]  || { echo "缺 ./pcc，先 make"; exit 1; }
[ -x ./pccp ] || { echo "缺 ./pccp，先 ./pcc -o pccp selfhost/pcc.p"; exit 1; }
TMP=${TMPDIR:-/tmp}
same=0; diffn=0; skip=0
for f in "$@"; do :; done
list=$(ls examples/*.p tests/cases/*.p 2>/dev/null; echo selfhost/pcc.p)
if [ $# -gt 0 ]; then list="$*"; fi
for f in $list; do
    ./pcc  -c "$f" > "$TMP/cd_a.c" 2>"$TMP/cd_ae.txt"; ra=$?
    ./pccp -c "$f" > "$TMP/cd_b.c" 2>"$TMP/cd_be.txt"; rb=$?
    if [ $ra -ne 0 ] && [ $rb -ne 0 ]; then
        skip=$((skip+1)); continue
    fi
    if [ $ra -ne $rb ]; then
        echo "== 退出码不同: $f  ($ra vs $rb)"; diffn=$((diffn+1)); continue
    fi
    if cmp -s "$TMP/cd_a.c" "$TMP/cd_b.c"; then
        same=$((same+1))
    else
        echo "== 不一致: $f"
        diff "$TMP/cd_a.c" "$TMP/cd_b.c" | head -20
        diffn=$((diffn+1))
    fi
done
echo "生成 C 完全一致 $same 个，有差异 $diffn 个，两边都过不去的 $skip 个"
