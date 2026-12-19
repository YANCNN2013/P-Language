# ============================================================
#  mem.p —— 内存管理
#
#   默认：编译器生成的程序带一个全局的标记-清除 GC。堆上的
#   str / list / class 实例都由它管；"abc" 这种静态字面量串
#   不在堆上，GC 不碰。文件、socket 之类的操作系统句柄 GC
#   更不管，close() 得自己写。
#
#   pcc --no-gc 编译出来的程序没有 GC，堆内存全靠这里的手动
#   释放。注意这是**编译期**决定：运行时改不了（is_gc_enabled()
#   永远返回同一个值）。
#
#   GC 开着的时候调 free_str / free_list 会抛一个 Exception
#   （不是 exit），所以理论上你能 catch 住，但那是你的 bug。
# ============================================================

# 立刻做一次回收，不等阈值。--no-gc 时是空操作。
def void gc_collect(){
    RunC("p_gc_collect();", : : : "memory");
}

# 攒够多少字节就自动回收一次（默认 32 MiB，最小值 1）。
# --no-gc 时是空操作。
def void gc_set_threshold(int64 n){
    RunC("p_gc_set_threshold((size_t)%[n]);", : : "r" n : "memory");
}

# 这个程序带 GC 吗？（只取决于编译时有没有 --no-gc）
def bool is_gc_enabled(){
    RunC("return p_gc_is_on();");
}

# 现在堆上活着多少字节（回收之后看这个数最准）
def int64 gc_live_bytes(){
    RunC("return (long long)p_gc_live_bytes();");
}

# 峰值多少字节
def int64 gc_peak_bytes(){
    RunC("return (long long)p_gc_peak_bytes();");
}

# 一共回收过多少次
def int64 gc_runs(){
    RunC("return p_gc_run_count();");
}

# ---- 手动释放（只在 --no-gc 下合法）----

def void free_str(str s){
    RunC("p_gc_free((void *)%[s], 0, \"str\");", : : "r" s : "memory");
}

def void free_list(list l){
    RunC("p_gc_free((void *)%[l], 1, \"list\");", : : "r" l : "memory");
}

# 类实例的通用释放：所有类都继承内建的 object，所以这个参数什么都收得住。
def void free_obj(object p){
    RunC("p_gc_free((void *)%[p], 2, \"obj\");", : : "r" p : "memory");
}
