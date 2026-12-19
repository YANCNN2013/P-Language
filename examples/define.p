import stdio as io;

# define 是纯文本替换：写下来是什么 token，用的时候就是什么 token
define PI 3.141592653589793
define TWO (1 + 1)
define AUTHOR "P"

io.print("PI   = " + PI);
io.print("TWO  = " + TWO);
io.print("2*TWO= " + (2 * TWO));
io.print("作者 = " + AUTHOR);

int64 r = 3;
io.print("圆面积 = " + (PI * r * r));
io.print("球体积 = " + (4 / 3 * PI * r * r * r));
