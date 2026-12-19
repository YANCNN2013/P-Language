# 加号：数字相加 / 字符串拼接 / 同类型拼接（list + list）
import stdio as io;
import stdlist as sl;

io.print("1 + 2 = " + (1 + 2));
io.print("拼字符串：" + "a" + 1 + 2.5 + true);
io.print("str + str：" + ("ab" + "cd"));

list a = [1, 2];
list b = [3, 4];
list c = a + b;
io.print(c);
io.print("c[0]=" + c[0] + " c[3]=" + c[3] + " len(c)=" + sl.len(c));
io.print(a);
io.print(b);
io.print("空拼接：");
io.print([] + []);
list d = c + [5];
io.print(d);
