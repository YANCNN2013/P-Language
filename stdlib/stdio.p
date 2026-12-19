# ============================================================
#  stdio.p —— P 标准库：控制台输入输出（纯 P 实现）
#  底下只用到 sys 模块的原语：put / put_int / put_float / put_bool
#                            / flush / getline
# ============================================================
import sys;

# print 用重载区分类型：print(1) 走 int64 版，print("a") 走 str 版
# 参数就三个：值、end（结尾串）、flush（是否立刻刷新）
# 一行要拼多段内容用 + 拼，不需要变参（P 也没有变参）
def void print(str v, str end = "\n", bool flush = false){
    sys.put(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(int64 v, str end = "\n", bool flush = false){
    sys.put_int(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(double v, str end = "\n", bool flush = false){
    sys.put_float(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(uint64 v, str end = "\n", bool flush = false){
    sys.put_uint(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(long double v, str end = "\n", bool flush = false){
    sys.put_ldouble(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(bool v, str end = "\n", bool flush = false){
    sys.put_bool(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

# 列表：用下标和 len 自己遍历，不依赖任何编译器魔法
def void print(dict v, str end = "\n", bool flush = false){
    sys.put(sys.dict_text(v));   # 键值怎么显示由运行时定
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(list v, str end = "\n", bool flush = false){
    sys.put(sys.list_text(v));   # 元素怎么显示由运行时按类型定
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

# 读一行（去掉换行）；EOF 时返回 NULL
def void eprint(str v, str end = "\n"){
    sys.put_err(v);
    sys.put_err(end);
}

def str input(str prompt = ""){
    sys.put(prompt);
    sys.flush();
    return sys.getline();
}
