import stdio as io;

# ---------------- 1. 带构造函数的类 ----------------
class Fraction {
    int64 up;
    int64 down;

    def Fraction(int64 up, int64 down) {   # 构造函数：名字等于类名，不写返回类型
        self.up = up;
        self.down = down;
    }

    def Fraction mul(Fraction o) {
        return Fraction(self.up * o.up, self.down * o.down);
    }

    def str tostr() {
        return self.up + "/" + self.down;
    }
}

# ---------------- 2. 不写构造函数，字段可以带初值 ----------------
class Counter {
    static int64 created = 0;    # 静态字段：所有 Counter 共用这一份
    int64 n;
    str name = "counter";

    def Counter() {
        Counter.created = Counter.created + 1;
    }

    def void inc() {
        self.n = self.n + 1;
    }

    def int64 value() {
        return self.n;
    }
}

# ---------------- 3. 字段是另一个类的实例 ----------------
class Pair {
    Counter first;
    Counter second;

    def int64 total() {
        return self.first.value() + self.second.value();
    }
}

Fraction f = Fraction(3, 4);
Fraction g = Fraction(2, 5);
io.print(f.tostr() + " * " + g.tostr() + " = " + f.mul(g).tostr());

Counter c = Counter();
c.inc();
c.inc();
c.inc();
io.print(c.name + " = " + c.value());

Pair p = Pair();
p.first = Counter();
p.second = Counter();
p.second.inc();
p.second.inc();
io.print("pair.total = " + p.total());
io.print("一共造过 " + Counter.created + " 个 Counter");
