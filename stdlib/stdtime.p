# ============================================================
#  stdtime.p —— 时间（纯 P + 一点 RunC）
#
#  底层只有四个函数碰 C：now / ticks / ticks_per_sec / 以及
#  拆解时间戳用的 localtime 那一个。上面的日期格式、耗时计算
#  都是用 P 拼出来的。
#
#  用法：
#      import stdtime as tm;
#      int64 t = tm.now();
#      io.print(tm.datetime(t));      # 2026-12-06 15:04:05
# ============================================================

# ---------------- 底层 ----------------

# Unix 时间戳（秒）
def int64 now(){
    RunC("return (long long)time(NULL);");
}

# 进程用掉的 CPU 时钟，单位是 CLOCKS_PER_SEC 分之一，用来量耗时
def int64 ticks(){
    RunC("return (long long)clock();");
}

def int64 ticks_per_sec(){
    RunC("return (long long)CLOCKS_PER_SEC;");
}

# 从 t0 到现在过了多少毫秒
def int64 since(int64 t0){
    int64 d = ticks() - t0;
    if(d < 0){
        d = 0;
    }
    return d * 1000 / ticks_per_sec();
}

# ---------------- 拆时间戳 ----------------

def int64 year(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_year + 1900 : 0;", : : "r" ts);
}

def int64 month(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_mon + 1 : 0;", : : "r" ts);
}

def int64 day(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_mday : 0;", : : "r" ts);
}

def int64 hour(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_hour : 0;", : : "r" ts);
}

def int64 minute(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_min : 0;", : : "r" ts);
}

def int64 second(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_sec : 0;", : : "r" ts);
}

# 0 = 周日, 1 = 周一 …
def int64 weekday(int64 ts){
    RunC("time_t t = (time_t)%[ts]; struct tm *m = localtime(&t); return m ? (long long)m->tm_wday : 0;", : : "r" ts);
}

# ---------------- 格式化 ----------------

def str pad2(int64 v){
    if(v < 10){
        return "0" + v;
    }
    return "" + v;
}

def str date(int64 ts){
    return year(ts) + "-" + pad2(month(ts)) + "-" + pad2(day(ts));
}

def str clock_str(int64 ts){
    return pad2(hour(ts)) + ":" + pad2(minute(ts)) + ":" + pad2(second(ts));
}

def str datetime(int64 ts){
    return date(ts) + " " + clock_str(ts);
}

# 星期几的名字
def str weekday_name(int64 ts){
    int64 w = weekday(ts);
    if(w == 0){ return "周日"; }
    if(w == 1){ return "周一"; }
    if(w == 2){ return "周二"; }
    if(w == 3){ return "周三"; }
    if(w == 4){ return "周四"; }
    if(w == 5){ return "周五"; }
    return "周六";
}
