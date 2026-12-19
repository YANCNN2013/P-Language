# 异常与继承：examples/exceptions.p
import stdio as io;

# 自己的异常：继承内建的 Exception，随便加字段
class DivErr(Exception) {
    int64 a;
    int64 b;
    def DivErr(str message, int64 a, int64 b) {
        self.message = message;
        self.a = a;
        self.b = b;
    }
    def str tostr() {
        return "DivErr: " + self.message + "（" + self.a + " / " + self.b + "）";
    }
}

class NetErr(Exception) {
    int64 code;
    def NetErr(str message, int64 code) {
        self.message = message;
        self.code = code;
    }
}

def int64 divide(int64 a, int64 b) {
    if (b == 0) {
        raise DivErr("不能除以零", a, b);
    }
    return a // b;
}

def void fetch(int64 tries) {
    if (tries > 0) {
        raise NetErr("连接超时", 408);
    }
    io.print("拿到了数据");
}

io.print("=== 1. 基本 try / except / finally ===");
try {
    io.print("10 / 2 = " + divide(10, 2));
    io.print("10 / 0 = " + divide(10, 0));
} except DivErr as e {
    io.print(e.tostr());
} finally {
    io.print("finally 一定跑");
}

io.print("");
io.print("=== 2. 按类型分别接 ===");
try {
    fetch(1);
} except NetErr as e {
    io.print("网络错误 " + e.code + "：" + e.message);
} except Exception as e {
    io.print("别的错：" + e.message);
}

io.print("");
io.print("=== 3. 运行时错误也是异常 ===");
try {
    list nums = [1, 2, 3];
    io.print("nums[9] = " + nums[9]);
} except Exception as e {
    io.print("接住了：" + e.message);
}

io.print("");
io.print("=== 4. finally 和 return 的先后 ===");
def int64 twice(int64 x) {
    try {
        return x * 2;
    } finally {
        io.print("  twice 的 finally 先跑");
    }
}
io.print("twice(21) = " + twice(21));

io.print("");
io.print("=== 5. 重抛：这层处理不了就交上去 ===");
def void layer2() {
    try {
        raise Exception("底层坏了");
    } except Exception as e {
        io.print("  layer2 记了一笔日志");
        raise;
    }
}
try {
    layer2();
} except Exception as e {
    io.print("最外层收到：" + e.message);
}
