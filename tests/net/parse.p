# HTTP 解析的回归：不建连接，手工造一个 Req 再查头部/参数/表单/工具函数。
import stdio as io;
import http as h;

Req r = h.request();
r.method = "POST";
r.target = "/a/b?x=1&y=%E4%BD%A0%E5%A5%BD";
r.path = "/a/b";
r.query = "x=1&y=%E4%BD%A0%E5%A5%BD";
r.head = "POST /a/b?x=1&y=1 HTTP/1.1\r\nHost: Example.COM\r\nContent-Length: 11\r\nX-Trace: abc";
r.body = "who=%E9%A3%8E";
r.ok = 1;

io.print("host=" + h.header(r, "host"));
io.print("host2=" + h.header(r, "HOST"));
io.print("trace=" + h.header(r, "x-trace"));
io.print("none=[" + h.header(r, "nope") + "]");
io.print("x=" + h.param(r, "x") + " y=" + h.param(r, "y"));
io.print("who=" + h.form(r, "who"));
io.print("mime=" + h.mime_of("index.CSS") + " / " + h.mime_of("a.png") + " / " + h.mime_of("x.unknownext"));
io.print("status=" + h.status_text(404) + " " + h.status_text(500));
io.print("decode=" + h.url_decode("a+b%21c%2F"));
io.print("decode_bad=" + h.url_decode("%zz"));
io.print("html=" + h.html_escape("<a href=\"x\">&</a>"));
io.print("json=" + h.json_escape("a\"b\\c"));
io.print("is_get=" + h.is_get(r) + " is_post=" + h.is_post(r));
