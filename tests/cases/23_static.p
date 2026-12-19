import stdio as io;

class Counter {
    static int64 total = 0;
    static str NAME = "counter";
    int64 mine;

    def Counter(int64 n) {
        self.mine = n;
        Counter.total = Counter.total + n;
    }

    def int64 share() {
        return Counter.total;
    }
}

class Math {
    static double PI = 3.141592653589793;
}

Counter a = Counter(3);
Counter b = Counter(4);
io.print("实例自己的 = " + a.mine + " / " + b.mine);
io.print("类共享的   = " + Counter.total);
io.print("方法里读   = " + a.share());
b.mine = 10;
io.print("改实例不影响共享 = " + Counter.total + " vs " + a.share());
io.print("静态字符串 = " + Counter.NAME);
io.print("静态 double = " + Math.PI);
Counter.total = 100;
io.print("从外面赋值 = " + a.share());
