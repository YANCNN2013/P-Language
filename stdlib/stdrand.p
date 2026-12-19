# ============================================================
#  stdrand.p —— 随机数：Mersenne Twister（MT19937），纯 P
#
#  状态是你自己拿着的一个列表：625 个数，第 0 个是游标，后面 624 个是
#  MT 的 624 个字。想要几路互不干扰的随机流都行。
#
#      import stdrand as rd;
#      list rng = rd.new();        # 用时间做种子：每次跑都不一样
#      list fixed = rd.new(42);    # 固定种子：可复现
#      rd.range(rng, 1, 6)         # 掷骰子
#      rd.shuffle(rng, deck)       # 原地洗牌
#
#  MT 里全是 32 位的异或、移位、掩码，P 没有这些符号，所以位运算放在
#  stdbit.p 里用 % 2 和 / 2 一位一位算。慢是慢，但一行 C 都没有。
# ============================================================

import sys;
import stdtime as tm;
import stdbit as b;

# 不给种子就用时间，见下面的 seed_from_time()
def list new(){
    return new(seed_from_time());
}

# 标准 MT19937 的 init_genrand：同样的种子必然给出同样的序列
def list new(int64 seed){
    list box = [];
    int64 i = 0;
    while(i <= 624){
        box[i] = 0;
        i = i + 1;
    }
    int64 s = seed % 4294967296;
    if(s < 0){
        s = -s;
    }
    if(s == 0){
        s = 1;
    }
    box[1] = s;
    i = 1;
    while(i < 624){
        int64 prev = box[i];
        int64 x = b.bxor(prev, prev // 1073741824);      # prev ^ (prev >> 30)
        box[i + 1] = (1812433253 * x + i) % 4294967296;
        i = i + 1;
    }
    box[0] = 624;                                     # 游标用尽，第一次取数先 twist
    return box;
}

# 时间的后几位 + CPU 时钟的低位 + 调用序号，再搅一下。
# 直接拿秒数当种子，前面几位太迟钝（几小时才动一次），所以只取后 5 位。
def int64 seed_from_time(){
    int64 s = tm.now() % 100000;          # 秒的后 5 位，约 27 小时一轮
    s = s * 1000 + tm.ticks() % 1000;   # 再掺进亚秒级变化
    s = (s + call_counter() * 7919) % 2147483647;
    s = (s * 2654435761) % 2147483647;  # 黄金比例散开，避免相邻种子给出相似序列
    if(s < 0){
        s = -s;
    }
    if(s == 0){
        s = 1;
    }
    return s;
}

# 每调用一次就 +1。RunC 里的 static 局部变量跨调用保留，
# 保证同一毫秒里连着开两条流也不会撞种子。
def int64 call_counter(){
    RunC("""
           static unsigned long long n = 0;
           n = n + 1;
           return (long long)n;
           """);
}

# 一次转 624 个字（MT 的 twist）
def void twist(list box){
    int64 i = 0;
    while(i < 624){
        int64 nx = i + 1;
        if(nx >= 624){
            nx = 0;
        }
        # y = (mt[i] & 0x80000000) | (mt[i+1] & 0x7fffffff)
        int64 y = (box[i + 1] // 2147483648) * 2147483648 + box[nx + 1] % 2147483648;
        int64 m = i + 397;
        if(m >= 624){
            m = m - 624;
        }
        int64 v = b.bxor(box[m + 1], y // 2);
        if(y % 2 == 1){
            v = b.bxor(v, 2567483615);                # ^ 0x9908b0df
        }
        box[i + 1] = v;
        i = i + 1;
    }
    box[0] = 0;
}

# 一个 32 位随机数
def int64 next32(list box){
    if(box[0] >= 624){
        twist(box);
    }
    int64 y = box[box[0] + 1];
    box[0] = box[0] + 1;
    y = b.bxor(y, y // 2048);                              # y ^= y >> 11
    y = b.bxor(y, b.band(b.shl(y, 7), 2636928640));       # y ^= (y << 7) & 0x9d2c5680
    y = b.bxor(y, b.band(b.shl(y, 15), 4022730752));      # y ^= (y << 15) & 0xefc60000
    y = b.bxor(y, y // 262144);                            # y ^= y >> 18
    return y;
}

# 0..32767，取高位
def int64 next(list box){
    return (next32(box) // 65536) % 32768;
}

# 0..2^30-1，两次抽取拼成 30 位
def int64 next30(list box){
    return next(box) * 32768 + next(box);
}

# [lo, hi] 闭区间
def int64 range(list box, int64 lo, int64 hi){
    int64 t;
    if(hi < lo){
        t = lo;
        lo = hi;
        hi = t;
    }
    int64 span = hi - lo + 1;
    if(span <= 32768){
        return lo + next(box) % span;
    }
    return lo + next30(box) % span;
}

# [0, 1) 的小数，30 位精度
def double float01(list box){
    return next30(box) / 1073741824.0;
}

def bool chance(list box, double p){
    return float01(box) < p;
}

# 原地洗牌（Fisher-Yates）
def void shuffle(list box, list lst){
    int64 i = sys.len(lst) - 1;
    while(i > 0){
        int64 j = range(box, 0, i);
        double t = lst[i];
        lst[i] = lst[j];
        lst[j] = t;
        i = i - 1;
    }
    return NULL;
}

# 从列表里随机拿一个
def double pick(list box, list lst){
    int64 n = sys.len(lst);
    if(n == 0){
        return 0;
    }
    return lst[range(box, 0, n - 1)];
}
