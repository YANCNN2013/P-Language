# ============================================================
#  stdfile.p —— 文件读写（纯 P，最底下几行靠 RunC）
#
#  设计取向：
#    1. 一次性函数，不搞 FILE* 句柄：一行读完、一行写完，
#       和 Python 的 open(p).read() 一个手感。
#    2. 出错直接终止：读不了 / 写不了就在 stderr 打一行然后 exit(1)，
#       调用方不用写一堆 if 判返回值。
#    3. 文本走 str，二进制走 list（每个元素 0~255）。
#
#  例：
#    import stdfile as fs;
#    fs.write_file("a.txt", "你好\n");
#    io.print(fs.read_file("a.txt"));
# ============================================================


# ---------------- 文本 ----------------

# 整个文件读成一个字符串（内部按二进制读，所以 CRLF 原样保留）
def str read_file(str path){
    RunC("""
        FILE *f = fopen(%[path], "rb");
        long n;
        char *buf;
        size_t got;
        if (!f) { fprintf(stderr, "P: 读不了文件 '%s'\\n", %[path] ? %[path] : ""); exit(1); }
        fseek(f, 0, SEEK_END);
        n = ftell(f);
        if (n < 0) n = 0;
        fseek(f, 0, SEEK_SET);
        buf = (char *)p_mem((size_t)n + 1);
        got = fread(buf, 1, (size_t)n, f);
        buf[got] = 0;
        fclose(f);
        return buf;
    """, : : "r" path);
}

# 覆盖写（文件不存在就建）
def void write_file(str path, str text){
    RunC("""
        FILE *f = fopen(%[path], "wb");
        if (!f) { fprintf(stderr, "P: 写不了文件 '%s'\\n", %[path] ? %[path] : ""); exit(1); }
        fwrite(%[text] ? %[text] : "", 1, strlen(%[text] ? %[text] : ""), f);
        fclose(f);
    """, : : "r" path, "r" text);
}

# 追加写（文件不存在就建）
def void append_file(str path, str text){
    RunC("""
        FILE *f = fopen(%[path], "ab");
        if (!f) { fprintf(stderr, "P: 写不了文件 '%s'\\n", %[path] ? %[path] : ""); exit(1); }
        fwrite(%[text] ? %[text] : "", 1, strlen(%[text] ? %[text] : ""), f);
        fclose(f);
    """, : : "r" path, "r" text);
}


# ---------------- 二进制 ----------------

# 按字节读成 list，每个元素是 0~255 的整数
def list read_bytes(str path){
    RunC("""
        FILE *f = fopen(%[path], "rb");
        PList *l;
        int c;
        if (!f) { fprintf(stderr, "P: 读不了文件 '%s'\\n", %[path] ? %[path] : ""); exit(1); }
        l = p_lnew();
        while ((c = fgetc(f)) != EOF) l = p_lpush(l, p_i((long long)c));
        fclose(f);
        return l;
    """, : : "r" path);
}

# 把 list 里的每个数当字节写出去（只取低 8 位，负数按补码截）
def void write_bytes(str path, list data){
    RunC("""
        FILE *f = fopen(%[path], "wb");
        long long i;
        if (!f) { fprintf(stderr, "P: 写不了文件 '%s'\\n", %[path] ? %[path] : ""); exit(1); }
        for (i = 0; i < p_sys_len(%[data]); i++)
            fputc((int)((unsigned long long)%[data]->it[i].u.d & 0xFFULL), f);
        fclose(f);
    """, : : "r" path, "r" data);
}


# ---------------- 基本信息 ----------------

# 文件能不能打开（目录在这里算不存在）
def bool exists(str path){
    RunC("""
        FILE *f = fopen(%[path], "rb");
        if (!f) return 0;
        fclose(f);
        return 1;
    """, : : "r" path);
}

# 文件大小（字节）
def int64 size(str path){
    RunC("""
        FILE *f = fopen(%[path], "rb");
        long n;
        if (!f) { fprintf(stderr, "P: 读不了文件 '%s'\\n", %[path] ? %[path] : ""); exit(1); }
        fseek(f, 0, SEEK_END);
        n = ftell(f);
        fclose(f);
        if (n < 0) n = 0;
        return (long long)n;
    """, : : "r" path);
}

# 删文件（不存在也当成功，不终止）
def bool remove(str path){
    RunC("""
        if (P_REMOVE(%[path]) == 0) return 1;      /* 删掉了 */
        {
            FILE *f = fopen(%[path], "rb");
            if (f) { fclose(f); return 0; }        /* 还打得开，说明真删不掉（权限 / 是目录） */
        }
        return 1;                                  /* 本来就没有，当成功 */
    """, : : "r" path);
}

# 建目录（已存在也算成功）
def bool make_dir(str path){
    RunC("""
        FILE *probe = fopen(%[path], "rb");
        if (probe) { fclose(probe); return 1; }
        return P_MKDIR(%[path]) == 0;
    """, : : "r" path);
}


# ---------------- 纯 P 的合成函数（不碰 C） ----------------

# 复制文件：读字节 + 写字节，就这两步
def void copy_file(str from, str to){
    write_bytes(to, read_bytes(from));
}
