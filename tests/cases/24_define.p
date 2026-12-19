import stdio as io;

define PI 3.141592653589793
define TWO (1 + 1)
define GREETING "你好，P"
define LIMIT 1000 ;

io.print("PI = " + PI);
io.print("2 * TWO = " + (2 * TWO));
io.print(GREETING);
io.print("圆的面积 = " + (PI * 2 * 2));

int64 i = 0;
int64 sum = 0;
while (i < LIMIT / 250) {
    sum = sum + i;
    i = i + 1;
}
io.print("循环 " + sum);

str s = "名字里带 PI 的字符串不会被替换";
io.print(s);

# 一条 define 只在它那一行展开一次：自底向上能套，最深也只是一次替换
define C3 42
define C2 C3
define C1 C2
io.print(C1);
