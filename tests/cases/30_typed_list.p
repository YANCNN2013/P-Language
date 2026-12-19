# 带元素类型的 list：int list / str list / bool list / double list / 类 list / 嵌套
import stdio as io;
import stdlist as sl;
import sys;

class Point {
    int x = 0;
    int y = 0;
}

# ---- 数字 ----
int list a = [1, 2, 3];
io.print(a);
io.print(a[0] + a[2] * 10);
a[1] = 20;
io.print(a);
io.print(a + [7, 8]);

# ---- 字符串 ----
str list s = ["b", "a", "c"];
io.print(s);
io.print(s[0] + s[2]);
sl.append(s, "d");
io.print(s);
sl.sort(s, "up");
io.print(s);
io.print(sl.remove(s, "a"));
io.print(s);

# ---- 布尔 ----
bool list b = [true, false, true];
io.print(b);
if(b[0]){
    io.print("b[0] 是真");
}

# ---- 小数 ----
double list d = [1.5, 2.5];
io.print(d[0] + d[1]);

# ---- 整数和小数混在同一个 list：按 double 收 ----
double list m = [1, 2.5];
io.print(m);

# ---- 类 ----
Point p = Point();
p.x = 7;
Point list ps = [p, Point()];
io.print(ps[0].x);
ps[1].x = 9;
io.print(ps[1].x);
io.print(ps);

# ---- 嵌套：list 的 list ----
int list list g = [[1, 2], [3]];
io.print(g);
io.print(g[0][1]);
g[2] = [4, 5];
io.print(g[1]);
io.print(sys.len(g));

# ---- NULL 能进任何 list ----
str list n = ["x", NULL, "y"];
io.print(n);

# ---- 函数收 / 还带元素的 list ----
def int total(int list v){
    int sum = 0;
    int i = 0;
    while(i < sl.len(v)){
        sum = sum + v[i];
        i = i + 1;
    }
    return sum;
}

def str list tag(str list v, str t){
    int i = 0;
    while(i < sl.len(v)){
        v[i] = v[i] + t;
        i = i + 1;
    }
    return v;
}

io.print(total([1, 2, 3, 4]));
io.print(tag(["a", "b"], "!"));
