import stdio as io;

# 类还能嵌套：字段本身就是一个类的实例（指针）
class Node {
    int64 v;
    Node next;

    def Node(int64 v) {
        self.v = v;
    }

    def void show() {
        io.print("Node(" + self.v + ")");
    }
}

# 类当参数、当返回值都可以
def int64 sum_v(Node a, Node b) {
    return a.v + b.v;
}

def Node tail(Node a, Node b) {
    a.next = b;
    return a.next;
}

Node a = Node(1);
Node b = Node(2);
a.next = b;
io.print("a.v=" + a.v + " a.next.v=" + a.next.v);
io.print("sum_v=" + sum_v(a, b));

Node t = tail(Node(10), Node(20));
t.show();

# 赋值是别名，不是拷贝：c 和 a 指向同一个对象
Node c = a;
c.v = 99;
io.print("改 c 之后 a.v=" + a.v);

# 方法重载
class Box {
    int64 n;

    def Box(int64 n) {
        self.n = n;
    }

    def int64 get() {
        return self.n;
    }

    def int64 get(int64 mul) {
        return self.n * mul;
    }
}

Box box = Box(6);
io.print("get()=" + box.get() + " get(7)=" + box.get(7));

# 链式：调用结果直接接着取字段/调方法
class Frac {
    int64 up;
    int64 down;

    def Frac(int64 up, int64 down) {
        self.up = up;
        self.down = down;
    }

    def Frac mul(Frac o) {
        return Frac(self.up * o.up, self.down * o.down);
    }

    def str tostr() {
        return self.up + "/" + self.down;
    }
}

Frac f1 = Frac(1, 2);
Frac f2 = Frac(3, 4);
io.print(f1.mul(f2).tostr());
io.print("临时对象的字段: " + Frac(5, 6).up);
io.print("嵌套对象的字段: " + a.next.v);
