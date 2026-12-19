# ============================================================================
# stddict —— 字典（dict）的常用操作
# ----------------------------------------------------------------------------
# P 的 dict 语法跟 Python 差不多：{"a": 1}、d["a"]、d["a"] = 2、len 来自这里。
#   * 键只能是 str 或数字（bool 按数字算）
#   * 值是哪种类型由声明的类型定：`int dict` / `str dict` / `int dict dict`
#   * 读一个不存在的键会抛异常（跟 Python 的 KeyError 一个意思），
#     拿不准就先 dd.has(d, k)，或者用 dd.get(d, k, 默认值)
#
# 没有 for / in 语法，键没法直接遍历，所以给了 keys / values 返回 list：
#     str list ks = dd.keys(d);
#     int i = 0;
#     while(i < sl.len(ks)){ io.print(d[ks[i]]); i = i + 1; }
# ============================================================================

import sys;

# 有多少对键值
def int len(dict d){
    return sys.dlen(d);
}

# 有没有这个键
def bool has(dict d, str k){
    return sys.dhas(d, k);
}

def bool has_int(dict d, long long k){
    return sys.dhas_int(d, k);
}

# 取，没有就给默认值（Python 的 d.get(k, default)）
def str get(dict d, str k, str dv){
    return sys.dget_def_s(d, k, dv);
}

def long long get_int(dict d, str k, long long dv){
    return sys.dget_def_i(d, k, dv);
}

# 删掉一个键；本来就没有返回 false
def bool remove(dict d, str k){
    return sys.dremove(d, k);
}

def bool remove_int(dict d, long long k){
    return sys.dremove_int(d, k);
}

# 所有键 / 所有值（顺序是哈希表的顺序，别指望跟插入顺序一样）
def list keys(dict d){
    return sys.dkeys(d);
}

def list values(dict d){
    return sys.dvals(d);
}

# 清空
def void clear(dict d){
    sys.dclear(d);
}
