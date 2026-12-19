# ============================================================
#  stdbit.p —— 位运算（纯 P）
#
#  P 没有 & | ^ << >> 这些符号，但位运算本身不需要特殊语法：
#  拿 % 2 取一位、拿 / 2 右移一位，一位一位算就行。
#  慢是慢一点，但随机数、哈希这些库就能全部用 P 写出来。
#
#  约定：只处理非负整数，位宽按 32 位用（掩码 4294967295）。
# ============================================================

def int64 mask32(){
    return 4294967295;
}

# 2 的 n 次方
def int64 pow2(int64 n){
    int64 r = 1;
    int64 i = 0;
    while(i < n){
        r = r * 2;
        i = i + 1;
    }
    return r;
}

def int64 band(int64 a, int64 b){
    int64 r = 0;
    int64 bit = 1;
    while(a > 0 and b > 0){
        if(a % 2 == 1 and b % 2 == 1){
            r = r + bit;
        }
        a = a // 2;
        b = b // 2;
        bit = bit * 2;
    }
    return r;
}

def int64 bor(int64 a, int64 b){
    int64 r = 0;
    int64 bit = 1;
    while(a > 0 or b > 0){
        if(a % 2 == 1 or b % 2 == 1){
            r = r + bit;
        }
        a = a // 2;
        b = b // 2;
        bit = bit * 2;
    }
    return r;
}

def int64 bxor(int64 a, int64 b){
    int64 r = 0;
    int64 bit = 1;
    while(a > 0 or b > 0){
        if((a % 2) != (b % 2)){
            r = r + bit;
        }
        a = a // 2;
        b = b // 2;
        bit = bit * 2;
    }
    return r;
}

# 左移（可能超过 32 位，用的时候自己 band 一下）
def int64 shl(int64 a, int64 n){
    return (a * pow2(n)) % 4294967296;
}

# 右移
def int64 shr(int64 a, int64 n){
    return a // pow2(n);
}

# 按 32 位取反
def int64 bnot32(int64 a){
    return 4294967295 - (a % 4294967296);
}

# 取第 n 位
def int64 bit(int64 a, int64 n){
    return (a // pow2(n)) % 2;
}

# 一共几个二进制位
def int64 popcount(int64 a){
    int64 c = 0;
    while(a > 0){
        c = c + a % 2;
        a = a // 2;
    }
    return c;
}
