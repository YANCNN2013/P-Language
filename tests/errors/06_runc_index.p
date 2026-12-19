# RunC 模板里引用了没绑定过的符号名
def int f(int a){
    RunC("return %[a] + %[b];", : : "r" a);
}
