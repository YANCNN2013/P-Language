#!/bin/sh
# 回归测试：逐个编译运行 tests/cases/*.p，和同名 .expected 比对
set -u

cd "$(dirname "$0")/.." || exit 1
PCC="./pcc"

if [ ! -x "$PCC" ]; then
    echo "先执行 make" >&2
    exit 1
fi

pass=0
fail=0
for src in tests/cases/*.p; do
    exp="${src%.p}.expected"
    [ -f "$exp" ] || continue
    actual=$("$PCC" "$src" </dev/null 2>&1)
    if [ "$actual" = "$(cat "$exp")" ]; then
        pass=$((pass + 1))
        printf '  ok   %s\n' "$src"
    else
        fail=$((fail + 1))
        printf '  FAIL %s\n' "$src"
        printf '%s\n' "$actual" | diff -u "$exp" - | sed 's/^/       /'
    fi
done

# 反例：这些程序必须编译失败，且报错里带指定文字
for src in tests/errors/*.p; do
    exp="${src%.p}.err"
    [ -f "$exp" ] || continue
    msg=$("$PCC" -c "$src" 2>&1)
    if [ $? -eq 0 ]; then
        fail=$((fail + 1))
        printf '  FAIL %s（应该报错，结果编译通过了）\n' "$src"
    elif ! printf '%s' "$msg" | grep -F -q "$(cat "$exp")"; then
        fail=$((fail + 1))
        printf '  FAIL %s（报错内容不对）\n' "$src"
        printf '%s\n' "$msg" | sed 's/^/       /'
    else
        pass=$((pass + 1))
        printf '  ok   %s\n' "$src"
    fi
done

# CLI：-o 只产出可执行文件；-c -o 只产出 C 文件
tmpdir=$(mktemp -d 2>/dev/null || echo /tmp/pcc_cli_test)
mkdir -p "$tmpdir"
if "$PCC" -o "$tmpdir/hello" examples/hello.p >/dev/null 2>&1 && [ -x "$tmpdir/hello" ]; then
    pass=$((pass + 1)); printf '  ok   pcc -o 产出可执行文件\n'
else
    fail=$((fail + 1)); printf '  FAIL pcc -o 没产出可执行文件\n'
fi
if "$PCC" -c -o "$tmpdir/hello.c" examples/hello.p >/dev/null 2>&1 && [ -s "$tmpdir/hello.c" ]; then
    pass=$((pass + 1)); printf '  ok   pcc -c -o 产出 C 文件\n'
else
    fail=$((fail + 1)); printf '  FAIL pcc -c -o 没产出 C 文件\n'
fi
# CLI：--no-gc 编译出来的程序 is_gc_enabled() 必须是 false，默认必须是 true
cat > "$tmpdir/gcflag.p" <<'EOF'
import stdio as io;
import mem as m;
io.print("gc=" + m.is_gc_enabled());
EOF
if [ "$("$PCC" --no-gc "$tmpdir/gcflag.p" </dev/null 2>&1)" = "gc=false" ]; then
    pass=$((pass + 1)); printf '  ok   pcc --no-gc 关掉了 GC\n'
else
    fail=$((fail + 1)); printf '  FAIL pcc --no-gc 没关掉 GC\n'
fi
if [ "$("$PCC" "$tmpdir/gcflag.p" </dev/null 2>&1)" = "gc=true" ]; then
    pass=$((pass + 1)); printf '  ok   默认带 GC\n'
else
    fail=$((fail + 1)); printf '  FAIL 默认没开 GC\n'
fi
# 自举：P 写的词法器（selfhost/pcc.p）必须跟 pcc --dump-tokens 逐 token 一样
if [ -f selfhost/pcc.p ] && "$PCC" -o "$tmpdir/pccp" selfhost/pcc.p >/dev/null 2>&1; then
    same=1
    for f in selfhost/pcc.p examples/demo.p tests/cases/08_runc.p tests/cases/17_types.p; do
        "$PCC" --dump-tokens "$f" > "$tmpdir/a.txt" 2>&1
        "$tmpdir/pccp" --dump-tokens "$f" > "$tmpdir/b.txt" 2>&1
        cmp -s "$tmpdir/a.txt" "$tmpdir/b.txt" || { same=0; printf '  FAIL 自举词法对不上：%s\n' "$f"; }
    done
    if [ "$same" -eq 1 ]; then
        pass=$((pass + 1)); printf '  ok   selfhost/pcc.p 的词法和 pcc 逐 token 一致\n'
    else
        fail=$((fail + 1))
    fi

    same=1
    for f in examples/demo.p examples/class.p examples/params.p tests/cases/32_dict.p; do
        "$PCC" --dump-ast "$f" > "$tmpdir/a.txt" 2>&1
        "$tmpdir/pccp" --dump-ast "$f" > "$tmpdir/b.txt" 2>&1
        cmp -s "$tmpdir/a.txt" "$tmpdir/b.txt" || { same=0; printf '  FAIL 自举语法树对不上：%s\n' "$f"; }
    done
    if [ "$same" -eq 1 ]; then
        pass=$((pass + 1)); printf '  ok   selfhost/pcc.p 的语法树和 pcc 一致（--dump-ast）\n'
    else
        fail=$((fail + 1))
    fi
else
    fail=$((fail + 1)); printf '  FAIL selfhost/pcc.p 编译不出来\n'
fi

rm -rf "$tmpdir"

echo
echo "通过 $pass，失败 $fail"
[ "$fail" -eq 0 ]
