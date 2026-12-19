# 这是注释
/*
多行注释
*/
import stdio as io; # io
import stdlist as sl; # 里面有append等函数

io.print("字符串", flush=true);
io.print(
"""
多行字符串
"""
) # print可以直接打印变量 例：print(var);
str var_i;
var_i = io.input("Please input：");
float var_f =2.0;
int var = 10;
str var_s = "str\n"; #转义符
list lst = [1, 2, 3]; # 只有数字 可用append remove sort函数
sl.append(lst, var, 3); # 列表名， 元素， 索引
sl.remove(lst, var, 3);
sl.sort(lst, "up"); # 这个能理解吧
bool var_b = true;   # true 或 false 全小写
def void funtion(int arg){    # 比 C、C++ 多了 def
    return NULL;    # void 是返回NULL或者没有返回
}
if(var == 10 or var >= 10 and not var>1 and 1 < var <= 10){ # 优先级 not > and > or, 括号能改变, 1 < var <= 10这种是被允许的
    #这里先留空，只展示语法，
}
elif(0){

}  # 空即假：0、NULL、""、[] 都是 false，其余都是 true
else{

}
while(var < 100){  # 与多数语言相同；条件不能留空，死循环要显式写 while(true)
    var = var + 1;
}
# 这里暂不实现for循环，因为可用while
# 最后有 + - * / //（整除）% **（乘方）
# 库目前 stdio, stdlist, 编译器只需实现函数是 RunC（）里面输入C代码，返回就是main函数的返回，输入也是main，所有的函数都可以根据RunC,和关键字运算符写出来
