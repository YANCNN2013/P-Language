#!/bin/sh
# 回归测试：逐个编译运行 tests/cases/*.p，和同名 .expected 比对
set -u

cd "$(dirname "$0")/.." || exit 1
PCC="${PCC:-./pcc}"

# 与平台无关的比对：Windows 的 C 运行时会把换行写成 CRLF，先去掉 CR
norm() { tr -d '\r'; }

if [ ! -x "$PCC" ]; then
    echo "先执行 make" >&2
    exit 1
fi

pass=0
fail=0
for src in tests/cases/*.p; do
    exp="${src%.p}.expected"
    [ -f "$exp" ] || continue
    actual=$("$PCC" "$src" </dev/null 2>&1 | norm)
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
    msg=$("$PCC" -c "$src" 2>&1); st=$?
    msg=$(printf '%s\n' "$msg" | norm)
    if [ $st -eq 0 ]; then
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
if [ "$("$PCC" --no-gc "$tmpdir/gcflag.p" </dev/null 2>&1 | norm)" = "gc=false" ]; then
    pass=$((pass + 1)); printf '  ok   pcc --no-gc 关掉了 GC\n'
else
    fail=$((fail + 1)); printf '  FAIL pcc --no-gc 没关掉 GC\n'
fi
if [ "$("$PCC" "$tmpdir/gcflag.p" </dev/null 2>&1 | norm)" = "gc=true" ]; then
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

# 网络：HTTP 解析（不建连接，纯字符串活）
if [ -f tests/net/parse.p ]; then
    actual=$("$PCC" tests/net/parse.p </dev/null 2>&1 | norm)
    if [ "$actual" = "$(cat tests/net/parse.expected)" ]; then
        pass=$((pass + 1)); printf '  ok   tests/net/parse.p（头部/参数/转义）\n'
    else
        fail=$((fail + 1)); printf '  FAIL tests/net/parse.p\n'
        printf '%s\n' "$actual" | diff -u tests/net/parse.expected - | sed 's/^/       /'
    fi
fi

# 网络：真的起一个 HTTP 服务，用 curl 打两下（没有 curl 就跳过）
if command -v curl >/dev/null 2>&1 && [ -f examples/serve.p ]; then
    if "$PCC" -o "$tmpdir/serve" examples/serve.p >/dev/null 2>&1; then
        "$tmpdir/serve" 18099 >/dev/null 2>&1 &
        srvpid=$!
        sleep 1
        body=$(curl -s --max-time 3 "http://127.0.0.1:18099/api/echo?msg=%E4%BD%A0" | norm)
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:18099/nope")
        kill "$srvpid" 2>/dev/null
        if [ "$body" = '{"msg": "你", "len": 3}' ] && [ "$code" = "404" ]; then
            pass=$((pass + 1)); printf '  ok   examples/serve.p（起服务 + 路由 + 404）\n'
        else
            fail=$((fail + 1)); printf '  FAIL examples/serve.p（body=%s code=%s）\n' "$body" "$code"
        fi
    else
        fail=$((fail + 1)); printf '  FAIL examples/serve.p 编译不出来\n'
    fi
else
    printf '  skip examples/serve.p（没有 curl）\n'
fi

# 客户端：URL 解析 / 跳转解析 / 转义（纯函数，不建连接）
if [ -f tests/httpc/url.p ]; then
    actual=$("$PCC" tests/httpc/url.p </dev/null 2>&1 | norm)
    if [ "$actual" = "$(cat tests/httpc/url.expected)" ]; then
        pass=$((pass + 1)); printf '  ok   tests/httpc/url.p（URL 拆分 / resolve / 转义）\n'
    else
        fail=$((fail + 1)); printf '  FAIL tests/httpc/url.p\n'
        printf '%s\n' "$actual" | diff -u tests/httpc/url.expected - | sed 's/^/       /'
    fi
fi

# 客户端：起一个本地服务，用 P 客户端打回去（HTTP 全链路，不需要 curl）
if [ -f tests/httpc/live.p ] && [ -f examples/serve.p ]; then
    if "$PCC" -o "$tmpdir/serve2" examples/serve.p >/dev/null 2>&1; then
        "$tmpdir/serve2" 18098 >/dev/null 2>&1 &
        srvpid=$!
        sleep 1
        if "$PCC" -o "$tmpdir/live" tests/httpc/live.p >/dev/null 2>&1; then
            actual=$("$tmpdir/live" 18098 </dev/null 2>&1 | norm)
        else
            actual="pcc: 编译不出 tests/httpc/live.p"
        fi
        kill "$srvpid" 2>/dev/null
        if [ "$actual" = "$(cat tests/httpc/live.expected)" ]; then
            pass=$((pass + 1)); printf '  ok   tests/httpc/live.p（P 客户端打 P 服务端）\n'
        else
            fail=$((fail + 1)); printf '  FAIL tests/httpc/live.p\n'
            printf '%s\n' "$actual" | diff -u tests/httpc/live.expected - | sed 's/^/       /'
        fi
    else
        fail=$((fail + 1)); printf '  FAIL examples/serve.p 编译不出来（客户端回归）\n'
    fi
fi

# ---------------- 自定义请求头（Cookie / Authorization / 跳转剥离） ----------------
if [ -f tests/httpc/headers.p ]; then
    if "$PCC" -o "$tmpdir/serve3" examples/serve.p >/dev/null 2>&1 && \
       "$PCC" -o "$tmpdir/hdr" tests/httpc/headers.p >/dev/null 2>&1; then
        "$tmpdir/serve3" 18096 >/dev/null 2>&1 &
        srvpid=$!
        sleep 1
        actual=$("$tmpdir/hdr" 18096 </dev/null 2>&1 | norm)
        kill "$srvpid" 2>/dev/null
        if [ "$actual" = "$(cat tests/httpc/headers.expected)" ]; then
            pass=$((pass + 1)); printf '  ok   tests/httpc/headers.p（自定义请求头）\n'
        else
            fail=$((fail + 1)); printf '  FAIL tests/httpc/headers.p\n'
            printf '%s\n' "$actual" | diff -u tests/httpc/headers.expected - | sed 's/^/       /'
        fi
    else
        fail=$((fail + 1)); printf '  FAIL examples/serve.p 或 tests/httpc/headers.p 编译不出来\n'
    fi
fi

# ---------------- net.poll：没人连 0，自己连自己 1 ----------------
if [ -f tests/net/poll.p ]; then
    if "$PCC" -o "$tmpdir/pl" tests/net/poll.p >/dev/null 2>&1; then
        actual=$("$tmpdir/pl" </dev/null 2>&1 | norm)
        if [ "$actual" = "$(cat tests/net/poll.expected)" ]; then
            pass=$((pass + 1)); printf '  ok   tests/net/poll.p（select 原语）\n'
        else
            fail=$((fail + 1)); printf '  FAIL tests/net/poll.p\n'
            printf '%s\n' "$actual" | diff -u tests/net/poll.expected - | sed 's/^/       /'
        fi
    else
        fail=$((fail + 1)); printf '  FAIL tests/net/poll.p 编译不出来\n'
    fi
fi

# ---------------- HTTPS 服务端：P 客户端 ↔ P 服务端，真校验证书 ----------------
if [ -f tests/https/live.p ] && command -v openssl >/dev/null 2>&1; then
    # MSYS2 会把 /CN=localhost 里的 /CN 当成盘符路径改写掉（变成 D:/msys64/CN=...），
    # 这里只对 /CN 开头的参数关掉转换；Linux 上这个变量没人看，不影响
    MSYS2_ARG_CONV_EXCL='/CN' \
    openssl req -x509 -newkey rsa:2048 -keyout "$tmpdir/key.pem" -out "$tmpdir/cert.pem" \
        -days 2 -nodes -subj "/CN=localhost" \
        -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1
    if [ -f "$tmpdir/cert.pem" ] && "$PCC" -o "$tmpdir/stls" examples/serve_tls.p >/dev/null 2>&1 \
       && "$PCC" -o "$tmpdir/hl" tests/https/live.p >/dev/null 2>&1; then
        "$tmpdir/stls" 18443 "$tmpdir/cert.pem" "$tmpdir/key.pem" >/dev/null 2>&1 &
        srvpid=$!
        sleep 1
        actual=$("$tmpdir/hl" 18443 "$tmpdir/cert.pem" </dev/null 2>&1 | norm)
        kill "$srvpid" 2>/dev/null
        if [ "$actual" = "$(cat tests/https/live.expected)" ]; then
            pass=$((pass + 1)); printf '  ok   tests/https/live.p（P 客户端打 P 服务端）\n'
        else
            fail=$((fail + 1)); printf '  FAIL tests/https/live.p\n'
            printf '%s\n' "$actual" | diff -u tests/https/live.expected - | sed 's/^/       /'
        fi
    else
        fail=$((fail + 1)); printf '  FAIL examples/serve_tls.p 或 tests/https/live.p 编译不出来\n'
    fi
else
    printf '  skip tests/https/live.p（没有 openssl）\n'
fi

# ---------------- 并发：一个线程的 select 循环同时伺候 6 个慢请求 ----------------
if [ -f examples/serve_async.p ]; then
    if "$PCC" -o "$tmpdir/sasync" examples/serve_async.p >/dev/null 2>&1; then
        "$tmpdir/sasync" 18097 >/dev/null 2>&1 &
        srvpid=$!
        sleep 1
        start=$(date +%s)
        if command -v curl >/dev/null 2>&1; then
            i=0
            pids=""
            while [ "$i" -lt 6 ]; do
                curl -s "http://127.0.0.1:18097/slow?ms=400" > "$tmpdir/c$i.txt" 2>/dev/null &
                pids="$pids $!"
                i=$((i + 1))
            done
            # 只等这几个 curl，别把后台的服务一起等进去
            for p in $pids; do wait "$p" 2>/dev/null; done
            end=$(date +%s)
            elapsed=$((end - start))
            bodies=$(cat "$tmpdir"/c*.txt 2>/dev/null | grep -c "等了约 400 毫秒" || true)
            stats=$(curl -s http://127.0.0.1:18097/stats 2>/dev/null)
            kill "$srvpid" 2>/dev/null
            if [ "$bodies" -eq 6 ] && [ "$elapsed" -le 1 ]; then
                pass=$((pass + 1)); printf '  ok   examples/serve_async.p（6 并发慢请求 %s 秒内全回）\n' "$elapsed"
            else
                fail=$((fail + 1)); printf '  FAIL examples/serve_async.p（回了 %s/6，耗时 %s 秒）\n' "$bodies" "$elapsed"
                printf '       stats=%s\n' "$stats"
            fi
        else
            kill "$srvpid" 2>/dev/null
            printf '  skip examples/serve_async.p（没有 curl）\n'
        fi
    else
        fail=$((fail + 1)); printf '  FAIL examples/serve_async.p 编译不出来\n'
    fi
fi

rm -rf "$tmpdir"

# GUI：需要 X11。有 xvfb-run 就自己起一个虚拟屏，否则看当前有没有 DISPLAY
if [ -f tests/gui/layout.p ]; then
    if command -v xvfb-run >/dev/null 2>&1; then
        actual=$(xvfb-run -a "$PCC" tests/gui/layout.p </dev/null 2>&1)
        if [ "$actual" = "$(cat tests/gui/layout.expected)" ]; then
            pass=$((pass + 1)); printf '  ok   tests/gui/layout.p（xvfb-run）\n'
        else
            fail=$((fail + 1)); printf '  FAIL tests/gui/layout.p\n'
            printf '%s\n' "$actual" | diff -u tests/gui/layout.expected - | sed 's/^/       /'
        fi
    elif [ -n "${DISPLAY:-}" ]; then
        actual=$("$PCC" tests/gui/layout.p </dev/null 2>&1 | norm)
        if [ "$actual" = "$(cat tests/gui/layout.expected)" ]; then
            pass=$((pass + 1)); printf '  ok   tests/gui/layout.p（当前 DISPLAY）\n'
        else
            fail=$((fail + 1)); printf '  FAIL tests/gui/layout.p\n'
            printf '%s\n' "$actual" | diff -u tests/gui/layout.expected - | sed 's/^/       /'
        fi
    else
        printf '  skip tests/gui/layout.p（没有 X11，也没有 xvfb-run）\n'
    fi
fi

# GUI 矢量层：纯几何，不建窗，不需要 DISPLAY
if [ -f tests/gui/vector.p ]; then
    actual=$(env -u DISPLAY "$PCC" tests/gui/vector.p </dev/null 2>&1 | norm)
    if [ "$actual" = "$(cat tests/gui/vector.expected)" ]; then
        pass=$((pass + 1)); printf '  ok   tests/gui/vector.p（路径与变换）\n'
    else
        fail=$((fail + 1)); printf '  FAIL tests/gui/vector.p\n'
        printf '%s\n' "$actual" | diff -u tests/gui/vector.expected - | sed 's/^/       /'
    fi
fi

echo
echo "通过 $pass，失败 $fail"
[ "$fail" -eq 0 ]
