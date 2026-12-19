import stdio as io;

class DivErr(Exception) {
    int64 a;
    int64 b;
    def DivErr(str message, int64 a, int64 b) {
        self.message = message;
        self.a = a;
        self.b = b;
    }
    def str tostr() {
        return "DivErr: " + self.message;
    }
}

def int64 divide(int64 a, int64 b) {
    if (b == 0) {
        raise DivErr("不能除以零", a, b);
    }
    return a // b;
}

io.print(divide(7, 2));

try {
    io.print(divide(1, 0));
} except DivErr as e {
    io.print(e.tostr());
    io.print("a=" + e.a + "，b=" + e.b);
} finally {
    io.print("finally 一定会跑");
}

try {
    raise Exception("普通异常");
} except DivErr as e {
    io.print("不该走到这");
} except Exception as e {
    io.print("接住：" + e.message);
}

try {
    int64 z = 0;
    io.print(10 // z);
} except Exception as e {
    io.print("运行时改抛异常：" + e.message);
}

io.print("结束");
