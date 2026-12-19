# float list：允许装长小数，但会按 float（32 位）截断
import stdio as io;

double pi = 3.14159265358979323846;
float list f = [3.14159265358979323846, 1.5];
io.print(f);
io.print(f[0] - pi);        # 不是 0：说明真的按 float 存了
io.print(f[0]);

double list d = [3.14159265358979323846];
io.print(d[0] - pi);        # 0：double 不丢精度

# int list 里的整数字面量没问题；double list 装 int 是自动提升
int list a = [1, 2, 3];
io.print(a[2] * 2);
double list m = [1, 2.5, 3];
io.print(m);

# 赋值进去也一样按元素类型来
f[1] = pi;
io.print(f[1] - pi);
