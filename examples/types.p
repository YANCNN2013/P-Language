# types.p —— 整数宽度、无符号、long double
import stdio as io;

# 每种宽度都有自己的范围，溢出按 C 回绕
int8  i8  = 127;
uint8 u8  = 255;
int16 i16 = 32767;
uint16 u16 = 65535;
int32 i32 = 2147483647;
uint32 u32 = 0;
int64 i64 = 9223372036854775807;

i8 = i8 + 1;
u8 = u8 + 1;
i16 = i16 + 1;
u16 = u16 + 1;
i32 = i32 + 1;
u32 = u32 - 1;

io.print("int8  127+1    = " + i8);
io.print("uint8 255+1    = " + u8);
io.print("int16 32767+1  = " + i16);
io.print("uint16 65535+1 = " + u16);
io.print("int32 max+1    = " + i32);
io.print("uint32 0-1     = " + u32);
io.print("int64 max      = " + i64);

# unsigned 当字面量修饰
io.print("unsigned -1    = " + (unsigned -1));
io.print("unsigned 3.14  = " + unsigned 3.14);

# 无符号的除法和取余走无符号指令
uint64 huge = 18446744073709551615;
io.print("2^64-1 // 3    = " + (huge // 3));
io.print("2^64-1 % 3     = " + (huge % 3));

# 三种浮点
float  f = 1.0 / 3.0;
double d = 1.0 / 3.0;
long double ld = 1.0;
ld = ld / 3.0;
io.print("float  1/3     = " + f);
io.print("double 1/3     = " + d);
io.print("long double 1/3= " + ld);
RunC("printf(\"LD 18 位       = %.18Lf\\n\", (long double)%[ld]);", : : "r" ld);

# 传参时按形参宽度截断
def int8 wrap(int8 x){
    return x;
}
io.print("wrap(300)      = " + wrap(300));
