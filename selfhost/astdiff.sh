#!/bin/sh
# 语法对拍：pcc --dump-ast 和 pccp --dump-ast 的输出必须一字不差。
# 用法：sh selfhost/astdiff.sh   （先 make 出 ./pcc，再 ./pcc -o pccp selfhost/pcc.p）
cd "$(dirname "$0")/.." || exit 1
PCC=${PCC:-./pcc}
PCCP=${PCCP:-./pccp}
[ -x "$PCCP" ] || { echo "先造 pccp：$PCC -o pccp selfhost/pcc.p"; exit 1; }

same=0; skip=0; bad=0
for f in tests/cases/*.p tests/errors/*.p examples/*.p stdlib/*.p selfhost/*.p; do
    [ -f "$f" ] || continue
    if ! "$PCC" --dump-ast "$f" > /tmp/ast_c.txt 2>/tmp/ast_c.err; then
        skip=$((skip + 1))          # C 版这一层也过不去（比如带 define / 故意的错例）
        continue
    fi
    if ! "$PCCP" --dump-ast "$f" > /tmp/ast_p.txt 2>/tmp/ast_p.err; then
        bad=$((bad + 1))
        echo "== P 版报了错: $f"
        head -3 /tmp/ast_p.err /tmp/ast_p.txt 2>/dev/null | sed 's/^/   /'
        continue
    fi
    if cmp -s /tmp/ast_c.txt /tmp/ast_p.txt; then
        same=$((same + 1))
    else
        bad=$((bad + 1))
        echo "== 不一致: $f"
        diff /tmp/ast_c.txt /tmp/ast_p.txt | head -12 | sed 's/^/   /'
    fi
done
echo "语法树完全一致 $same 个，有差异 $bad 个，两边都过不去的 $skip 个"
[ "$bad" -eq 0 ]
