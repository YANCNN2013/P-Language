# ============================================================
#  sys.p —— P 的宿主原语层（纯 P 写）
#
#  编译器只认一个关键字：RunC。它不是函数调用，是照着 GCC 内联
#  汇编的样子，把一段 C 原样塞进当前 C 函数体里，所以里面可以
#  直接 return，返回的就是外层这个 P 函数的返回值。
#
#  RunC( 模板 , : 输出 , : 输入 , : 破坏项 ) [volatile] ;
#
#    第一个参数   C 代码模板（必须是字符串字面量）
#    %[名字]      引用某个操作数在这个块里的 C 副本
#    输出段       "=r" x  /  "+r" x      —— 块里算完，块尾抄回 x
#    输入段       "r" x   /  "m" x       —— 只读副本，动不了外面的 x
#    破坏项       "memory" / "cc" ...    —— 告诉编译器这块碰了什么
#    volatile     不允许被优化掉、不许跨块重排
#
#  例：
#    def int64 len(list lst){
#        RunC("return p_sys_len(%[lst]);", : : "r" lst);
#    }
#
#  这就是整个标准库离机器最近的一层，再往上（stdio.p / stdlist.p）
#  全是普通 P 代码，看不到 C。
# ============================================================


# ---------------- 输出 ----------------

def void put(str s){
    RunC("fputs(%[s] ? %[s] : \"\", stdout);", : : "r" s);
}

def void put_int(int64 v){
    RunC("printf(\"%lld\", %[v]);", : : "r" v);
}

def void put_float(double v){
    RunC("printf(\"%g\", %[v]);", : : "r" v);
}

def void put_uint(uint64 v){
    RunC("printf(\"%llu\", (unsigned long long)%[v]);", : : "r" v);
}

def void put_ldouble(long double v){
    RunC("printf(\"%Lg\", (long double)%[v]);", : : "r" v);
}

def void put_bool(bool v){
    RunC("fputs(%[v] ? \"true\" : \"false\", stdout);", : : "r" v);
}

def void flush(){
    RunC("fflush(stdout);");
}

# 报错走标准错误：编译器自己的错都往这儿写，stdout 留给 -c 生成的代码
def void put_err(str s){
    RunC("fflush(stdout); fputs(%[s] ? %[s] : \"\", stderr); fflush(stderr);", : : "r" s);
}

# 退出码跟 C 的 exit() 一样：编译器报错一律 1，命令行用法错一律 2
def void quit(int64 code){
    RunC("fflush(stdout); fflush(stderr); exit((int)%[code]);", : : "r" code);
}


# ---------------- 输入 ----------------

# 读一行（丢掉换行），EOF 时返回 NULL
def str getline(){
    RunC("return p_sys_getline();");
}


# ---------------- 列表底层 ----------------

def int64 len(list lst){
    RunC("return p_sys_len(%[lst]);", : : "r" lst);
}

# 把列表截断到 n 个元素（n 超范围会自动夹紧）
def void cut(list lst, int64 n){
    RunC("p_sys_cut(%[lst], %[n]);", : : "r" lst, "r" n);
}

# 命令行参数：argc() 是总个数（含程序名），argv(i) 是第 i 个（越界返回空串）
def int64 argc(){
    RunC("return p_args_count();");
}

def str argv(int64 i){
    RunC("return p_args_at((long long)%[i]);", : : "r" i);
}

# 列表 -> 文本（运行时会按元素类型渲染：数字 %g、字符串带引号、嵌套递归）
def str list_text(list v){
    RunC("return p_lstr(%[v]);", : : "r" v);
}

# 字典 -> 文本（{"键": 值, ...}，值按类型渲染）
def str dict_text(dict v){
    RunC("return p_dstr(%[v]);", : : "r" v);
}

# ------------- 字典的底层原语（stdlib/stddict.p 用，你也可以直接用） -------------
def int dlen(dict d){
    RunC("return p_dlen(%[d]);", : : "r" d);
}

def bool dhas(dict d, str k){
    RunC("return p_dhas(%[d], p_vstr(%[k]));", : : "r" d, "r" k);
}

def bool dhas_int(dict d, long long k){
    RunC("return p_dhas(%[d], p_vnum((double)%[k]));", : : "r" d, "r" k);
}

def bool dremove(dict d, str k){
    RunC("return p_dremove(%[d], p_vstr(%[k]));", : : "r" d, "r" k);
}

def bool dremove_int(dict d, long long k){
    RunC("return p_dremove(%[d], p_vnum((double)%[k]));", : : "r" d, "r" k);
}

def str dget_def_s(dict d, str k, str dv){
    RunC("return p_dgetdef(%[d], p_vstr(%[k]), p_vstr(%[dv])).u.s;", : : "r" d, "r" k, "r" dv);
}

def long long dget_def_i(dict d, str k, long long dv){
    RunC("return (long long)p_dgetdef(%[d], p_vstr(%[k]), p_vnum((double)%[dv])).u.d;", : : "r" d, "r" k, "r" dv);
}

def list dkeys(dict d){
    RunC("return p_dkeys(%[d]);", : : "r" d);
}

def list dvals(dict d){
    RunC("return p_dvals(%[d]);", : : "r" d);
}

def void dclear(dict d){
    RunC("p_dclear(%[d]);", : : "r" d);
}


# ---------------- 环境 ----------------

# 环境变量，没有就是空串
def str getenv(str name){
    RunC("const char *p_sys_v = getenv(%[name]); return p_sys_v ? p_sys_v : \"\";", : : "r" name);
}
