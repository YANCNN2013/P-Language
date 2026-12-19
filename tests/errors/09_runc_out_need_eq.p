# 输出段里写了纯输入约束
int64 a = 1;
RunC("int dummy = %[a];", : "r" a);
