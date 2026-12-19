import stdio as io;

def int64 pick(int64 x) {
    try {
        if (x > 0) {
            return x * 10;
        }
        raise Exception("x 不能是 0");
    } finally {
        io.print("  pick 的 finally");
    }
    return -1;
}

io.print("pick(3) = " + pick(3));

try {
    io.print(pick(0));
} except Exception as e {
    io.print("接住了：" + e.message);
}

def void loop() {
    int64 i = 0;
    while (i < 4) {
        i = i + 1;
        try {
            if (i == 2) { continue; }
            if (i == 3) { break; }
            io.print("  循环体 i=" + i);
        } finally {
            io.print("  循环的 finally i=" + i);
        }
        io.print("  循环体之后 i=" + i);
    }
    io.print("循环完 i=" + i);
}
loop();

def void nested() {
    try {
        try {
            raise Exception("内部");
        } except Exception as e {
            io.print("内层看到：" + e.message);
            raise;
        } finally {
            io.print("内层 finally");
        }
    } except Exception as e {
        io.print("外层看到：" + e.message);
    } finally {
        io.print("外层 finally");
    }
}
nested();

def int64 at(list lst, int64 i) {
    return lst[i];
}
try {
    io.print(at([1, 2, 3], 10));
} except Exception as e {
    io.print("越界：" + e.message);
}

def int64 only_finally(int64 x) {
    try {
        return x;
    } finally {
        io.print("  only_finally 的 finally");
    }
}
io.print("only_finally(8) = " + only_finally(8));

def int64 no_finally(int64 x) {
    try {
        return x + 1;
    } except Exception as e {
        io.print("不该来");
    }
    return -1;
}

try {
    io.print("no_finally(1) = " + no_finally(1));
    raise Exception("外层自己的异常");
} except Exception as e {
    io.print("接到：" + e.message);
}
io.print("活到最后");
