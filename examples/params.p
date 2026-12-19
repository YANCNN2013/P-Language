# params.p —— 参数表的四种身份：普通 / 强制位置(/) / 强制关键字(*) / *args
import stdio as io;
import stdlist as sl;

# a、b 只能按位置传（它们写在 / 前面）
# c 位置、关键字都行，有默认值
# d 只能按关键字传（它写在 * 后面）
def int64 f(int64 a, int64 b = 2, /, str c = "C", *, str d = "D") {
    io.print("f(" + a + ", " + b + ", " + c + ", " + d + ")");
    return a + b;
}

# 多余的位置实参全进 args
def int64 sum(int64 first, *args) {
    double s = first;
    int64 i = 0;
    while (i < sl.len(args)) {
        s = s + args[i];
        i = i + 1;
    }
    io.print("sum(" + first + ", *" + sl.len(args) + ") = " + s);
    return s;
}

class Rect {
    int64 w;
    int64 h;

    def Rect(int64 w, int64 h = 1, *, str name = "rect") {
        self.w = w;
        self.h = h;
        io.print("Rect " + name + ": " + w + "x" + h);
    }

    def int64 area(int64 scale = 1, /, int64 bonus = 0) {
        return self.w * self.h * scale + bonus;
    }
}

io.print("=== 1. 默认值 ===");
f(1);
f(1, 9);

io.print("=== 2. 可选位置参数 ===");
f(1, 9, "x");

io.print("=== 3. 关键字 ===");
f(1, 9, "x", d="y");
f(1, 9, d="z");

io.print("=== 4. *args ===");
sum(1);
sum(1, 2);
sum(1, 2, 3, 4);

io.print("=== 5. 类里也一样 ===");
Rect a = Rect(3);
Rect b = Rect(3, 4);
Rect c = Rect(3, 4, name="box");
io.print(a.area());
io.print(a.area(10));
io.print(a.area(10, bonus=7));

io.print("=== 6. 想写错？编译器会说清楚 ===");
# f(a=1);              -> 参数 'a' 只能按位置传（它写在 '/' 前面）
# f(1, 2, "x", "y");   -> 位置实参最多 3 个，给了 4 个
# sum(1, "s");         -> *args 收的是 list，而 list 只存数字
