# 函数：先用后定义、递归、重载、默认参数
import stdio as io;

io.print(fib(10) + " " + gcd(12, 18) + " " + max(3, 9));
io.print(twice(21) + " " + twice("ab"));
io.print(add(1) + " " + add(1, 2) + " " + add(b=5, a=1));

def int fib(int n){
    if(n < 2){
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}

def int gcd(int a, int b){
    while(b != 0){
        int t = b;
        b = a % b;
        a = t;
    }
    return a;
}

def int max(int a, int b){
    if(a > b){
        return a;
    }
    return b;
}

def int twice(int x){
    return x * 2;
}

def str twice(str x){
    return x + x;
}

def int add(int a, int b = 10){
    return a + b;
}
