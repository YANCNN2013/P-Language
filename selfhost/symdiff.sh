#!/bin/sh
# 类型/符号表对拍：pcc --dump-syms 和 pccp --dump-syms 的输出必须一字不差。
# 用法：sh selfhost/symdiff.sh   （先 make 出 ./pcc，再 ./pcc -o pccp selfhost/pcc.p）
cd "$(dirname "$0")/.." || exit 1
PCC=${PCC:-./pcc}
PCCP=${PCCP:-./pccp}
[ -x "$PCCP" ] || { echo "先造 pccp：$PCC -o pccp selfhost/pcc.p"; exit 1; }

same=0; skip=0; bad=0
for f in tests/cases/*.p tests/errors/*.p examples/*.p stdlib/*.p selfhost/*.p; do
    [ -f "$f" ] || continue
    if ! timeout 60 "$PCC" --dump-syms "$f" > /tmp/sym_c.txt 2>/tmp/sym_c.err; then
        skip=$((skip + 1))          # C 版这一层也过不去（带 define / 故意的错例 / 类型不存在）
        continue
    fi
    if ! timeout 120 "$PCCP" --dump-syms "$f" > /tmp/sym_p.txt 2>/tmp/sym_p.err; then
        bad=$((bad + 1))
        echo "== P 版报了错: $f"
        head -3 /tmp/sym_p.err /tmp/sym_p.txt 2>/dev/null | sed 's/^/   /'
        continue
    fi
    if cmp -s /tmp/sym_c.txt /tmp/sym_p.txt; then
        same=$((same + 1))
    else
        bad=$((bad + 1))
        echo "== 不一致: $f"
        diff /tmp/sym_c.txt /tmp/sym_p.txt | head -12 | sed 's/^/   /'
    fi
done
echo "符号表完全一致 $same 个，有差异 $bad 个，两边都过不去的 $skip 个"
[ "$bad" -eq 0 ]
