# 列表（append / remove / sort / len 全是 stdlib/stdlist.p 里的 P 代码）
import stdio as io;
import stdlist as sl;

list l = [3, 1, 2];
sl.append(l, 9, 0);
io.print(l);
io.print("len=" + sl.len(l));
sl.sort(l, "up");
io.print(l);
sl.sort(l, "down");
io.print(l);
io.print("remove=" + sl.remove(l, 1, 0));
io.print(l);
l[0] = 42;
io.print("l[0]=" + l[0]);
io.print(l);
