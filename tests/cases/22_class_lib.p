import geo_lib;
import stdio as io;

# 类写在库文件里，主程序 import 之后直接裸用类型名
Vec a = Vec(3.0, 4.0);
Vec b = Vec(1.0, 2.0);
Vec c = a.add(b);

io.print(a.tostr());
io.print(b.tostr());
io.print(c.tostr());
io.print("a 的长度 = " + a.len());
io.print("c 的长度 = " + c.len());
