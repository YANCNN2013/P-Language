# ============================================================
#  stdstr.p —— 字符串库（纯 P）
#
#  只有最前面四个函数用了 RunC：C 的字符串是裸指针，取长度、
#  取某个字符、切一段，这三件事离开指针做不了。
#  往上一层（大小写、修剪、查找、替换、数字解析…）全是 P 写的。
#
#  用法：import stdstr as st;   st.upper("abc")
# ============================================================

# ---------------- 基底：唯一碰 C 的几行 ----------------

def int64 len(str s){
    RunC("return %[s] ? (long long)strlen(%[s]) : 0;", : : "r" s);
}

# 第 i 个字符的 ASCII 码；越界返回 -1
def int64 ord(str s, int64 i){
    RunC("""
           long long n = %[s] ? (long long)strlen(%[s]) : 0;
           if (%[i] < 0 || %[i] >= n) return -1;
           return (long long)(unsigned char)%[s][%[i]];
           """, : : "r" s, "r" i);
}

# 一个字符码变成长度 1 的字符串
def str chr(int64 c){
    RunC("char b[2]; b[0] = (char)%[c]; b[1] = 0; return p_dup(b);", : : "r" c);
}

# 取 [start, end) 这一截；end 省略或越界就取到末尾；反过来就返回空串
def str sub(str s, int64 start, int64 end = -1){
    RunC("""
           long long n = %[s] ? (long long)strlen(%[s]) : 0;
           long long a = %[start], b = %[end];
           if (a < 0) a = 0;
           if (a > n) a = n;
           if (b < 0 || b > n) b = n;
           if (b < a) b = a;
           char *r = (char *)p_mem((size_t)(b - a + 1));
           memcpy(r, %[s] + a, (size_t)(b - a));
           r[b - a] = 0;
           return r;
           """, : : "r" s, "r" start, "r" end);
}


# ---------------- 大小写 ----------------

def str upper(str s){
    str out = "";
    int64 i = 0;
    int64 n = len(s);
    while(i < n){
        int64 c = ord(s, i);
        if(c >= 97 and c <= 122){
            out = out + chr(c - 32);
        }
        else {
            out = out + chr(c);
        }
        i = i + 1;
    }
    return out;
}

def str lower(str s){
    str out = "";
    int64 i = 0;
    int64 n = len(s);
    while(i < n){
        int64 c = ord(s, i);
        if(c >= 65 and c <= 90){
            out = out + chr(c + 32);
        }
        else {
            out = out + chr(c);
        }
        i = i + 1;
    }
    return out;
}

def str reverse(str s){
    str out = "";
    int64 i = len(s) - 1;
    while(i >= 0){
        out = out + chr(ord(s, i));
        i = i - 1;
    }
    return out;
}


# ---------------- 前后空白 ----------------

def str ltrim(str s){
    int64 i = 0;
    int64 n = len(s);
    while(i < n){
        int64 c = ord(s, i);
        if(c == 32 or c == 9 or c == 10 or c == 13){
            i = i + 1;
        }
        else {
            break;
        }
    }
    return sub(s, i);
}

def str rtrim(str s){
    int64 n = len(s);
    while(n > 0){
        int64 c = ord(s, n - 1);
        if(c == 32 or c == 9 or c == 10 or c == 13){
            n = n - 1;
        }
        else {
            break;
        }
    }
    return sub(s, 0, n);
}

def str trim(str s){
    return rtrim(ltrim(s));
}


# ---------------- 查找 ----------------

# 从 start 开始找 p，返回下标；找不到 -1
def int64 find(str s, str p, int64 start = 0){
    int64 n = len(s);
    int64 m = len(p);
    int64 i = start;
    if(i < 0){
        i = 0;
    }
    if(m == 0){
        if(i > n){
            return n;
        }
        return i;
    }
    while(i + m <= n){
        int64 j = 0;
        bool hit = true;
        while(j < m){
            if(ord(s, i + j) != ord(p, j)){
                hit = false;
                break;
            }
            j = j + 1;
        }
        if(hit){
            return i;
        }
        i = i + 1;
    }
    return -1;
}

def bool contains(str s, str p){
    return find(s, p) >= 0;
}

def bool starts_with(str s, str p){
    if(len(p) > len(s)){
        return false;
    }
    return sub(s, 0, len(p)) == p;
}

def bool ends_with(str s, str p){
    int64 n = len(s);
    int64 m = len(p);
    if(m > n){
        return false;
    }
    return sub(s, n - m, n) == p;
}

def int64 count(str s, str p){
    if(len(p) == 0){
        return 0;
    }
    int64 c = 0;
    int64 i = find(s, p, 0);
    while(i >= 0){
        c = c + 1;
        i = find(s, p, i + len(p));
    }
    return c;
}


# ---------------- 拼接与替换 ----------------

def str repeat(str s, int64 n){
    str out = "";
    int64 i = 0;
    while(i < n){
        out = out + s;
        i = i + 1;
    }
    return out;
}

def str replace(str s, str from, str to){
    if(len(from) == 0){
        return s;
    }
    str out = "";
    int64 i = 0;
    int64 n = len(s);
    while(i < n){
        if(sub(s, i, i + len(from)) == from){
            out = out + to;
            i = i + len(from);
        }
        else {
            out = out + chr(ord(s, i));
            i = i + 1;
        }
    }
    return out;
}

# 左边补到宽度 w
def str pad_left(str s, int64 w, str ch = " "){
    int64 n = len(s);
    if(n >= w){
        return s;
    }
    int64 need = w - n;
    str pad = "";
    while(need > 0){
        pad = pad + ch;
        need = need - 1;
    }
    return pad + s;
}


# ---------------- 转数字 ----------------

def int64 to_int(str s){
    str t = trim(s);
    int64 n = len(t);
    int64 i = 0;
    bool neg = false;
    if(i < n){
        int64 c = ord(t, i);
        if(c == 45){
            neg = true;
            i = i + 1;
        }
        elif(c == 43){
            i = i + 1;
        }
    }
    int64 v = 0;
    while(i < n){
        int64 c = ord(t, i);
        if(c < 48 or c > 57){
            break;
        }
        v = v * 10 + (c - 48);
        i = i + 1;
    }
    if(neg){
        return -v;
    }
    return v;
}

def double to_float(str s){
    str t = trim(s);
    int64 n = len(t);
    int64 i = 0;
    bool neg = false;
    if(i < n){
        int64 c = ord(t, i);
        if(c == 45){
            neg = true;
            i = i + 1;
        }
        elif(c == 43){
            i = i + 1;
        }
    }
    double v = 0.0;
    while(i < n){
        int64 c = ord(t, i);
        if(c < 48 or c > 57){
            break;
        }
        v = v * 10.0 + (c - 48);
        i = i + 1;
    }
    if(i < n and ord(t, i) == 46){
        i = i + 1;
        double scale = 0.1;
        while(i < n){
            int64 c = ord(t, i);
            if(c < 48 or c > 57){
                break;
            }
            v = v + (c - 48) * scale;
            scale = scale * 0.1;
            i = i + 1;
        }
    }
    if(neg){
        return -v;
    }
    return v;
}

# 数字转字符串（+ 本来就会，这里给个显式名字）
def str from_int(int64 v){
    return "" + v;
}

def str from_float(double v){
    return "" + v;
}
