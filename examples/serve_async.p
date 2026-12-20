# 并发后端示例：一个线程、一个 select 事件循环，同时伺候很多连接
#
#   ./pcc -o serve_async examples/serve_async.p && ./serve_async        # 默认 8100
#   ./serve_async 8200
#
# 跟 examples/serve.p 的区别在「怎么等」：serve.p 一次只 accept 一个连接、收完再回去等，
# 慢请求会把后面的人堵住；这里用 net.poll（select）同时盯住监听口和所有在跑的连接，
# 谁的字节到了就处理谁，慢请求只占着它自己那条连接。
#
# 结构是四张平行表（下标一一对应）：
#   int64 list conns  每条在跑连接的句柄（关掉之后置 0，留着占位不挪动下标）
#   str list bufs     收字节缓冲
#   int64 list due    /slow 这类延迟响应的到期拍数，0 = 没有待发的响应
#   str list pend     到期之后要发出去的正文
#
# 延迟响应不 sleep，而是记一个到期拍数，回头再发 —— 这才是事件循环该有的样子：
# 慢请求只占着自己那条连接，循环照转，别人照常被服务。
#
# 一次请求一个连接（Connection: close），收齐就回、回完就关，跟 http.p 的口径一致。

import stdio as io;
import stdstr as ss;
import stdlist as sl;
import net as n;
import http as h;
import sys as sy;

def str page(){
    str s = "<!doctype html><meta charset=utf-8><title>P 并发后端</title>";
    s = s + "<h1>一个线程，select 伺候所有连接</h1>";
    s = s + "<p>这里没有线程、没有 fork：一个 select 循环，谁可读就处理谁。</p>";
    s = s + "<ul>";
    s = s + "<li><a href=/api/time>GET /api/time</a></li>";
    s = s + "<li><a href=\"/api/echo?msg=你好\">GET /api/echo?msg=…</a></li>";
    s = s + "<li><a href=\"/slow?ms=800\">GET /slow?ms=800</a>（延迟 800 毫秒才回，用来验并发）</li>";
    s = s + "<li><a href=/stats>GET /stats</a></li>";
    s = s + "</ul>";
    return s;
}

int64 port = 8100;
if (sy.argc() > 1) { port = ss.to_int(sy.argv(1)); }

n.net_start();
int64 srv = n.listen(port);
if (srv == 0) {
    io.print("端口 " + ss.from_int(port) + " 监听失败", "\n", true);
    return 1;
}
io.print("P 并发后端已启动：http://127.0.0.1:" + ss.from_int(port) + "/", "\n", true);
io.print("（单线程 select 事件循环；FD_SETSIZE 是同时连接数的硬上限）", "\n", true);

int64 list conns = [];
str list bufs = [];
int64 list due = [];
str list pend = [];
int64 tick = 0;
int64 served = 0;
int64 opened = 0;

while (true) {
    tick = tick + 1;

    # 0. 先还债：到期的延迟响应这一轮发出去
    int64 d = 0;
    int64 dn = sl.len(due);
    while (d < dn) {
        if (due[d] > 0 and due[d] <= tick) {
            h.send_text(conns[d], pend[d]);
            n.close(conns[d]);
            conns[d] = 0;
            bufs[d] = "";
            due[d] = 0;
            pend[d] = "";
        }
        d = d + 1;
    }

    # 1. 把监听口和所有活着的连接凑成这一轮要盯的名单
    int64 list watch = [];
    watch[0] = srv;
    int64 w = 1;
    int64 i = 0;
    int64 cn = sl.len(conns);
    while (i < cn) {
        if (conns[i] != 0) { watch[w] = conns[i]; w = w + 1; }
        i = i + 1;
    }

    # 2. 等，最多 200 毫秒
    int64 k = n.poll(watch, 200);
    int64 j = 0;
    while (j < k) {
        int64 fd = n.poll_at(j);
        j = j + 1;

        # 2a. 监听口可读 —— 来新人了
        if (fd == srv) {
            int64 c = n.accept(srv, 0);
            if (c == 0) { continue; }
            n.set_timeout(c, 5000);
            int64 idx = sl.len(conns);
            conns[idx] = c;
            bufs[idx] = "";
            due[idx] = 0;
            pend[idx] = "";
            opened = opened + 1;
            continue;
        }

        # 2b. 某条连接可读 —— 先查它在表里的下标
        int64 idx2 = -1;
        int64 t = 0;
        int64 cn2 = sl.len(conns);
        while (t < cn2) {
            if (conns[t] == fd) { idx2 = t; break; }
            t = t + 1;
        }
        if (idx2 < 0) { n.close(fd); continue; }

        str chunk = n.recv(fd, 4096);
        if (chunk == "") {
            # 对端关了或者超时
            n.close(fd);
            conns[idx2] = 0;
            bufs[idx2] = "";
            continue;
        }
        bufs[idx2] = bufs[idx2] + chunk;

        # 3. 攒够了就解析、路由、回、关
        if (h.complete(bufs[idx2]) == true) {
            Req r = h.parse_buf(bufs[idx2]);
            served = served + 1;
            if (r.ok == false) {
                h.bad_request(fd);
            } else if (r.path == "/") {
                h.send_html(fd, page());
            } else if (r.path == "/api/time") {
                h.send_json(fd, "{\"now\":\"" + h.now() + "\",\"served\":" + ss.from_int(served) + "}");
            } else if (r.path == "/api/echo") {
                str msg = h.param(r, "msg");
                str ping = h.header(r, "x-ping");
                h.send_json(fd, "{\"msg\":\"" + h.json_escape(msg) + "\",\"x-ping\":\"" + h.json_escape(ping) + "\"}");
            } else if (r.path == "/slow") {
                # 延迟响应：不 sleep，记一个到期拍数，回头再发
                int64 ms = ss.to_int(h.param(r, "ms"));
                if (ms <= 0) { ms = 800; }
                if (ms > 20000) { ms = 20000; }
                int64 need = ms / 200;
                if (ms % 200 != 0) { need = need + 1; }
                due[idx2] = tick + need + 1;
                pend[idx2] = "等了约 " + ss.from_int(ms) + " 毫秒，这期间别的连接照常被服务（到期拍 " + ss.from_int(due[idx2]) + "）\n";
                bufs[idx2] = "";
                continue;
            } else if (r.path == "/stats") {
                int64 live = 0;
                int64 q = 0;
                int64 cn3 = sl.len(conns);
                while (q < cn3) {
                    if (conns[q] != 0) { live = live + 1; }
                    q = q + 1;
                }
                h.send_json(fd, "{\"opened\":" + ss.from_int(opened) + ",\"served\":" + ss.from_int(served) + ",\"live\":" + ss.from_int(live) + "}");
            } else {
                h.not_found(fd);
            }
            n.close(fd);
            conns[idx2] = 0;
            bufs[idx2] = "";
        }
    }
}
