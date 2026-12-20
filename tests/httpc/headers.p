# 自定义请求头：Cookie / Authorization / 任意 X-* 能不能真的发到服务端，
# 以及跨主机跳转时凭据有没有被摘掉。
# 用法：headers.p <port>（先起 examples/serve.p）

import stdio as io;
import stdstr as ss;
import httpc as hc;
import sys as sy;

int64 port = 18096;
if (sy.argc() > 1) { port = ss.to_int(sy.argv(1)); }
str base = "http://127.0.0.1:" + ss.from_int(port);

str extra = hc.hdr("Cookie", "sid=abc; theme=dark")
    + hc.hdr("Authorization", "Bearer token123")
    + hc.hdr("X-Extra", "hi");

Resp a = hc.get(base + "/api/whoami", extra);
io.print("A " + hc.status_text(a.status) + " " + a.body + "\n", "", true);

Resp b = hc.get(base + "/api/whoami");
io.print("B " + hc.status_text(b.status) + " " + b.body + "\n", "", true);

Resp c = hc.post(base + "/api/whoami", "x=1", "application/x-www-form-urlencoded", hc.hdr("Cookie", "only=this"));
io.print("C " + hc.status_text(c.status) + " " + c.body + "\n", "", true);

# 跳去 localhost 也算换了主机：Cookie 和 Authorization 要被摘掉，其余头留着
Resp d = hc.get(base + "/go?to=http://localhost:" + ss.from_int(port) + "/api/whoami", extra);
io.print("D " + hc.status_text(d.status) + " " + d.body + "\n", "", true);
