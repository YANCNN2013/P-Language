# 字典：{"键": 值}，键只能 str 或数字，值的类型写在前面
import stdio as io;
import stddict as dd;
import stdlist as sl;

# ---- 基本读写 ----
int dict d = {"a": 1, "b": 2};
io.print(d);                 # 保插入顺序，跟 Python 一样
io.print(d["a"] + d["b"]);
d["c"] = 3;
d["a"] = 10;                 # 改已存在的键
io.print(d);
io.print(dd.len(d));

# ---- 有 / 没有 ----
io.print(dd.has(d, "a"));
io.print(dd.has(d, "zz"));
io.print(dd.get(d, "zz", "没这个键"));

# ---- 删 ----
io.print(dd.remove(d, "b"));
io.print(dd.remove(d, "b"));
io.print(d);

# ---- 键的顺序 = 插入顺序 ----
str list ks = dd.keys(d);
int i = 0;
while(i < sl.len(ks)){
    io.print(ks[i] + " -> " + d[ks[i]]);
    i = i + 1;
}

# ---- 数字键 ----
int dict bynum = {1: 10, 2: 20};
bynum[3] = 30;
io.print(bynum[2]);
io.print(bynum);

# ---- 键不存在：抛异常，能 try/except ----
try {
    io.print(bynum[99]);
} except Exception as e {
    io.print("抓到：" + e.message);
}

# ---- 值是 list / 字典 / 类实例 ----
int list dict buckets = {"xs": [1, 2, 3], "ys": [4]};
io.print(buckets["xs"][1]);
io.print(buckets);

int dict dict nested = {"one": {"a": 1}, "two": {"b": 2}};
io.print(nested["one"]["a"]);
nested["three"] = {"c": 3};
io.print(nested["three"]["c"]);

class Point {
    int x = 0;
}
Point p = Point();
p.x = 7;
Point dict pm = {"p": p};
io.print(pm["p"].x);

# ---- list 里装字典 ----
int dict list rows = [{"n": 1}, {"n": 2}];
io.print(rows[1]["n"]);

# ---- 空字典是假 ----
dict empty = {};
io.print(empty);
if(empty){ io.print("真"); } else { io.print("空字典是假"); }
if(d){ io.print("非空字典是真"); }

# ---- 当参数传：带值类型的形参 ----
def int sum_of(int dict v){
    int s = 0;
    int j = 0;
    str list kk = dd.keys(v);
    while(j < sl.len(kk)){
        s = s + v[kk[j]];
        j = j + 1;
    }
    return s;
}

io.print(sum_of({"x": 1, "y": 2, "z": 3}));

# ---- 清空 ----
dd.clear(d);
io.print(dd.len(d));
