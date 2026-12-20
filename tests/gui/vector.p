# 矢量层的几何回归：不建窗，只验证路径扁平化、子路径断点、变换、渐变投影。
import stdio as io;
import stdlist as sl;
import gui as g;

def int64 sl_len(double list a){ return sl.len(a); }

# 1. 矩形：move + 3 条边 + close 补一点 = 5 个点
Pth r = g.pth_rect(10, 20, 100, 50);
double list f = g.pth_flat(r);
io.print("rect len=" + (sl_len(f) // 2));

# 2. 圆：move + 4 段三次贝塞尔（每段 20 点）+ close
Pth c = g.pth_circle(0, 0, 10);
double list fc = g.pth_flat(c);
io.print("circle len=" + (sl_len(fc) // 2));
io.print("circle first=" + (fc[0] == fc[sl_len(fc) - 2]) + " " + (fc[1] == fc[sl_len(fc) - 1]));

# 3. 旋转 90 度：(10,0) 绕着原点 -> (0,10)
Pth d = g.pth_rect(10, 0, 1, 1);
g.pth_rotate(d, 90, 0, 0);
double list fd = g.pth_flat(d);
io.print("rotate ok=" + ((fd[0] > -0.01) and (fd[0] < 0.01) and (fd[1] > 9.99) and (fd[1] < 10.01)));

# 4. 缩放：(10,0) 以原点为中心放大 2 倍 -> (20,0)
Pth e = g.pth_rect(10, 0, 1, 1);
g.pth_scale(e, 2.0, 2.0, 0, 0);
double list fe = g.pth_flat(e);
io.print("scale p0=" + fe[0] + "," + fe[1]);

# 5. 子路径断点：两个 move 之间要插一个 1e9 的哨兵
Pth t = g.path();
g.move_to(t, 0, 0);
g.line_to(t, 10, 0);
g.move_to(t, 0, 10);
g.line_to(t, 10, 10);
double list ft = g.pth_flat(t);
io.print("tick len=" + (sl_len(ft) // 2) + " brk=" + (ft[4] > 900000000.0));

# 6. 渐变投影：起点 0 终点 1
io.print("grad t mid=" + g.grad_t(50, 0, 0, 0, 100, 0));
io.print("grad t out=" + g.grad_t(-20, 0, 0, 0, 100, 0) + " " + g.grad_t(300, 0, 0, 0, 100, 0));

# 7. 颜色插值：红到蓝的中点是 (127,0,127)
int64 m = g.grad_at(g.rgb(255, 0, 0), g.rgb(0, 0, 255), 0.5);
io.print("grad_at mid=" + g.red_of(m) + "," + g.green_of(m) + "," + g.blue_of(m));

# 8. 多边形：3 个点 + close
int64 list xs = [0, 10, 5];
int64 list ys = [0, 0, 8];
io.print("poly len=" + (sl_len(g.pth_flat(g.pth_poly(xs, ys))) // 2));
