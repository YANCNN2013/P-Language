# fib.p —— 递归函数 + while 循环
import stdio as io;

int i = 0;
while(i <= 10){
    io.print("fib(" + i + ") = " + fib(i));
    i = i + 1;
}

# 定义写在调用之后也行：编译器先把所有函数签名扫一遍
def int fib(int n){
    if(n < 2){
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}
