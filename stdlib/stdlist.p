# ============================================================
#  stdlist.p —— P 标准库：列表（纯 P 实现）
#  插入 / 删除靠下标读写 + sys.len + sys.cut，
#  排序是教科书式插入排序，一行 C 都没有。
# ============================================================
import sys;

def int64 len(list lst){
    return sys.len(lst);
}

# 在 idx 处插入 elem；idx 省略（或越界）就追加到末尾
def list append(list lst, double elem, int64 idx = -1){
    int64 n = sys.len(lst);
    if(idx < 0 or idx > n){
        idx = n;
    }
    lst[n] = 0;              # 先扩一格：下标 == len 就是追加
    int64 i = n;
    while(i > idx){
        lst[i] = lst[i - 1];
        i = i - 1;
    }
    lst[idx] = elem;
    return lst;
}

# 从 start 开始找第一个等于 elem 的元素删掉，删成功返回 true
def bool remove(list lst, double elem, int64 start = 0){
    int64 n = sys.len(lst);
    int64 i = start;
    if(i < 0){
        i = 0;
    }
    while(i < n){
        if(lst[i] == elem){
            int64 k = i;
            while(k < n - 1){
                lst[k] = lst[k + 1];
                k = k + 1;
            }
            sys.cut(lst, n - 1);
            return true;
        }
        i = i + 1;
    }
    return false;
}

# order = "up" 升序，其它（"down"）降序
# 具体比较交给运行时：数字比数值，字符串比字典序，别的类型按指针
def void sort(list lst, str order){
    RunC("p_lsort(%[lst], %[order]);", : : "r" lst, "r" order);
}


# ---------------- 常用统计与查找 ----------------

def void reverse(list lst){
    int64 i = 0;
    int64 j = sys.len(lst) - 1;
    while(i < j){
        double t = lst[i];
        lst[i] = lst[j];
        lst[j] = t;
        i = i + 1;
        j = j - 1;
    }
    return NULL;
}

def bool contains(list lst, double v){
    return index_of(lst, v) >= 0;
}

def int64 index_of(list lst, double v){
    int64 i = 0;
    int64 n = sys.len(lst);
    while(i < n){
        if(lst[i] == v){
            return i;
        }
        i = i + 1;
    }
    return -1;
}

def double sum(list lst){
    double s = 0.0;
    int64 i = 0;
    int64 n = sys.len(lst);
    while(i < n){
        s = s + lst[i];
        i = i + 1;
    }
    return s;
}

def double avg(list lst){
    int64 n = sys.len(lst);
    if(n == 0){
        return 0.0;
    }
    return sum(lst) / n;
}

def double max(list lst){
    int64 n = sys.len(lst);
    if(n == 0){
        return 0.0;
    }
    double m = lst[0];
    int64 i = 1;
    while(i < n){
        if(lst[i] > m){
            m = lst[i];
        }
        i = i + 1;
    }
    return m;
}

def double min(list lst){
    int64 n = sys.len(lst);
    if(n == 0){
        return 0.0;
    }
    double m = lst[0];
    int64 i = 1;
    while(i < n){
        if(lst[i] < m){
            m = lst[i];
        }
        i = i + 1;
    }
    return m;
}

# 取 [start, end) 一段，返回新列表；end 省略或越界就取到末尾
def list slice(list lst, int64 start, int64 end = -1){
    list out = [];
    int64 n = sys.len(lst);
    if(start < 0){
        start = 0;
    }
    if(end < 0 or end > n){
        end = n;
    }
    int64 i = start;
    while(i < end){
        append(out, lst[i]);
        i = i + 1;
    }
    return out;
}

# ---------------- 带元素类型的 list 也要能加/删 ----------------
# 数字列表走上面那个（元素统一是 tag=0 的数字），下面这几个是字符串 / 布尔 / 对象
# 注意：嵌套列表（`int list list`）用下标写法追加：grid[len(grid)] = row;

def list append(str list lst, str elem, int64 idx = -1){
    int64 n = sys.len(lst);
    if(idx < 0 or idx > n){
        idx = n;
    }
    lst[n] = "";
    int64 i = n;
    while(i > idx){
        lst[i] = lst[i - 1];
        i = i - 1;
    }
    lst[idx] = elem;
    return lst;
}

def list append(bool list lst, bool elem, int64 idx = -1){
    int64 n = sys.len(lst);
    if(idx < 0 or idx > n){
        idx = n;
    }
    lst[n] = false;
    int64 i = n;
    while(i > idx){
        lst[i] = lst[i - 1];
        i = i - 1;
    }
    lst[idx] = elem;
    return lst;
}

def list append(object list lst, object elem, int64 idx = -1){
    int64 n = sys.len(lst);
    if(idx < 0 or idx > n){
        idx = n;
    }
    lst[n] = NULL;
    int64 i = n;
    while(i > idx){
        lst[i] = lst[i - 1];
        i = i - 1;
    }
    lst[idx] = elem;
    return lst;
}

def bool remove(str list lst, str elem, int64 start = 0){
    int64 n = sys.len(lst);
    int64 i = start;
    if(i < 0){
        i = 0;
    }
    while(i < n){
        if(lst[i] == elem){
            int64 k = i;
            while(k < n - 1){
                lst[k] = lst[k + 1];
                k = k + 1;
            }
            sys.cut(lst, n - 1);
            return true;
        }
        i = i + 1;
    }
    return false;
}

# 对象 list 的删除：比的是"是不是同一个实例"（指针相等）
def bool remove(object list lst, object elem, int64 start = 0){
    int64 n = sys.len(lst);
    int64 i = start;
    if(i < 0){
        i = 0;
    }
    while(i < n){
        if(lst[i] == elem){
            int64 k = i;
            while(k < n - 1){
                lst[k] = lst[k + 1];
                k = k + 1;
            }
            sys.cut(lst, n - 1);
            return true;
        }
        i = i + 1;
    }
    return false;
}
