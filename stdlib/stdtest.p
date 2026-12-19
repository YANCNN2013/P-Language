# ============================================================
#  stdtest.p —— 断言 / 迷你测试框架（纯 P）
#
#  每个断言打印一行，返回 1（通过）或 0（失败），记不记分由你决定：
#
#      import stdtest as t;
#      int64 p = 0;
#      p = p + t.eq_int(" fib(10)", 55, fib(10));
#      p = p + t.eq_str(" hello", "hi", "hi");
#      t.summary(p, 2);        # 第二个参数是断言总数
#
#  这个模块是拿自己的语言写自己的测试的样板。
# ============================================================

import stdio as io;
import stdmath as mt;

def void pass(str name){
    io.print("  ok   " + name);
    return NULL;
}

def void fail(str name, str detail){
    io.print("  FAIL " + name + "：" + detail);
    return NULL;
}

def int64 eq_int(str name, int64 got, int64 want){
    if(got == want){
        pass(name);
        return 1;
    }
    fail(name, "期望 " + want + "，实际 " + got);
    return 0;
}

def int64 eq_str(str name, str got, str want){
    if(got == want){
        pass(name);
        return 1;
    }
    fail(name, "期望 [" + want + "]，实际 [" + got + "]");
    return 0;
}

def int64 eq_float(str name, double got, double want){
    if(mt.abs(got - want) < 0.000001){
        pass(name);
        return 1;
    }
    fail(name, "期望 " + want + "，实际 " + got);
    return 0;
}

def int64 eq_bool(str name, bool got, bool want){
    if(got == want){
        pass(name);
        return 1;
    }
    fail(name, "期望 " + want + "，实际 " + got);
    return 0;
}

def int64 ok(str name, bool cond){
    if(cond){
        pass(name);
        return 1;
    }
    fail(name, "条件为假");
    return 0;
}

# pass_count 通过几条，total 一共断言几条
def void summary(int64 pass_count, int64 total){
    int64 fail_count = total - pass_count;
    io.print("");
    io.print("通过 " + pass_count + "，失败 " + fail_count);
    return NULL;
}
