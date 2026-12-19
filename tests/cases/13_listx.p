# stdlist 的统计与查找
import stdio as io;
import stdlist as sl;

list a = [5, 3, 9, 1, 7, 2];
sl.sort(a, "up");
io.print(a);
io.print("sum=" + sl.sum(a) + " avg=" + sl.avg(a) + " max=" + sl.max(a) + " min=" + sl.min(a));
io.print("index_of(7)=" + sl.index_of(a, 7) + " index_of(8)=" + sl.index_of(a, 8) + " contains(9)=" + sl.contains(a, 9));
sl.reverse(a);
io.print(a);
io.print(sl.slice(a, 1, 4));
io.print(sl.slice(a, 2));
io.print(sl.slice(a, 10));
io.print(sl.sum([]) + " " + sl.max([]) + " " + sl.avg([]));
