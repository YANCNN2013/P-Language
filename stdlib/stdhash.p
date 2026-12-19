# ============================================================
#  stdhash.p —— 哈希（纯 P）
#
#  三个经典字符串哈希 + 一个整数混合器，全都只用 P 的算术和
#  stdbit.p 的位运算——因为 P 没有 & | ^ << >>，那些都在 stdbit 里
#  用 % 2 和 // 2 一位一位算出来的。
#
#  用法：
#      import stdhash as hs;
#      hs.fnv1a("hello")      # 0x4f9f2cab = 1335831723
#      hs.crc32("hello")      # 0x3610a686 = 907060870
# ============================================================

import stdstr as st;
import stdbit as b;

# FNV-1a 32 位
def int64 fnv1a(str s){
    int64 h = 2166136261;
    int64 i = 0;
    int64 n = st.len(s);
    while(i < n){
        h = b.bxor(h, st.ord(s, i));
        h = (h * 16777619) % 4294967296;
        i = i + 1;
    }
    return h;
}

# djb2（Dan Bernstein 那个）
def int64 djb2(str s){
    int64 h = 5381;
    int64 i = 0;
    int64 n = st.len(s);
    while(i < n){
        h = (h * 33 + st.ord(s, i)) % 4294967296;
        i = i + 1;
    }
    return h;
}

# CRC-32（IEEE 802.3，多项式 0xEDB88320，逐位算，不用查表）
def int64 crc32(str s){
    int64 crc = 4294967295;
    int64 i = 0;
    int64 n = st.len(s);
    while(i < n){
        crc = b.bxor(crc, st.ord(s, i));
        int64 k = 0;
        while(k < 8){
            if(crc % 2 == 1){
                crc = b.bxor(crc // 2, 3988292384);
            }
            else {
                crc = crc // 2;
            }
            k = k + 1;
        }
        i = i + 1;
    }
    return b.bxor(crc, 4294967295);
}

# 32 位整数混合（Thomas Wang 的 mix 思想，打散低位）
def int64 mix32(int64 x){
    int64 h = x % 4294967296;
    if(h < 0){
        h = -h;
    }
    h = b.bxor(b.bxor(h, 61), h // 65536);
    h = (h + h * 8) % 4294967296;
    h = b.bxor(h, h // 16);
    h = (h * 668265261) % 4294967296;
    h = b.bxor(h, h // 32768);
    return h;
}

# 整数对：把 v 混进已有的哈希值里，做哈希表时用
def int64 combine(int64 h, int64 v){
    return b.bxor((h * 33) % 4294967296, mix32(v));
}

# 默认哈希：FNV-1a 再跟长度搅一下，短串不容易撞
def int64 hash(str s){
    return b.bxor(fnv1a(s), (st.len(s) * 2654435761) % 4294967296);
}

# 取模到 [0, m)
def int64 bucket(str s, int64 m){
    if(m <= 0){
        return 0;
    }
    return hash(s) % m;
}
