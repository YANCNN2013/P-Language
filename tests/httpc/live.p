# httpc 的联网回归：先起 examples/serve.p，再用客户端打它。
# 端口从 argv(1) 取，缺省 18098。
import stdio as io;
import stdstr as ss;
import sys as sy;
import httpc as hc;

int64 port = 18098;
if (sy.argc() > 1){ port = ss.to_int(sy.argv(1)); }
str base = "http://127.0.0.1:" + ss.from_int(port);

Resp a = hc.get(base + "/api/echo?msg=%E4%BD%A0%E5%A5%BD");
io.print("get=" + ss.from_int(a.ok) + " " + ss.from_int(a.status) + " " + a.body);
io.print("get_type=" + hc.header(a, "content-type"));

Resp b = hc.post(base + "/hello", "who=%E9%A3%8E%E6%8E%A0", "application/x-www-form-urlencoded");
io.print("post=" + ss.from_int(b.ok) + " " + ss.from_int(b.status) + " " + b.body);

Resp c = hc.get(base + "/nope");
io.print("miss=" + ss.from_int(c.status));

Resp d = hc.head(base + "/");
io.print("head=" + ss.from_int(d.status) + " body_len=" + ss.from_int(ss.len(d.body)) + " len_hdr=" + hc.header(d, "content-length"));
