# ============================================================
#  stdbase.p —— 进制转换（纯 P）
#
#      import stdbase as nb;
#      nb.to_hex(255)          # "ff"
#      nb.to_hex_u(255)        # "FF"
#      nb.to_bin(5)            # "101"
#      nb.to_base(255, 36)     # "73"
#      nb.from_base("ff", 16)  # 255
#
#  支持 2..36 进制，负号会保留。
# ============================================================

import stdstr as st;

# 一位数字 -> 字符
def str digit_of(int64 d, bool upper){
    if(d < 10){
        return st.chr(48 + d);
    }
    if(upper){
        return st.chr(55 + d);
    }
    return st.chr(87 + d);
}

# 字符 -> 一位数字；看不懂的返回 -1
def int64 value_of(int64 c){
    if(c >= 48 and c <= 57){
        return c - 48;
    }
    if(c >= 97 and c <= 122){
        return c - 87;
    }
    if(c >= 65 and c <= 90){
        return c - 55;
    }
    return -1;
}

def str to_base(int64 v, int64 base){
    return to_base_case(v, base, false);
}

def str to_base_u(int64 v, int64 base){
    return to_base_case(v, base, true);
}

def str to_base_case(int64 v, int64 base, bool upper){
    if(base < 2 or base > 36){
        return "";
    }
    if(v == 0){
        return "0";
    }
    bool neg = v < 0;
    int64 x = v;
    if(neg){
        x = -x;
    }
    str out = "";
    while(x > 0){
        out = digit_of(x % base, upper) + out;
        x = x // base;
    }
    if(neg){
        out = "-" + out;
    }
    return out;
}

def str to_bin(int64 v){
    return to_base(v, 2);
}

def str to_oct(int64 v){
    return to_base(v, 8);
}

def str to_hex(int64 v){
    return to_base(v, 16);
}

def str to_hex_u(int64 v){
    return to_base_u(v, 16);
}

def str to_dec(int64 v){
    return "" + v;
}

def int64 from_base(str s, int64 base){
    if(base < 2 or base > 36){
        return 0;
    }
    int64 n = st.len(s);
    int64 i = 0;
    bool neg = false;
    if(n > 0 and st.ord(s, 0) == 45){
        neg = true;
        i = 1;
    }
    int64 v = 0;
    while(i < n){
        int64 d = value_of(st.ord(s, i));
        if(d < 0 or d >= base){
            break;
        }
        v = v * base + d;
        i = i + 1;
    }
    if(neg){
        return -v;
    }
    return v;
}

def int64 from_bin(str s){
    return from_base(s, 2);
}

def int64 from_oct(str s){
    return from_base(s, 8);
}

# 认 "0x" / "0X" 前缀
def int64 from_hex(str s){
    if(st.starts_with(s, "0x") or st.starts_with(s, "0X")){
        return from_base(st.sub(s, 2), 16);
    }
    return from_base(s, 16);
}

def int64 from_dec(str s){
    return from_base(s, 10);
}
