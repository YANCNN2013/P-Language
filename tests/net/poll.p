# net.poll / poll_at 的语义：没人连 → 0；自己连自己 → 监听口可读
# 端口写死 18095，跟 run.sh 里的用法对齐

import stdio as io;
import stdstr as ss;
import net as n;

n.net_start();
int64 srv = n.listen(18095);
if (srv == 0) {
    io.print("listen=0\n", "", true);
    return 1;
}
io.print("listen=1\n", "", true);

int64 list one = [];
one[0] = srv;
int64 k0 = n.poll(one, 100);
io.print("empty=" + ss.from_int(k0) + "\n", "", true);

int64 c = n.connect("127.0.0.1", 18095);
if (c == 0) { io.print("connect=0\n", "", true); return 1; }
int64 k1 = n.poll(one, 500);
io.print("ready=" + ss.from_int(k1) + "\n", "", true);

int64 hit = 0;
if (k1 > 0) {
    if (n.poll_at(0) == srv) { hit = 1; }
}
io.print("hit=" + ss.from_int(hit) + "\n", "", true);

int64 a = n.accept(srv, 0);
io.print("acc=" + ss.from_int(a != 0) + "\n", "", true);

n.close(c);
if (a != 0) { n.close(a); }
n.close(srv);
