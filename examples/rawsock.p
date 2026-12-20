# examples/rawsock.p —— 裸套接字客户端（不经过 http.p / httpc.p）
#
#   ./pcc -o rawsock examples/rawsock.p
#   ./rawsock                                  # 默认：whois.iana.org:43 查 example.com
#   ./rawsock whois.iana.org 43 "baidu.com"    # 自己换主机 / 端口 / 查询词
#   ./rawsock http example.com /                # 手写 HTTP/1.0 请求，看原始字节
#
# 这个例子只用 net.p 的 connect / send / recv / close —— 也就是最下面那一层。
# 协议怎么说话，全在下面这几行字符串里，没有任何库替你拼。

import stdio as io;
import stdstr as ss;
import sys as sy;
import net as n;

str mode = "whois";
str host = "whois.iana.org";
int64 port = 43;
str query = "example.com";

if (sy.argc() > 1){ mode = sy.argv(1); }
if (mode == "http"){
    host = "example.com";
    port = 80;
    query = "/";
    if (sy.argc() > 2){ host = sy.argv(2); }
    if (sy.argc() > 3){ query = sy.argv(3); }
} else {
    if (sy.argc() > 2){ host = sy.argv(2); }
    if (sy.argc() > 3){ port = ss.to_int(sy.argv(3)); }
    if (sy.argc() > 4){ query = sy.argv(4); }
}

io.print("连 " + host + ":" + ss.from_int(port) + " …\n", "", false);

n.net_start();
int64 fd = n.connect(host, port);
if (fd == 0){ io.print("连不上：" + n.net_error() + "\n"); }
else {
    n.set_timeout(fd, 10000);

    str packet = "";
    if (mode == "http"){
        packet = "GET " + query + " HTTP/1.0\r\nHost: " + host + "\r\nConnection: close\r\n\r\n";
    } else {
        packet = query + "\r\n";
    }
    int64 sent = n.send(fd, packet);
    io.print("发了 " + ss.from_int(sent) + " 字节：\n" + packet + "\n", "", false);

    str got = "";
    while (true) {
        str c = n.recv(fd, 4096);
        if (c == ""){ break; }
        got = got + c;
        if (ss.len(got) > 40000){ break; }
    }
    n.close(fd);

    io.print("收到 " + ss.from_int(ss.len(got)) + " 字节：\n", "", false);
    io.print("--------------------------------\n", "", false);
    if (ss.len(got) > 1200){ io.print(ss.sub(got, 0, 1200) + "\n……（后面还有 " + ss.from_int(ss.len(got) - 1200) + " 字节）\n"); }
    else { io.print(got); }
    io.print("--------------------------------\n", "", false);
}
