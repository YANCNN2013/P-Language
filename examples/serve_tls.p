# HTTPS 站点示例：同一个后端，换个加密通道
#
#   openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem -days 30 -nodes -subj "/CN=localhost"
#   ./pcc -o serve_tls examples/serve_tls.p
#   ./serve_tls                                   # 默认 8443 + ./cert.pem ./key.pem
#   ./serve_tls 9443 cert.pem key.pem
#   curl -k https://127.0.0.1:8443/                # 自签证书，浏览器/curl 要 -k 或者手动信任
#
# 明文的 stdlib/http.p 会和 tls.p 拼在一起：解析、路由、响应全是 http.p 那套，
# 只是每条响应要多传一个 ssl 句柄，字节才会经过 OpenSSL。

import stdio as io;
import stdstr as ss;
import net as n;
import http as h;
import https as hs;
import stdfile as fs;
import sys as sy;

def str page(){
    str s = "<!doctype html><meta charset=utf-8><title>P HTTPS</title>";
    s = s + "<h1>用 P 语言写的 HTTPS 站点</h1>";
    s = s + "<p>这个站点的证书由 OpenSSL 加载，握手、加密、解密都在 P 里调度。</p>";
    s = s + "<ul>";
    s = s + "<li><a href=/api/time>GET /api/time</a></li>";
    s = s + "<li><a href=/api/tls>GET /api/tls</a>（看看协商出来的协议版本）</li>";
    s = s + "<li><a href=/static/style.css>GET /static/style.css</a></li>";
    s = s + "</ul>";
    return s;
}

int64 port = 8443;
str cert = "cert.pem";
str key = "key.pem";
if (sy.argc() > 1) { port = ss.to_int(sy.argv(1)); }
if (sy.argc() > 2) { cert = sy.argv(2); }
if (sy.argc() > 3) { key = sy.argv(3); }

if (fs.exists(cert) == false) {
    io.print("找不到证书 " + cert + "，先生成一个自签的：", "\n", true);
    io.print("  openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem -days 30 -nodes -subj \"/CN=localhost\"", "\n", true);
    return 1;
}

Site site = hs.open(port, cert, key);
if (site.fd == 0) {
    io.print("HTTPS 起不来：" + hs.error(), "\n", true);
    return 1;
}
io.print("P HTTPS 站点已启动：https://127.0.0.1:" + ss.from_int(port) + "/", "\n", true);
io.print("（证书 " + cert + "；自签的记得 -k）", "\n", true);

int64 served = 0;
while (true) {
    Req r = hs.wait(site, 500);
    if (r.ok == false) {
        # 握手失败也会走到这里，原因在 hs.error() 里
        if (hs.error() != "") { io.print("握手失败：" + hs.error(), "\n", true); }
        continue;
    }
    served = served + 1;
    io.print(r.method + " " + r.path + "  #" + ss.from_int(served) + "  " + hs.version(r), "\n", true);

    if (r.path == "/") {
        h.send_html(r.fd, page(), r.ssl);
    }
    elif (r.path == "/api/time") {
        h.send_json(r.fd, "{\"now\": \"" + h.now() + "\", \"secure\": 1}", r.ssl);
    }
    elif (r.path == "/api/tls") {
        h.send_json(r.fd, "{\"version\": \"" + hs.version(r) + "\", \"served\": " + ss.from_int(served) + "}", r.ssl);
    }
    elif (r.path == "/static/style.css") {
        h.respond(r.fd, 200, "text/css; charset=utf-8", "body{font-family:sans-serif;margin:2rem}", r.ssl);
    }
    else {
        h.not_found(r.fd, r.ssl);
    }
    hs.finish(r);
}
