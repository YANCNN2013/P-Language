# sort_in_p.p —— 用 P 自己写排序
# 顺便说明：stdlib/stdlist.p 里的 sort 就是这样手写的插入排序，
# 整份标准库都是 P 源码，不是编译器内建。
import stdio as io;
import stdlist as sl;

def void my_sort(list a){
    int i = 1;
    while(i < sl.len(a)){
        float key = a[i];
        int j = i - 1;
        while(j >= 0 and a[j] > key){
            a[j + 1] = a[j];
            j = j - 1;
        }
        a[j + 1] = key;
        i = i + 1;
    }
    return NULL;
}

list a = [5, 3, 9, 1, 7, 2];
list b = [5, 3, 9, 1, 7, 2];

my_sort(a);
sl.sort(b, "up");
io.print("P 手写排序：");
io.print(a);
io.print("库函数排序：");
io.print(b);
io.print("结果一致：" + (a[0] == b[0] and a[5] == b[5]));
