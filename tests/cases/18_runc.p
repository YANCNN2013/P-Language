# RunC：照 GCC 内联汇编的写法塞 C 代码
import stdio as io;

int64 a = 6;
int64 b = 7;

# 1. 纯输入：各给一份只读副本
RunC("printf(\"%lld * %lld = %lld\\n\", (long long)%[a], (long long)%[b], (long long)%[a] * (long long)%[b]);",
     : : "r" a, "r" b);

# 2. 输出：块里算完，块尾抄回
int64 sum = 0;
RunC("%[sum] = %[a] + %[b];", : "=r" sum : "r" a, "r" b);
io.print(sum);

# 3. 读写：进来先抄、写完抄回
int64 acc = 100;
RunC("%[acc] += %[a];", : "+r" acc : "r" a);
io.print(acc);

# 4. GCC 原生写法：[符号名] "约束" (表达式)
int64 d = 0;
RunC("%[d] = %[a] * 2;", : [d] "=r" (d) : [a] "r" (a));
io.print(d);

# 5. volatile + 破坏项
RunC("printf(\"volatile block\\n\");", : : : "memory", "cc") volatile;

# 6. 没有任何操作数
RunC("printf(\"bare block\\n\");");
