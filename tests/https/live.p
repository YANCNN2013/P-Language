# P 客户端 ↔ P 服务端的真 HTTPS：先用系统证书链去连通不过（自签），
# 把站点证书当 CA 装上之后通过 —— 说明真的在校验，而不是蒙的。
# 用法：live.p <port> <cert.pem>

import stdio as io;
import stdstr as ss;
import httpc as hc;
import tls;
import sys as sy;

int64 port = 18443;
str cert = "cert.pem";
if (sy.argc() > 1) { port = ss.to_int(sy.argv(1)); }
if (sy.argc() > 2) { cert = sy.argv(2); }
str base = "https://localhost:" + ss.from_int(port);

Resp bad = hc.get(base + "/static/style.css");
str flag = "no";
if (bad.status == 0 and bad.error != "") { flag = "yes"; }
io.print("FAIL status=" + ss.from_int(bad.status) + " err=" + flag + "\n", "", true);

tls.ca_file(cert);
Resp ok = hc.get(base + "/static/style.css");
io.print("OK " + hc.status_text(ok.status) + " " + ok.body + "\n", "", true);

Resp t = hc.get(base + "/api/tls");
str v = "?";
int64 i = ss.find(t.body, "\"version\": \"");
if (i >= 0) {
    int64 e = ss.find(t.body, "\"", i + 12);
    if (e > i) { v = ss.sub(t.body, i + 12, e); }
}
io.print("VER " + v + "\n", "", true);
