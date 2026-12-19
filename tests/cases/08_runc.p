# sys.p 是纯 P；RunC 是唯一的底层原语，用户自己也能用
import sys;
import stdio as io;

sys.put("直接调 sys：");
sys.put_int(6);
sys.put(" * 7 = ");
sys.put_int(42);
sys.put("\n");
io.print("混着用也没问题");

# 自己写一个原语：整数开方，走 C 的 sqrt
def int isqrt(int n){
    RunC("return (long long)sqrt((double)%[n]);", : : "r" n);
}

# 多参数 + 自己 return
def int clamp(int v, int lo, int hi){
    RunC("if (%[v] < %[lo]) return %[lo]; if (%[v] > %[hi]) return %[hi]; return %[v];", : : "r" v, "r" lo, "r" hi);
}

# 没有参数、多行的 C 代码
def void banner(){
    RunC("fputs(\"---\\n\", stdout);");
}

banner();
io.print("isqrt(144) = " + isqrt(144));
io.print("clamp(-5, 0, 100) = " + clamp(-5, 0, 100));
io.print("clamp(150, 0, 100) = " + clamp(150, 0, 100));
io.print("clamp(50, 0, 100) = " + clamp(50, 0, 100));
