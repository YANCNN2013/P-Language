# demo.p —— 规范里的特性逐条走一遍
#
# 注意：stdio.p 和 stdlist.p 都是 P 源码（在 stdlib/ 目录里），
# 编译器只是把它们当成普通模块编译进来，一行库的 C 代码都没有。
import stdio as io;
import stdlist as sl;

io.print("=== 1. print 按类型重载 ===", flush=true);
io.print("字符串");
io.print(42);
io.print(2.5);
io.print(true);
io.print([1, 2, 3]);
io.print("""
多行字符串
可以用三个引号跨行
""");

io.print("=== 2. 输入 ===");
str name = io.input("请输入你的名字：");
io.print("你好，" + name + "！");

str var_i;
var_i = io.input("Please input：");
io.print("你输入了：" + var_i);

io.print("=== 3. 变量与字符串 ===");
float var_f = 2.0;
int var = 10;
str var_s = "str\n";
bool var_b = true;
io.print("var_f = " + var_f + ", var = " + var + ", var_b = " + var_b);
io.print("转义：" + var_s, end="");

io.print("=== 4. 列表 ===");
list lst = [1, 2, 3];
io.print(lst);
io.print("len(lst) = " + sl.len(lst));
sl.append(lst, var, 3);
io.print("append(lst, 10, 3) 之后：");
io.print(lst);
bool ok = sl.remove(lst, var, 3);
io.print("remove(lst, 10, 3) = " + ok);
io.print(lst);

list raw = [5, 3, 9, 1, 7];
sl.sort(raw, "up");
io.print("升序：");
io.print(raw);
sl.sort(raw, "down");
io.print("降序：");
io.print(raw);
io.print("raw[0] = " + raw[0] + "，raw[4] = " + raw[4]);
raw[0] = 100;
io.print("raw[0] = 100 之后：");
io.print(raw);

list joined = [1, 2] + [3, 4];
io.print("list 拼接 [1,2] + [3,4]：");
io.print(joined);

io.print("=== 5. 运算符 ===");
io.print("7 + 3 = " + (7 + 3));
io.print("7 - 3 = " + (7 - 3));
io.print("7 * 3 = " + (7 * 3));
io.print("7 / 3 = " + (7 / 3));
io.print("7 // 3 = " + (7 // 3));
io.print("-7 // 3 = " + (-7 // 3));
io.print("7 % 3 = " + (7 % 3));
io.print("2 ** 10 = " + (2 ** 10));
io.print("2 ** 0.5 = " + (2 ** 0.5));
io.print("\"a\" + 1 + \"b\" = " + ("a" + 1 + "b"));

io.print("=== 6. 布尔与优先级 ===");
io.print("true: " + true + "  false: " + false);
io.print("not > and > or : " + (true or false and not false));
if(var == 10 or var >= 10 and not var > 1 and 1 < var <= 10){
    io.print("1 < var <= 10 且 var >= 10 -> 命中");
}
elif(0){
    io.print("不会到这里（0 是假）");
}
else {
    io.print("也不会到这里");
}

if(""){
    io.print("错：空串应该为假");
}
else {
    io.print("空串是假，[] 也是假: " + ([] or false));
}

io.print("=== 7. 函数：递归 + 重载 + 默认参数 ===");
io.print("fib(20) = " + fib(20));
io.print("twice(21) = " + twice(21));
io.print("twice(\"ab\") = " + twice("ab"));
io.print("add(1) = " + add(1));
io.print("add(1, 2) = " + add(1, 2));
io.print("add(b=5, a=1) = " + add(b=5, a=1));

io.print("=== 8. while 与控制流 ===");
int i = 0;
int sum = 0;
while(i < 5){
    sum = sum + i;
    i = i + 1;
}
io.print("0+1+2+3+4 = " + sum);

int n = 0;
while(true){
    n = n + 1;
    if(n % 2 == 0){
        continue;
    }
    if(n > 7){
        break;
    }
    io.print("odd: " + n, end=" ");
}
io.print("");
io.print("done");

io.print("=== 9. RunC：库底下那层原语 ===");
io.print("isqrt(144) = " + isqrt(144));
io.print("clamp(150, 0, 100) = " + clamp(150, 0, 100));

# 函数定义写在调用之后也没问题
# RunC 把这段 C 塞进函数体，$1 $2 就是参数
def int isqrt(int n){
    RunC("return (long long)sqrt((double)%[n]);", : : "r" n);
}

def int clamp(int v, int lo, int hi){
    RunC("if (%[v] < %[lo]) return %[lo]; if (%[v] > %[hi]) return %[hi]; return %[v];", : : "r" v, "r" lo, "r" hi);
}

def int fib(int n){
    if(n < 2){
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}

def int twice(int x){
    return x * 2;
}

def str twice(str x){
    return x + x;
}

def int add(int a, int b = 10){
    return a + b;
}

def void noop(int arg){
    return NULL;
}
