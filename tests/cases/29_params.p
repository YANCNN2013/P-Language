# 29_params.p —— 参数表的四种身份：普通 / 强制位置(/) / 强制关键字(*) / *args
import stdio as io;
import stdlist as sl;

def int64 f(int64 a, int64 b = 2, /, str c = "C", *, str d = "D") {
    io.print("f: " + a + " " + b + " " + c + " " + d);
    return a + b;
}

def int64 mix(int64 first, *args) {
    int64 s = first;
    int64 i = 0;
    while (i < sl.len(args)) { s = s + args[i]; i = i + 1; }
    return s;
}

class Point {
    int64 x;
    int64 y;

    def Point(int64 x, int64 y = 0, *, str tag = "p") {
        self.x = x;
        self.y = y;
        io.print("ctor " + x + "," + y + " tag=" + tag);
    }

    def int64 add(int64 d = 1, /, int64 e = 0) { return self.x + self.y + d + e; }
}

io.print("--- 默认值 ---");
io.print(f(1));
io.print(f(1, 9));
io.print("--- 按位置给可选参数 ---");
io.print(f(1, 9, "x"));
io.print("--- 关键字 ---");
io.print(f(1, 9, "x", d="y"));
io.print(f(1, 9, d="z"));
io.print("--- *args ---");
io.print(mix(1));
io.print(mix(1, 2));
io.print(mix(1, 2, 3, 4));
io.print("--- 类 ---");
Point p = Point(1);
Point q = Point(1, 2);
Point r = Point(1, 2, tag="t");
io.print(p.add());
io.print(p.add(10));
io.print(p.add(10, e=5));
io.print("混起来: " + mix(1, 2, 3) + " 个起头");
