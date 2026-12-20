# 网站后端示例：一个用 P 写的 HTTP 服务
#
#   ./pcc -o serve examples/serve.p && ./serve          # 然后打开 http://127.0.0.1:8099
#
# 路由就是 if/elif；响应由 stdlib/http.p 拼。整个服务端只有 net.p 里那几条
# RunC 是 C，其余都是 P。

import stdio as io;
import stdstr as ss;
import net as n;
import http as h;
import sys as sy;

def str page_home(){
    str s = "<!doctype html><meta charset=utf-8><title>P 后端</title>";
    s = s + "<h1>用 P 语言写的网站后端</h1>";
    s = s + "<p>这个页面、这条响应、这次路由判断，全部由 P 代码产生。</p>";
    s = s + "<form method=post action=/hello>";
    s = s + "<input name=who placeholder=你的名字> <button>打个招呼</button></form>";
    s = s + "<p><a href=/api/time>GET /api/time</a> · ";
    s = s + "<a href=\"/api/echo?msg=你好\">GET /api/echo?msg=…</a></p>";
    return s;
}

# 端口默认 8099，可以用第一个命令行参数覆盖
int64 port = 8099;
if (sy.argc() > 1) { port = ss.to_int(sy.argv(1)); }
int64 srv = h.listen(port);
if (srv == 0) {
    io.print("端口 " + port + " 监听失败");
    return 1;
}
io.print("P 后端已启动：http://127.0.0.1:" + port + "/", "\n", true);

int64 served = 0;
while (true) {
    Req r = h.accept(srv, 500);
    if (r.ok == false) { continue; }
    served = served + 1;
    io.print(r.method + " " + r.path + "  #" + served + "  " + n.peer(r.fd), "\n", true);

    if (r.path == "/") {
        h.send_html(r.fd, page_home());
    }
    elif (r.path == "/api/time") {
        h.send_json(r.fd, "{\"now\": " + h.now() + ", \"iso\": \"" + h.http_date() + "\"}");
    }
    elif (r.path == "/api/echo") {
        str msg = h.param(r, "msg");
        h.send_json(r.fd, "{\"msg\": \"" + h.json_escape(msg) + "\", \"len\": " + ss.len(msg) + "}");
    }
    elif (r.path == "/api/whoami") {
        # 把客户端自己带的头原样回显一份，用来验自定义请求头（Cookie / Authorization）
        str ua = h.header(r, "user-agent");
        str ck = h.header(r, "cookie");
        str au = h.header(r, "authorization");
        str xs = h.header(r, "x-extra");
        h.send_json(r.fd, "{\"ua\": \"" + h.json_escape(ua) + "\", \"cookie\": \"" + h.json_escape(ck)
            + "\", \"authorization\": \"" + h.json_escape(au) + "\", \"x-extra\": \"" + h.json_escape(xs) + "\"}");
    }
    elif (r.path == "/hello" and r.method == "POST") {
        str who = h.form(r, "who");
        if (who == "") { who = "陌生人"; }
        h.send_html(r.fd, "<meta charset=utf-8><h1>你好，" + h.html_escape(who) + "！</h1>");
    }
    elif (r.path == "/go") {
        # 302 到别处：用来演示客户端跟随跳转（跨主机时会摘掉 Cookie / Authorization）
        str to = h.param(r, "to");
        if (to == ""){ h.bad_request(r.fd); }
        else { h.redirect(r.fd, to); }
    }
    elif (r.path == "/static/style.css") {
        h.respond(r.fd, 200, "text/css; charset=utf-8", "body{font-family:sans-serif;margin:2rem}");
    }
    else {
        h.not_found(r.fd);
    }
    n.close(r.fd);
}
return 0;
