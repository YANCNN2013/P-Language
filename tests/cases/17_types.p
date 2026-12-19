# 整数宽度、unsigned 字面量、long double
import stdio as io;

int8  a = 127;
a = a + 1;
io.print("int8 127+1 = " + a);

uint8 b = 255;
b = b + 1;
io.print("uint8 255+1 = " + b);

int16 c = 32767;
c = c + 1;
io.print("int16 32767+1 = " + c);

uint16 d = 65535;
d = d + 1;
io.print("uint16 65535+1 = " + d);

int32 e = 2147483647;
e = e + 1;
io.print("int32 2147483647+1 = " + e);

uint32 f = 0;
f = f - 1;
io.print("uint32 0-1 = " + f);

int64 g = 9223372036854775807;
io.print("int64 max = " + g);

io.print("unsigned -1 = " + (unsigned -1));
io.print("unsigned 42 = " + unsigned 42);
io.print("unsigned -3.5 = " + unsigned -3.5);

uint32 big = 4000000000;
io.print("big//7 = " + (big // 7) + " big%7 = " + (big % 7));

int8 p = 100;
int8 q = 100;
io.print("int8 100+100 = " + (p + q));

int32 neg = -1;
uint32 pos = 4000000000;
io.print("-1 < 4000000000(u32) ? " + (neg < pos));

float  f32 = 1.0 / 3.0;
double f64 = 1.0 / 3.0;
io.print("float == double ? " + (f32 == f64));

long double ld = 1.0;
ld = ld / 3.0;
io.print("long double 1/3 = " + ld);
RunC("printf(\"long double 18 位: %.18Lf\\n\", (long double)%[ld]);", : : "r" ld);

def int8 narrow(int8 x){
    return x;
}
io.print("narrow(300) = " + narrow(300));

uint32 raw = 4294967295;
RunC("printf(\"C: %u\\n\", %[raw]);", : : "r" raw);
