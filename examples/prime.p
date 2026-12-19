# prime.p —— 素数筛选（函数 + 循环 + 列表）
import stdio as io;
import stdlist as sl;

def bool is_prime(int n){
    if(n < 2){
        return false;
    }
    int i = 2;
    while(i * i <= n){
        if(n % i == 0){
            return false;
        }
        i = i + 1;
    }
    return true;
}

list primes = [];
int n = 2;
while(n <= 50){
    if(is_prime(n)){
        sl.append(primes, n);
    }
    n = n + 1;
}
io.print("50 以内的素数：");
io.print(primes);
io.print("共 " + sl.len(primes) + " 个");
