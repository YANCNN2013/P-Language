# ============================================================
#  stdmath.p —— 数学库（纯 P）
#
#  整数的部分全用 P 写：gcd、质数、整数开方（牛顿迭代）、幂…
#  浮点的开方/三角/对数没法自己算，这七个函数用 RunC 直接调 libm，
#  只有那一行是 C。
#
#  用法：import stdmath as mt;   mt.gcd(12, 18)
# ============================================================

# ---------------- 整数 ----------------

def int64 abs(int64 x){
    if(x < 0){
        return -x;
    }
    return x;
}

def int64 max(int64 a, int64 b){
    if(a > b){
        return a;
    }
    return b;
}

def int64 min(int64 a, int64 b){
    if(a < b){
        return a;
    }
    return b;
}

def int64 clamp(int64 v, int64 lo, int64 hi){
    if(v < lo){
        return lo;
    }
    if(v > hi){
        return hi;
    }
    return v;
}

def int64 sign(int64 x){
    if(x < 0){
        return -1;
    }
    if(x > 0){
        return 1;
    }
    return 0;
}

def int64 gcd(int64 a, int64 b){
    if(a < 0){
        a = -a;
    }
    if(b < 0){
        b = -b;
    }
    while(b != 0){
        int64 t = a % b;
        a = b;
        b = t;
    }
    return a;
}

def int64 lcm(int64 a, int64 b){
    if(a == 0 or b == 0){
        return 0;
    }
    return abs(a / gcd(a, b) * b);
}

# 整数幂；指数为负返回 0（整除的世界里没有负次幂）
def int64 pow_int(int64 base, int64 exp){
    if(exp < 0){
        return 0;
    }
    int64 r = 1;
    int64 i = 0;
    while(i < exp){
        r = r * base;
        i = i + 1;
    }
    return r;
}

def int64 fact(int64 n){
    if(n < 0){
        return 0;
    }
    int64 r = 1;
    int64 i = 2;
    while(i <= n){
        r = r * i;
        i = i + 1;
    }
    return r;
}

def bool is_prime(int64 n){
    if(n < 2){
        return false;
    }
    if(n % 2 == 0){
        return n == 2;
    }
    int64 i = 3;
    while(i * i <= n){
        if(n % i == 0){
            return false;
        }
        i = i + 2;
    }
    return true;
}

# 牛顿迭代求整数平方根（向下取整）
def int64 isqrt(int64 n){
    if(n < 0){
        return -1;
    }
    if(n < 2){
        return n;
    }
    int64 x = n;
    int64 y = (x + 1) // 2;
    while(y < x){
        x = y;
        y = (x + n // x) // 2;
    }
    return x;
}

# 第 n 个斐波那契数（迭代，不递归）
def int64 fib(int64 n){
    int64 a = 0;
    int64 b = 1;
    int64 i = 0;
    while(i < n){
        int64 t = a + b;
        a = b;
        b = t;
        i = i + 1;
    }
    return a;
}


# ---------------- 浮点：这几个只能靠 libm ----------------

def double abs(double x){
    if(x < 0.0){
        return -x;
    }
    return x;
}

def double sqrt(double x){
    RunC("return sqrt(%[x]);", : : "r" x);
}

def double pow(double x, double y){
    RunC("return pow(%[x], %[y]);", : : "r" x, "r" y);
}

def double sin(double x){
    RunC("return sin(%[x]);", : : "r" x);
}

def double cos(double x){
    RunC("return cos(%[x]);", : : "r" x);
}

def double tan(double x){
    RunC("return tan(%[x]);", : : "r" x);
}

def double atan2(double y, double x){
    RunC("return atan2(%[y], %[x]);", : : "r" y, "r" x);
}

def double log(double x){
    RunC("return log(%[x]);", : : "r" x);
}

def double exp(double x){
    RunC("return exp(%[x]);", : : "r" x);
}


# ---------------- 浮点到整数 ----------------

def int64 floor(double x){
    int64 t = x;
    if(x < 0.0 and t * 1.0 != x){
        t = t - 1;
    }
    return t;
}

def int64 ceil(double x){
    int64 t = x;
    if(x > 0.0 and t * 1.0 != x){
        t = t + 1;
    }
    return t;
}

def int64 round(double x){
    return floor(x + 0.5);
}


# ---------------- 常量与角度 ----------------
#
#  库文件里不能有全局变量，但类可以有 static 字段——它就是"这个类自己的一份存储"。
#  所以常量放这里：mt.pi() 是老写法，mt.Math.PI 是新的直接读法。

class Math {
    static double PI = 3.141592653589793;
    static double E = 2.718281828459045;
    static double DEG2RAD = 0.017453292519943295;
    static double RAD2DEG = 57.29577951308232;
}

def double pi(){
    return Math.PI;
}

def double e(){
    return Math.E;
}

def double deg2rad(double d){
    return d * Math.DEG2RAD;
}

def double rad2deg(double r){
    return r * Math.RAD2DEG;
}
