# 库文件里的 define —— 库里的常量
define SQRT2 1.4142135623730951
define HALF (1 / 2)
define APP "geo2"

def double diag(double a){
    return a * SQRT2;
}

def double half_of(double a){
    return a * HALF;
}

def str name(){
    return APP;
}
