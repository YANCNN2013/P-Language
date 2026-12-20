# ============================================================================
#  pcc.p —— 用 P 语言写的 P 编译器（自举版）
#
#  规矩跟 pcc.c 一模一样：同样的词法、同样的语法、同样的语义，同样"生成 C、
#  再交给 cc"，RunC 也照样是一条内联的 C 语句块。区别只在谁来写这些规则。
#
#  为什么后端必须是"生成 C + 调真正的 C 编译器"：
#    * 标准库 sys/stdio/stdfile 全靠 RunC 写，RunC 的正文就是 C 代码，
#      不生成 C 就没法把它变成机器码；
#    * RunC 还带 GCC 那套 %[名字] 模板和约束，等价于内联汇编，
#      自己写汇编器/链接器就没意义了。
#  所以自举版跟 C 版一样，是"P -> C"的翻译器，最后一步永远调 cc。
#
#  跟 C 版的分工对应关系（按顺序读就是编译流水线）：
#    1. 词法      字符 -> token 链
#    2. 语法      token 链 -> AST
#    3. 类型/重载 AST -> 带类型的 AST（顺便查错）
#    4. 生成      AST -> C 源码（含整套 P 运行时 + RunC 展开）
#    5. 驱动      调 cc、跑程序、把退出码带回来
#
#  现在完成的是第 1 段，且跟 pcc.c 的词法器逐 token 对齐：
#      pcc  --dump-tokens x.p > a.txt
#      pccp --dump-tokens x.p > b.txt
#      diff a.txt b.txt          # 必须一字不差
#
#  P 的三个硬约束（决定了后面几段怎么建数据结构）：
#    * list 只存数字 —— token / AST 都用 class + next 串成链表；
#    * 字符串不可变、不能下标 —— 取字节用 ss.ord / ss.sub；
#    * 没有字典 —— 名字表用"一个长字符串 + 查找"，或者 class 链表线性找。
# ============================================================================

import stdio as io;
import stdlist as sl;
import stdstr as ss;
import stdfile as sf;
import sys as sy;

# ---------------- token 种类（编号跟 pcc.c 的 TokKind 一模一样） ----------------
define T_EOF 0
define T_INT_LIT 1
define T_FLOAT_LIT 2
define T_STR_LIT 3
define T_IDENT 4
define T_KW_IMPORT 5
define T_KW_AS 6
define T_KW_DEF 7
define T_KW_RETURN 8
define T_KW_IF 9
define T_KW_ELIF 10
define T_KW_ELSE 11
define T_KW_WHILE 12
define T_KW_TRUE 13
define T_KW_FALSE 14
define T_KW_NULL 15
define T_KW_NOT 16
define T_KW_AND 17
define T_KW_OR 18
define T_KW_INT 19
define T_KW_FLOAT 20
define T_KW_STR 21
define T_KW_BOOL 22
define T_KW_LIST 23
define T_KW_VOID 24
define T_KW_I8 25
define T_KW_I16 26
define T_KW_I32 27
define T_KW_I64 28
define T_KW_U8 29
define T_KW_U16 30
define T_KW_U32 31
define T_KW_U64 32
define T_KW_CHAR 33
define T_KW_SHORT 34
define T_KW_LONG 35
define T_KW_DOUBLE 36
define T_KW_UNSIGNED 37
define T_KW_SIGNED 38
define T_KW_BREAK 39
define T_KW_CONTINUE 40
define T_KW_RUNC 41
define T_KW_VOLATILE 42
define T_KW_CLASS 43
define T_KW_STATIC 44
define T_KW_DEFINE 45
define T_KW_TRY 46
define T_KW_EXCEPT 47
define T_KW_FINALLY 48
define T_KW_RAISE 49
define T_PLUS 50
define T_MINUS 51
define T_STAR 52
define T_SLASH 53
define T_DSLASH 54
define T_PERCENT 55
define T_POW 56
define T_ASSIGN 57
define T_EQ 58
define T_NE 59
define T_LT 60
define T_LE 61
define T_GT 62
define T_GE 63
define T_LPAREN 64
define T_RPAREN 65
define T_LBRACE 66
define T_RBRACE 67
define T_LBRACKET 68
define T_RBRACKET 69
define T_COMMA 70
define T_SEMI 71
define T_DOT 72
define T_BANG 73
define T_COLON 74
define T_KW_DICT 75

# ---------------- 常用字符码 ----------------
define CH_TAB 9
define CH_LF 10
define CH_CR 13
define CH_SPACE 32
define CH_BANG 33
define CH_DQ 34
define CH_HASH 35
define CH_PERCENT 37
define CH_SQUOTE 39
define CH_LPAREN 40
define CH_RPAREN 41
define CH_STAR 42
define CH_PLUS 43
define CH_COMMA 44
define CH_MINUS 45
define CH_DOT 46
define CH_SLASH 47
define CH_0 48
define CH_9 57
define CH_COLON 58
define CH_SEMI 59
define CH_LT 60
define CH_ASSIGN 61
define CH_GT 62
define CH_UPPER_A 65
define CH_UPPER_Z 90
define CH_LBRACKET 91
define CH_BACKSLASH 92
define CH_RBRACKET 93
define CH_UNDER 95
define CH_LOWER_A 97
define CH_LOWER_Z 122
define CH_LBRACE 123
define CH_RBRACE 125
define CH_DEL 127

# 所有种类的名字，一行一个、按编号排（tok_name 靠它反查）
str TOK_NAMES = "T_EOF\nT_INT_LIT\nT_FLOAT_LIT\nT_STR_LIT\nT_IDENT\nT_KW_IMPORT\nT_KW_AS\nT_KW_DEF\nT_KW_RETURN\nT_KW_IF\nT_KW_ELIF\nT_KW_ELSE\nT_KW_WHILE\nT_KW_TRUE\nT_KW_FALSE\nT_KW_NULL\nT_KW_NOT\nT_KW_AND\nT_KW_OR\nT_KW_INT\nT_KW_FLOAT\nT_KW_STR\nT_KW_BOOL\nT_KW_LIST\nT_KW_VOID\nT_KW_I8\nT_KW_I16\nT_KW_I32\nT_KW_I64\nT_KW_U8\nT_KW_U16\nT_KW_U32\nT_KW_U64\nT_KW_CHAR\nT_KW_SHORT\nT_KW_LONG\nT_KW_DOUBLE\nT_KW_UNSIGNED\nT_KW_SIGNED\nT_KW_BREAK\nT_KW_CONTINUE\nT_KW_RUNC\nT_KW_VOLATILE\nT_KW_CLASS\nT_KW_STATIC\nT_KW_DEFINE\nT_KW_TRY\nT_KW_EXCEPT\nT_KW_FINALLY\nT_KW_RAISE\nT_PLUS\nT_MINUS\nT_STAR\nT_SLASH\nT_DSLASH\nT_PERCENT\nT_POW\nT_ASSIGN\nT_EQ\nT_NE\nT_LT\nT_LE\nT_GT\nT_GE\nT_LPAREN\nT_RPAREN\nT_LBRACE\nT_RBRACE\nT_LBRACKET\nT_RBRACKET\nT_COMMA\nT_SEMI\nT_DOT\nT_BANG\nT_COLON\nT_KW_DICT";

# ============================================================================
#  1. 词法
# ============================================================================

# 一个 token：种类 + 文本 + 行号 + 在源码里的字节区间
# list 只装数字，装不下 token，所以用 next 串成单链表
class Tok {
    int64 kind;
    str text;
    int64 line;
    int64 off;
    int64 end;
    Tok next;
}

# 词法状态机：源码 + 读到哪 + 已经产出的 token 链
class Lex {
    str src;
    list bytes;      # 源码的字节值，先摊平成数字表，取字节就变成一次下标（P 没有 O(1) 的字符串下标）
    int64 len;
    int64 pos;
    int64 line;
    Tok head;
    Tok tail;
    int64 ntok;
}

def void lex_init(Lex L, str src){
    L.src = src;
    L.len = ss.len(src);
    # 一次性把字节摊平成 list：后面 at() 就是 O(1)，不用每取一个字节都 strlen 一遍
    list bs = [];
    int64 bi = 0;
    while (bi < L.len) {
        bs[bi] = ss.ord(ss.sub(src, bi, bi + 1), 0);
        bi = bi + 1;
    }
    L.bytes = bs;
    L.pos = 0;
    L.line = 1;
    L.head = NULL;
    L.tail = NULL;
    L.ntok = 0;
}

# 报错格式跟 C 版一致（行号: error: 说明），用异常往上抛
def void lex_die(Lex L, int64 line, str msg){
    raise Exception("" + line + ": error: " + msg);
}

# 第 i 个字节的码值；越界给 -1
def int64 at(Lex L, int64 i){
    if (i < 0 or i >= L.len) {
        return -1;
    }
    return L.bytes[i];
}

def bool is_digit(int64 c){
    return c >= CH_0 and c <= CH_9;
}

def bool is_upper(int64 c){
    return c >= CH_UPPER_A and c <= CH_UPPER_Z;
}

def bool is_lower(int64 c){
    return c >= CH_LOWER_A and c <= CH_LOWER_Z;
}

def bool is_alpha(int64 c){
    return is_upper(c) or is_lower(c) or c == CH_UNDER;
}

def bool is_alnum(int64 c){
    return is_alpha(c) or is_digit(c);
}

# 一个字节写成两位小写十六进制
def str hex2(int64 c){
    str digits = "0123456789abcdef";
    int64 hi = c // 16;
    int64 lo = c % 16;
    return ss.sub(digits, hi, hi + 1) + ss.sub(digits, lo, lo + 1);
}

# 收一个 token 进链
def void emit(Lex L, int64 kind, str text, int64 line, int64 off, int64 end){
    Tok t = Tok();
    t.kind = kind;
    t.text = text;
    t.line = line;
    t.off = off;
    t.end = end;
    t.next = NULL;
    if (L.head == NULL) {
        L.head = t;
    }
    else {
        L.tail.next = t;
    }
    L.tail = t;
    L.ntok = L.ntok + 1;
}

# 关键字表：给个词，回它属于哪个关键字；不是关键字就回 T_IDENT
def int64 kw_kind(str w){
    if (w == "import") { return T_KW_IMPORT; }
    if (w == "as") { return T_KW_AS; }
    if (w == "def") { return T_KW_DEF; }
    if (w == "return") { return T_KW_RETURN; }
    if (w == "if") { return T_KW_IF; }
    if (w == "elif") { return T_KW_ELIF; }
    if (w == "else") { return T_KW_ELSE; }
    if (w == "while") { return T_KW_WHILE; }
    if (w == "true") { return T_KW_TRUE; }
    if (w == "false") { return T_KW_FALSE; }
    if (w == "NULL") { return T_KW_NULL; }
    if (w == "not") { return T_KW_NOT; }
    if (w == "and") { return T_KW_AND; }
    if (w == "or") { return T_KW_OR; }
    if (w == "int") { return T_KW_INT; }
    if (w == "float") { return T_KW_FLOAT; }
    if (w == "str") { return T_KW_STR; }
    if (w == "bool") { return T_KW_BOOL; }
    if (w == "list") { return T_KW_LIST; }
    if (w == "dict") { return T_KW_DICT; }
    if (w == "void") { return T_KW_VOID; }
    if (w == "int8") { return T_KW_I8; }
    if (w == "int16") { return T_KW_I16; }
    if (w == "int32") { return T_KW_I32; }
    if (w == "int64") { return T_KW_I64; }
    if (w == "uint8") { return T_KW_U8; }
    if (w == "uint16") { return T_KW_U16; }
    if (w == "uint32") { return T_KW_U32; }
    if (w == "uint64") { return T_KW_U64; }
    if (w == "char") { return T_KW_CHAR; }
    if (w == "short") { return T_KW_SHORT; }
    if (w == "long") { return T_KW_LONG; }
    if (w == "double") { return T_KW_DOUBLE; }
    if (w == "unsigned") { return T_KW_UNSIGNED; }
    if (w == "signed") { return T_KW_SIGNED; }
    if (w == "break") { return T_KW_BREAK; }
    if (w == "continue") { return T_KW_CONTINUE; }
    if (w == "RunC") { return T_KW_RUNC; }
    if (w == "volatile") { return T_KW_VOLATILE; }
    if (w == "class") { return T_KW_CLASS; }
    if (w == "static") { return T_KW_STATIC; }
    if (w == "define") { return T_KW_DEFINE; }
    if (w == "try") { return T_KW_TRY; }
    if (w == "except") { return T_KW_EXCEPT; }
    if (w == "finally") { return T_KW_FINALLY; }
    if (w == "raise") { return T_KW_RAISE; }
    return T_IDENT;
}

# 编号 -> 名字（"T_KW_DEF" 这种），只给对拍用
def str tok_name(int64 k){
    int64 i = 0;
    int64 idx = 0;
    str cur = "";
    int64 n = ss.len(TOK_NAMES);
    while (i <= n) {
        if (i == n or ss.ord(ss.sub(TOK_NAMES, i, i + 1), 0) == CH_LF) {
            if (idx == k) { return cur; }
            idx = idx + 1;
            cur = "";
        }
        else {
            cur = cur + ss.sub(TOK_NAMES, i, i + 1);
        }
        i = i + 1;
    }
    return "T_UNKNOWN";
}

# 按 --dump-tokens 的规矩转义：反斜杠、\n \t \r、其余控制字符写 \xNN
def str dump_escape(str s){
    str out = "";
    int64 i = 0;
    int64 n = ss.len(s);
    while (i < n) {
        int64 c = ss.ord(ss.sub(s, i, i + 1), 0);
        if (c == CH_BACKSLASH) { out = out + "\\\\"; }
        elif (c == CH_LF) { out = out + "\\n"; }
        elif (c == CH_TAB) { out = out + "\\t"; }
        elif (c == CH_CR) { out = out + "\\r"; }
        elif (c < 32 or c == CH_DEL) { out = out + "\\x" + hex2(c); }
        else { out = out + ss.chr(c); }
        i = i + 1;
    }
    return out;
}

# 反斜杠后面的那个字符 -> 真正的字节；不认识的直接报错
def str lex_escape(Lex L){
    if (L.pos >= L.len) {
        lex_die(L, L.line, "字符串写在末尾的 '\\' 后面没有字符了");
    }
    int64 e = at(L, L.pos);
    L.pos = L.pos + 1;
    if (e == 110) { return ss.chr(10); }        # n
    if (e == 116) { return ss.chr(9); }         # t
    if (e == 114) { return ss.chr(13); }        # r
    if (e == 48) { return ss.chr(0); }          # 0
    if (e == 97) { return ss.chr(7); }          # a
    if (e == 98) { return ss.chr(8); }          # b
    if (e == 102) { return ss.chr(12); }        # f
    if (e == 118) { return ss.chr(11); }        # v
    if (e == CH_BACKSLASH) { return ss.chr(92); }
    if (e == CH_SQUOTE) { return ss.chr(39); }
    if (e == CH_DQ) { return ss.chr(34); }
    lex_die(L, L.line, "未知转义符：反斜杠后面跟着一个不认识的字符（支持 n t r 0 a b f v 和反斜杠、引号）");
    return "";
}

# 吃一个字符串字面量的正文（开头引号已经吃掉了），返回解转义后的内容
def str lex_string(Lex L, bool triple){
    str out = "";
    bool cut = false;      # 遇到 \0 之后 C 字符串就到头了，后面不再算
    while (true) {
        if (L.pos >= L.len) {
            if (triple) { lex_die(L, L.line, "多行字符串没有闭合"); }
            lex_die(L, L.line, "字符串没有闭合");
        }
        int64 c = at(L, L.pos);
        if (triple) {
            if (c == CH_DQ and L.pos + 2 < L.len and at(L, L.pos + 1) == CH_DQ and at(L, L.pos + 2) == CH_DQ) {
                L.pos = L.pos + 3;
                break;
            }
        }
        elif (c == CH_DQ) {
            L.pos = L.pos + 1;
            break;
        }
        if (c == CH_LF) {
            if (not triple) {
                lex_die(L, L.line, "单行字符串不能直接换行（要用多行字符串或写成 \\n）");
            }
            L.line = L.line + 1;
            if (not cut) { out = out + ss.chr(10); }
            L.pos = L.pos + 1;
            continue;
        }
        if (c == CH_BACKSLASH) {
            L.pos = L.pos + 1;
            str piece = lex_escape(L);
            if (ss.len(piece) == 0) { cut = true; }
            elif (not cut) { out = out + piece; }
            continue;
        }
        if (not cut) { out = out + ss.chr(c); }
        L.pos = L.pos + 1;
    }
    return out;
}

# 数字：十进制整数，或"数字.数字"的浮点（跟 C 版一致，不认 0x / 1e5）
def void lex_number(Lex L){
    int64 start = L.pos;
    bool isfloat = false;
    while (L.pos < L.len and is_digit(at(L, L.pos))) { L.pos = L.pos + 1; }
    if (L.pos + 1 < L.len and at(L, L.pos) == CH_DOT and is_digit(at(L, L.pos + 1))) {
        isfloat = true;
        L.pos = L.pos + 1;
        while (L.pos < L.len and is_digit(at(L, L.pos))) { L.pos = L.pos + 1; }
    }
    str txt = ss.sub(L.src, start, L.pos);
    if (isfloat) { emit(L, T_FLOAT_LIT, txt, L.line, start, L.pos); }
    else { emit(L, T_INT_LIT, txt, L.line, start, L.pos); }
}

# 标识符 / 关键字
def void lex_ident(Lex L){
    int64 start = L.pos;
    while (L.pos < L.len and is_alnum(at(L, L.pos))) { L.pos = L.pos + 1; }
    str txt = ss.sub(L.src, start, L.pos);
    int64 k = kw_kind(txt);
    if (k == T_IDENT and (txt == "True" or txt == "False" or txt == "None")) {
        lex_die(L, L.line, "'" + txt + "' 不是 P 的关键字：布尔字面量全小写写 true / false，空值写 NULL");
    }
    emit(L, k, txt, L.line, start, L.pos);
}

# 主循环：把整份源码切成 token 链，末尾补一个 T_EOF
def void lex_run(Lex L){
    # 跳过 UTF-8 BOM（记事本存的文件常带）
    if (L.len >= 3 and at(L, 0) == 239 and at(L, 1) == 187 and at(L, 2) == 191) {
        L.pos = 3;
    }
    while (L.pos < L.len) {
        int64 c = at(L, L.pos);

        # 空白
        if (c == CH_SPACE or c == CH_TAB or c == CH_CR) { L.pos = L.pos + 1; continue; }
        if (c == CH_LF) { L.line = L.line + 1; L.pos = L.pos + 1; continue; }

        # 注释：# 单行，/* */ 多行
        if (c == CH_HASH) {
            while (L.pos < L.len and at(L, L.pos) != CH_LF) { L.pos = L.pos + 1; }
            continue;
        }
        if (c == CH_SLASH and at(L, L.pos + 1) == CH_STAR) {
            int64 startline = L.line;
            L.pos = L.pos + 2;
            while (true) {
                if (L.pos + 1 >= L.len) {
                    lex_die(L, startline, "多行注释 /* 没有闭合");
                }
                if (at(L, L.pos) == CH_STAR and at(L, L.pos + 1) == CH_SLASH) {
                    L.pos = L.pos + 2;
                    break;
                }
                if (at(L, L.pos) == CH_LF) { L.line = L.line + 1; }
                L.pos = L.pos + 1;
            }
            continue;
        }

        # 字符串
        if (c == CH_DQ) {
            int64 startline = L.line;
            bool triple = false;
            if (L.pos + 2 < L.len and at(L, L.pos + 1) == CH_DQ and at(L, L.pos + 2) == CH_DQ) {
                triple = true;
                L.pos = L.pos + 3;
            }
            else {
                L.pos = L.pos + 1;
            }
            str txt = lex_string(L, triple);
            emit(L, T_STR_LIT, txt, startline, 0, 0);
            continue;
        }

        # 数字
        if (is_digit(c)) { lex_number(L); continue; }

        # 标识符 / 关键字
        if (is_alpha(c)) { lex_ident(L); continue; }

        # 运算符与分隔符
        int64 start = L.pos;
        int64 kind = T_EOF;
        int64 nxt = at(L, L.pos + 1);
        if (c == CH_PLUS) { kind = T_PLUS; L.pos = L.pos + 1; }
        elif (c == CH_MINUS) { kind = T_MINUS; L.pos = L.pos + 1; }
        elif (c == CH_STAR) {
            if (nxt == CH_STAR) { kind = T_POW; L.pos = L.pos + 2; }
            else { kind = T_STAR; L.pos = L.pos + 1; }
        }
        elif (c == CH_SLASH) {
            if (nxt == CH_SLASH) { kind = T_DSLASH; L.pos = L.pos + 2; }
            else { kind = T_SLASH; L.pos = L.pos + 1; }
        }
        elif (c == CH_PERCENT) { kind = T_PERCENT; L.pos = L.pos + 1; }
        elif (c == CH_ASSIGN) {
            if (nxt == CH_ASSIGN) { kind = T_EQ; L.pos = L.pos + 2; }
            else { kind = T_ASSIGN; L.pos = L.pos + 1; }
        }
        elif (c == CH_BANG) {
            if (nxt == CH_ASSIGN) { kind = T_NE; L.pos = L.pos + 2; }
            else { kind = T_BANG; L.pos = L.pos + 1; }
        }
        elif (c == CH_LT) {
            if (nxt == CH_ASSIGN) { kind = T_LE; L.pos = L.pos + 2; }
            else { kind = T_LT; L.pos = L.pos + 1; }
        }
        elif (c == CH_GT) {
            if (nxt == CH_ASSIGN) { kind = T_GE; L.pos = L.pos + 2; }
            else { kind = T_GT; L.pos = L.pos + 1; }
        }
        elif (c == CH_LPAREN) { kind = T_LPAREN; L.pos = L.pos + 1; }
        elif (c == CH_RPAREN) { kind = T_RPAREN; L.pos = L.pos + 1; }
        elif (c == CH_LBRACE) { kind = T_LBRACE; L.pos = L.pos + 1; }
        elif (c == CH_RBRACE) { kind = T_RBRACE; L.pos = L.pos + 1; }
        elif (c == CH_LBRACKET) { kind = T_LBRACKET; L.pos = L.pos + 1; }
        elif (c == CH_RBRACKET) { kind = T_RBRACKET; L.pos = L.pos + 1; }
        elif (c == CH_COMMA) { kind = T_COMMA; L.pos = L.pos + 1; }
        elif (c == CH_SEMI) { kind = T_SEMI; L.pos = L.pos + 1; }
        elif (c == CH_DOT) { kind = T_DOT; L.pos = L.pos + 1; }
        elif (c == CH_COLON) { kind = T_COLON; L.pos = L.pos + 1; }
        else {
            lex_die(L, L.line, "不认识的字符 '" + ss.chr(c) + "' (0x" + hex2(c) + ")");
        }
        emit(L, kind, "", L.line, start, L.pos);
    }
    emit(L, T_EOF, "", L.line, L.pos, L.pos);
}

# ============================================================================
#  2. 语法：token 链 -> 语法树
#
#  跟 pcc.c 的递归下降一一对应，产出的树也一模一样：每个节点的形状都写死
#  在下面这几个注释里，pcc --dump-ast 和 pccp --dump-ast 的输出必须一字不差。
#
#  P 没有"联合体 + 一堆指针字段"，所以树用一锅烩的通用节点 Nd：
#      kind  节点种类（"S_IF" / "E_BIN" ...）
#      a b c 三个附加字符串（名字 / 类型名 / 运算符名 / 原文）
#      n     一个附加整数（子节点个数 / 参数个数 / -1 表示没有）
#      kids  子节点
#  dump 的规矩：KIND [a] [b] [c] [n]，空串和 -1 不打；子节点缩进 2 格。
# ============================================================================

class Nd {
    str kind;
    str a;
    str b;
    str c;
    int64 n;
    Nd list kids;
    int64 line;      # 这个节点从哪一行来的（报错用；不影响 dump 格式）
}

# 建节点时顺手记下"当前正在看的 token 行号"（ptok 每次都会更新 g_ln）
int64 g_ln = 1;

def Nd nd(str k){
    Nd x = Nd();
    x.kind = k;
    x.a = "";
    x.b = "";
    x.c = "";
    x.n = -1;
    x.line = g_ln;
    Nd list ks = [];
    x.kids = ks;
    return x;
}

def Nd nd1(str k, str a){
    Nd x = nd(k);
    x.a = a;
    return x;
}

def Nd nd2(str k, str a, str b){
    Nd x = nd(k);
    x.a = a;
    x.b = b;
    return x;
}

def Nd nd3(str k, str a, str b, str c){
    Nd x = nd(k);
    x.a = a;
    x.b = b;
    x.c = c;
    return x;
}

# 挂一个子节点（P 的 list 只存数字，但可以声明成 Nd list；下标写到末尾就相当于 push）
def void push(Nd x, Nd y){
    Nd list ks = x.kids;
    ks[sl.len(ks)] = y;
    x.kids = ks;
}

def str spaces(int64 n){
    str s = "";
    int64 i = 0;
    while (i < n) { s = s + " "; i = i + 1; }
    return s;
}

def void nd_dump(Nd x, int64 ind){
    str s = spaces(ind) + x.kind;
    if (x.a != "") { s = s + " " + x.a; }
    # E_INT/E_STR/S_CCODE 的 b 是"生成 C 用的真值"，dump 口径跟 C 一样只看 a
    if (x.b != "" and x.kind != "E_INT" and x.kind != "E_STR" and x.kind != "S_CCODE") {
        s = s + " " + x.b;
    }
    if (x.c != "") { s = s + " " + x.c; }
    if (x.n >= 0) { s = s + " " + x.n; }
    io.print(s);
    Nd list ks = x.kids;
    int64 i = 0;
    while (i < sl.len(ks)) {
        nd_dump(ks[i], ind + 2);
        i = i + 1;
    }
}

# ---------------- 语法分析器的状态 ----------------

class Par {
    str src;
    Tok list toks;
    int64 i;
}

def void pdie(Par p, str msg){
    raise Exception("" + ptok(p, 0).line + ": error: " + msg);
}

# 往前看第 off 个 token（越界就给最后一个，也就是 T_EOF）
def Tok ptok(Par p, int64 off){
    int64 n = sl.len(p.toks);
    int64 j = p.i + off;
    if (j >= n) { j = n - 1; }
    if (j < 0) { j = 0; }
    Tok t = p.toks[j];
    g_ln = t.line;
    return t;
}

def bool pcheck(Par p, int64 k){
    return ptok(p, 0).kind == k;
}

def Tok padv(Par p){
    Tok t = p.toks[p.i];
    if (p.i + 1 < sl.len(p.toks)) { p.i = p.i + 1; }
    return t;
}

def bool paccept(Par p, int64 k){
    if (pcheck(p, k)) { padv(p); return true; }
    return false;
}

def Tok pexpect(Par p, int64 k, str where){
    if (not pcheck(p, k)) {
        pdie(p, where + " 这里应该是 " + tok_desc(tok_name(k)) + "，实际是 " + tok_desc(tok_name(ptok(p, 0).kind)));
    }
    return padv(p);
}

# ---------------- 类型 ----------------

# 一次类型扫描的结果：类型的写法 + 吃掉了几个 token
class Tr {
    str name;
    int64 used;
}

def bool is_ty_tok(int64 k){
    if (k == T_KW_INT or k == T_KW_FLOAT or k == T_KW_STR or k == T_KW_BOOL) { return true; }
    if (k == T_KW_LIST or k == T_KW_DICT or k == T_KW_VOID) { return true; }
    if (k >= T_KW_I8 and k <= T_KW_DOUBLE) { return true; }
    if (k == T_KW_UNSIGNED or k == T_KW_SIGNED) { return true; }
    return false;
}

# 基础类型（不含后面的 list / dict 后缀）。
# 返回的 used == 0 表示"这里不是一个类型"，典型情况是 `unsigned 42` 里的 unsigned。
def Tr scan_ty1(Par p, int64 off){
    Tr r = Tr();
    r.name = "";
    r.used = 0;

    int64 i = off;
    int64 uns = 0;
    int64 sgnd = 0;
    while (ptok(p, i).kind == T_KW_UNSIGNED or ptok(p, i).kind == T_KW_SIGNED) {
        if (ptok(p, i).kind == T_KW_UNSIGNED) { uns = 1; }
        else { sgnd = 1; }
        i = i + 1;
    }
    int64 k = ptok(p, i).kind;

    if (k == T_KW_STR or k == T_KW_BOOL or k == T_KW_LIST or k == T_KW_DICT or k == T_KW_VOID) {
        if (uns == 1 or sgnd == 1) { return r; }
        if (k == T_KW_STR) { r.name = "str"; }
        elif (k == T_KW_BOOL) { r.name = "bool"; }
        elif (k == T_KW_LIST) { r.name = "list"; }
        elif (k == T_KW_DICT) { r.name = "dict"; }
        else { r.name = "void"; }
        r.used = i - off + 1;
        return r;
    }
    if (k == T_KW_FLOAT) {
        if (uns == 1 or sgnd == 1) { return r; }
        r.name = "float";
        r.used = i - off + 1;
        return r;
    }
    if (k == T_KW_DOUBLE) {
        if (uns == 1 or sgnd == 1) { return r; }
        r.name = "double";
        r.used = i - off + 1;
        return r;
    }
    if (k == T_KW_LONG) {
        i = i + 1;
        if (ptok(p, i).kind == T_KW_DOUBLE) {
            if (uns == 1 or sgnd == 1) { return r; }
            r.name = "long double";
            r.used = i - off + 1;
            return r;
        }
        if (ptok(p, i).kind == T_KW_LONG) { i = i + 1; }
        if (ptok(p, i).kind == T_KW_INT) { i = i + 1; }
        if (uns == 1) { r.name = "unsigned long long"; }
        else { r.name = "long long"; }
        r.used = i - off;
        return r;
    }
    if (k == T_KW_SHORT) {
        i = i + 1;
        if (ptok(p, i).kind == T_KW_INT) { i = i + 1; }
        if (uns == 1) { r.name = "uint16"; }
        else { r.name = "int16"; }
        r.used = i - off;
        return r;
    }
    if (k == T_KW_CHAR) {
        i = i + 1;
        if (uns == 1) { r.name = "uint8"; }
        else { r.name = "int8"; }
        r.used = i - off;
        return r;
    }
    if (k == T_KW_INT) {
        i = i + 1;
        if (uns == 1) { r.name = "unsigned int"; }
        else { r.name = "int"; }
        r.used = i - off;
        return r;
    }
    if (k >= T_KW_I8 and k <= T_KW_U64) {
        int64 isu = 0;
        if (k >= T_KW_U8) { isu = 1; }
        if (uns == 1 and isu == 1) { return r; }
        if (sgnd == 1 and isu == 0) { return r; }
        int64 idx = k - T_KW_I8;
        if (isu == 1) { idx = k - T_KW_U8; }
        # 名字跟 pcc.c 的 type_name 一模一样：int8 / int16 / int / long long
        if (idx == 0) { r.name = "int8"; }
        elif (idx == 1) { r.name = "int16"; }
        elif (idx == 2) { r.name = "int"; }
        else { r.name = "long long"; }
        if (isu == 1) {
            if (idx == 0) { r.name = "uint8"; }
            elif (idx == 1) { r.name = "uint16"; }
            elif (idx == 2) { r.name = "unsigned int"; }
            else { r.name = "unsigned long long"; }
        }
        r.used = i - off + 1;
        return r;
    }
    # 用户定义的类型：class 的名字，后面必须再跟一个变量名，免得把 a.b 里的 a 当类型
    if (uns == 0 and sgnd == 0 and k == T_IDENT) {
        int64 nx = ptok(p, i + 1).kind;
        if (nx == T_IDENT or nx == T_KW_LIST or nx == T_KW_DICT) {
            r.name = ptok(p, i).text;
            r.used = i - off + 1;
            return r;
        }
    }
    if (uns == 1 or sgnd == 1) {
        # 只有 unsigned / signed，后面直接跟变量名：当 unsigned int / int 用
        if (ptok(p, i).kind == T_IDENT) {
            if (uns == 1) { r.name = "unsigned int"; }
            else { r.name = "int"; }
            r.used = i - off;
            return r;
        }
        return r;
    }
    return r;
}

# 基础类型读完，后面每跟一个 list / dict 就套一层
def Tr scan_ty(Par p, int64 off){
    Tr r = scan_ty1(p, off);
    if (r.used <= 0) { return r; }
    while (true) {
        int64 k = ptok(p, r.used).kind;
        if (k == T_KW_LIST) {
            r.name = r.name + " list";
            r.used = r.used + 1;
            continue;
        }
        if (k == T_KW_DICT) {
            r.name = r.name + " dict";
            r.used = r.used + 1;
            continue;
        }
        break;
    }
    return r;
}

def str parse_type(Par p, str where){
    Tr r = scan_ty(p, 0);
    if (r.used <= 0) {
        pdie(p, where + " 这里需要一个类型（int / long / double / uint8 … str / bool / list / dict / void），实际是 "
                 + tok_desc(tok_name(ptok(p, 0).kind)));
    }
    int64 n = r.used;
    while (n > 0) { padv(p); n = n - 1; }
    return r.name;
}

# ---------------- 表达式 ----------------
#
# E_INT    a=十进制值 [c="u"]
# E_FLOAT  a=源码原文
# E_STR    a=转义后的文本
# E_BOOL   a="1" / "0"
# E_NULL   —
# E_IDENT  a=名字
# E_MEMBER a=成员名            + 1 个孩子（左边）
# E_BIN    a=运算符            + 2 个孩子
# E_UN     a=运算符            + 1 个孩子
# E_INDEX                      + 2 个孩子（被索引的、下标）
# E_CALL   n=实参个数          + 孩子：被调用者，然后每个 E_ARG（a=名字或 -，1 个孩子）
# E_CHAIN  n=比较符个数        + 孩子：表达式, E_OP, 表达式, ...
# E_LIST   n=元素个数          + 元素孩子
# E_DICT   n=键值对个数        + 每个 E_PAIR（2 个孩子：键、值）
# --------------------------------------------------------------------------

# 十进制字面量是不是超过了 int64 上限（超过就按无符号 64 位看，跟 C 版的 u64 标志一样）
def bool int_too_big(str txt){
    str mx = "9223372036854775807";
    int64 n = ss.len(txt);
    if (n > 19) { return true; }
    if (n < 19) { return false; }
    int64 i = 0;
    while (i < 19) {
        int64 a = ss.ord(ss.sub(txt, i, i + 1), 0);
        int64 b = ss.ord(ss.sub(mx, i, i + 1), 0);
        if (a > b) { return true; }
        if (a < b) { return false; }
        i = i + 1;
    }
    return false;
}

def Nd p_primary(Par p){
    Tok t = ptok(p, 0);
    int64 k = t.kind;

    if (k == T_INT_LIT) {
        Nd e = nd("E_INT");
        str txt = t.text;
        e.a = "" + ss.to_int(txt);
        e.b = txt;                       # 原文：无符号字面量要按原文取 u64，别走有符号
        if (int_too_big(txt)) { e.c = "u"; }
        padv(p);
        return e;
    }
    if (k == T_FLOAT_LIT) {
        Nd e = nd("E_FLOAT");
        e.a = t.text;
        padv(p);
        return e;
    }
    if (k == T_STR_LIT) {
        Nd e = nd("E_STR");
        e.a = dump_escape(t.text);   # 给 --dump-ast 用（跟 C 版的 d_esc 一样）
        e.b = t.text;                # 真值：生成 C 的时候直接按字节转义
        padv(p);
        return e;
    }
    if (k == T_KW_TRUE or k == T_KW_FALSE) {
        Nd e = nd("E_BOOL");
        if (k == T_KW_TRUE) { e.a = "1"; }
        else { e.a = "0"; }
        padv(p);
        return e;
    }
    if (k == T_KW_NULL) {
        Nd e = nd("E_NULL");
        padv(p);
        return e;
    }
    if (k == T_IDENT) {
        Nd e = nd1("E_IDENT", t.text);
        padv(p);
        return e;
    }
    if (k == T_LPAREN) {
        padv(p);
        Nd e = p_expr(p);
        pexpect(p, T_RPAREN, "括号表达式");
        return e;
    }
    if (k == T_LBRACKET) {
        Nd e = nd("E_LIST");
        int64 cnt = 0;
        padv(p);
        if (not pcheck(p, T_RBRACKET)) {
            while (true) {
                push(e, p_expr(p));
                cnt = cnt + 1;
                if (not paccept(p, T_COMMA)) { break; }
                if (pcheck(p, T_RBRACKET)) { break; }
            }
        }
        pexpect(p, T_RBRACKET, "列表字面量");
        e.n = cnt;
        return e;
    }
    if (k == T_LBRACE) {
        Nd e = nd("E_DICT");
        int64 cnt = 0;
        padv(p);
        if (not pcheck(p, T_RBRACE)) {
            while (true) {
                Nd pair = nd("E_PAIR");
                push(pair, p_expr(p));
                pexpect(p, T_COLON, "字典的键值对（写成 键: 值）");
                push(pair, p_expr(p));
                push(e, pair);
                cnt = cnt + 1;
                if (not paccept(p, T_COMMA)) { break; }
                if (pcheck(p, T_RBRACE)) { break; }
            }
        }
        pexpect(p, T_RBRACE, "字典字面量");
        e.n = cnt;
        return e;
    }
    pdie(p, "这里需要一个表达式，实际是 " + tok_desc(tok_name(k)));
    return nd("E_NULL");
}

def Nd p_postfix(Par p){
    Nd e = p_primary(p);
    while (true) {
        if (pcheck(p, T_LPAREN)) {
            Nd call = nd("E_CALL");
            push(call, e);
            int64 cnt = 0;
            padv(p);
            if (not pcheck(p, T_RPAREN)) {
                while (true) {
                    str aname = "-";
                    # 具名实参： name=expr
                    if (pcheck(p, T_IDENT) and ptok(p, 1).kind == T_ASSIGN) {
                        aname = padv(p).text;
                        padv(p);
                    }
                    Nd arg = nd1("E_ARG", aname);
                    push(arg, p_expr(p));
                    push(call, arg);
                    cnt = cnt + 1;
                    if (not paccept(p, T_COMMA)) { break; }
                    if (pcheck(p, T_RPAREN)) { break; }
                }
            }
            pexpect(p, T_RPAREN, "函数调用的参数表");
            call.n = cnt;
            e = call;
            continue;
        }
        if (pcheck(p, T_DOT)) {
            Nd mem = nd("E_MEMBER");
            push(mem, e);
            padv(p);
            mem.a = pexpect(p, T_IDENT, "'.' 后面").text;
            e = mem;
            continue;
        }
        if (pcheck(p, T_LBRACKET)) {
            Nd idx = nd("E_INDEX");
            push(idx, e);
            padv(p);
            push(idx, p_expr(p));
            pexpect(p, T_RBRACKET, "下标");
            e = idx;
            continue;
        }
        break;
    }
    return e;
}

# 幂是右结合，而且比一元运算符高： -2**2 == -(2**2)
def Nd p_pow(Par p){
    Nd base = p_postfix(p);
    if (pcheck(p, T_POW)) {
        padv(p);
        Nd e = nd1("E_BIN", "T_POW");
        push(e, base);
        push(e, p_unary(p));
        return e;
    }
    return base;
}

def Nd p_unary(Par p){
    Tok t = ptok(p, 0);

    # unsigned 42 / unsigned -1 / unsigned 3.14：把字面量当无符号数
    if (t.kind == T_KW_UNSIGNED) {
        int64 neg = 0;
        Tok num = ptok(p, 0);
        if (ptok(p, 1).kind == T_INT_LIT or ptok(p, 1).kind == T_FLOAT_LIT) {
            padv(p);
            num = padv(p);
        }
        elif (ptok(p, 1).kind == T_MINUS and
              (ptok(p, 2).kind == T_INT_LIT or ptok(p, 2).kind == T_FLOAT_LIT)) {
            padv(p);
            padv(p);
            num = padv(p);
            neg = 1;
        }
        else {
            pdie(p, "unsigned 后面要跟一个数字字面量（unsigned 42 / unsigned -1 / unsigned 3.14）");
        }
        if (num.kind == T_INT_LIT) {
            Nd e = nd("E_INT");
            int64 v = ss.to_int(num.text);
            if (neg == 1) { v = -v; }
            e.a = "" + v;
            e.c = "u";
            if (neg == 1) { e.b = "-" + num.text; }
            else { e.b = num.text; }
            return e;
        }
        Nd e = nd("E_FLOAT");
        e.a = num.text;
        return e;
    }

    if (t.kind == T_MINUS or t.kind == T_PLUS or t.kind == T_BANG) {
        padv(p);
        Nd e = nd1("E_UN", tok_name(t.kind));
        push(e, p_unary(p));
        return e;
    }
    return p_pow(p);
}

def Nd p_mul(Par p){
    Nd left = p_unary(p);
    while (true) {
        int64 k = ptok(p, 0).kind;
        if (k == T_STAR or k == T_SLASH or k == T_DSLASH or k == T_PERCENT) {
            padv(p);
            Nd e = nd1("E_BIN", tok_name(k));
            push(e, left);
            push(e, p_unary(p));
            left = e;
        }
        else { break; }
    }
    return left;
}

def Nd p_add(Par p){
    Nd left = p_mul(p);
    while (true) {
        int64 k = ptok(p, 0).kind;
        if (k == T_PLUS or k == T_MINUS) {
            padv(p);
            Nd e = nd1("E_BIN", tok_name(k));
            push(e, left);
            push(e, p_mul(p));
            left = e;
        }
        else { break; }
    }
    return left;
}

def bool is_cmp(int64 k){
    if (k == T_LT or k == T_LE or k == T_GT or k == T_GE) { return true; }
    if (k == T_EQ or k == T_NE) { return true; }
    return false;
}

# 比较，支持连写： 1 < x <= 10（多于一个比较符才做成 E_CHAIN）
def Nd p_cmp(Par p){
    Nd first = p_add(p);
    if (not is_cmp(ptok(p, 0).kind)) { return first; }

    Nd e = nd("E_CHAIN");
    push(e, first);
    int64 cnt = 0;
    while (is_cmp(ptok(p, 0).kind)) {
        int64 op = padv(p).kind;
        Nd opn = nd1("E_OP", tok_name(op));
        push(e, opn);
        push(e, p_add(p));
        cnt = cnt + 1;
    }
    e.n = cnt;
    if (cnt == 1) {
        # 只有一个比较符就是普通二元运算，不用套链式结构
        Nd list ks = e.kids;
        Nd b = nd1("E_BIN", ks[1].a);
        push(b, ks[0]);
        push(b, ks[2]);
        return b;
    }
    return e;
}

def Nd p_not(Par p){
    if (pcheck(p, T_KW_NOT)) {
        padv(p);
        Nd e = nd1("E_UN", "T_KW_NOT");
        push(e, p_not(p));
        return e;
    }
    return p_cmp(p);
}

def Nd p_and(Par p){
    Nd left = p_not(p);
    while (true) {
        if (pcheck(p, T_KW_AND)) {
            padv(p);
            Nd e = nd1("E_BIN", "T_KW_AND");
            push(e, left);
            push(e, p_not(p));
            left = e;
        }
        elif (pcheck(p, T_KW_NOT)) {
            pdie(p, "两个操作数之间缺少运算符：`not` 前面要写 and 或 or（「并且不是」写 and not）");
        }
        else { break; }
    }
    return left;
}

def Nd p_or(Par p){
    Nd left = p_and(p);
    while (pcheck(p, T_KW_OR)) {
        padv(p);
        Nd e = nd1("E_BIN", "T_KW_OR");
        push(e, left);
        push(e, p_and(p));
        left = e;
    }
    return left;
}

def Nd p_expr(Par p){
    return p_or(p);
}

# ---------------- 语句 ----------------
#
# S_BLOCK   n=语句条数          + 语句
# S_IMPORT  a=模块 b=别名
# S_DECL    a=类型              + 每个 S_NAME（a=名字，有初值就带 1 个孩子）
# S_ASSIGN                      + 2 个孩子：目标、值
# S_EXPR                        + 1 个孩子
# S_IF      n=分支数            + 每个分支：S_COND（1 个孩子）, 块；else 是 S_ELSE（1 个孩子）
# S_WHILE                       + 条件、块
# S_RETURN                      + 0 或 1 个孩子
# S_BREAK / S_CONTINUE          —
# S_DEF     a=返回类型 b=名字 c="ctor" n=*args 下标   + 形参 S_PARAM（a=身份 b=类型 c=名字，可带默认值孩子）, 块
# S_RUNC    n=volatile          + S_CCODE（a=转义后的模板）, S_OP（a=约束 b=名字 n=段号，1 个孩子）, S_CLOBBER（a=名字）
# S_CLASS   a=类名 b=父类或 - n=字段数   + S_FIELD（a=static b=类型 c=名字，可带初值孩子）, 方法
# S_TRY                         + S_TRYBODY（1 个孩子）, S_EXCEPT（a=类型或 - b=变量或 -，1 个孩子）, S_FINALLY（1 个孩子）
# S_RAISE                       + 0 或 1 个孩子
# --------------------------------------------------------------------------

def bool is_literal(Nd e){
    if (e.kind == "E_UN" and (e.a == "T_MINUS" or e.a == "T_PLUS")) {
        Nd list ks = e.kids;
        if (sl.len(ks) == 1 and (ks[0].kind == "E_INT" or ks[0].kind == "E_FLOAT")) {
            return true;
        }
        return false;
    }
    if (e.kind == "E_INT" or e.kind == "E_FLOAT" or e.kind == "E_STR") { return true; }
    if (e.kind == "E_BOOL" or e.kind == "E_NULL") { return true; }
    return false;
}

def Nd p_block(Par p){
    Nd blk = nd("S_BLOCK");
    int64 cnt = 0;
    pexpect(p, T_LBRACE, "语句块");
    while (not pcheck(p, T_RBRACE)) {
        if (pcheck(p, T_EOF)) { pdie(p, "语句块 { 没有闭合"); }
        push(blk, p_stmt(p));
        cnt = cnt + 1;
    }
    pexpect(p, T_RBRACE, "语句块");
    blk.n = cnt;
    return blk;
}

def Nd p_import(Par p){
    padv(p);
    str mod = pexpect(p, T_IDENT, "import 后面").text;
    str alias = mod;
    if (paccept(p, T_KW_AS)) {
        alias = pexpect(p, T_IDENT, "as 后面").text;
    }
    return nd2("S_IMPORT", mod, alias);
}

def Nd p_decl(Par p){
    Nd s = nd("S_DECL");
    s.a = parse_type(p, "变量声明");
    if (s.a == "void") { pdie(p, "不能声明 void 类型的变量"); }
    while (true) {
        str nm = pexpect(p, T_IDENT, "变量声明").text;
        Nd item = nd1("S_NAME", nm);
        if (paccept(p, T_ASSIGN)) {
            push(item, p_expr(p));
        }
        push(s, item);
        if (not paccept(p, T_COMMA)) { break; }
    }
    return s;
}

# def 的形参表。ctor_name 非空表示"这是在写类的构造函数"。
# 形参身份：pos / posonly / kwonly / varargs
def Nd p_def(Par p, str ctor_name){
    Nd s = nd("S_DEF");
    padv(p);

    str ret = "";
    str fname = "";
    int64 is_ctor = 0;

    # 构造函数：def Point(...) —— 名字等于类名、返回类型省略
    if (ctor_name != "" and pcheck(p, T_IDENT) and ptok(p, 0).text == ctor_name and
        ptok(p, 1).kind == T_LPAREN) {
        ret = "void";
        is_ctor = 1;
        fname = padv(p).text;
    }
    else {
        ret = parse_type(p, "def 的返回类型");
        fname = pexpect(p, T_IDENT, "def 的函数名").text;
        if (ctor_name != "" and fname == ctor_name) {
            if (ret != "void") {
                pdie(p, "构造函数 '" + ctor_name + "' 不能有返回类型");
            }
            is_ctor = 1;
        }
    }

    pexpect(p, T_LPAREN, "函数参数表");
    int64 vararg = -1;
    int64 nparams = 0;
    if (not pcheck(p, T_RPAREN)) {
        int64 konly = 0;
        int64 slash_done = 0;
        int64 seen_default_pos = 0;
        while (true) {
            # '/'：它前面的形参只能按位置传
            if (pcheck(p, T_SLASH)) {
                padv(p);
                if (slash_done == 1) { pdie(p, "'/' 只能写一次"); }
                if (konly == 1) { pdie(p, "'/' 要写在 '*' 前面"); }
                if (nparams == 0) { pdie(p, "'/' 前面至少要有一个参数（它标的是它前面那些）"); }
                Nd list ks = s.kids;
                int64 q = 0;
                while (q < nparams) {
                    ks[q].a = "posonly";
                    q = q + 1;
                }
                slash_done = 1;
                if (not paccept(p, T_COMMA)) { break; }
                continue;
            }
            # '*'：单独一个表示后面全是强制关键字参数；*args 收多余的位置实参
            if (pcheck(p, T_STAR)) {
                padv(p);
                if (konly == 1) { pdie(p, "'*' 只能写一次"); }
                konly = 1;
                if (pcheck(p, T_IDENT) and
                    (ptok(p, 1).kind == T_COMMA or ptok(p, 1).kind == T_RPAREN)) {
                    str pn = padv(p).text;
                    if (vararg >= 0) { pdie(p, "只能有一个 *args"); }
                    Nd prm = nd3("S_PARAM", "varargs", "list", pn);
                    push(s, prm);
                    vararg = nparams;
                    nparams = nparams + 1;
                }
                elif (not pcheck(p, T_COMMA) and not pcheck(p, T_RPAREN)) {
                    pdie(p, "'*' 后面要么直接跟 ',' 或 ')'，要么跟一个名字（*args）");
                }
                if (not paccept(p, T_COMMA)) { break; }
                continue;
            }
            if (pcheck(p, T_POW)) {
                pdie(p, "**kwargs 还不支持");
            }
            {
                str pt = parse_type(p, "参数类型");
                Tok pn = pexpect(p, T_IDENT, "参数名");
                if (pt == "void") { pdie(p, "参数不能是 void 类型"); }
                str kind = "pos";
                if (konly == 1) { kind = "kwonly"; }
                Nd prm = nd3("S_PARAM", kind, pt, pn.text);
                if (paccept(p, T_ASSIGN)) {
                    Nd dflt = p_expr(p);
                    if (not is_literal(dflt)) {
                        pdie(p, "参数的默认值只能是字面量（数字 / 字符串 / true / false / NULL）");
                    }
                    push(prm, dflt);
                    if (konly == 0) { seen_default_pos = 1; }
                }
                elif (konly == 0 and seen_default_pos == 1) {
                    pdie(p, "参数 '" + pn.text + "' 没有默认值，但它前面已经有带默认值的参数了（位置参数的默认值只能从右往左连续给；想随便给就放到 '*' 后面）");
                }
                push(s, prm);
                nparams = nparams + 1;
            }
            if (not paccept(p, T_COMMA)) { break; }
        }
    }
    pexpect(p, T_RPAREN, "函数参数表");
    push(s, p_block(p));

    s.a = ret;
    s.b = fname;
    if (is_ctor == 1) { s.c = "ctor"; }
    s.n = vararg;
    return s;
}

# class Point(Parent) { 字段; 方法 }
def Nd p_class(Par p){
    Nd s = nd("S_CLASS");
    int64 nfields = 0;
    padv(p);
    s.a = pexpect(p, T_IDENT, "class 后面").text;
    s.b = "-";
    if (paccept(p, T_LPAREN)) {
        s.b = pexpect(p, T_IDENT, "class 的父类名").text;
        if (paccept(p, T_COMMA)) {
            pdie(p, "P 只支持单继承");
        }
        pexpect(p, T_RPAREN, "class 的父类后面的 ')'");
    }
    pexpect(p, T_LBRACE, "class 的 {");
    while (not pcheck(p, T_RBRACE)) {
        if (pcheck(p, T_EOF)) { pdie(p, "class 的 { 没有闭合"); }
        if (pcheck(p, T_KW_DEF)) {
            push(s, p_def(p, s.a));
            continue;
        }
        {
            int64 is_static = 0;
            if (pcheck(p, T_KW_STATIC)) {
                padv(p);
                is_static = 1;
            }
            if (is_ty_tok(ptok(p, 0).kind) or
                (pcheck(p, T_IDENT) and (ptok(p, 1).kind == T_IDENT or
                                         ptok(p, 1).kind == T_KW_LIST or
                                         ptok(p, 1).kind == T_KW_DICT))) {
                Tr tr = scan_ty(p, 0);
                if (tr.used <= 0) {
                    pdie(p, "class 的字段这里需要一个类型，实际是 " + tok_desc(tok_name(ptok(p, 0).kind)));
                }
                int64 n = tr.used;
                while (n > 0) { padv(p); n = n - 1; }
                if (tr.name == "void") { pdie(p, "字段不能是 void 类型"); }
                while (true) {
                    str nm = pexpect(p, T_IDENT, "字段名").text;
                    Nd fld = nd3("S_FIELD", "", tr.name, nm);
                    if (is_static == 1) { fld.a = "1"; }
                    else { fld.a = "0"; }
                    if (paccept(p, T_ASSIGN)) {
                        push(fld, p_expr(p));
                    }
                    push(s, fld);
                    nfields = nfields + 1;
                    if (not paccept(p, T_COMMA)) { break; }
                }
                while (pcheck(p, T_SEMI)) { padv(p); }
                continue;
            }
            if (is_static == 1) {
                pdie(p, "static 后面要跟一个字段声明（static double PI = 3.14;）");
            }
        }
        pdie(p, "class 里只能写字段和方法，实际是 " + tok_desc(tok_name(ptok(p, 0).kind)));
    }
    pexpect(p, T_RBRACE, "class 的 }");
    s.n = nfields;
    return s;
}

def Nd p_try(Par p){
    Nd s = nd("S_TRY");
    int64 ncatch = 0;
    int64 nfin = 0;
    padv(p);
    Nd body = nd("S_TRYBODY");
    push(body, p_block(p));
    push(s, body);

    while (pcheck(p, T_KW_EXCEPT)) {
        padv(p);
        str ty = "-";
        str var = "-";
        if (not pcheck(p, T_LBRACE)) {
            ty = pexpect(p, T_IDENT, "except 后面").text;
            if (paccept(p, T_KW_AS)) {
                var = pexpect(p, T_IDENT, "as 后面").text;
            }
        }
        Nd ex = nd2("S_EXCEPT", ty, var);
        push(ex, p_block(p));
        push(s, ex);
        ncatch = ncatch + 1;
    }

    if (pcheck(p, T_KW_FINALLY)) {
        padv(p);
        Nd fin = nd("S_FINALLY");
        push(fin, p_block(p));
        push(s, fin);
        nfin = 1;
    }
    if (ncatch == 0 and nfin == 0) {
        pdie(p, "try 后面至少要有一个 except 或 finally");
    }
    return s;
}

def Nd p_if(Par p){
    Nd s = nd("S_IF");
    int64 nbranch = 0;
    padv(p);
    pexpect(p, T_LPAREN, "if 后面");
    {
        Nd c = nd("S_COND");
        push(c, p_expr(p));
        pexpect(p, T_RPAREN, "if 条件");
        push(s, c);
        push(s, p_block(p));
        nbranch = nbranch + 1;
    }
    while (pcheck(p, T_KW_ELIF)) {
        padv(p);
        pexpect(p, T_LPAREN, "elif 后面");
        Nd c = nd("S_COND");
        push(c, p_expr(p));
        pexpect(p, T_RPAREN, "elif 条件");
        push(s, c);
        push(s, p_block(p));
        nbranch = nbranch + 1;
    }
    if (paccept(p, T_KW_ELSE)) {
        Nd els = nd("S_ELSE");
        if (pcheck(p, T_KW_IF)) {
            push(els, p_if(p));
        }
        else {
            push(els, p_block(p));
        }
        push(s, els);
    }
    s.n = nbranch;
    return s;
}

def Nd p_while(Par p){
    Nd s = nd("S_WHILE");
    padv(p);
    pexpect(p, T_LPAREN, "while 后面");
    if (pcheck(p, T_RPAREN)) {
        pdie(p, "while 的条件不能为空；要写死循环请显式写 while(true)");
    }
    push(s, p_expr(p));
    pexpect(p, T_RPAREN, "while 条件");
    push(s, p_block(p));
    return s;
}

# RunC( 模板 , : 输出 , : 输入 , : 破坏项 ) [volatile] ;
def void runc_operand(Par p, Nd s, int64 section){
    while (not pcheck(p, T_COLON) and not pcheck(p, T_RPAREN) and not pcheck(p, T_EOF)) {
        str name = "";
        str constr = "";
        Nd val = nd("E_NULL");
        if (pcheck(p, T_LBRACKET)) {
            # GCC 原生写法：[名字] "约束" (表达式)
            padv(p);
            if (not pcheck(p, T_IDENT)) { pdie(p, "RunC 的 '[' 后面要写符号名"); }
            name = padv(p).text;
            pexpect(p, T_RBRACKET, "RunC 的符号名");
            if (not pcheck(p, T_STR_LIT)) { pdie(p, "RunC 的 [名字] 后面要紧跟约束串"); }
            constr = padv(p).text;
            if (not pcheck(p, T_LPAREN)) { pdie(p, "RunC 的 [名字] \"约束\" 后面要跟 (表达式)"); }
            padv(p);
            val = p_expr(p);
            pexpect(p, T_RPAREN, "RunC 的操作数表达式");
        }
        else {
            if (not pcheck(p, T_STR_LIT)) { pdie(p, "RunC 的操作数要以约束串开头，比如 \"r\" x"); }
            constr = padv(p).text;
            if (not pcheck(p, T_IDENT)) {
                pdie(p, "RunC 的约束串后面要写变量名（表达式先赋值给一个变量再绑）");
            }
            name = padv(p).text;
            val = nd1("E_IDENT", name);
        }
        int64 prefix = 0;
        if (ss.len(constr) > 0) { prefix = ss.ord(constr, 0); }
        if (section == 1 and prefix != 61 and prefix != 43) {
            pdie(p, "RunC 第一段是输出，约束串要用 \"=...\" 或 \"+...\" 开头，实际写的是 \"" + constr + "\"");
        }
        if (section == 2 and (prefix == 61 or prefix == 43)) {
            pdie(p, "RunC 第二段是输入，" + constr + " 这种写回约束只能放第一段");
        }
        Nd op = nd2("S_OP", constr, name);
        op.n = section;
        push(op, val);
        push(s, op);
        if (not paccept(p, T_COMMA)) { break; }
    }
}

def Nd p_runc(Par p){
    int64 section = 0;
    Nd s = nd("S_RUNC");
    padv(p);
    pexpect(p, T_LPAREN, "RunC 后面");
    if (not pcheck(p, T_STR_LIT)) {
        pdie(p, "RunC 的第一个参数必须是字符串字面量（C 代码模板）");
    }
    Tok ctmp = padv(p);
    Nd code = nd1("S_CCODE", dump_escape(ctmp.text));  # a：ast dump 用的转义文本
    code.b = ctmp.text;                                # b：真文本，生成 C 时原样写出去
    push(s, code);
    paccept(p, T_COMMA);
    while (pcheck(p, T_COLON)) {
        padv(p);
        section = section + 1;
        if (section > 3) { pdie(p, "RunC 最多三段（输出 : 输入 : 破坏项）"); }
        if (section == 3) {
            while (pcheck(p, T_STR_LIT)) {
                push(s, nd1("S_CLOBBER", dump_escape(padv(p).text)));
                if (not paccept(p, T_COMMA)) { break; }
            }
            if (pcheck(p, T_COLON)) { pdie(p, "RunC 的破坏项是最后一段，后面不能再有 ':'"); }
        }
        else {
            runc_operand(p, s, section);
        }
    }
    pexpect(p, T_RPAREN, "RunC 的小括号");
    int64 vol = 0;
    if (pcheck(p, T_KW_VOLATILE)) {
        vol = 1;
        padv(p);
    }
    s.n = vol;
    return s;
}

def Nd p_stmt(Par p){
    Tok t = ptok(p, 0);
    int64 k = t.kind;
    Nd s = nd("S_NONE");

    if (k == T_SEMI) {
        padv(p);
        Nd empty = nd("S_BLOCK");
        empty.n = 0;
        return empty;
    }
    if (k == T_KW_IMPORT) { s = p_import(p); }
    elif (k == T_KW_DEF) { return p_def(p, ""); }
    elif (k == T_KW_CLASS) { return p_class(p); }
    elif (k == T_KW_IF) { return p_if(p); }
    elif (k == T_KW_WHILE) { return p_while(p); }
    elif (k == T_KW_TRY) { return p_try(p); }
    elif (k == T_KW_RAISE) {
        s = nd("S_RAISE");
        padv(p);
        if (not pcheck(p, T_SEMI) and not pcheck(p, T_RBRACE) and not pcheck(p, T_EOF)) {
            push(s, p_expr(p));
        }
    }
    elif (k == T_KW_RETURN) {
        s = nd("S_RETURN");
        padv(p);
        if (not pcheck(p, T_SEMI) and not pcheck(p, T_RBRACE) and not pcheck(p, T_EOF)) {
            push(s, p_expr(p));
        }
    }
    elif (k == T_KW_BREAK) { s = nd("S_BREAK"); padv(p); }
    elif (k == T_KW_CONTINUE) { s = nd("S_CONTINUE"); padv(p); }
    elif (k == T_KW_RUNC) { s = p_runc(p); }
    elif (k == T_LBRACE) { return p_block(p); }
    else {
        int64 is_decl = 0;
        if (is_ty_tok(k)) { is_decl = 1; }
        elif (k == T_IDENT and (ptok(p, 1).kind == T_IDENT or ptok(p, 1).kind == T_KW_LIST or
                                ptok(p, 1).kind == T_KW_DICT)) {
            is_decl = 1;
        }
        if (is_decl == 1) {
            Tr tr = scan_ty(p, 0);
            if (tr.used > 0 and ptok(p, tr.used).kind == T_IDENT) {
                s = p_decl(p);
                while (pcheck(p, T_SEMI)) { padv(p); }
                return s;
            }
        }
        if (k == T_IDENT and ptok(p, 1).kind == T_DOT and ptok(p, 2).kind == T_IDENT and
            ptok(p, 3).kind == T_IDENT) {
            pdie(p, "类型不要写成 '模块.类名'：类名 import 进来之后直接写类名");
        }

        # 赋值或表达式语句
        Nd e = p_expr(p);
        if (paccept(p, T_ASSIGN)) {
            s = nd("S_ASSIGN");
            push(s, e);
            push(s, p_expr(p));
        }
        else {
            s = nd("S_EXPR");
            push(s, e);
        }
    }
    while (pcheck(p, T_SEMI)) { padv(p); }
    return s;
}

def Nd p_program(Par p){
    Nd prog = nd("S_BLOCK");
    int64 cnt = 0;
    while (not pcheck(p, T_EOF)) {
        push(prog, p_stmt(p));
        cnt = cnt + 1;
    }
    prog.n = cnt;
    return prog;
}


# ============================================================================
#  2.5 define：C 风格的文本替换（跟 pcc.c 同一条规则）
#
#  define NAME 值         ← 名字后面的整行 token 就是"值"
#  之后任何地方出现 NAME（除了紧跟 '.' 的位置）都换成那些 token。
#  完全在词法之后、语法之前做，所以对类型系统透明。
#
#  一条 define 只展开一次：登记的时候就把"值"里的宏名换掉（压平），
#  以后用的时候直接粘贴，不再回头查表。所以被引用的宏必须写在前面。
# ============================================================================

class Macro {
    str name;
    Tok list body;
    int64 line;
    str file;
    Macro next;
}

Macro g_macro = NULL;

def Macro macro_find(str name){
    Macro m = g_macro;
    while (m != NULL) {
        if (m.name == name) { return m; }
        m = m.next;
    }
    return NULL;
}

# Tok 在 P 里是 class（引用），宏体如果直接存原文 token，改 line 会把词法流改坏；
# 所以凡是"抄一份 token"的地方都走这里，效果等价于 C 里的结构体赋值。
def Tok tok_copy(Tok t){
    Tok u = Tok();
    u.kind = t.kind;
    u.text = t.text;
    u.line = t.line;
    u.off = t.off;
    u.end = t.end;
    return u;
}

def void ade(int64 line, str msg){
    raise Exception("" + line + ": error: " + msg);
}

# 把 body 里的宏名就地换掉一次。不递归：已登记的 body 本身已经是压平的，
# 所以"换一次"就等于"换到底"，换完 body 里不可能再藏着别的宏名。
def Tok list macro_flatten(Tok list body, int64 line){
    Tok list out = [];
    int64 prev = 0;
    int64 i = 0;
    while (i < sy.len(body)) {
        Tok t = tok_copy(body[i]);
        t.line = line;
        bool hit = false;
        if (t.kind == T_IDENT and prev != T_DOT) {          
            Macro m = macro_find(t.text);
            if (m != NULL) {
                hit = true;
                int64 k = 0;
                while (k < sy.len(m.body)) {
                    Tok u = tok_copy(m.body[k]);
                    u.line = line;
                    out[sy.len(out)] = u;
                    k = k + 1;
                }
                if (sy.len(m.body) > 0) { prev = m.body[sy.len(m.body) - 1].kind; }
                else { prev = 0; }
            }
        }
        if (hit == false) {
            out[sy.len(out)] = t;
            prev = t.kind;
        }
        i = i + 1;
    }
    return out;
}

def void macro_add(str name, Tok list body, int64 line, str file){
    Macro old = macro_find(name);
    if (old != NULL) {
        ade(line, "define '" + name + "' 已经在 " + old.file + ":" + old.line
                 + " 里定义过了（define 是全局文本替换，一个程序里只能有一份）");
    }
    Tok list flat = macro_flatten(body, line);    # 一条 define 只展开这一次
    Macro m = Macro();
    m.name = name;
    m.body = flat;
    m.line = line;
    m.file = file;
    m.next = g_macro;
    g_macro = m;
}

# 把一份 token 里的宏名换掉，define 那一行本身丢掉
def Tok list expand_list(Tok list toks){
    Tok list out = [];
    int64 pk = 0;
    int64 i = 0;
    int64 n = sy.len(toks);
    while (i < n) {
        Tok t = toks[i];
        if (t.kind == T_KW_DEFINE) {
            while (i + 1 < n and toks[i + 1].line == t.line) { i = i + 1; }
            i = i + 1;
            continue;
        }
        bool hit = false;
        if (t.kind == T_IDENT and pk != T_DOT) {
            Macro m = macro_find(t.text);
            if (m != NULL) {
                hit = true;
                Tok pk2 = t;
                int64 k = 0;
                # 直接粘贴：登记时已经展开过一次，这里不再回头查表。
                # 万一 body 里还躺着宏名，说明它是"定义时还不存在"（前向 / 自引用 / 互相引用）
                while (k < sy.len(m.body)) {
                    Tok u = tok_copy(m.body[k]);
                    u.line = t.line;
                    if (u.kind == T_IDENT and pk2.kind != T_DOT) {
                        if (macro_find(u.text) != NULL) {
                            if (u.text == m.name) {
                                ade(t.line, "define '" + m.name + "' 的值里又出现了 '" + u.text
                                          + "' 自己（define 只在定义那一行展开一次，套不出结果）");
                            }
                            ade(t.line, "define '" + m.name + "' 用到了 '" + u.text + "'，但 '"
                                      + u.text + "' 在 '" + m.name
                                      + "' 定义的那一行还没定义（define 只在定义时展开一次，被引用的要写在前面）");
                        }
                    }
                    out[sy.len(out)] = u;
                    pk2 = u;
                    k = k + 1;
                }
                pk = pk2.kind;
            }
        }
        if (hit == false) {
            out[sy.len(out)] = t;
            pk = t.kind;
        }
        i = i + 1;
    }
    return out;
}

# 扫一遍 token：登记 define，递归扫 import 进来的模块（在真正语法分析之前跑）
str list g_scanned = [];

def bool visited_has(str path){
    int64 i = 0;
    while (i < sy.len(g_scanned)) {
        if (g_scanned[i] == path) { return true; }
        i = i + 1;
    }
    return false;
}

def void scan_tokens(Tok list toks, str path){
    if (visited_has(path) == true) { return; }
    g_scanned[sy.len(g_scanned)] = path;

    int64 depth = 0;
    int64 i = 0;
    int64 n = sy.len(toks);
    while (i < n) {
        Tok t = toks[i];
        if (t.kind == T_LBRACE) { depth = depth + 1; i = i + 1; continue; }
        if (t.kind == T_RBRACE) { depth = depth - 1; i = i + 1; continue; }
        if (depth > 0) {
            if (t.kind == T_KW_DEFINE) {
                ade(t.line, "define 只能写在文件最外层（不写在函数或 class 里）");
            }
            i = i + 1;
            continue;
        }
        if (t.kind == T_KW_IMPORT and i + 1 < n and toks[i + 1].kind == T_IDENT) {
            str dir = dir_of(path);
            str mpath = find_module_file(toks[i + 1].text, dir);
            if (mpath != "") {
                str msrc = sf.read_file(mpath);
                Lex ML = Lex();
                lex_init(ML, msrc);
                lex_run(ML);
                Tok list mtoks = [];
                Tok q = ML.head;
                while (q != NULL) {
                    mtoks[sy.len(mtoks)] = q;
                    q = q.next;
                }
                scan_tokens(mtoks, mpath);
            }
            i = i + 1;
            continue;
        }
        if (t.kind == T_KW_DEFINE) {
            int64 line = t.line;
            if (i + 1 >= n or toks[i + 1].kind != T_IDENT) {
                ade(line, "define 后面要一个名字（例如 define PI 3.14159）");
            }
            str name = toks[i + 1].text;
            int64 end = i + 2;
            while (end < n and toks[end].line == line) { end = end + 1; }
            int64 nbody = end - (i + 2);
            if (nbody > 0 and toks[end - 1].kind == T_SEMI) { nbody = nbody - 1; }   # 末尾允许写 ;
            if (nbody <= 0) {
                ade(line, "define '" + name + "' 后面要一个值（例如 define " + name + " 3.14159）");
            }
            Tok list body = [];
            int64 k = 0;
            while (k < nbody) {
                body[sy.len(body)] = tok_copy(toks[i + 2 + k]);
                k = k + 1;
            }
            macro_add(name, body, line, path);
            i = end;
            continue;
        }
        i = i + 1;
    }
}

# ============================================================================
#  3. 类型与重载：模块加载 + 符号表
#
#  这一段跟 pcc.c 的第 5 节一一对应：import 进来的 .p 模块要真的去读、去词法、
#  去语法分析；函数 / 方法 / 构造函数 / 类 / 字段 / static 字段登记成表；
#  父类绑上去，构造函数沿父链继承。跑完这张表，"每个名字是什么类型"就定了。
#
#  类型在这里就直接用 pcc.c 里 type_name() 的规范字符串表示：
#      int / long long / unsigned int / float / double / long double /
#      str / bool / list / dict / NULL / 类名 / "int list" / "int list list"
#  因为名字是唯一的、能嵌套的，"类型相等"就是字符串相等，
#  所以 P 这边不需要再搞一套类型结构——反正后面报错、生成 C 也都打这个名字。
#
#  对拍口径：pcc --dump-syms 和 pccp --dump-syms 的输出必须一字不差。
# ============================================================================

# 形参身份：0 pos / 1 posonly / 2 kwonly / 3 varargs（跟 pcc.c 的 PK_* 一样）
class Prm {
    int64 kind;
    str ty;
    str name;
    bool hasdef;
    Nd dflt;         # 默认值表达式（没有就是 NULL）
}

class Fld {
    str ty;
    str name;
    bool init;
    bool st;
    Nd initx;        # 初始值表达式（没有就是 NULL）
    int64 line;
}

class Fn {
    str name;
    str ret;
    bool isctor;
    str oname;
    Prm list ps;
    int64 vararg;
    str cfrom;
    # ---- 生成 C 要用的（--dump-syms 不打这些） ----
    str cname;       # 生成的 C 符号名
    Mod module;
    Nd body;         # NULL 表示内建函数（实现写在运行时里）
    str path;
    int64 line;
    Cls owner;
}

class Cls {
    str name;
    str pname;
    Cls parent;
    Fld list fields;
    Fld list statics;
    Fn list methods;
    Fn ctor;
    Cls next;
    # ---- 生成 C 要用的 ----
    Mod mod;
    str path;
    int64 line;
    bool rtti;
}

class Imp {
    str alias;
    str mname;
}

class Mod {
    str name;
    str path;
    int64 state;
    Fn list funcs;
    Imp list imports;
    Cls list classes;
    Mod next;
}

Mod g_mods = NULL;
Cls g_cls = NULL;
str g_file = "";    # 正在处理哪个文件（报错和生成 C 里的注释要用）

def void tdie(str msg){
    raise Exception(msg);
}

def str kind_name(int64 k){
    if (k == 1) { return "posonly"; }
    if (k == 2) { return "kwonly"; }
    if (k == 3) { return "varargs"; }
    return "pos";
}

def int64 kind_num(str k){
    if (k == "posonly") { return 1; }
    if (k == "kwonly") { return 2; }
    if (k == "varargs") { return 3; }
    return 0;
}

# ---------------- 模块表 ----------------

def Mod find_mod(str name){
    Mod m = g_mods;
    while (m != NULL) {
        if (m.name == name) { return m; }
        m = m.next;
    }
    return NULL;
}

def Mod new_mod(str name, str path){
    Mod m = Mod();
    m.name = name;
    m.path = path;
    m.state = 0;
    Mod x = m;
    x.funcs = [];
    x.imports = [];
    x.classes = [];
    x.next = g_mods;
    g_mods = x;
    return x;
}

def Cls find_cls(str name){
    Cls c = g_cls;
    while (c != NULL) {
        if (c.name == name) { return c; }
        c = c.next;
    }
    return NULL;
}

def Imp find_imp(Mod m, str alias){
    int64 i = 0;
    while (i < sy.len(m.imports)) {
        if (m.imports[i].alias == alias) { return m.imports[i]; }
        i = i + 1;
    }
    return NULL;
}

# ---------------- 路径 ----------------

def str dir_of(str path){
    int64 n = ss.len(path);
    int64 last = -1;
    int64 i = 0;
    while (i < n) {
        int64 c = ss.ord(path, i);
        if (c == 47 or c == 92) { last = i; }
        i = i + 1;
    }
    if (last < 0) { return "."; }
    return ss.sub(path, 0, last);
}

def str try_dir(str dir, str name){
    str p = dir + "/" + name + ".p";
    if (sf.exists(p)) { return p; }
    return "";
}

# 跟 pcc.c 的 find_module_file 同序：源文件目录、源文件旁边的 stdlib/、
# $P_PATH、./stdlib。少了"可执行文件旁的 stdlib"和 /usr/local/lib/p 两级
# （那两级只在从别的目录跑的时候才用得上，等驱动那段补）。
def str find_module_file(str name, str from_dir){
    str hit = "";
    if (from_dir != "") {
        hit = try_dir(from_dir, name);
        if (hit != "") { return hit; }
        hit = try_dir(from_dir + "/stdlib", name);
        if (hit != "") { return hit; }
    }
    str env = sy.getenv("P_PATH");
    if (env != "") {
        int64 n = ss.len(env);
        int64 start = 0;
        int64 i = 0;
        while (i <= n) {
            int64 c = 0;
            if (i < n) { c = ss.ord(env, i); }
            if (i == n or c == 59) {
                str one = ss.sub(env, start, i);
                if (one != "") {
                    hit = try_dir(one, name);
                    if (hit != "") { return hit; }
                }
                start = i + 1;
            }
            i = i + 1;
        }
    }
    hit = try_dir("stdlib", name);
    if (hit != "") { return hit; }
    return "";
}

# ---------------- 词法 + 语法（给模块加载用） ----------------

# 词法 → 收起 define（含 import 进来的模块）→ 展开 define → 语法
def Nd parse_src(str src, str path){
    Lex lx = Lex();
    lex_init(lx, src);
    lex_run(lx);
    Tok list raw = [];
    Tok q = lx.head;
    while (q != NULL) {
        raw[sy.len(raw)] = q;
        q = q.next;
    }
    scan_tokens(raw, path);
    Tok list toks = expand_list(raw);
    Par pp = Par();
    pp.src = src;
    pp.toks = toks;
    pp.i = 0;
    return p_program(pp);
}

# ---------------- 登记函数 ----------------

def str sig_of(Prm list ps, bool skipfirst){
    str s = "";
    int64 i = 0;
    if (skipfirst == true) { i = 1; }
    while (i < sy.len(ps)) {
        if (s != "") { s = s + ","; }
        s = s + ps[i].ty;
        i = i + 1;
    }
    return s;
}

def bool same_ps(Prm list a, Prm list b){
    if (sy.len(a) != sy.len(b)) { return false; }
    int64 i = 0;
    while (i < sy.len(a)) {
        if (a[i].ty != b[i].ty) { return false; }
        i = i + 1;
    }
    return true;
}

def bool is_lit(Nd e){
    if (e.kind == "E_INT" or e.kind == "E_FLOAT" or e.kind == "E_STR") { return true; }
    if (e.kind == "E_BOOL" or e.kind == "E_NULL") { return true; }
    if (e.kind == "E_UN") {
        if (e.a == "T_MINUS" or e.a == "T_PLUS") {
            if (sl.len(e.kids) == 1) {
                Nd c = e.kids[0];
                if (c.kind == "E_INT" or c.kind == "E_FLOAT") { return true; }
            }
        }
    }
    return false;
}

def str mod_cname(str name){
    if (ss.sub(name, 0, 1) == "_") { return "main"; }
    return name;
}

def Fn add_def(Mod m, Nd d, Cls owner){
    str fname = d.b;
    bool isctor = false;
    if (d.c == "ctor") { isctor = true; }

    Prm list ps = [];
    int64 i = 0;
    while (i < sl.len(d.kids)) {
        Nd c = d.kids[i];
        if (c.kind == "S_PARAM") {
            Prm p = Prm();
            p.kind = kind_num(c.a);
            p.ty = c.b;
            p.name = c.c;
            p.hasdef = false;
            p.dflt = NULL;
            if (sl.len(c.kids) > 0) { p.hasdef = true; p.dflt = c.kids[0]; }
            ps[sl.len(ps)] = p;
        }
        i = i + 1;
    }

    str list ptys = [];
    i = 0;
    while (i < sl.len(ps)) {
        ptys[sl.len(ptys)] = ps[i].ty;
        i = i + 1;
    }

    if (owner != NULL) {
        i = 0;
        while (i < sl.len(owner.methods)) {
            Fn o = owner.methods[i];
            if (o.name == fname and sig_of(o.ps, true) == sig_of(ps, false)) {
                ade(d.line, "类 '" + owner.name + "' 的方法 '" + fname + "' 参数类型组合重复定义了");
            }
            i = i + 1;
        }
        if (isctor == true and owner.ctor != NULL) {
            ade(d.line, "类 '" + owner.name + "' 已经有构造函数了（一个类只能有一个构造函数）");
        }
        i = 0;
        while (i < sl.len(ps)) {
            if (ps[i].name == "self") {
                ade(d.line, "方法 '" + fname + "' 的参数里不要写 self；self 是自动的");
            }
            i = i + 1;
        }
    }
    else {
        i = 0;
        while (i < sl.len(m.funcs)) {
            Fn o = m.funcs[i];
            if (o.name == fname and sig_of(o.ps, false) == sig_of(ps, false)) {
                ade(d.line, "函数 '" + fname + "' 的参数类型组合重复定义了（P 用参数类型区分重载）");
            }
            i = i + 1;
        }
    }
    i = 0;
    while (i < sl.len(ps)) {
        int64 j = i + 1;
        while (j < sl.len(ps)) {
            if (ps[i].name == ps[j].name) {
                ade(d.line, "函数 '" + fname + "' 的参数 '" + ps[i].name + "' 重名");
            }
            j = j + 1;
        }
        i = i + 1;
    }

    str suffix = ty_suffix(ptys);
    Fn f = Fn();
    f.name = fname;
    f.ret = d.a;
    f.isctor = isctor;
    f.oname = "";
    f.vararg = d.n;
    f.cfrom = "";
    f.path = g_file;
    f.line = d.line;
    f.owner = owner;
    f.module = m;
    f.body = NULL;
    if (sl.len(d.kids) > 0) {
        Nd lastk = d.kids[sl.len(d.kids) - 1];
        if (lastk.kind == "S_BLOCK") { f.body = lastk; }
    }

    if (owner != NULL) {
        f.oname = owner.name;
        if (isctor == true) {
            f.ret = owner.name;
            f.ps = ps;
            owner.ctor = f;
        }
        else {
            Prm me = Prm();
            me.kind = 0;
            me.ty = owner.name;
            me.name = "self";
            me.hasdef = false;
            me.dflt = NULL;
            Prm list q = [];
            q[0] = me;
            int64 k = 0;
            while (k < sl.len(ps)) {
                q[sl.len(q)] = ps[k];
                k = k + 1;
            }
            f.ps = q;
            if (f.vararg >= 0) { f.vararg = f.vararg + 1; }
            owner.methods[sl.len(owner.methods)] = f;
        }
        if (isctor == true) {
            f.cname = "f_" + mod_cname(m.name) + "_" + owner.name + "_ctor_" + suffix;
        }
        else {
            f.cname = "f_" + mod_cname(m.name) + "_" + owner.name + "_" + fname + "_" + suffix;
        }
        return f;
    }

    f.ps = ps;
    if (mod_cname(m.name) == m.name) {
        f.cname = "f_" + m.name + "_" + fname + "_" + suffix;
    }
    else {
        f.cname = "f_" + fname + "_" + suffix;
    }
    m.funcs[sl.len(m.funcs)] = f;
    return f;
}

def Cls add_class(Mod m, Nd cls){
    Cls old = find_cls(cls.a);
    if (old != NULL) {
        ade(cls.line, "类 '" + cls.a + "' 已经在 " + old.path + " 里定义过了（P 的类名在整个程序里唯一）");
    }
    Cls c = Cls();
    c.name = cls.a;
    c.pname = "";
    if (cls.b != "-") { c.pname = cls.b; }
    c.parent = NULL;
    c.ctor = NULL;
    c.mod = m;
    c.path = g_file;
    c.line = cls.line;
    c.rtti = false;
    Cls x = c;
    x.fields = [];
    x.statics = [];
    x.methods = [];
    x.next = g_cls;
    g_cls = x;

    int64 i = 0;
    while (i < sl.len(cls.kids)) {
        Nd k = cls.kids[i];
        if (k.kind == "S_FIELD") {
            int64 q = 0;
            while (q < i) {
                Nd ok = cls.kids[q];
                if (ok.kind == "S_FIELD" and ok.c == k.c) {
                    ade(k.line, "类 '" + cls.a + "' 的字段 '" + k.c + "' 重复声明");
                }
                q = q + 1;
            }
            bool st = false;
            if (k.a == "1") { st = true; }
            if (st == true and (ty_is_list(k.b) or ty_is_dict(k.b))) {
                ade(k.line, "static 字段不能是 list（静态区没法调用运行时的分配函数）");
            }
            Fld fd = Fld();
            fd.ty = k.b;
            fd.name = k.c;
            fd.init = false;
            fd.st = st;
            fd.initx = NULL;
            fd.line = k.line;
            if (sl.len(k.kids) > 0) {
                fd.init = true;
                fd.initx = k.kids[0];
                if (not is_lit(fd.initx)) {
                    str what = "字段";
                    if (st == true) { what = "static 字段"; }
                    ade(k.line, what + " '" + k.c + "' 的初始值只能是字面量（数字 / 字符串 / true / false / NULL）");
                }
            }
            if (st == true) { x.statics[sl.len(x.statics)] = fd; }
            else { x.fields[sl.len(x.fields)] = fd; }
        }
        elif (k.kind == "S_DEF") {
            add_def(m, k, x);
        }
        i = i + 1;
    }

    m.classes[sl.len(m.classes)] = x;
    return x;
}

def void collect_defs(Mod m, Nd prog){
    int64 i = 0;
    while (i < sy.len(prog.kids)) {
        Nd s = prog.kids[i];
        if (s.kind == "S_DEF") { add_def(m, s, NULL); }
        elif (s.kind == "S_CLASS") { add_class(m, s); }
        elif (s.kind == "S_IMPORT") { s = s; }
        elif (s.kind == "S_BLOCK") {
            if (sy.len(s.kids) > 0) {
                tdie("库文件里只能写 def、class 和 import（" + m.path + " 不允许）");
            }
        }
        else {
            tdie("库文件里只能写 def、class 和 import（" + m.path + " 不允许）");
        }
        i = i + 1;
    }
}

def void collect_main_defs(Mod m, Nd prog){
    int64 i = 0;
    while (i < sy.len(prog.kids)) {
        Nd s = prog.kids[i];
        if (s.kind == "S_DEF") { add_def(m, s, NULL); }
        elif (s.kind == "S_CLASS") { add_class(m, s); }
        i = i + 1;
    }
}

def Mod load_module(str name, str from_dir, int64 line){
    Mod old = find_mod(name);
    if (old != NULL) {
        if (old.state == 1) {
            tdie("检测到循环导入：模块 '" + name + "' 还在加载中，又被 import 了一次");
        }
        return old;
    }
    str path = find_module_file(name, from_dir);
    if (path == "") {
        tdie("找不到模块 '" + name + "'（要找 " + name + ".p；搜索路径：源文件目录、源文件旁的 stdlib/、$P_PATH、./stdlib）");
    }
    Mod m = new_mod(name, path);
    m.state = 1;
    str saved_f = g_file;
    g_file = path;
    str src = sf.read_file(path);
    Nd prog = parse_src(src, path);
    collect_defs(m, prog);
    load_imports_of(m, prog);
    m.state = 2;
    g_file = saved_f;
    return m;
}

def void load_imports_of(Mod m, Nd prog){
    str dir = "";
    if (m.path != "") { dir = dir_of(m.path); }
    int64 i = 0;
    while (i < sy.len(prog.kids)) {
        Nd s = prog.kids[i];
        if (s.kind == "S_IMPORT") {
            Mod dep = load_module(s.a, dir, 0);
            int64 k = 0;
            while (k < sy.len(m.imports)) {
                if (m.imports[k].alias == s.b) {
                    tdie("模块别名 '" + s.b + "' 在同一个文件里已经用过了");
                }
                k = k + 1;
            }
            Imp im = Imp();
            im.alias = s.b;
            im.mname = dep.name;
            m.imports[sy.len(m.imports)] = im;
        }
        i = i + 1;
    }
}

# 所有类登记完之后：默认父类 object、绑父类、构造函数沿父链继承
def void resolve_parents(){
    Cls root = find_cls("object");
    Cls c = g_cls;
    while (c != NULL) {
        if (c.pname == "" and c != root) { c.pname = "object"; }
        c = c.next;
    }
    c = g_cls;
    while (c != NULL) {
        if (c.pname != "") {
            Cls q = find_cls(c.pname);
            if (q == NULL) {
                tdie("类 '" + c.name + "' 的父类 '" + c.pname + "' 不存在（P 的类名整个程序唯一，父类也要先定义好）");
            }
            if (q == c) { tdie("类 '" + c.name + "' 不能继承自己"); }
            c.parent = q;
        }
        c = c.next;
    }
    c = g_cls;
    while (c != NULL) {
        if (c.ctor == NULL) {
            Cls q = c.parent;
            Cls src = NULL;
            while (q != NULL) {
                if (q.ctor != NULL) {
                    src = q;
                    break;
                }
                q = q.parent;
            }
            if (src != NULL) {
                Fn sf = src.ctor;
                str list ptys = [];
                int64 k = 0;
                while (k < sl.len(sf.ps)) {
                    ptys[sl.len(ptys)] = sf.ps[k].ty;
                    k = k + 1;
                }
                str suffix = ty_suffix(ptys);
                Fn f = Fn();
                f.name = c.name;
                f.ret = c.name;
                f.isctor = true;
                f.oname = c.name;
                f.ps = sf.ps;
                f.vararg = sf.vararg;
                f.cfrom = src.name;
                f.owner = c;
                f.module = c.mod;
                f.body = NULL;
                f.path = sf.path;
                f.line = sf.line;
                f.cname = "f_" + mod_cname(c.mod.name) + "_" + c.name + "_ctor_" + suffix;
                c.ctor = f;
            }
        }
        c = c.next;
    }
}

# ---------------- 内建模块（跟 pcc.c 的 BUILTIN_SRC 一个字都不能差） ----------------

def str builtin_src(){
    return "class object {\n"
         + "    def object() { }\n"
         + "    def str tostr() {\n"
         + "        RunC(\"return p_class_name((void *)%[self]);\", : : \"r\" self : \"memory\");\n"
         + "    }\n"
         + "}\n"
         + "class Exception {\n"
         + "    str message;\n"
         + "    def Exception(str message) {\n"
         + "        self.message = message;\n"
         + "    }\n"
         + "    def str tostr() {\n"
         + "        return self.message;\n"
         + "    }\n"
         + "}\n";
}

def void load_builtin(){
    str saved = g_file;
    g_file = "<内建>";
    Nd prog = parse_src(builtin_src(), "<内建>");
    Mod bm = new_mod("builtin", "<内建>");
    bm.state = 2;
    collect_defs(bm, prog);
    g_file = saved;
}

# ---------------- 建整张表 ----------------

def Nd build_tables(str src, str path, Mod main_out){
    g_file = path;
    Nd prog = parse_src(src, path);
    Mod mm = new_mod("__main", path);
    mm.state = 2;
    load_builtin();
    collect_main_defs(mm, prog);
    load_imports_of(mm, prog);
    resolve_parents();
    check_name_clashes();
    return prog;
}

# 类名和函数名撞了：调用点会说不清，直接报错（和 pcc 同一条规则）
def void check_name_clashes(){
    Cls c = g_cls;
    while (c != NULL) {
        Mod m = g_mods;
        while (m != NULL) {
            int64 i = 0;
            while (i < sy.len(m.funcs)) {
                Fn f = m.funcs[i];
                if (f.name == c.name) {
                    str mp = m.path;
                    if (mp == "") { mp = "模块"; }
                    g_file = c.path;
                    ade(c.line, "类 '" + c.name + "' 和函数 '" + f.name + "' 重名了（" + mp + " 里定义了同名函数）");
                }
                i = i + 1;
            }
            m = m.next;
        }
        c = c.next;
    }
}

# ---------------- 打印 ----------------

def void ds_params(Fn f){
    int64 i = 0;
    while (i < sy.len(f.ps)) {
        Prm p = f.ps[i];
        str d = "0";
        if (p.hasdef == true) { d = "1"; }
        io.print("    PARAM " + i + " " + kind_name(p.kind) + " " + p.ty + " " + p.name + " def=" + d);
        i = i + 1;
    }
}

def void ds_func(str tag, Fn f, str extra){
    str nm = f.name;
    if (f.isctor == true) { nm = f.oname; }
    io.print("  " + tag + " " + nm + " ret=" + f.ret + " npar=" + sy.len(f.ps)
             + " vararg=" + f.vararg + extra);
    ds_params(f);
}

def void dump_syms(Nd mainprog){
    Mod m = g_mods;
    while (m != NULL) {
        str mp = m.path;
        if (mp == "") { mp = "-"; }
        io.print("MODULE " + m.name + " path=" + mp + " state=" + m.state);

        int64 i = 0;
        while (i < sy.len(m.imports)) {
            io.print("  IMPORT " + m.imports[i].alias + " -> " + m.imports[i].mname);
            i = i + 1;
        }
        if (m.name == "__main") {
            int64 k = 0;
            while (k < sy.len(mainprog.kids)) {
                Nd s = mainprog.kids[k];
                if (s.kind == "S_DECL") {
                    int64 q = 0;
                    while (q < sy.len(s.kids)) {
                        Nd it = s.kids[q];
                        if (it.kind == "S_NAME") {
                            io.print("  GLOBAL " + s.a + " " + it.a);
                        }
                        q = q + 1;
                    }
                }
                k = k + 1;
            }
        }
        i = 0;
        while (i < sy.len(m.funcs)) {
            ds_func("FUNC", m.funcs[i], "");
            i = i + 1;
        }
        i = 0;
        while (i < sy.len(m.classes)) {
            Cls c = m.classes[i];
            str pn = c.pname;
            if (pn == "") { pn = "-"; }
            io.print("  CLASS " + c.name + " parent=" + pn + " nfield=" + sy.len(c.fields)
                     + " nstatic=" + sy.len(c.statics));
            int64 q = 0;
            while (q < sy.len(c.fields)) {
                Fld fd = c.fields[q];
                str b = "0";
                if (fd.init == true) { b = "1"; }
                io.print("    FIELD " + fd.ty + " " + fd.name + " init=" + b);
                q = q + 1;
            }
            q = 0;
            while (q < sy.len(c.statics)) {
                Fld fd = c.statics[q];
                str b = "0";
                if (fd.init == true) { b = "1"; }
                io.print("    SFIELD " + fd.ty + " " + fd.name + " init=" + b);
                q = q + 1;
            }
            if (c.ctor != NULL) {
                str from = "-";
                if (c.ctor.cfrom != "") { from = c.ctor.cfrom; }
                ds_func("CTOR", c.ctor, " from=" + from);
            }
            q = 0;
            while (q < sy.len(c.methods)) {
                ds_func("METHOD", c.methods[q], "");
                q = q + 1;
            }
            i = i + 1;
        }
        m = m.next;
    }
}

def void dump_syms_file(str path){
    str src = sf.read_file(path);
    Nd prog = build_tables(src, path, NULL);
    dump_syms(prog);
}



# ============================================================================
#  4. 生成 C
#
#  这一段跟 pcc.c 的第 7 节一一对应。规则一模一样，只是"类型"在这里是规范名字符串
#  （type_name 的输出），所以类型相等就是字符串相等，复合类型也不用编号表。
#
#  输出用 Buf（一串 str 拼起来，攒够 8KB 就压进 parts，最后 join 一次）——
#  P 的 str 不可变，"每加一点就重新拼"在这种规模的输出上会退化成平方复杂度。
# ============================================================================

# ---------------------------------------------------------------- 类型名字工具

def bool ty_is_int(str t){
    if (t == "int8" or t == "int16" or t == "int" or t == "long long") { return true; }
    if (t == "uint8" or t == "uint16") { return true; }
    if (t == "unsigned int" or t == "unsigned long long") { return true; }
    return false;
}

def bool ty_is_uint(str t){
    if (t == "uint8" or t == "uint16") { return true; }
    if (t == "unsigned int" or t == "unsigned long long") { return true; }
    return false;
}

def bool ty_is_float(str t){
    if (t == "float" or t == "double" or t == "long double") { return true; }
    return false;
}

def bool ty_is_numeric(str t){
    if (ty_is_int(t) == true or ty_is_float(t) == true or t == "bool") { return true; }
    return false;
}

def bool ty_is_list(str t){
    if (t == "list") { return true; }
    return ss.ends_with(t, " list");
}

def str ty_elem(str t){
    if (t == "list") { return "double"; }
    return ss.sub(t, 0, ss.len(t) - 5);
}

def bool ty_is_dict(str t){
    if (t == "dict") { return true; }
    return ss.ends_with(t, " dict");
}

def str ty_val(str t){
    if (t == "dict") { return "double"; }
    return ss.sub(t, 0, ss.len(t) - 5);
}

def str ty_list_of(str e){
    if (e == "list") { return "list"; }
    return e + " list";
}

def str ty_dict_of(str v){
    if (v == "dict") { return "dict"; }
    return v + " dict";
}

def bool ty_is_class(str t){
    if (ty_is_int(t) == true or ty_is_float(t) == true) { return false; }
    if (t == "str" or t == "bool" or t == "void" or t == "NULL") { return false; }
    if (ty_is_list(t) == true or ty_is_dict(t) == true) { return false; }
    return true;
}

def int64 ty_bits(str t){
    if (t == "int8" or t == "uint8") { return 8; }
    if (t == "int16" or t == "uint16") { return 16; }
    if (t == "int" or t == "unsigned int") { return 32; }
    if (t == "long long" or t == "unsigned long long") { return 64; }
    return 0;
}

# 生成的 C 代码里对应的类型
def str ty_c(str t){
    if (ty_is_list(t) == true) { return "PList *"; }
    if (ty_is_dict(t) == true) { return "PDict *"; }
    if (t == "int8") { return "signed char"; }
    if (t == "int16") { return "short"; }
    if (t == "int") { return "int"; }
    if (t == "long long") { return "long long"; }
    if (t == "uint8") { return "unsigned char"; }
    if (t == "uint16") { return "unsigned short"; }
    if (t == "unsigned int") { return "unsigned int"; }
    if (t == "unsigned long long") { return "unsigned long long"; }
    if (t == "float") { return "float"; }
    if (t == "double") { return "double"; }
    if (t == "long double") { return "long double"; }
    if (t == "str") { return "const char *"; }
    if (t == "bool") { return "int"; }
    if (t == "void") { return "void"; }
    if (ty_is_class(t) == true) { return "struct P_" + t + " *"; }
    return "void *";
}

def str ty_zero(str t){
    if (ty_is_list(t) == true or ty_is_dict(t) == true) { return "NULL"; }
    if (t == "float" or t == "double" or t == "long double") { return "0.0"; }
    if (t == "str" or t == "list" or t == "void" or t == "NULL") { return "NULL"; }
    if (ty_is_class(t) == true) { return "NULL"; }
    return "0";
}

# 参数类型串：给重载函数编 C 符号名。跟 C 版同一套编码（按类型名，不按运行期编号）：
#   整数 a b c d e f g h、float j、double k、long double m、str s、bool o、
#   裸 list l、裸 dict u、类 "z"+类名；带元素的 list = "L"+元素编码+"_"，dict 同理用 D。
def void ty_code(str t, Buf o){
    if (t == "int8") { badd(o, "a"); return; }
    if (t == "int16") { badd(o, "b"); return; }
    if (t == "int") { badd(o, "c"); return; }
    if (t == "long long") { badd(o, "d"); return; }
    if (t == "uint8") { badd(o, "e"); return; }
    if (t == "uint16") { badd(o, "f"); return; }
    if (t == "unsigned int") { badd(o, "g"); return; }
    if (t == "unsigned long long") { badd(o, "h"); return; }
    if (t == "float") { badd(o, "j"); return; }
    if (t == "double") { badd(o, "k"); return; }
    if (t == "long double") { badd(o, "m"); return; }
    if (t == "str") { badd(o, "s"); return; }
    if (t == "bool") { badd(o, "o"); return; }
    if (t == "list") { badd(o, "l"); return; }
    if (t == "dict") { badd(o, "u"); return; }
    if (ty_is_list(t) == true) {
        badd(o, "L");
        ty_code(ty_elem(t), o);
        badd(o, "_");
        return;
    }
    if (ty_is_dict(t) == true) {
        badd(o, "D");
        ty_code(ty_val(t), o);
        badd(o, "_");
        return;
    }
    if (ty_is_class(t) == true) {
        badd(o, "z");
        badd(o, t);
        return;
    }
    badd(o, "x");
}

def str ty_suffix(str list ptys){
    Buf b = bufu();
    if (sl.len(ptys) == 0) { badd(b, "v"); }
    int64 i = 0;
    while (i < sl.len(ptys)) {
        if (i > 0) { badd(b, "_"); }
        ty_code(ptys[i], b);
        i = i + 1;
    }
    return bstr(b);
}

# 常规算术转换：C 那一套（整数提升 + 有符号/无符号规则）
def str usual_arith(str a, str b){
    if (a == "bool") { a = "int"; }
    if (b == "bool") { b = "int"; }
    if (ty_is_float(a) == true or ty_is_float(b) == true) {
        if (a == "long double" or b == "long double") { return "long double"; }
        if (a == "double" or b == "double") { return "double"; }
        return "float";
    }
    if (ty_bits(a) < 32) { a = "int"; }
    if (ty_bits(b) < 32) { b = "int"; }
    if (a == b) { return a; }
    bool ua = ty_is_uint(a);
    bool ub = ty_is_uint(b);
    int64 ba = ty_bits(a);
    int64 bb = ty_bits(b);
    if (ua == ub) {
        if (ba >= bb) { return a; }
        return b;
    }
    if (ua == true) {
        if (ba >= bb) { return a; }
        return b;
    }
    if (bb >= ba) { return b; }
    return a;
}

# ---------------------------------------------------------------- 输出缓冲

class Buf {
    str list parts;
    str cur;
}

def Buf bufu(){
    Buf b = Buf();
    str list ps = [];
    b.parts = ps;
    b.cur = "";
    return b;
}

def void badd(Buf b, str s){
    if (s == "") { return; }
    b.cur = b.cur + s;
    if (ss.len(b.cur) > 8192) {
        b.parts[sl.len(b.parts)] = b.cur;
        b.cur = "";
    }
}

def void baddc(Buf b, int64 code){
    badd(b, ss.chr(code));
}

def str bstr(Buf b){
    str s = "";
    int64 i = 0;
    while (i < sl.len(b.parts)) {
        s = s + b.parts[i];
        i = i + 1;
    }
    return s + b.cur;
}

int64 g_indent = 1;
int64 g_top_level = 0;
str g_cur_ret = "void";

def void b_ind(Buf o){
    int64 i = 0;
    while (i < g_indent) {
        badd(o, "  ");
        i = i + 1;
    }
}

# 临时变量（声明落在当前函数开头）
class Aux {
    str ty;
    str name;
}

Aux list g_aux = [];
int64 g_loop_depth = 0;
str g_hint = "void";

# 把一段字符串写成 C 字符串字面量（UTF-8 原样保留）
def void emit_c_string(Buf out, str s){
    badd(out, "\"");
    int64 n = ss.len(s);
    int64 i = 0;
    while (i < n) {
        int64 c = ss.ord(s, i);
        if (c == 34) { badd(out, "\\\""); }
        elif (c == 92) { badd(out, "\\\\"); }
        elif (c == 10) { badd(out, "\\n"); }
        elif (c == 9) { badd(out, "\\t"); }
        elif (c == 13) { badd(out, "\\r"); }
        elif (c < 32) {
            int64 a1 = 0;
            int64 a2 = 0;
            int64 a3 = 0;
            int64 v = c;
            a3 = v % 8;
            v = v // 8;
            a2 = v % 8;
            v = v // 8;
            a1 = v % 8;
            badd(out, "\\" + a1 + a2 + a3);
        }
        else { baddc(out, c); }
        i = i + 1;
    }
    badd(out, "\"");
}

# 浮点字面量必须以 double 的形式出现在 C 里：%.17g，没小数点就补 .0
def double strtod_c(str s){
    RunC("return (double)strtod(%[s], NULL);", : : "r" s);
}

def str u64_text(str raw){
    RunC("return p_dup(p_u2s((unsigned long long)strtoull(%[raw], NULL, 10)));", : : "r" raw);
}

def str fmt17(double v){
    RunC("char b[64]; snprintf(b, sizeof b, \"%.17g\", %[v]); return p_dup(b);", : : "r" v : "memory");
}

def void emit_float(Buf out, double v){
    str t = fmt17(v);
    if (ss.contains(t, ".") == false and ss.contains(t, "e") == false) {
        if (ss.contains(t, "E") == false and ss.contains(t, "n") == false) {
            if (ss.contains(t, "N") == false) { t = t + ".0"; }
        }
    }
    badd(out, t);
}

# ---------------------------------------------------------------- 作用域与变量

class Vr {
    str name;
    str ty;
    Vr next;
}

class Sc {
    Vr vars;
    Sc parent;
}

Sc g_scope = NULL;
Mod g_cur_module = NULL;

def void scope_push(){
    Sc s = Sc();
    s.parent = g_scope;
    Vr head = NULL;
    s.vars = head;
    g_scope = s;
}

def void scope_pop(){
    g_scope = g_scope.parent;
}

def Vr scope_find_here(str name){
    Vr v = g_scope.vars;
    while (v != NULL) {
        if (v.name == name) { return v; }
        v = v.next;
    }
    return NULL;
}

def Vr find_var(str name){
    Sc s = g_scope;
    while (s != NULL) {
        Vr v = s.vars;
        while (v != NULL) {
            if (v.name == name) { return v; }
            v = v.next;
        }
        s = s.parent;
    }
    return NULL;
}

def Vr declare_var(str name, str ty, int64 line){
    Vr old = scope_find_here(name);
    if (old != NULL) {
        ade(line, "变量 '" + name + "' 在当前作用域里已经声明过了");
    }
    Vr v = Vr();
    v.name = name;
    v.ty = ty;
    v.next = g_scope.vars;
    g_scope.vars = v;
    return v;
}

# ---------------------------------------------------------------- 类的查找

def Fld class_static(Cls c, str name){
    int64 i = 0;
    while (i < sl.len(c.statics)) {
        if (c.statics[i].name == name) { return c.statics[i]; }
        i = i + 1;
    }
    return NULL;
}

def Fld class_field(Cls c, str name){
    Cls q = c;
    while (q != NULL) {
        int64 i = 0;
        while (i < sl.len(q.fields)) {
            if (q.fields[i].name == name) { return q.fields[i]; }
            i = i + 1;
        }
        q = q.parent;
    }
    return NULL;
}

def Fn class_method(Cls c, str name){
    Cls q = c;
    while (q != NULL) {
        int64 i = 0;
        while (i < sl.len(q.methods)) {
            if (q.methods[i].name == name) { return q.methods[i]; }
            i = i + 1;
        }
        q = q.parent;
    }
    return NULL;
}

# a 是不是 b 或者 b 的子孙
def bool class_is_sub(Cls a, Cls b){
    Cls q = a;
    while (q != NULL) {
        if (q == b) { return true; }
        q = q.parent;
    }
    return false;
}

def Cls class_ancestor_ctor(Cls c){
    Cls q = c.parent;
    while (q != NULL) {
        if (q.ctor != NULL) { return q; }
        q = q.parent;
    }
    return NULL;
}

# 把 c 一直到根的字段按"根在前、自己在后"收集起来
def Fld list class_collect_fields(Cls c){
    Fld list out = [];
    if (c.parent != NULL) {
        Fld list par = class_collect_fields(c.parent);
        int64 i = 0;
        while (i < sl.len(par)) {
            out[sl.len(out)] = par[i];
            i = i + 1;
        }
    }
    int64 i = 0;
    while (i < sl.len(c.fields)) {
        out[sl.len(out)] = c.fields[i];
        i = i + 1;
    }
    return out;
}

def Fn func_ret_type(Fn f){
    if (f.isctor == true) { return f; }
    return f;
}

def str func_ret_name(Fn f){
    if (f.isctor == true) { return f.owner.name; }
    return f.ret;
}

def bool module_has_func(Mod m, str name){
    if (m == NULL) { return false; }
    int64 i = 0;
    while (i < sl.len(m.funcs)) {
        if (m.funcs[i].name == name) { return true; }
        i = i + 1;
    }
    return false;
}

def Mod resolve_module(Mod from, str alias){
    if (from == NULL) { return NULL; }
    int64 i = 0;
    while (i < sl.len(from.imports)) {
        if (from.imports[i].alias == alias) {
            return find_mod(from.imports[i].mname);
        }
        i = i + 1;
    }
    return NULL;
}

def str no_arg_ctor_name(Cls c){
    return "f_" + mod_cname(c.mod.name) + "_" + c.name + "_ctor_v";
}

# ---------------------------------------------------------------- 类型转换

# 把 from 类型的表达式文本转成 to 类型写进 out
def void emit_cast(Buf out, str from, str to, str text){
    if (from == to) {
        badd(out, text);
        return;
    }
    if (ty_is_dict(to) == true and ty_is_dict(from) == true) {
        if (from != "dict" and to != "dict") {
            str va = ty_val(from);
            str vb = ty_val(to);
            if (va != vb) {
                if (ty_is_float(va) == true and ty_is_int(vb) == true) {
                    ade(0, "不能把 " + from + " 当成 " + to + "：字典里的小数会被截断成整数");
                }
                if (ty_is_float(va) == true and ty_is_float(vb) == true and ty_bits(va) > ty_bits(vb)) {
                    ade(0, "不能把 " + from + " 直接当成 " + to + "：运行时的 dict 不做逐元素转换");
                }
                if ((va == "bool") != (vb == "bool")) {
                    ade(0, "布尔 dict 和数字 dict 是两种东西：不能把 " + from + " 当成 " + to);
                }
                if (not (ty_is_numeric(va) == true and ty_is_numeric(vb) == true)) {
                    ade(0, "不能把 " + from + " 当成 " + to);
                }
            }
        }
        badd(out, text);
        return;
    }
    if (ty_is_list(to) == true and ty_is_list(from) == true) {
        if (from != "list" and to != "list") {
            str ea = ty_elem(from);
            str eb = ty_elem(to);
            if (ea != eb) {
                if (ty_is_float(ea) == true and ty_is_int(eb) == true) {
                    ade(0, "不能把 " + from + " 当成 " + to + "：列表里的小数会被截断成整数。"
                          + "要小数就把左边改成 float list / double list，"
                          + "要整数就把元素都写成整数（或对每个元素写 int(...)）");
                }
                if (ty_is_float(ea) == true and ty_is_float(eb) == true and ty_bits(ea) > ty_bits(eb)) {
                    ade(0, "不能把 " + from + " 直接当成 " + to + "：运行时的 list 不做逐元素转换，"
                          + "精度会悄悄丢掉。写个循环把元素一个个搬过去");
                }
                if ((ea == "bool") != (eb == "bool")) {
                    ade(0, "布尔 list 和数字 list 是两种东西：不能把 " + from + " 当成 " + to);
                }
                if (not (ty_is_numeric(ea) == true and ty_is_numeric(eb) == true)) {
                    ade(0, "不能把 " + from + " 当成 " + to);
                }
            }
        }
        badd(out, text);
        return;
    }
    if (ty_is_class(to) == true and ty_is_class(from) == true) {
        if (class_is_sub(find_cls(from), find_cls(to)) == true) {
            badd(out, "((" + ty_c(to) + ")" + text + ")");
            return;
        }
        ade(0, "不能把 " + from + " 当成 " + to + "（只有子类能当父类用，反过来不行）");
    }
    if (ty_is_class(to) == true) {
        if (from == "NULL") { badd(out, "NULL"); return; }
        ade(0, "不能把 " + from + " 当成 " + to);
    }
    if (ty_is_class(from) == true) {
        if (to == "bool") { badd(out, "((" + text + ") != NULL)"); return; }
        ade(0, "类的实例 " + from + " 不能转成 " + to);
    }
    if (from == "NULL") {
        badd(out, ty_zero(to));
        return;
    }
    if (to == "bool") {
        if (ty_is_numeric(from) == true) { badd(out, "((" + text + ") != 0)"); return; }
        if (from == "str") { badd(out, "p_istrue_s(" + text + ")"); return; }
        if (ty_is_list(from) == true) { badd(out, "p_istrue_l(" + text + ")"); return; }
        if (ty_is_dict(from) == true) { badd(out, "p_istrue_d(" + text + ")"); return; }
        ade(0, "不能把 " + from + " 当成 bool");
    }
    if (to == "str") {
        if (from == "unsigned long long") { badd(out, "p_u2s((unsigned long long)(" + text + "))"); return; }
        if (from == "long double") { badd(out, "p_ld2s((long double)(" + text + "))"); return; }
        if (ty_is_int(from) == true) { badd(out, "p_i2s((long long)(" + text + "))"); return; }
        if (from == "bool") { badd(out, "p_b2s((int)(" + text + "))"); return; }
        if (ty_is_float(from) == true) { badd(out, "p_f2s((double)(" + text + "))"); return; }
        ade(0, "不能把 " + from + " 转成 str");
    }
    if (to == "void") {
        badd(out, text);
        return;
    }
    if (ty_is_numeric(from) == true and ty_is_numeric(to) == true) {
        badd(out, "((" + ty_c(to) + ")(" + text + "))");
        return;
    }
    ade(0, "不能把 " + from + " 转成 " + to);
}

# 生成表达式并转换到 want 类型
def void gen_expr_as(Nd e, str want, Buf out){
    if (e.kind == "E_NULL") {
        badd(out, ty_zero(want));
        return;
    }
    if ((ty_is_list(want) == true and e.kind == "E_LIST") or
        (ty_is_dict(want) == true and e.kind == "E_DICT")) {
        g_hint = want;
    }
    Buf tmp = bufu();
    str t = gen_expr(e, tmp);
    if (t == "void") {
        ade(e.line, "这里是 void 表达式，没有值可以用");
    }
    emit_cast(out, t, want, bstr(tmp));
}

# 这个表达式本身就已经是 0/1 结果（比较/逻辑运算）
def bool is_bool_expr(Nd e){
    if (e.kind == "E_CHAIN" or e.kind == "E_BOOL") { return true; }
    if (e.kind == "E_UN") {
        if (e.a == "T_KW_NOT" or e.a == "T_BANG") { return true; }
    }
    if (e.kind == "E_BIN") {
        if (is_cmp_tok(e.a) == true) { return true; }
        if (e.a == "T_KW_AND" or e.a == "T_KW_OR") { return true; }
    }
    return false;
}

def bool is_cmp_tok(str k){
    if (k == "T_EQ" or k == "T_NE" or k == "T_LT") { return true; }
    if (k == "T_LE" or k == "T_GT" or k == "T_GE") { return true; }
    return false;
}

# 条件表达式：任何类型都按「非 0 / 非 NULL 为真」来解释
def void gen_cond(Nd e, Buf out){
    if (is_bool_expr(e) == true) {
        gen_expr(e, out);
        return;
    }
    Buf tmp = bufu();
    str t = gen_expr(e, tmp);
    str tx = bstr(tmp);
    if (t == "NULL") { badd(out, "0"); }
    elif (ty_is_numeric(t) == true) { badd(out, "((" + tx + ") != 0)"); }
    elif (t == "str") { badd(out, "p_istrue_s(" + tx + ")"); }
    elif (ty_is_list(t) == true) { badd(out, "p_istrue_l(" + tx + ")"); }
    elif (ty_is_dict(t) == true) { badd(out, "p_istrue_d(" + tx + ")"); }
    elif (ty_is_class(t) == true) { badd(out, "((" + tx + ") != NULL)"); }
    else { ade(e.line, "void 不能作为条件"); }
}

# 表达式里有没有函数调用（调用是 P 里唯一的副作用来源）
def bool expr_has_call(Nd e){
    if (e == NULL) { return false; }
    if (e.kind == "E_CALL") { return true; }
    int64 i = 0;
    while (i < sl.len(e.kids)) {
        if (expr_has_call(e.kids[i]) == true) { return true; }
        i = i + 1;
    }
    return false;
}

def str aux_tmp(str ty, int64 line){
    if (sl.len(g_aux) >= 64) {
        ade(line, "表达式太复杂：临时变量用完了");
    }
    Aux a = Aux();
    a.ty = ty;
    a.name = "_pk" + (sl.len(g_aux) + 1);
    g_aux[sl.len(g_aux)] = a;
    return a.name;
}

# 已经有文本的情况下的"转成字符串"，不重复求值
def void gen_as_str_ty(str t, str txt, int64 line, Buf out){
    if (t == "str") { badd(out, txt); return; }
    if (t == "unsigned long long") { badd(out, "p_u2s((unsigned long long)(" + txt + "))"); return; }
    if (t == "long double") { badd(out, "p_ld2s((long double)(" + txt + "))"); return; }
    if (ty_is_int(t) == true) { badd(out, "p_i2s((long long)(" + txt + "))"); return; }
    if (t == "bool") { badd(out, "p_b2s((int)(" + txt + "))"); return; }
    if (ty_is_float(t) == true) { badd(out, "p_f2s((double)(" + txt + "))"); return; }
    if (t == "NULL") { badd(out, "\"NULL\""); return; }
    ade(line, "list/void 不能和字符串拼接");
}

# 列表/字典字面量里单个元素往目标元素类型上转
def void emit_lit_elem_(str from, str to, str txt, int64 line, str what, Buf out){
    if (from == to) { badd(out, txt); return; }
    if (ty_is_float(from) == true and ty_is_int(to) == true) {
        ade(line, what + " 的元素类型是 " + to + "，装不下小数（" + txt + "）：要小数就把左边改成 float/double 版本");
    }
    if ((ty_is_list(from) == true and ty_is_list(to) == true) or
        (ty_is_dict(from) == true and ty_is_dict(to) == true)) {
        ade(line, what + " 里的元素必须是同一种类型：这个是 " + from + "，" + what + " 的元素类型是 " + to);
    }
    if ((from == "bool") != (to == "bool")) {
        ade(line, "布尔和数字不能混在同一个 " + what + " 里（元素类型是 " + to + "，这个是 " + from + "）");
    }
    if (not (ty_is_numeric(from) == true and ty_is_numeric(to) == true)) {
        ade(line, what + " 里的元素必须是同一种类型：这个是 " + from + "，" + what + " 的元素类型是 " + to);
    }
    emit_cast(out, from, to, txt);
}

def void emit_lit_elem(str from, str to, str txt, int64 line, Buf out){
    emit_lit_elem_(from, to, txt, line, "list", out);
}

# 已知类型和文本，发射一个带标签的列表元素
def void gen_pval_ty(str t, str txt, int64 line, Buf out){
    if (t == "bool") { badd(out, "p_vbool(" + txt + ")"); return; }
    if (ty_is_int(t) == true) { badd(out, "p_vnum((double)(long long)(" + txt + "))"); return; }
    if (ty_is_float(t) == true) { badd(out, "p_vnum((double)(" + txt + "))"); return; }
    if (t == "str") { badd(out, "p_vstr(" + txt + ")"); return; }
    if (ty_is_list(t) == true) { badd(out, "p_vlist(" + txt + ")"); return; }
    if (ty_is_dict(t) == true) { badd(out, "p_vdict(" + txt + ")"); return; }
    if (ty_is_class(t) == true) { badd(out, "p_vobj((void *)(" + txt + "))"); return; }
    if (t == "NULL") { badd(out, "p_vnull()"); return; }
    ade(line, "这种值不能放进 list：" + t);
}

def str cmp_cs(str op){
    if (op == "T_EQ") { return "=="; }
    if (op == "T_NE") { return "!="; }
    if (op == "T_LT") { return "<"; }
    if (op == "T_LE") { return "<="; }
    if (op == "T_GT") { return ">"; }
    if (op == "T_GE") { return ">="; }
    return "?";
}

# 生成 C 用的运算符原文（不要引号）；tok_desc 是报错信息用的 "'+'" 这种写法
def str op_sym(str k){
    if (k == "T_PLUS") { return "+"; }
    if (k == "T_MINUS") { return "-"; }
    if (k == "T_STAR") { return "*"; }
    if (k == "T_SLASH") { return "/"; }
    if (k == "T_DSLASH") { return "/"; }
    if (k == "T_PERCENT") { return "%"; }
    if (k == "T_POW") { return "**"; }
    if (k == "T_ASSIGN") { return "="; }
    if (k == "T_EQ") { return "=="; }
    if (k == "T_NE") { return "!="; }
    if (k == "T_LT") { return "<"; }
    if (k == "T_LE") { return "<="; }
    if (k == "T_GT") { return ">"; }
    if (k == "T_GE") { return ">="; }
    if (k == "T_AND_W") { return "and"; }
    return k;
}

def str tok_desc(str k){
    if (k == "T_EOF") { return "文件结尾"; }
    if (k == "T_INT_LIT") { return "整数"; }
    if (k == "T_FLOAT_LIT") { return "浮点数"; }
    if (k == "T_STR_LIT") { return "字符串"; }
    if (k == "T_IDENT") { return "标识符"; }
    if (k == "T_KW_IMPORT") { return "'import'"; }
    if (k == "T_KW_AS") { return "'as'"; }
    if (k == "T_KW_DEF") { return "'def'"; }
    if (k == "T_KW_RETURN") { return "'return'"; }
    if (k == "T_KW_IF") { return "'if'"; }
    if (k == "T_KW_ELIF") { return "'elif'"; }
    if (k == "T_KW_ELSE") { return "'else'"; }
    if (k == "T_KW_WHILE") { return "'while'"; }
    if (k == "T_KW_TRUE") { return "'true'"; }
    if (k == "T_KW_FALSE") { return "'false'"; }
    if (k == "T_KW_NULL") { return "'NULL'"; }
    if (k == "T_KW_NOT") { return "'not'"; }
    if (k == "T_KW_AND") { return "'and'"; }
    if (k == "T_KW_OR") { return "'or'"; }
    if (k == "T_KW_INT") { return "'int'"; }
    if (k == "T_KW_FLOAT") { return "'float'"; }
    if (k == "T_KW_STR") { return "'str'"; }
    if (k == "T_KW_BOOL") { return "'bool'"; }
    if (k == "T_KW_LIST") { return "'list'"; }
    if (k == "T_KW_DICT") { return "'dict'"; }
    if (k == "T_KW_VOID") { return "'void'"; }
    if (k == "T_KW_I8") { return "'int8'"; }
    if (k == "T_KW_I16") { return "'int16'"; }
    if (k == "T_KW_I32") { return "'int32'"; }
    if (k == "T_KW_I64") { return "'int64'"; }
    if (k == "T_KW_U8") { return "'uint8'"; }
    if (k == "T_KW_U16") { return "'uint16'"; }
    if (k == "T_KW_U32") { return "'uint32'"; }
    if (k == "T_KW_U64") { return "'uint64'"; }
    if (k == "T_KW_CHAR") { return "'char'"; }
    if (k == "T_KW_SHORT") { return "'short'"; }
    if (k == "T_KW_LONG") { return "'long'"; }
    if (k == "T_KW_DOUBLE") { return "'double'"; }
    if (k == "T_KW_UNSIGNED") { return "'unsigned'"; }
    if (k == "T_KW_SIGNED") { return "'signed'"; }
    if (k == "T_KW_BREAK") { return "'break'"; }
    if (k == "T_KW_CONTINUE") { return "'continue'"; }
    if (k == "T_KW_RUNC") { return "'RunC'"; }
    if (k == "T_KW_VOLATILE") { return "'volatile'"; }
    if (k == "T_KW_CLASS") { return "'class'"; }
    if (k == "T_KW_STATIC") { return "'static'"; }
    if (k == "T_KW_DEFINE") { return "'define'"; }
    if (k == "T_KW_TRY") { return "'try'"; }
    if (k == "T_KW_EXCEPT") { return "'except'"; }
    if (k == "T_KW_FINALLY") { return "'finally'"; }
    if (k == "T_KW_RAISE") { return "'raise'"; }
    if (k == "T_PLUS") { return "'+'"; }
    if (k == "T_MINUS") { return "'-'"; }
    if (k == "T_STAR") { return "'*'"; }
    if (k == "T_SLASH") { return "'/'"; }
    if (k == "T_DSLASH") { return "'//'"; }
    if (k == "T_PERCENT") { return "'%'"; }
    if (k == "T_POW") { return "'**'"; }
    if (k == "T_ASSIGN") { return "'='"; }
    if (k == "T_EQ") { return "'=='"; }
    if (k == "T_NE") { return "'!='"; }
    if (k == "T_LT") { return "'<'"; }
    if (k == "T_LE") { return "'<='"; }
    if (k == "T_GT") { return "'>'"; }
    if (k == "T_GE") { return "'>='"; }
    if (k == "T_LPAREN") { return "'('"; }
    if (k == "T_RPAREN") { return "')'"; }
    if (k == "T_LBRACE") { return "'{'"; }
    if (k == "T_RBRACE") { return "'}'"; }
    if (k == "T_LBRACKET") { return "'['"; }
    if (k == "T_RBRACKET") { return "']'"; }
    if (k == "T_COMMA") { return "','"; }
    if (k == "T_SEMI") { return "';'"; }
    if (k == "T_DOT") { return "'.'"; }
    if (k == "T_BANG") { return "'!'"; }
    if (k == "T_COLON") { return "':'"; }
    return "?";
}

# 比较运算：输出一个 C 的 0/1 表达式
def void emit_cmp(Buf out, str op, str ta, str a, str tb, str b){
    str cs = cmp_cs(op);
    if (op != "T_EQ" and op != "T_NE" and (ta == "NULL" or tb == "NULL")) {
        ade(0, "NULL 只能做 == / != 比较");
    }
    if (ta == "NULL" or tb == "NULL") {
        if (ta == "NULL" and tb == "NULL") {
            badd(out, "(1 " + cs + " 1)");
            return;
        }
        if (op == "T_EQ") {
            if (ta == "NULL") { badd(out, "((" + b + ") == NULL)"); }
            else { badd(out, "((" + a + ") == NULL)"); }
            return;
        }
        if (ta == "NULL") { badd(out, "((" + b + ") != NULL)"); }
        else { badd(out, "((" + a + ") != NULL)"); }
        return;
    }
    if (ty_is_class(ta) == true or ty_is_class(tb) == true) {
        if (op != "T_EQ" and op != "T_NE") {
            ade(0, "类的实例只能比较 == / !=，不能用 " + tok_desc(op));
        }
        if (ty_is_class(ta) == true and ty_is_class(tb) == true and ta != tb) {
            ade(0, "不能拿 " + ta + " 和 " + tb + " 比较");
        }
        badd(out, "((" + a + ") " + cs + " (" + b + "))");
        return;
    }
    if (ta == "str" or tb == "str") {
        if (ta != "str" or tb != "str") {
            str other = ta;
            if (ta == "str") { other = tb; }
            ade(0, "str 只能和 str 比较，不能和 " + other + " 比");
        }
        if (op == "T_EQ") { badd(out, "p_streq(" + a + ", " + b + ")"); return; }
        if (op == "T_NE") { badd(out, "(!p_streq(" + a + ", " + b + "))"); return; }
        badd(out, "(p_scmp(" + a + ", " + b + ") " + cs + " 0)");
        return;
    }
    if (ty_is_list(ta) == true or ty_is_list(tb) == true) {
        if (op != "T_EQ" and op != "T_NE") {
            ade(0, "list 只能做 == / != 比较");
        }
        bool oka = ty_is_list(ta) == true or ta == "NULL";
        bool okb = ty_is_list(tb) == true or tb == "NULL";
        if (not (oka == true and okb == true)) {
            ade(0, "list 只能和 list / NULL 比较");
        }
        badd(out, "((" + a + ") " + cs + " (" + b + "))");
        return;
    }
    if (ty_is_numeric(ta) == true and ty_is_numeric(tb) == true) {
        str r = usual_arith(ta, tb);
        badd(out, "(");
        emit_cast(out, ta, r, a);
        badd(out, " " + cs + " ");
        emit_cast(out, tb, r, b);
        badd(out, ")");
        return;
    }
    ade(0, "不能比较 " + ta + " 和 " + tb);
}

# ---------------------------------------------------------------- 二元/一元/链式

int64 g_cur_line = 0;

def str gen_bin_apply(Nd e, str ta, str tb, str A, str B, Buf out){
    str op = e.a;
    if (op == "T_PLUS" and ty_is_list(ta) == true and ty_is_list(tb) == true) {
        str r = "list";
        if (ta != "list" and tb != "list") {
            str ea = ty_elem(ta);
            str eb = ty_elem(tb);
            if (ea == eb) { r = ta; }
            elif (ty_is_numeric(ea) == true and ty_is_numeric(eb) == true) { r = "double list"; }
            else { ade(e.line, ta + " 和 " + tb + " 不能拼在一起（元素类型不一样）"); }
        }
        badd(out, "p_lcat(" + A + ", " + B + ")");
        return r;
    }
    if (op == "T_PLUS" and (ta == "str" or tb == "str")) {
        badd(out, "p_cat(");
        gen_as_str_ty(ta, A, e.line, out);
        badd(out, ", ");
        gen_as_str_ty(tb, B, e.line, out);
        badd(out, ")");
        return "str";
    }
    if (is_cmp_tok(op) == true) {
        emit_cmp(out, op, ta, A, tb, B);
        return "bool";
    }
    if (ty_is_numeric(ta) == false or ty_is_numeric(tb) == false) {
        ade(e.line, "运算符 " + tok_desc(op) + " 不能用在 " + ta + " 和 " + tb + " 上");
    }

    str r = usual_arith(ta, tb);
    if (op == "T_PLUS" or op == "T_MINUS" or op == "T_STAR") {
        badd(out, "((" + ty_c(r) + ")(");
        emit_cast(out, ta, r, A);
        badd(out, " " + op_sym(op) + " ");
        emit_cast(out, tb, r, B);
        badd(out, "))");
        return r;
    }
    if (op == "T_SLASH") {
        if (r == "long double") {
            badd(out, "p_fdivl(");
            emit_cast(out, ta, "long double", A);
            badd(out, ", ");
            emit_cast(out, tb, "long double", B);
            badd(out, ")");
            return "long double";
        }
        badd(out, "p_fdiv(");
        emit_cast(out, ta, "double", A);
        badd(out, ", ");
        emit_cast(out, tb, "double", B);
        badd(out, ")");
        return "double";
    }
    if (op == "T_DSLASH") {
        if (ty_is_float(r) == false) {
            if (ty_is_uint(r) == true) {
                badd(out, "((" + ty_c(r) + ")p_udiv(");
                emit_cast(out, ta, "unsigned long long", A);
                badd(out, ", ");
                emit_cast(out, tb, "unsigned long long", B);
                badd(out, "))");
            }
            else {
                badd(out, "((" + ty_c(r) + ")p_idiv(");
                emit_cast(out, ta, "long long", A);
                badd(out, ", ");
                emit_cast(out, tb, "long long", B);
                badd(out, "))");
            }
            return r;
        }
        if (r == "long double") {
            badd(out, "p_fldivl(");
            emit_cast(out, ta, "long double", A);
            badd(out, ", ");
            emit_cast(out, tb, "long double", B);
            badd(out, ")");
        }
        else {
            badd(out, "p_fldiv(");
            emit_cast(out, ta, "double", A);
            badd(out, ", ");
            emit_cast(out, tb, "double", B);
            badd(out, ")");
        }
        return "long long";
    }
    if (op == "T_PERCENT") {
        if (ty_is_float(r) == false) {
            if (ty_is_uint(r) == true) {
                badd(out, "((" + ty_c(r) + ")p_umod(");
                emit_cast(out, ta, "unsigned long long", A);
                badd(out, ", ");
                emit_cast(out, tb, "unsigned long long", B);
                badd(out, "))");
            }
            else {
                badd(out, "((" + ty_c(r) + ")p_imod(");
                emit_cast(out, ta, "long long", A);
                badd(out, ", ");
                emit_cast(out, tb, "long long", B);
                badd(out, "))");
            }
            return r;
        }
        if (r == "long double") {
            badd(out, "p_fmodl(");
            emit_cast(out, ta, "long double", A);
            badd(out, ", ");
            emit_cast(out, tb, "long double", B);
            badd(out, ")");
            return "long double";
        }
        badd(out, "p_fmod2(");
        emit_cast(out, ta, "double", A);
        badd(out, ", ");
        emit_cast(out, tb, "double", B);
        badd(out, ")");
        return "double";
    }
    if (op == "T_POW") {
        if (r == "long double") {
            badd(out, "p_powl(");
            emit_cast(out, ta, "long double", A);
            badd(out, ", ");
            emit_cast(out, tb, "long double", B);
            badd(out, ")");
            return "long double";
        }
        badd(out, "pow(");
        emit_cast(out, ta, "double", A);
        badd(out, ", ");
        emit_cast(out, tb, "double", B);
        badd(out, ")");
        return "double";
    }
    ade(e.line, "内部错误：没处理的运算符 " + tok_desc(op));
}

def str gen_bin(Nd e, Buf out){
    str op = e.a;
    g_cur_line = e.line;

    if (op == "T_KW_AND" or op == "T_KW_OR") {
        badd(out, "(");
        gen_cond(e.kids[0], out);
        if (op == "T_KW_AND") { badd(out, " && "); }
        else { badd(out, " || "); }
        gen_cond(e.kids[1], out);
        badd(out, ")");
        return "bool";
    }

    Buf A = bufu();
    Buf B = bufu();
    str ta = gen_expr(e.kids[0], A);
    str tb = gen_expr(e.kids[1], B);

    if (ta == "void" or tb == "void") {
        ade(e.line, "void 不能参与运算");
    }
    if (op == "T_PLUS" and (ty_is_list(ta) != ty_is_list(tb))) {
        str other = ta;
        if (ty_is_list(ta) == true) { other = tb; }
        ade(e.line, "list 只能和 list 拼（list + list），不能和 " + other
                    + " 拼；要拼成一行文字请把元素逐个转成字符串");
    }

    str at = bstr(A);
    str bt = bstr(B);

    # C 不保证二元运算符先算左边：两边都有调用就先存临时变量，顺序就是源码顺序
    if (ta != "NULL" and tb != "NULL" and expr_has_call(e.kids[0]) == true and
        expr_has_call(e.kids[1]) == true) {
        str ax = aux_tmp(ta, e.line);
        Buf res = bufu();
        str rt = gen_bin_apply(e, ta, tb, ax, bt, res);
        badd(out, "(" + ax + " = " + at + ", " + bstr(res) + ")");
        return rt;
    }
    return gen_bin_apply(e, ta, tb, at, bt, out);
}

def str gen_un(Nd e, Buf out){
    Buf A = bufu();
    str t = gen_expr(e.kids[0], A);
    str at = bstr(A);

    if (e.a == "T_BANG" or e.a == "T_KW_NOT") {
        badd(out, "(!");
        gen_cond(e.kids[0], out);
        badd(out, ")");
        return "bool";
    }
    if (e.a == "T_MINUS") {
        if (ty_is_float(t) == true) {
            badd(out, "(-(" + ty_c(t) + ")(" + at + "))");
            return t;
        }
        if (ty_is_int(t) == true) {
            str r = t;
            if (ty_bits(t) < 32) { r = "int"; }
            badd(out, "((" + ty_c(r) + ")(-(" + ty_c(t) + ")(" + at + ")))");
            return r;
        }
        ade(e.line, "负号不能用在 " + t + " 上");
    }
    if (e.a == "T_PLUS") {
        if (ty_is_numeric(t) == false) {
            ade(e.line, "正号不能用在 " + t + " 上");
        }
        if (ty_is_int(t) == true and ty_bits(t) < 32) {
            badd(out, "((int)(" + at + "))");
            return "int";
        }
        badd(out, at);
        return t;
    }
    ade(e.line, "内部错误：没处理的一元运算符");
}

# 链式比较： 1 < x <= 10  =>  (1 < x) && (x <= 10)，中间值存临时变量
def str gen_chain(Nd e, Buf out){
    # 1 < x <= 10  =>  (1 < x) && (x <= 10)，中间的 x 只算一次，存进临时变量
    int64 n = 0;
    int64 i = 0;
    while (i < sl.len(e.kids)) {
        if (e.kids[i].kind != "E_OP") { n = n + 1; }
        i = i + 1;
    }
    str list txt = [];
    str list ty = [];
    str list usex = [];
    str list ops = [];
    i = 0;
    while (i < sl.len(e.kids)) {
        Nd item = e.kids[i];
        if (item.kind == "E_OP") {
            ops[sl.len(ops)] = item.a;
            i = i + 1;
            continue;
        }
        Buf b = bufu();
        str t = gen_expr(item, b);
        str tx = bstr(b);
        txt[sl.len(txt)] = tx;
        ty[sl.len(ty)] = t;
        usex[sl.len(usex)] = tx;
        i = i + 1;
    }

    badd(out, "(");
    i = 1;
    while (i < n - 1) {
        if (sl.len(g_aux) >= 64) { ade(e.line, "链式比较太长"); }
        Aux a = Aux();
        a.ty = ty[i];
        a.name = "_pk" + (sl.len(g_aux) + 1);
        g_aux[sl.len(g_aux)] = a;
        badd(out, "(" + a.name + " = (" + txt[i] + ")), ");
        usex[i] = a.name;
        i = i + 1;
    }
    badd(out, "(");
    i = 0;
    while (i + 1 < n) {
        if (i > 0) { badd(out, " && "); }
        emit_cmp(out, ops[i], ty[i], usex[i], ty[i + 1], usex[i + 1]);
        i = i + 1;
    }
    badd(out, "))");
    return "bool";
}

def int64 conv_score(str arg, str param){
    if (arg == param) { return 4; }
    if (arg == "NULL") { return 1; }
    if (ty_is_class(arg) == true and ty_is_class(param) == true) {
        if (class_is_sub(find_cls(arg), find_cls(param)) == true) { return 2; }
        return 0;
    }
    if (ty_is_class(arg) == true or ty_is_class(param) == true) { return 0; }
    if (ty_is_dict(arg) == true and ty_is_dict(param) == true) {
        if (param == "dict") { return 3; }
        if (arg == "dict") { return 1; }
        str va = ty_val(arg);
        str vb = ty_val(param);
        if (va == vb) { return 4; }
        if (ty_is_float(va) == true and ty_is_int(vb) == true) { return 0; }
        if (ty_is_float(va) == true and ty_is_float(vb) == true and ty_bits(va) > ty_bits(vb)) { return 0; }
        if ((va == "bool") != (vb == "bool")) { return 0; }
        if (ty_is_numeric(va) == true and ty_is_numeric(vb) == true) { return 2; }
        return 0;
    }
    if (ty_is_list(arg) == true and ty_is_list(param) == true) {
        if (param == "list") { return 3; }
        if (arg == "list") { return 1; }
        str ea = ty_elem(arg);
        str eb = ty_elem(param);
        if (ea == eb) { return 4; }
        if (ty_is_float(ea) == true and ty_is_int(eb) == true) { return 0; }
        if (ty_is_float(ea) == true and ty_is_float(eb) == true and ty_bits(ea) > ty_bits(eb)) { return 0; }
        if ((ea == "bool") != (eb == "bool")) { return 0; }
        if (ty_is_numeric(ea) == true and ty_is_numeric(eb) == true) { return 2; }
        return 0;
    }
    if (arg == "bool") { arg = "int"; }
    if (ty_is_numeric(arg) == false or ty_is_numeric(param) == false) { return 0; }
    if (param == "bool") { return 1; }
    if (ty_is_int(arg) == true and ty_is_int(param) == true) {
        int64 ba = ty_bits(arg);
        int64 bb = ty_bits(param);
        bool ua = ty_is_uint(arg);
        bool ub = ty_is_uint(param);
        if (ua == ub) {
            if (bb > ba) { return 3; }
            return 1;
        }
        if (bb > ba) { return 2; }
        return 1;
    }
    if (ty_is_float(arg) == true and ty_is_float(param) == true) {
        if (arg == "float" and param == "double") { return 3; }
        if (arg == "float" and param == "long double") { return 2; }
        if (arg == "double" and param == "long double") { return 3; }
        return 1;
    }
    if (ty_is_int(arg) == true and ty_is_float(param) == true) {
        if (param == "float") { return 1; }
        return 2;
    }
    return 1;
}

class BindR {
    bool ok;
    str msg;
    int64 npos;
    int64 list slots;
    int64 list extra;
}

def BindR bind_args(Fn f, int64 nargs, str list anames){
    BindR r = BindR();
    r.ok = true;
    r.msg = "";
    int64 list slots = [];
    int64 nposparams = 0;
    int64 i = 0;
    while (i < sl.len(f.ps)) {
        slots[sl.len(slots)] = -1;
        if (f.ps[i].kind == 0 or f.ps[i].kind == 1) { nposparams = nposparams + 1; }
        i = i + 1;
    }
    r.npos = nposparams;
    int64 list extra = [];
    int64 pos = 0;

    i = 0;
    while (i < nargs) {
        str an = anames[i];
        if (an != "-") {
            int64 idx = -1;
            int64 k = 0;
            while (k < sl.len(f.ps)) {
                if (f.ps[k].kind != 3 and f.ps[k].name == an) { idx = k; break; }
                k = k + 1;
            }
            if (idx < 0) {
                r.ok = false;
                r.msg = "它没有名叫 '" + an + "' 的参数";
                return r;
            }
            if (f.ps[idx].kind == 1) {
                r.ok = false;
                r.msg = "参数 '" + an + "' 只能按位置传（它写在 '/' 前面）";
                return r;
            }
            if (slots[idx] >= 0) {
                r.ok = false;
                r.msg = "参数 '" + an + "' 给了两次";
                return r;
            }
            slots[idx] = i;
        }
        else {
            while (pos < sl.len(f.ps)) {
                if (f.ps[pos].kind != 2 and f.ps[pos].kind != 3) { break; }
                pos = pos + 1;
            }
            if (pos < sl.len(f.ps) and (f.ps[pos].kind == 0 or f.ps[pos].kind == 1)) {
                slots[pos] = i;
                pos = pos + 1;
            }
            elif (f.vararg >= 0) {
                extra[sl.len(extra)] = i;
            }
            else {
                if (nposparams == 0) { r.msg = "它不收位置实参"; }
                else { r.msg = "位置实参最多 " + nposparams + " 个，给了 " + (i + 1) + " 个"; }
                r.ok = false;
                return r;
            }
        }
        i = i + 1;
    }
    i = 0;
    while (i < sl.len(f.ps)) {
        if (f.ps[i].kind == 3) { i = i + 1; continue; }
        if (slots[i] >= 0) { i = i + 1; continue; }
        if (f.ps[i].hasdef == true) { i = i + 1; continue; }
        if (f.ps[i].kind == 2) {
            r.msg = "强制关键字参数 '" + f.ps[i].name + "' 没给（它只能写成 "
                    + f.ps[i].name + "=...）";
        }
        else {
            r.msg = "少了参数 '" + f.ps[i].name + "'";
        }
        r.ok = false;
        return r;
    }
    r.slots = slots;
    r.extra = extra;
    return r;
}

def void print_candidates(Fn list flist, str name, bool has_class_arg){
    Cls cls = find_cls(name);
    if (cls != NULL) {
        io.print(g_file + ":" + g_cur_line + ": error: 类 '" + name + "' 的构造函数不接受这组实参，现有的定义：");
    }
    else {
        io.print(g_file + ":" + g_cur_line + ": error: '" + name + "' 没有能匹配这次调用的重载，现有定义：");
    }
    if (has_class_arg == true) {
        io.print("    提示：类的实例不能自动变成别的类型；要打印它，给类写一个返回 str 的方法（比如 tostr），再 print(p.tostr())");
    }
    int64 n = 0;
    int64 i = 0;
    while (i < sl.len(flist)) {
        Fn f = flist[i];
        i = i + 1;
        if (f.name != name) { continue; }
        str line = "    ";
        if (f.isctor == true) { line = line + f.name + "("; }
        else { line = line + f.ret + " " + f.name + "("; }
        int64 start = 0;
        if (f.owner != NULL and f.isctor == false) { start = 1; }
        int64 slash_after = -1;
        int64 star_before = -1;
        int64 q = start;
        while (q < sl.len(f.ps)) {
            if (f.ps[q].kind == 1) { slash_after = q; }
            if (star_before < 0 and f.ps[q].kind == 2) { star_before = q; }
            q = q + 1;
        }
        int64 k = start;
        while (k < sl.len(f.ps)) {
            if (k > start) { line = line + ", "; }
            if (k == star_before) { line = line + "*, "; }
            if (f.ps[k].kind == 3) { line = line + "*" + f.ps[k].name; }
            else {
                line = line + f.ps[k].ty + " " + f.ps[k].name;
                if (f.ps[k].hasdef == true) { line = line + " = ..."; }
            }
            if (k == slash_after) { line = line + ", /"; }
            k = k + 1;
        }
        io.print(line + ")");
        n = n + 1;
    }
    if (n == 0) { io.print("    （这里没有叫 '" + name + "' 的函数）"); }
    ade(g_cur_line, "'" + name + "' 没有能匹配这次调用的重载");
}

def str gen_resolved_call(Nd e, Fn list flist, str name,
                          Nd selfarg, str selftext, str selfty, Buf out){
    int64 nself = 0;
    if (selfarg != NULL) { nself = 1; }
    int64 nargs = e.n;
    int64 n = nargs + nself;
    g_cur_line = e.line;

    Nd list args = [];
    str list text = [];
    str list anames = [];
    str list atypes = [];

    int64 i = 0;
    while (i < n) {
        if (i < nself) {
            args[sl.len(args)] = selfarg;
            anames[sl.len(anames)] = "-";
            atypes[sl.len(atypes)] = selfty;
            text[sl.len(text)] = selftext;
        }
        else {
            Nd argnode = e.kids[i - nself + 1];
            Nd val = argnode.kids[0];
            str an = argnode.a;
            Buf b = bufu();
            str t = gen_expr(val, b);
            args[sl.len(args)] = val;
            anames[sl.len(anames)] = an;
            atypes[sl.len(atypes)] = t;
            text[sl.len(text)] = bstr(b);
        }
        if (atypes[i] == "void") {
            ade(args[i].line, "void 不能作为实参");
        }
        i = i + 1;
    }

    Fn list cands = [];
    int64 list cand_score = [];
    BindR list cand_bind = [];

    i = 0;
    while (i < sl.len(flist)) {
        Fn f = flist[i];
        i = i + 1;
        if (f.name != name) { continue; }
        BindR br = bind_args(f, n, anames);
        if (br.ok == false) { continue; }
        int64 score = 0;
        bool ok = true;
        int64 k = 0;
        while (k < sl.len(f.ps)) {
            int64 ai = br.slots[k];
            if (ai >= 0) {
                int64 sc = conv_score(atypes[ai], f.ps[k].ty);
                if (sc == 0) { ok = false; break; }
                score = score + sc;
            }
            k = k + 1;
        }
        if (ok == true) {
            int64 q = 0;
            while (q < sl.len(br.extra)) {
                if (ty_is_numeric(atypes[br.extra[q]]) == false) { ok = false; break; }
                q = q + 1;
            }
        }
        if (ok == false) { continue; }
        cands[sl.len(cands)] = f;
        cand_score[sl.len(cand_score)] = score;
        cand_bind[sl.len(cand_bind)] = br;
    }

    if (sl.len(cands) == 0) {
        int64 same = 0;
        i = 0;
        while (i < sl.len(flist)) {
            if (flist[i].name == name) { same = same + 1; }
            i = i + 1;
        }
        bool has_class_arg = false;
        i = nself;
        while (i < n) {
            if (ty_is_class(atypes[i]) == true) { has_class_arg = true; }
            i = i + 1;
        }
        BindR lastbr = BindR();
        lastbr.ok = false;
        lastbr.msg = "";
        if (same == 1) {
            i = 0;
            while (i < sl.len(flist)) {
                if (flist[i].name == name) { lastbr = bind_args(flist[i], n, anames); }
                i = i + 1;
            }
            if (lastbr.msg != "") {
                io.print(g_file + ":" + e.line + ": error: 调用 '" + name + "' 的参数对不上：" + lastbr.msg);
            }
        }
        print_candidates(flist, name, has_class_arg);
    }

    int64 best = 0;
    i = 1;
    while (i < sl.len(cands)) {
        if (cand_score[i] > cand_score[best]) { best = i; }
        i = i + 1;
    }
    i = 0;
    while (i < sl.len(cands)) {
        if (i != best and cand_score[i] == cand_score[best]) {
            ade(e.line, "调用 '" + name + "' 有歧义：'" + cands[best].cname
                        + "' 和 '" + cands[i].cname + "' 都能匹配");
        }
        i = i + 1;
    }

    # 多个实参里都有函数调用：按源码顺序先全算出来，再一次性调用
    bool ordered = false;
    if (n >= 2) {
        int64 ncall = 0;
        int64 k = 0;
        while (k < n) {
            if (text[k] != "" and atypes[k] != "NULL" and expr_has_call(args[k]) == true) {
                ncall = ncall + 1;
            }
            k = k + 1;
        }
        if (ncall >= 2) {
            Buf pre = bufu();
            k = 0;
            while (k < n) {
                if (text[k] == "" or atypes[k] == "NULL" or expr_has_call(args[k]) == false) {
                    k = k + 1;
                    continue;
                }
                str ax = aux_tmp(atypes[k], e.line);
                badd(pre, ax + " = " + text[k] + ", ");
                text[k] = ax;
                k = k + 1;
            }
            badd(out, "(");
            badd(out, bstr(pre));
            ordered = true;
        }
    }

    Fn sel = cands[best];
    BindR br2 = bind_args(sel, n, anames);

    badd(out, sel.cname + "(");
    int64 pi = 0;
    while (pi < sl.len(sel.ps)) {
        if (pi > 0) { badd(out, ", "); }
        if (sel.ps[pi].kind == 3) {
            Buf acc = bufu();
            badd(acc, "p_lnew()");
            int64 q = 0;
            while (q < sl.len(br2.extra)) {
                int64 ai = br2.extra[q];
                str at = atypes[ai];
                if (ty_is_numeric(at) == false) {
                    ade(args[ai].line, "*args 收到的是 P 的 list，而 list 只存数字；第 "
                        + (q + 1) + " 个多余实参是 " + at
                        + "。要收字符串就把参数一个个写出来");
                }
                Buf nb = bufu();
                if (at == "double" or at == "float" or at == "long double") {
                    badd(nb, "p_lpush(" + bstr(acc) + ", p_f((double)(" + text[ai] + ")))");
                }
                else {
                    badd(nb, "p_lpush(" + bstr(acc) + ", p_i((long long)(" + text[ai] + ")))");
                }
                acc = nb;
                q = q + 1;
            }
            badd(out, bstr(acc));
        }
        elif (br2.slots[pi] >= 0) {
            int64 ai = br2.slots[pi];
            emit_cast(out, atypes[ai], sel.ps[pi].ty, text[ai]);
        }
        else {
            gen_expr_as(sel.ps[pi].dflt, sel.ps[pi].ty, out);
        }
        pi = pi + 1;
    }
    badd(out, ")");
    if (ordered == true) { badd(out, ")"); }
    return func_ret_name(sel);
}

# 构造一个实例：Point(1, 2) —— 类名直接当函数用
def str gen_ctor_call(Nd e, Cls c, Buf out){
    if (c.ctor != NULL) {
        Fn list one = [];
        one[0] = c.ctor;
        return gen_resolved_call(e, one, c.name, NULL, "", "void", out);
    }
    if (e.n != 0) {
        ade(e.line, "类 '" + c.name + "' 没有构造函数，只能写 " + c.name
                    + "()（不带参数）；要带参数请写 def " + c.name + "(...) { }");
    }
    badd(out, no_arg_ctor_name(c) + "()");
    return c.name;
}

# 生成"哪个实例的哪个方法"
def str gen_method_call(Nd e, Cls cls, str member, str recv_text, str rt, Buf out){
    Fn list cands = [];
    Cls q = cls;
    while (q != NULL) {
        int64 i = 0;
        while (i < sl.len(q.methods)) {
            if (q.methods[i].name == member) { cands[sl.len(cands)] = q.methods[i]; }
            i = i + 1;
        }
        q = q.parent;
    }
    if (sl.len(cands) == 0) {
        if (class_field(cls, member) != NULL) {
            ade(e.line, "类 '" + cls.name + "' 的字段 '" + member + "' 不是方法，不能这样调用");
        }
        ade(e.line, "类 '" + cls.name + "' 没有方法 '" + member + "'");
    }
    return gen_resolved_call(e, cands, member, e.kids[0].kids[0], recv_text, rt, out);
}

def str gen_call(Nd e, Buf out){
    Mod m = NULL;
    Mod main_mod = find_mod("__main");
    Nd callee = e.kids[0];

    if (callee.kind == "E_MEMBER") {
        Nd recv = callee.kids[0];
        str member = callee.a;

        if (recv.kind == "E_IDENT" and find_var(recv.a) == NULL) {
            m = resolve_module(g_cur_module, recv.a);
            if (m == NULL) {
                if (ss.contains(recv.a, ".") == true) {
                    ade(e.line, "'" + recv.a + "' 这条路径不成立，用不了 ." + member);
                }
                ade(e.line, "模块别名 '" + recv.a + "' 没有被 import（在文件顶部写 import ... as "
                            + recv.a + ";），也没有叫 '" + recv.a + "' 的变量");
            }
            return gen_resolved_call(e, m.funcs, member, NULL, "", "void", out);
        }
        Buf probe = bufu();
        str rt = gen_expr(recv, probe);
        if (ty_is_class(rt) == false) {
            ade(e.line, "只有类的实例能调用 ." + member + "（这里左边是 " + rt + "）");
        }
        return gen_method_call(e, find_cls(rt), member, bstr(probe), rt, out);
    }

    if (callee.kind != "E_IDENT") {
        ade(e.line, "只能调用函数名");
    }

    Cls cls = find_cls(callee.a);
    if (cls != NULL) { return gen_ctor_call(e, cls, out); }

    if (g_cur_module != NULL and module_has_func(g_cur_module, callee.a) == true) { m = g_cur_module; }
    elif (module_has_func(main_mod, callee.a) == true) { m = main_mod; }
    else { m = g_cur_module; }
    return gen_resolved_call(e, m.funcs, callee.a, NULL, "", "void", out);
}

def str gen_expr(Nd e, Buf out){
    str hint = g_hint;
    g_hint = "void";
    g_cur_line = e.line;

    if (e.kind == "E_INT") {
        if (e.c == "u") {
            badd(out, u64_text(e.b) + "ULL");
            return "unsigned long long";
        }
        int64 v = ss.to_int(e.a);
        if (ss.len(e.a) <= 19 and v >= -2147483648 and v <= 2147483647) {
            badd(out, e.a);
            return "int";
        }
        badd(out, e.a + "LL");
        return "long long";
    }
    if (e.kind == "E_FLOAT") {
        emit_float(out, strtod_c(e.a));
        return "double";
    }
    if (e.kind == "E_STR") {
        emit_c_string(out, e.b);
        return "str";
    }
    if (e.kind == "E_BOOL") {
        if (e.a == "1") { badd(out, "1"); }
        else { badd(out, "0"); }
        return "bool";
    }
    if (e.kind == "E_NULL") {
        badd(out, "NULL");
        return "NULL";
    }
    if (e.kind == "E_MEMBER") {
        Nd left = e.kids[0];
        if (left.kind == "E_IDENT" and find_var(left.a) == NULL) {
            Cls sc = find_cls(left.a);
            if (sc != NULL) {
                Fld sf = class_static(sc, e.a);
                if (sf == NULL) {
                    if (class_field(sc, e.a) != NULL) {
                        ade(e.line, "'" + sc.name + "." + e.a + "' 是实例字段，得先有实例：p." + e.a);
                    }
                    ade(e.line, "类 '" + sc.name + "' 没有 static 字段 '" + e.a + "'");
                }
                badd(out, "v_" + sc.name + "_" + sf.name);
                return sf.ty;
            }
            if (resolve_module(g_cur_module, left.a) != NULL) {
                ade(e.line, "模块 '" + left.a + "' 里的成员不能当值用（要调用就写 "
                            + left.a + "." + e.a + "(...)）");
            }
        }
        Buf recv = bufu();
        str rt = gen_expr(left, recv);
        if (ty_is_class(rt) == false) {
            ade(e.line, "只有类的实例能用 ." + e.a + "（这里左边是 " + rt + "）");
        }
        Cls c = find_cls(rt);
        Fld fl = class_field(c, e.a);
        if (fl == NULL) {
            if (class_static(c, e.a) != NULL) {
                ade(e.line, "类 '" + c.name + "' 的 '" + e.a + "' 是 static 字段，不跟着实例走：写 "
                            + c.name + "." + e.a);
            }
            if (class_method(c, e.a) != NULL) {
                ade(e.line, "类 '" + c.name + "' 的方法 '" + e.a + "' 不能当值用（要调用就写 ."
                            + e.a + "(...)）");
            }
            ade(e.line, "类 '" + c.name + "' 没有字段 '" + e.a + "'");
        }
        badd(out, "(" + bstr(recv) + ")->" + e.a);
        return fl.ty;
    }
    if (e.kind == "E_IDENT") {
        Vr v = find_var(e.a);
        if (v == NULL) {
            if (e.a == "self") {
                ade(e.line, "self 只能在 class 的方法里用");
            }
            if ((g_cur_module != NULL and module_has_func(g_cur_module, e.a) == true) or
                module_has_func(find_mod("__main"), e.a) == true) {
                ade(e.line, "函数 '" + e.a + "' 不能当值使用（要调用就写 " + e.a + "(...)）");
            }
            ade(e.line, "变量 '" + e.a + "' 没有声明");
        }
        badd(out, "v_" + v.name);
        return v.ty;
    }
    if (e.kind == "E_LIST") {
        int64 n = sl.len(e.kids);
        if (ty_is_list(hint) == true and hint != "list") {
            str et2 = ty_elem(hint);
            Buf acc2 = bufu();
            badd(acc2, "p_lnew()");
            int64 i = 0;
            while (i < n) {
                Nd item = e.kids[i];
                Buf one = bufu();
                Buf cast = bufu();
                Buf wrap = bufu();
                if (ty_is_list(et2) == true) { g_hint = et2; }
                str ti = gen_expr(item, one);
                if (ti == "void") { ade(item.line, "void 不能放进 list"); }
                badd(wrap, "p_lpush(");
                badd(wrap, bstr(acc2));
                badd(wrap, ", ");
                if (ti == "NULL") { badd(wrap, "p_vnull()"); }
                else {
                    emit_lit_elem(ti, et2, bstr(one), item.line, cast);
                    gen_pval_ty(et2, bstr(cast), item.line, wrap);
                }
                badd(wrap, ")");
                acc2 = wrap;
                i = i + 1;
            }
            badd(out, bstr(acc2));
            return hint;
        }

        str list txt = [];
        str list ty = [];
        str et = "NULL";
        int64 i = 0;
        while (i < n) {
            Nd item = e.kids[i];
            Buf b = bufu();
            str t = gen_expr(item, b);
            if (t == "void") { ade(e.line, "void 不能放进 list"); }
            txt[sl.len(txt)] = bstr(b);
            ty[sl.len(ty)] = t;
            i = i + 1;
        }
        i = 0;
        while (i < n) {
            if (i == 0 or et == "NULL") { et = ty[i]; i = i + 1; continue; }
            if (ty[i] == "NULL") { i = i + 1; continue; }
            if (et == ty[i]) { i = i + 1; continue; }
            if (ty_is_numeric(et) == true and ty_is_numeric(ty[i]) == true) { et = "double"; i = i + 1; continue; }
            ade(e.line, "list 里的元素必须是同一种类型：第 1 个是 " + et
                        + "，第 " + (i + 1) + " 个是 " + ty[i]);
        }
        Buf acc = bufu();
        badd(acc, "p_lnew()");
        i = 0;
        while (i < n) {
            Buf wrap = bufu();
            Buf cast = bufu();
            str use = et;
            if (et == "NULL" or ty[i] == "NULL") { use = ty[i]; }
            badd(wrap, "p_lpush(");
            badd(wrap, bstr(acc));
            badd(wrap, ", ");
            emit_cast(cast, ty[i], use, txt[i]);
            gen_pval_ty(use, bstr(cast), e.line, wrap);
            badd(wrap, ")");
            acc = wrap;
            i = i + 1;
        }
        badd(out, bstr(acc));
        if (n == 0) { return "list"; }
        return ty_list_of(et);
    }
    if (e.kind == "E_INDEX") {
        Buf L = bufu();
        str tl = gen_expr(e.kids[0], L);
        str lt = bstr(L);
        if (ty_is_dict(tl) == true) {
            Buf K = bufu();
            str kt = gen_expr(e.kids[1], K);
            str ktx = bstr(K);
            bool kok = false;
            if (kt == "str" or ty_is_int(kt) == true or ty_is_float(kt) == true or kt == "bool") { kok = true; }
            if (kok == false) {
                ade(e.line, "字典的键只能是 str 或数字，这里是 " + kt);
            }
            str vt = ty_val(tl);
            str kb = "";
            if (kt == "str") { kb = "p_vstr((const char *)(" + ktx + "))"; }
            else { kb = "p_vnum((double)(" + ktx + "))"; }
            if (vt == "str") { badd(out, "p_dgets(" + lt + ", " + kb + ")"); }
            elif (vt == "bool") { badd(out, "p_dgetb(" + lt + ", " + kb + ")"); }
            elif (ty_is_int(vt) == true) { badd(out, "p_dgeti(" + lt + ", " + kb + ")"); }
            elif (ty_is_float(vt) == true) { badd(out, "p_dgetn(" + lt + ", " + kb + ")"); }
            elif (ty_is_list(vt) == true) { badd(out, "p_dgetl(" + lt + ", " + kb + ")"); }
            elif (ty_is_dict(vt) == true) { badd(out, "p_dgetd(" + lt + ", " + kb + ")"); }
            elif (ty_is_class(vt) == true) { badd(out, "((" + ty_c(vt) + ")p_dgeto(" + lt + ", " + kb + "))"); }
            else { vt = "double"; badd(out, "p_dgetn(" + lt + ", " + kb + ")"); }
            return vt;
        }
        if (ty_is_list(tl) == false) {
            ade(e.line, "只有 list / dict 能下标访问，这里是 " + tl);
        }
        Buf I = bufu();
        gen_expr_as(e.kids[1], "long long", I);
        str ix = bstr(I);
        str et = ty_elem(tl);
        if (et == "str") { badd(out, "p_lgets(" + lt + ", " + ix + ")"); }
        elif (et == "bool") { badd(out, "p_lgetb(" + lt + ", " + ix + ")"); }
        elif (ty_is_int(et) == true) { badd(out, "p_lgeti(" + lt + ", " + ix + ")"); }
        elif (ty_is_float(et) == true) { badd(out, "p_lgetf(" + lt + ", " + ix + ")"); }
        elif (ty_is_list(et) == true) { badd(out, "p_lgetl(" + lt + ", " + ix + ")"); }
        elif (ty_is_dict(et) == true) { badd(out, "((PDict *)p_lgeto(" + lt + ", " + ix + "))"); }
        elif (ty_is_class(et) == true) { badd(out, "((" + ty_c(et) + ")p_lgeto(" + lt + ", " + ix + "))"); }
        else { et = "double"; badd(out, "p_lgetf(" + lt + ", " + ix + ")"); }
        return et;
    }
    if (e.kind == "E_DICT") {
        int64 n = sl.len(e.kids);
        str vt = "NULL";
        bool has_hint = false;
        if (ty_is_dict(hint) == true and hint != "dict") { has_hint = true; vt = ty_val(hint); }

        str list vtys = [];
        str list vtx = [];
        Buf acc = bufu();
        badd(acc, "p_dnew()");
        int64 i = 0;
        while (i < n) {
            Nd pair = e.kids[i];
            Nd kn = pair.kids[0];
            Nd vn = pair.kids[1];
            Buf K = bufu();
            str kt = gen_expr(kn, K);
            bool kok = false;
            if (kt == "str" or ty_is_int(kt) == true or ty_is_float(kt) == true or kt == "bool") { kok = true; }
            if (kok == false) {
                ade(kn.line, "字典的键只能是 str 或数字，这里是 " + kt);
            }
            if (ty_is_dict(vt) == true or ty_is_list(vt) == true) { g_hint = vt; }
            Buf V = bufu();
            str ti = gen_expr(vn, V);
            if (ti == "void") { ade(vn.line, "void 不能当字典的值"); }
            vtys[sl.len(vtys)] = ti;
            vtx[sl.len(vtx)] = bstr(V);
            str kb = "";
            if (kt == "str") { kb = "p_vstr((const char *)(" + bstr(K) + "))"; }
            else { kb = "p_vnum((double)(" + bstr(K) + "))"; }
            Buf wrap = bufu();
            badd(wrap, "p_dset(" + bstr(acc) + ", " + kb + ", @)");
            acc = wrap;
            i = i + 1;
        }
        if (has_hint == false) {
            i = 0;
            while (i < n) {
                if (vtys[i] == "NULL") { i = i + 1; continue; }
                if (vt == "NULL") { vt = vtys[i]; i = i + 1; continue; }
                if (vt == vtys[i]) { i = i + 1; continue; }
                if (ty_is_numeric(vt) == true and ty_is_numeric(vtys[i]) == true) { vt = "double"; i = i + 1; continue; }
                ade(e.line, "dict 里的值必须是同一种类型：第 1 个是 " + vt
                            + "，第 " + (i + 1) + " 个是 " + vtys[i]);
            }
        }
        if (vt == "NULL") {
            badd(out, bstr(acc));
            return "dict";
        }
        Buf fin = bufu();
        badd(fin, "p_dnew()");
        i = 0;
        while (i < n) {
            Nd pair = e.kids[i];
            Nd kn = pair.kids[0];
            Nd vn = pair.kids[1];
            Buf K2 = bufu();
            str kt2 = gen_expr(kn, K2);
            str kb2 = "";
            if (kt2 == "str") { kb2 = "p_vstr((const char *)(" + bstr(K2) + "))"; }
            else { kb2 = "p_vnum((double)(" + bstr(K2) + "))"; }
            Buf wrap2 = bufu();
            badd(wrap2, "p_dset(" + bstr(fin) + ", " + kb2 + ", ");
            if (vtys[i] == "NULL") { badd(wrap2, "p_vnull()"); }
            else {
                Buf cast = bufu();
                emit_lit_elem_(vtys[i], vt, vtx[i], vn.line, "dict", cast);
                gen_pval_ty(vt, bstr(cast), vn.line, wrap2);
            }
            badd(wrap2, ")");
            fin = wrap2;
            i = i + 1;
        }
        badd(out, bstr(fin));
        return ty_dict_of(vt);
    }
    if (e.kind == "E_BIN") { return gen_bin(e, out); }
    if (e.kind == "E_UN") { return gen_un(e, out); }
    if (e.kind == "E_CHAIN") { return gen_chain(e, out); }
    if (e.kind == "E_CALL") { return gen_call(e, out); }
    ade(e.line, "内部错误：未知表达式");
}

# ---------------------------------------------------------------- 语句

Buf g_clsdefs = NULL;
Buf g_globals = NULL;
Buf g_gcroots = NULL;
Buf g_protos = NULL;
Buf g_fnbody = NULL;
Buf g_main = NULL;
int64 g_gcroot_n = 0;
int64 g_gc_on = 1;

class Fin {
    Nd body;
    int64 loop;
    str frame;
}

Fin list g_fin = [];
str list g_cur_exc = [];
int64 g_try_seq = 0;

# 把 RunC 的模板写出去：%[名字] 换成该操作数对应的 C 副本 p_rc_<名字>
def void emit_runc_code(Buf out, Nd s){
    str c = "";
    int64 i = 0;
    while (i < sl.len(s.kids)) {
        Nd k = s.kids[i];
        if (k.kind == "S_CCODE") { c = k.b; }
        i = i + 1;
    }
    int64 n = ss.len(c);
    int64 p = 0;
    while (p < n) {
        if (p + 1 < n and ss.ord(c, p) == 37 and ss.ord(c, p + 1) == 91) {
            int64 q = p + 2;
            while (q < n and ss.ord(c, q) != 93) { q = q + 1; }
            if (q >= n) { ade(s.line, "RunC 的模板里 '%[' 没找到配对的 ']'"); }
            str nm = ss.sub(c, p + 2, q);
            if (ss.len(nm) == 0) { ade(s.line, "RunC 的模板里写了 '%[]'，方括号中间是空的"); }
            bool hit = false;
            int64 t = 0;
            while (t < sl.len(s.kids)) {
                Nd k = s.kids[t];
                if (k.kind == "S_OP" and k.b == nm) { hit = true; }
                t = t + 1;
            }
            if (hit == false) {
                ade(s.line, "RunC 的模板里引用了 %" + nm + "，但约束表里没绑这个名字");
            }
            badd(out, "p_rc_" + nm);
            p = q + 1;
            continue;
        }
        baddc(out, ss.ord(c, p));
        p = p + 1;
    }
}

def bool pending_has_finally(){
    int64 i = 0;
    while (i < sl.len(g_fin)) {
        if (g_fin[i].body != NULL) { return true; }
        i = i + 1;
    }
    return false;
}

# 对象 / 字符串 list 不能用 stdlist 的 slice（那个只做数字 list）：
# 切片结果会退化成数字 list，再往里塞对象就炸
# "list 里的元素必须是同一种类型：这个 list 装的是数字，现在要塞进去一个对象"。
def Fin list fin_keep(Fin list s, int64 n){
    Fin list r = [];
    int64 i = 0;
    while (i < n) { r[sy.len(r)] = s[i]; i = i + 1; }
    return r;
}

def str list str_keep(str list s, int64 n){
    str list r = [];
    int64 i = 0;
    while (i < n) { r[sy.len(r)] = s[i]; i = i + 1; }
    return r;
}

def void emit_pending_finally(Buf out, bool for_break){
    int64 i = sl.len(g_fin) - 1;
    while (i >= 0) {
        Fin f = g_fin[i];
        if (for_break == true and f.loop < g_loop_depth) { i = i - 1; continue; }
        b_ind(out);
        badd(out, "p_try_top = " + f.frame + ".prev;\n");
        if (f.body != NULL) {
            b_ind(out);
            badd(out, "{\n");
            g_indent = g_indent + 1;
            gen_body(f.body, out);
            g_indent = g_indent - 1;
            b_ind(out);
            badd(out, "}\n");
        }
        i = i - 1;
    }
}

def str c_zero_ret(){
    return ty_zero(g_cur_ret);
}

# if / elif / else 链。再注意 else 后面如果又是个 if（写成了 else if），
# 那个节点是 S_IF、不是块，不能当块展开，必须递归
def void gen_if(Nd s, Buf out){
    bool first = true;
    Nd cur = NULL;
    int64 i = 0;
    while (i < sl.len(s.kids)) {
        Nd k = s.kids[i];
        if (k.kind == "S_COND") {
            cur = k.kids[0];
        }
        elif (k.kind == "S_ELSE") {
            b_ind(out);
            Nd e = k.kids[0];
            if (e.kind == "S_IF") {
                badd(out, "else ");
                gen_if(e, out);
            }
            else {
                badd(out, "else {\n");
                g_indent = g_indent + 1;
                gen_body(e, out);
                g_indent = g_indent - 1;
                b_ind(out);
                badd(out, "}\n");
            }
        }
        else {
            if (first == false) { b_ind(out); }
            if (first == true) { badd(out, "if ("); }
            else { badd(out, "else if ("); }
            gen_cond(cur, out);
            badd(out, ") {\n");
            g_indent = g_indent + 1;
            gen_body(k, out);
            g_indent = g_indent - 1;
            b_ind(out);
            badd(out, "}\n");
            first = false;
        }
        i = i + 1;
    }
    return NULL;
}

def void gen_stmt(Nd s, Buf out){
    g_cur_line = s.line;

    if (s.kind == "S_IMPORT") {
        ade(s.line, "import 只能写在文件最外层（不能写在函数或语句块里）");
    }
    if (s.kind == "S_DECL") {
        int64 i = 0;
        while (i < sl.len(s.kids)) {
            Nd nm = s.kids[i];
            if (g_top_level == 1) {
                Vr v = scope_find_here(nm.a);
                if (v == NULL) { ade(s.line, "内部错误：全局变量 '" + nm.a + "' 没登记"); }
                if (sl.len(nm.kids) > 0) {
                    b_ind(g_main);
                    badd(g_main, "v_" + v.name + " = ");
                    gen_expr_as(nm.kids[0], v.ty, g_main);
                    badd(g_main, ";\n");
                }
            }
            else {
                Vr v = declare_var(nm.a, s.a, s.line);
                b_ind(out);
                badd(out, ty_c(v.ty) + " v_" + v.name);
                if (sl.len(nm.kids) > 0) {
                    badd(out, " = ");
                    gen_expr_as(nm.kids[0], v.ty, out);
                }
                else {
                    badd(out, " = " + ty_zero(v.ty));
                }
                badd(out, ";\n");
            }
            i = i + 1;
        }
        return;
    }
    if (s.kind == "S_ASSIGN") {
        Nd t = s.kids[0];
        Nd val = s.kids[1];
        if (t.kind == "E_MEMBER") {
            Buf L = bufu();
            str lt = gen_expr(t, L);
            b_ind(out);
            badd(out, bstr(L) + " = ");
            gen_expr_as(val, lt, out);
            badd(out, ";\n");
            return;
        }
        if (t.kind == "E_IDENT") {
            Vr v = find_var(t.a);
            if (v == NULL) { ade(s.line, "变量 '" + t.a + "' 没有声明"); }
            b_ind(out);
            badd(out, "v_" + v.name + " = ");
            gen_expr_as(val, v.ty, out);
            badd(out, ";\n");
            return;
        }
        if (t.kind == "E_INDEX") {
            Buf L = bufu();
            str tl = gen_expr(t.kids[0], L);
            str lt = bstr(L);
            if (ty_is_dict(tl) == true) {
                Buf K = bufu();
                str kt = gen_expr(t.kids[1], K);
                bool kok = false;
                if (kt == "str" or ty_is_int(kt) == true or ty_is_float(kt) == true or kt == "bool") { kok = true; }
                if (kok == false) {
                    ade(s.line, "字典的键只能是 str 或数字，这里是 " + kt);
                }
                str kb = "";
                if (kt == "str") { kb = "p_vstr((const char *)(" + bstr(K) + "))"; }
                else { kb = "p_vnum((double)(" + bstr(K) + "))"; }
                str et = ty_val(tl);
                Buf V = bufu();
                str tv = gen_expr(val, V);
                b_ind(out);
                badd(out, "p_dset(" + lt + ", " + kb + ", ");
                if (tv == "NULL") { badd(out, "p_vnull()"); }
                else {
                    Buf cast = bufu();
                    emit_lit_elem_(tv, et, bstr(V), s.line, "dict", cast);
                    gen_pval_ty(et, bstr(cast), s.line, out);
                }
                badd(out, ");\n");
                return;
            }
            if (ty_is_list(tl) == false) {
                ade(s.line, "只有 list 能按下标赋值，这里是 " + tl);
            }
            str et = ty_elem(tl);
            Buf V = bufu();
            str tv = gen_expr(val, V);
            b_ind(out);
            badd(out, "p_lset(");
            badd(out, lt);
            badd(out, ", ");
            gen_expr_as(t.kids[1], "long long", out);
            badd(out, ", ");
            if (tv == "NULL") { badd(out, "p_vnull()"); }
            else {
                Buf cast = bufu();
                emit_lit_elem(tv, et, bstr(V), s.line, cast);
                gen_pval_ty(et, bstr(cast), s.line, out);
            }
            badd(out, ");\n");
            return;
        }
        ade(s.line, "赋值号左边必须是变量、list 下标或 dict 键");
    }
    if (s.kind == "S_EXPR") {
        b_ind(out);
        gen_expr(s.kids[0], out);
        badd(out, ";\n");
        return;
    }
    if (s.kind == "S_RUNC") {
        b_ind(out);
        badd(out, "{\n");
        g_indent = g_indent + 1;
        int64 i = 0;
        while (i < sl.len(s.kids)) {
            Nd o = s.kids[i];
            if (o.kind == "S_OP") {
                Buf v = bufu();
                str t = gen_expr(o.kids[0], v);
                if (t == "void") {
                    ade(o.line, "RunC 的操作数 " + o.b + " 是 void，没有值可绑");
                }
                b_ind(out);
                bool eq = false;
                if (ss.len(o.a) > 0 and ss.sub(o.a, 0, 1) == "=") { eq = true; }
                if (eq == true) {
                    badd(out, ty_c(t) + " p_rc_" + o.b + " = (" + ty_c(t) + ")0;\n");
                }
                else {
                    badd(out, ty_c(t) + " p_rc_" + o.b + " = (" + ty_c(t) + ")(" + bstr(v) + ");\n");
                }
            }
            i = i + 1;
        }
        if (s.n == 1) {
            b_ind(out);
            badd(out, "__asm__ __volatile__(\"\" ::: \"memory\");\n");
        }
        b_ind(out);
        emit_runc_code(out, s);
        badd(out, "\n");
        if (s.n == 1) {
            b_ind(out);
            badd(out, "__asm__ __volatile__(\"\" ::: \"memory\");\n");
        }
        i = 0;
        while (i < sl.len(s.kids)) {
            Nd o = s.kids[i];
            if (o.kind == "S_OP") {
                str c0 = ss.sub(o.a, 0, 1);
                if (c0 == "=" or c0 == "+") {
                    Buf v = bufu();
                    gen_expr(o.kids[0], v);
                    b_ind(out);
                    badd(out, bstr(v) + " = p_rc_" + o.b + ";\n");
                }
            }
            i = i + 1;
        }
        g_indent = g_indent - 1;
        b_ind(out);
        badd(out, "}\n");
        return;
    }
    if (s.kind == "S_IF") {
        b_ind(out);
        gen_if(s, out);
        return;
    }
    if (s.kind == "S_WHILE") {
        b_ind(out);
        badd(out, "while (");
        gen_cond(s.kids[0], out);
        badd(out, ") {\n");
        g_indent = g_indent + 1;
        g_loop_depth = g_loop_depth + 1;
        gen_body(s.kids[1], out);
        g_loop_depth = g_loop_depth - 1;
        g_indent = g_indent - 1;
        b_ind(out);
        badd(out, "}\n");
        return;
    }
    if (s.kind == "S_RETURN") {
        bool any_try = false;
        if (sl.len(g_fin) > 0) { any_try = true; }
        bool need_fin = pending_has_finally();
        str tmp = "";
        Nd ex = NULL;
        if (sl.len(s.kids) > 0) { ex = s.kids[0]; }
        if (need_fin == true and g_cur_ret != "void" and ex != NULL and ex.kind != "E_NULL") {
            tmp = aux_tmp(g_cur_ret, s.line);
            b_ind(out);
            badd(out, tmp + " = ");
            gen_expr_as(ex, g_cur_ret, out);
            badd(out, ";\n");
        }
        if (any_try == true) { emit_pending_finally(out, false); }
        b_ind(out);
        if (tmp != "") {
            badd(out, "return " + tmp + ";\n");
        }
        elif (g_cur_ret == "void") {
            badd(out, "return;\n");
        }
        elif (ex == NULL or ex.kind == "E_NULL") {
            badd(out, "return " + ty_zero(g_cur_ret) + ";\n");
        }
        else {
            badd(out, "return ");
            gen_expr_as(ex, g_cur_ret, out);
            badd(out, ";\n");
        }
        return;
    }
    if (s.kind == "S_BREAK") {
        if (g_loop_depth == 0) { ade(s.line, "break 只能写在 while 里面"); }
        emit_pending_finally(out, true);
        b_ind(out);
        badd(out, "break;\n");
        return;
    }
    if (s.kind == "S_CONTINUE") {
        if (g_loop_depth == 0) { ade(s.line, "continue 只能写在 while 里面"); }
        emit_pending_finally(out, true);
        b_ind(out);
        badd(out, "continue;\n");
        return;
    }
    if (s.kind == "S_BLOCK") {
        if (sl.len(s.kids) == 0) { return; }
        b_ind(out);
        badd(out, "{\n");
        g_indent = g_indent + 1;
        gen_body(s, out);
        g_indent = g_indent - 1;
        b_ind(out);
        badd(out, "}\n");
        return;
    }
    if (s.kind == "S_DEF") {
        ade(s.line, "函数只能在最外层定义（P 暂不支持嵌套函数/闭包）");
    }
    if (s.kind == "S_CLASS") {
        ade(s.line, "class 只能写在文件最外层；它已经在解析阶段被处理了");
    }
    if (s.kind == "S_RAISE") {
        if (sl.len(s.kids) == 0) {
            if (sl.len(g_cur_exc) == 0) {
                ade(s.line, "raise 后面要跟一个异常对象；只有 except 块里的裸 raise 才是重抛当前异常");
            }
            b_ind(out);
            badd(out, "p_throw((void *)" + g_cur_exc[sl.len(g_cur_exc) - 1] + ");\n");
            return;
        }
        Buf t = bufu();
        str ty = gen_expr(s.kids[0], t);
        if (ty_is_class(ty) == false) {
            ade(s.line, "raise 后面要一个异常对象（Exception 或它的子类），这里是 " + ty);
        }
        Cls exc = find_cls("Exception");
        if (class_is_sub(find_cls(ty), exc) == false) {
            ade(s.line, "raise 的是 " + ty + "，它不是 Exception 的子类（想抛就让它 class X(Exception)）");
        }
        b_ind(out);
        badd(out, "p_throw((void *)" + bstr(t) + ");\n");
        return;
    }
    if (s.kind == "S_TRY") {
        Nd trybody = NULL;
        Nd finbody = NULL;
        Nd list catches = [];
        int64 i = 0;
        while (i < sl.len(s.kids)) {
            Nd k = s.kids[i];
            if (k.kind == "S_TRYBODY") { trybody = k.kids[0]; }
            elif (k.kind == "S_FINALLY") { finbody = k.kids[0]; }
            elif (k.kind == "S_EXCEPT") { catches[sl.len(catches)] = k; }
            i = i + 1;
        }
        bool has_fin = false;
        if (finbody != NULL and sl.len(finbody.kids) > 0) { has_fin = true; }
        g_try_seq = g_try_seq + 1;
        int64 seq = g_try_seq;
        str fa = "tfa" + seq;
        str fb = "tfb" + seq;

        b_ind(out);
        badd(out, "{\n");
        g_indent = g_indent + 1;
        b_ind(out); badd(out, "P_TryFrame " + fa + ", " + fb + ";\n");
        b_ind(out); badd(out, "int st, st2;\n");
        b_ind(out); badd(out, "void *ex = NULL;\n");
        b_ind(out); badd(out, "int caught = 0;\n");
        b_ind(out); badd(out, fa + ".prev = p_try_top; " + fa + ".exc = NULL;\n");
        b_ind(out); badd(out, "p_try_top = &" + fa + ";\n");
        b_ind(out); badd(out, "st = setjmp(" + fa + ".buf);\n");
        b_ind(out); badd(out, "if (st == 0) {\n");
        g_indent = g_indent + 1;
        if (has_fin == true) {
            Fin f1 = Fin();
            f1.body = finbody;
            f1.loop = g_loop_depth;
            f1.frame = fa;
            g_fin[sl.len(g_fin)] = f1;
        }
        else {
            Fin f1 = Fin();
            f1.body = NULL;
            f1.loop = g_loop_depth;
            f1.frame = fa;
            g_fin[sl.len(g_fin)] = f1;
        }
        gen_body(trybody, out);
        g_fin = fin_keep(g_fin, sl.len(g_fin) - 1);
        b_ind(out); badd(out, "p_try_top = " + fa + ".prev;\n");
        g_indent = g_indent - 1;
        b_ind(out); badd(out, "} else {\n");
        g_indent = g_indent + 1;
        b_ind(out); badd(out, "p_try_top = " + fa + ".prev;\n");
        b_ind(out); badd(out, "ex = " + fa + ".exc;\n");
        b_ind(out); badd(out, fb + ".prev = p_try_top; " + fb + ".exc = NULL;\n");
        b_ind(out); badd(out, "p_try_top = &" + fb + ";\n");
        b_ind(out); badd(out, "st2 = setjmp(" + fb + ".buf);\n");
        b_ind(out); badd(out, "if (st2 == 0) {\n");
        g_indent = g_indent + 1;

        i = 0;
        while (i < sl.len(catches)) {
            Nd cb = catches[i];
            str tyname = cb.a;
            str var = cb.b;
            Cls cc = NULL;
            if (i == 0) { b_ind(out); badd(out, "if ("); }
            else { b_ind(out); badd(out, "} else if ("); }
            if (tyname == "-") {
                badd(out, "1");
            }
            else {
                cc = find_cls(tyname);
                if (cc == NULL) {
                    ade(s.line, "except 后面的 '" + tyname + "' 不是一个类（P 的类名整个程序唯一，要裸名）");
                }
                if (class_is_sub(cc, find_cls("Exception")) == false) {
                    ade(s.line, "except 只能接 Exception 和它的子类，'" + tyname
                                + "' 不是（自定义异常要写 class " + tyname + "(Exception)）");
                }
                badd(out, "p_is_a(ex, &p_cls_P_" + cc.name + ")");
            }
            badd(out, ") {\n");
            g_indent = g_indent + 1;
            b_ind(out); badd(out, "caught = 1;\n");

            scope_push();
            if (var != "-" and cc != NULL) {
                declare_var(var, cc.name, s.line);
                b_ind(out);
                badd(out, "struct P_" + cc.name + " *v_" + var + " = (struct P_" + cc.name + " *)ex;\n");
            }
            if (sl.len(g_cur_exc) < 16) { g_cur_exc[sl.len(g_cur_exc)] = "ex"; }
            if (has_fin == true) {
                Fin f2 = Fin();
                f2.body = finbody;
                f2.loop = g_loop_depth;
                f2.frame = fb;
                g_fin[sl.len(g_fin)] = f2;
            }
            else {
                Fin f2 = Fin();
                f2.body = NULL;
                f2.loop = g_loop_depth;
                f2.frame = fb;
                g_fin[sl.len(g_fin)] = f2;
            }
            gen_body(cb.kids[0], out);
            g_fin = fin_keep(g_fin, sl.len(g_fin) - 1);
            g_cur_exc = str_keep(g_cur_exc, sl.len(g_cur_exc) - 1);
            scope_pop();

            g_indent = g_indent - 1;
            i = i + 1;
        }
        if (sl.len(catches) > 0) { b_ind(out); badd(out, "}\n"); }
        b_ind(out); badd(out, "p_try_top = " + fb + ".prev;\n");
        g_indent = g_indent - 1;
        b_ind(out); badd(out, "} else {\n");
        g_indent = g_indent + 1;
        b_ind(out); badd(out, "p_try_top = " + fb + ".prev;\n");
        b_ind(out); badd(out, "ex = " + fb + ".exc; /* except 体里又抛了：finally 跑完继续往外抛 */\n");
        b_ind(out); badd(out, "caught = 0; st = 1;\n");
        g_indent = g_indent - 1;
        b_ind(out); badd(out, "}\n");
        g_indent = g_indent - 1;
        b_ind(out); badd(out, "}\n");

        if (has_fin == true) {
            b_ind(out);
            badd(out, "{\n");
            g_indent = g_indent + 1;
            gen_body(finbody, out);
            g_indent = g_indent - 1;
            b_ind(out);
            badd(out, "}\n");
        }
        b_ind(out); badd(out, "if (st != 0 && !caught) p_throw(ex);\n");
        g_indent = g_indent - 1;
        b_ind(out);
        badd(out, "}\n");
        return;
    }
}

def void gen_body(Nd blk, Buf out){
    scope_push();
    int64 i = 0;
    while (i < sl.len(blk.kids)) {
        gen_stmt(blk.kids[i], out);
        i = i + 1;
    }
    scope_pop();
}

# ---------------------------------------------------------------- 整程序

# 类表就是 g_cls 这条前插链表（跟 C 版的 g_classes 同一个顺序：最后定义的排在最前）

def void emit_global_decls(Nd prog){
    int64 i = 0;
    while (i < sl.len(prog.kids)) {
        Nd s = prog.kids[i];
        if (s.kind == "S_DECL") {
            int64 k = 0;
            while (k < sl.len(s.kids)) {
                Nd nm = s.kids[k];
                if (scope_find_here(nm.a) != NULL) {
                    ade(s.line, "变量 '" + nm.a + "' 重复声明");
                }
                Vr v = declare_var(nm.a, s.a, s.line);
                badd(g_globals, "static " + ty_c(v.ty) + " v_" + v.name + ";\n");
                if (v.ty == "str" or ty_is_list(v.ty) == true or ty_is_dict(v.ty) == true
                    or ty_is_class(v.ty) == true) {
                    badd(g_gcroots, "(void **)&v_" + v.name + ", ");
                    g_gcroot_n = g_gcroot_n + 1;
                }
                k = k + 1;
            }
        }
        i = i + 1;
    }
}

def void emit_default_ctor(Cls c, Fld list all){
    str cn = no_arg_ctor_name(c);
    badd(g_protos, "static struct P_" + c.name + " *" + cn + "(void);\n");
    badd(g_fnbody, "static struct P_" + c.name + " *" + cn + "(void) {\n");
    badd(g_fnbody, "  size_t v_sz = sizeof(struct P_" + c.name + ");\n");
    badd(g_fnbody, "  struct P_" + c.name + " *v_self = (struct P_" + c.name
                   + " *)p_mem(v_sz);\n");
    badd(g_fnbody, "  memset(v_self, 0, v_sz);\n");
    badd(g_fnbody, "  v_self->__cls = &p_cls_P_" + c.name + ";\n");
    int64 i = 0;
    while (i < sl.len(all)) {
        if (all[i].initx != NULL) {
            badd(g_fnbody, "  v_self->" + all[i].name + " = ");
            gen_expr_as(all[i].initx, all[i].ty, g_fnbody);
            badd(g_fnbody, ";\n");
        }
        i = i + 1;
    }
    badd(g_fnbody, "  return v_self;\n}\n\n");
}

def void emit_inherited_ctor(Cls c, Fld list all){
    Fn f = c.ctor;
    int64 i = 0;

    badd(g_protos, "static struct P_" + c.name + " *" + f.cname + "(");
    if (sl.len(f.ps) == 0) { badd(g_protos, "void"); }
    i = 0;
    while (i < sl.len(f.ps)) {
        if (i > 0) { badd(g_protos, ", "); }
        badd(g_protos, ty_c(f.ps[i].ty) + " v_" + f.ps[i].name);
        i = i + 1;
    }
    badd(g_protos, ");\n");

    badd(g_fnbody, "static struct P_" + c.name + " *" + f.cname + "(");
    if (sl.len(f.ps) == 0) { badd(g_fnbody, "void"); }
    i = 0;
    while (i < sl.len(f.ps)) {
        if (i > 0) { badd(g_fnbody, ", "); }
        badd(g_fnbody, ty_c(f.ps[i].ty) + " v_" + f.ps[i].name);
        i = i + 1;
    }
    badd(g_fnbody, ") {\n");
    badd(g_fnbody, "  struct P_" + c.name + " *v_self;\n");
    badd(g_fnbody, "  p_alloc_hint = sizeof(struct P_" + c.name + ");\n");
    Cls src_cls = find_cls(f.cfrom);
    str src_cname = "";
    if (src_cls != NULL and src_cls.ctor != NULL) { src_cname = src_cls.ctor.cname; }
    badd(g_fnbody, "  v_self = (struct P_" + c.name + " *)" + src_cname + "(");
    i = 0;
    while (i < sl.len(f.ps)) {
        if (i > 0) { badd(g_fnbody, ", "); }
        badd(g_fnbody, "v_" + f.ps[i].name);
        i = i + 1;
    }
    badd(g_fnbody, ");\n");
    badd(g_fnbody, "  v_self->__cls = &p_cls_P_" + c.name + ";\n");

    # 祖先里"自己没写构造函数"的那些，字段初值没人替它们跑，这里补上
    Cls list chain = [];
    Cls q = c;
    while (q != NULL and sl.len(chain) < 64) {
        chain[sl.len(chain)] = q;
        q = q.parent;
    }
    int64 ci = sl.len(chain) - 1;
    while (ci >= 0) {
        Cls qq = chain[ci];
        bool skip = false;
        if (qq.ctor != NULL and qq.ctor.cfrom == "") { skip = true; }
        if (skip == false) {
            int64 k = 0;
            while (k < sl.len(qq.fields)) {
                if (qq.fields[k].initx != NULL) {
                    badd(g_fnbody, "  v_self->" + qq.fields[k].name + " = ");
                    gen_expr_as(qq.fields[k].initx, qq.fields[k].ty, g_fnbody);
                    badd(g_fnbody, ";\n");
                }
                k = k + 1;
            }
        }
        ci = ci - 1;
    }
    badd(g_fnbody, "  return v_self;\n}\n\n");
}

def void emit_classes(){
    Cls c = g_cls;
    int64 i = 0;

    while (c != NULL) {
        badd(g_clsdefs, "struct P_" + c.name + ";\n");
        c = c.next;
    }
    badd(g_clsdefs, "\n");

    c = g_cls;
    while (c != NULL) {
        i = 0;
        while (i < sl.len(c.statics)) {
            Fld sf = c.statics[i];
            badd(g_globals, "static " + ty_c(sf.ty) + " v_" + c.name + "_" + sf.name);
            if (sf.initx != NULL) {
                badd(g_globals, " = ");
                gen_expr_as(sf.initx, sf.ty, g_globals);
            }
            else {
                badd(g_globals, " = " + ty_zero(sf.ty));
            }
            badd(g_globals, ";\n");
            if (sf.ty == "str" or ty_is_list(sf.ty) == true or ty_is_dict(sf.ty) == true
                or ty_is_class(sf.ty) == true) {
                badd(g_gcroots, "(void **)&v_" + c.name + "_" + sf.name + ", ");
                g_gcroot_n = g_gcroot_n + 1;
            }
            i = i + 1;
        }
        c = c.next;
    }

    # RTTI：每个类一张类型卡，先父后子（父类没好就先跳过，下一轮再来）
    c = g_cls;
    while (c != NULL) {
        c.rtti = false;
        c = c.next;
    }
    while (true) {
        bool progressed = false;
        c = g_cls;
        while (c != NULL) {
            Cls nx = c.next;
            if (c.rtti == false) {
                bool pblock = false;
                if (c.parent != NULL and c.parent.rtti == false) { pblock = true; }
                if (pblock == false) {
                    badd(g_clsdefs, "static P_ClassInfo p_cls_P_" + c.name + " = { \""
                                    + c.name + "\", ");
                    if (c.parent != NULL) { badd(g_clsdefs, "&p_cls_P_" + c.parent.name); }
                    else { badd(g_clsdefs, "NULL"); }
                    badd(g_clsdefs, " };\n");
                    c.rtti = true;
                    progressed = true;
                }
            }
            c = nx;
        }
        if (progressed == false) { break; }
    }
    badd(g_clsdefs, "\n");

    c = g_cls;
    while (c != NULL) {
        Fld list all = class_collect_fields(c);

        badd(g_clsdefs, "/* class " + c.name + "（定义在 ");
        if (c.path != "") { badd(g_clsdefs, c.path); }
        else { badd(g_clsdefs, "?"); }
        badd(g_clsdefs, "）");
        if (c.parent != NULL) { badd(g_clsdefs, "，继承 " + c.parent.name); }
        badd(g_clsdefs, " */\n");
        badd(g_clsdefs, "struct P_" + c.name + " {\n");
        badd(g_clsdefs, "  P_ClassInfo *__cls; /* RTTI */\n");
        i = 0;
        while (i < sl.len(all)) {
            badd(g_clsdefs, "  " + ty_c(all[i].ty) + " " + all[i].name + ";\n");
            i = i + 1;
        }
        if (sl.len(all) == 0) {
            badd(g_clsdefs, "  char _empty; /* 空类，C 里不能有空 struct */\n");
        }
        badd(g_clsdefs, "};\n\n");

        if (c.ctor == NULL) {
            emit_default_ctor(c, all);
        }
        elif (c.ctor.cfrom != "") {
            emit_inherited_ctor(c, all);
        }
        c = c.next;
    }

    badd(g_fnbody, "static void p_uncaught(void *e) {\n"
        + "    struct P_Exception *x = (struct P_Exception *)e;\n"
        + "    fflush(stdout);\n"
        + "    fprintf(stderr, \"\\n未捕获的异常：%s: %s\\n\",\n"
        + "            (x && x->__cls) ? x->__cls->name : \"?\", (x && x->message) ? x->message : \"\");\n"
        + "    exit(70);\n"
        + "}\n"
        + "static void p_throw_msg(const char *msg) {\n"
        + "    struct P_Exception *e = (struct P_Exception *)p_mem(sizeof(struct P_Exception));\n"
        + "    memset(e, 0, sizeof *e);\n"
        + "    e->__cls = &p_cls_P_Exception;\n"
        + "    e->message = p_dup(msg);\n"
        + "    p_throw((void *)e);\n"
        + "}\n\n");
}

def void emit_signature(Buf o, Fn f){
    badd(o, "static " + ty_c(func_ret_name(f)) + " " + f.cname + "(");
    if (sl.len(f.ps) == 0) {
        badd(o, "void");
    }
    else {
        int64 i = 0;
        while (i < sl.len(f.ps)) {
            if (i > 0) { badd(o, ", "); }
            badd(o, ty_c(f.ps[i].ty) + " v_" + f.ps[i].name);
            i = i + 1;
        }
    }
    badd(o, ")");
}

def void emit_prototype(Fn f){
    emit_signature(g_protos, f);
    badd(g_protos, ";\n");
}

def void gen_function(Fn f){
    Aux list saved_list = g_aux;
    int64 saved_top = g_top_level;
    str saved_file = g_file;
    Buf body = bufu();
    Buf prologue = bufu();
    int64 i = 0;

    if (f.path != "") { g_file = f.path; }
    g_aux = [];
    g_indent = 1;
    g_cur_ret = f.ret;
    g_top_level = 0;
    g_cur_line = f.line;

    scope_push();
    if (f.isctor == true) { declare_var("self", f.oname, f.line); }
    i = 0;
    while (i < sl.len(f.ps)) {
        declare_var(f.ps[i].name, f.ps[i].ty, f.line);
        i = i + 1;
    }

    if (f.isctor == true) {
        Cls c = f.owner;
        badd(prologue, "  size_t v_sz = p_alloc_hint ? p_alloc_hint : sizeof(struct P_"
                        + c.name + ");\n");
        badd(prologue, "  p_alloc_hint = 0;\n");
        badd(prologue, "  struct P_" + c.name + " * v_self = (struct P_" + c.name
                        + " *)p_mem(v_sz);\n");
        badd(prologue, "  memset(v_self, 0, v_sz);\n");
        badd(prologue, "  v_self->__cls = &p_cls_P_" + c.name + ";\n");
        i = 0;
        while (i < sl.len(c.fields)) {
            if (c.fields[i].initx != NULL) {
                badd(prologue, "  v_self->" + c.fields[i].name + " = ");
                gen_expr_as(c.fields[i].initx, c.fields[i].ty, prologue);
                badd(prologue, ";\n");
            }
            i = i + 1;
        }
    }

    if (f.body != NULL) {
        i = 0;
        while (i < sl.len(f.body.kids)) {
            gen_stmt(f.body.kids[i], body);
            i = i + 1;
        }
    }
    scope_pop();

    emit_signature(g_fnbody, f);
    badd(g_fnbody, " {\n");
    i = 0;
    while (i < sl.len(g_aux)) {
        badd(g_fnbody, "  " + ty_c(g_aux[i].ty) + " " + g_aux[i].name + ";\n");
        i = i + 1;
    }
    badd(g_fnbody, bstr(prologue));
    badd(g_fnbody, bstr(body));
    if (f.isctor == true) {
        badd(g_fnbody, "  return v_self;\n");
    }
    elif (f.ret != "void") {
        badd(g_fnbody, "  return " + ty_zero(f.ret) + ";\n");
    }
    badd(g_fnbody, "}\n\n");

    g_aux = saved_list;
    g_top_level = saved_top;
    g_file = saved_file;
}

def void gen_module_bodies(Mod m){
    g_cur_module = m;
    int64 i = 0;
    while (i < sl.len(m.funcs)) {
        if (m.funcs[i].body != NULL) { gen_function(m.funcs[i]); }
        i = i + 1;
    }
    i = 0;
    while (i < sl.len(m.classes)) {
        Cls c = m.classes[i];
        if (c.ctor != NULL and c.ctor.body != NULL) { gen_function(c.ctor); }
        int64 k = 0;
        while (k < sl.len(c.methods)) {
            if (c.methods[k].body != NULL) { gen_function(c.methods[k]); }
            k = k + 1;
        }
        i = i + 1;
    }
}

def str emit_program(Nd prog, str filename){
    Mod main_mod = find_mod("__main");
    Mod m = NULL;
    int64 i = 0;
    int64 k = 0;

    g_clsdefs = bufu();
    g_globals = bufu();
    g_gcroots = bufu();
    g_protos = bufu();
    g_fnbody = bufu();
    g_main = bufu();
    g_gcroot_n = 0;
    g_aux = [];

    # 0) 类的 struct 定义 + 默认构造函数
    emit_classes();

    # 1) 所有模块（含主程序）的函数原型
    m = g_mods;
    while (m != NULL) {
        i = 0;
        while (i < sl.len(m.funcs)) {
            if (m.funcs[i].body != NULL) { emit_prototype(m.funcs[i]); }
            i = i + 1;
        }
        k = 0;
        while (k < sl.len(m.classes)) {
            Cls c = m.classes[k];
            if (c.ctor != NULL and c.ctor.body != NULL) { emit_prototype(c.ctor); }
            int64 q = 0;
            while (q < sl.len(c.methods)) {
                if (c.methods[q].body != NULL) { emit_prototype(c.methods[q]); }
                q = q + 1;
            }
            k = k + 1;
        }
        m = m.next;
    }

    # 2) 库模块的函数体：作用域互相隔离，看不到主程序的全局变量
    m = g_mods;
    while (m != NULL) {
        if (m.name != "__main") { gen_module_bodies(m); }
        m = m.next;
    }

    # 3) 主程序：全局变量 -> 函数体 -> main 里的语句
    g_cur_module = main_mod;
    g_file = filename;
    g_scope = NULL;
    scope_push();
    g_top_level = 1;
    emit_global_decls(prog);

    gen_module_bodies(main_mod);

    g_indent = 1;
    g_aux = [];
    g_cur_ret = "long long";

    # 只有直接挂在程序顶层的声明才是全局变量；循环/分支里的声明是 main 的局部变量
    g_top_level = 0;
    i = 0;
    while (i < sl.len(prog.kids)) {
        Nd s = prog.kids[i];
        bool skip = false;
        if (s.kind == "S_DEF" or s.kind == "S_IMPORT" or s.kind == "S_CLASS") { skip = true; }
        if (skip == true) { i = i + 1; continue; }
        if (s.kind == "S_DECL") {
            g_top_level = 1;
            gen_stmt(s, g_main);
            g_top_level = 0;
        }
        else {
            gen_stmt(s, g_main);
        }
        i = i + 1;
    }

    Buf o = bufu();
    if (has_gui_module() == true) { badd(o, "#define P_HAS_GUI 1\n"); }
    if (has_net_module() == true) { badd(o, "#define P_HAS_NET 1\n"); }
    if (has_tls_module() == true) { badd(o, "#define P_HAS_TLS 1\n"); }
    badd(o, P_RUNTIME);
    badd(o, "\n/* ===== 类（struct 定义） ===== */\n");
    badd(o, bstr(g_clsdefs));
    badd(o, "\n/* ===== 全局变量 ===== */\n");
    badd(o, bstr(g_globals));
    badd(o, "\n/* ===== GC 根：这些全局变量里可能握着堆指针 ===== */\n");
    if (g_gcroot_n == 0) {
        badd(o, "static void **p_gc_roots[1] = { 0 };\n");
    }
    else {
        badd(o, "static void **p_gc_roots[" + g_gcroot_n + "] = { " + bstr(g_gcroots) + " };\n");
    }
    badd(o, "\n/* ===== 函数原型 ===== */\n");
    badd(o, bstr(g_protos));
    badd(o, "\n/* ===== 函数定义（标准库 + 你的函数） ===== */\n");
    badd(o, bstr(g_fnbody));
    badd(o, "\nint main(int argc, char **argv) {\n");
    badd(o, "  p_set_args(argc, argv);\n");
    badd(o, "  p_console_utf8();\n");
    badd(o, "  p_stack_bottom = (char *)&argc;\n");
    badd(o, "  p_gc_on = " + g_gc_on + ";\n");
    badd(o, "  p_gc_root_tab = p_gc_roots;\n");
    badd(o, "  p_gc_root_n = " + g_gcroot_n + ";\n");
    i = 0;
    while (i < sl.len(g_aux)) {
        badd(o, "  " + ty_c(g_aux[i].ty) + " " + g_aux[i].name + ";\n");
        i = i + 1;
    }
    badd(o, bstr(g_main));
    badd(o, "  p_console_done();\n  return 0;\n}\n");
    return bstr(o);
}

# 字符串里有没有子串（pcc.c 里用的是 strstr）
def bool has_txt(str s, str sub){
    int64 n = ss.len(s);
    int64 m = ss.len(sub);
    if (m == 0 or m > n) { return false; }
    int64 i = 0;
    while (i + m <= n) {
        if (ss.sub(s, i, i + m) == sub) { return true; }
        i = i + 1;
    }
    return false;
}

# 程序里有没有 import 过 GUI 库（模块名以 gui 开头）。
# 有的话生成的 C 要带上系统窗口头文件，链接时还要多挂几个库
def bool has_gui_module(){
    Mod m = g_mods;
    while (m != NULL) {
        if (ss.len(m.name) >= 3 and ss.sub(m.name, 0, 3) == "gui") { return true; }
        m = m.next;
    }
    return false;
}

# 程序里有没有 import 过网络库（net / http / websocket）。
# 有的话生成 C 要带套接字头文件，Windows 上还要多挂 ws2_32
def bool has_net_module(){
    Mod m = g_mods;
    while (m != NULL) {
        if (ss.len(m.name) >= 3 and ss.sub(m.name, 0, 3) == "net") { return true; }
        if (ss.len(m.name) >= 4 and ss.sub(m.name, 0, 4) == "http") { return true; }
        if (ss.len(m.name) >= 3 and ss.sub(m.name, 0, 3) == "tls") { return true; }
        if (ss.len(m.name) >= 9 and ss.sub(m.name, 0, 9) == "websocket") { return true; }
        m = m.next;
    }
    return false;
}

# 程序里有没有 import 过 TLS（tls / httpc）。有的话要带 OpenSSL 的头，
# 链接时多挂 libssl、libcrypto
def bool has_tls_module(){
    Mod m = g_mods;
    while (m != NULL) {
        if (ss.len(m.name) >= 3 and ss.sub(m.name, 0, 3) == "tls") { return true; }
        if (ss.len(m.name) >= 5 and ss.sub(m.name, 0, 5) == "httpc") { return true; }
        m = m.next;
    }
    return false;
}

str P_RUNTIME = """/* ===== P 运行时（pcc 自动生成） ===== */
/* MinGW 默认走 msvcrt 的 printf，它不认 %llu / %Lg；强制用 mingw 自己的实现 */
#if defined(__MINGW32__) && !defined(__USE_MINGW_ANSI_STDIO)
#define __USE_MINGW_ANSI_STDIO 1
#endif
/* 网络库（stdlib/net.p）要用到套接字头文件。Windows 上 winsock2.h 必须先于
   windows.h，所以这一段放在 GUI 块之前 */
#ifdef P_HAS_NET
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#ifndef FD_SETSIZE
#define FD_SETSIZE 4096
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
typedef SOCKET p_sock;
typedef int p_socklen;
#define P_INV_SOCK INVALID_SOCKET
#else
/* -std=c11 会让 glibc 进入严格 ISO 模式，getaddrinfo / addrinfo 被藏起来，
   所以这里补上 POSIX 2008 的特性宏（必须在任何系统头文件之前） */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
typedef int p_sock;
typedef socklen_t p_socklen;
#define P_INV_SOCK (-1)
#endif
/* select 事件循环的暂存区：stdlib/net.p 的 poll / poll_at 读写它 */
static long long p_sel_fd[FD_SETSIZE];
static long long p_sel_n;
/* http.p 要在同一个函数里同时发明文和 TLS。程序 import 了 tls 就是用真实现，
   没 import 就是永远返回 -1 的桩，这样明文服务器不必链接 OpenSSL */
#ifdef P_HAS_TLS
#define P_TLS_SEND(ssl, data, len) p_tls_send_impl((SSL *)(ssl), (data), (len))
#define P_TLS_RECV(ssl, buf, len)  p_tls_recv_impl((SSL *)(ssl), (buf), (len))
#else
static long long p_tls_io_stub(long long s, const char *b, long long n) { (void)s; (void)b; (void)n; return -1; }
#define P_TLS_SEND(ssl, data, len) p_tls_io_stub((ssl), (data), (len))
#define P_TLS_RECV(ssl, buf, len)  p_tls_io_stub((ssl), (buf), (len))
#endif
#endif
/* GUI 库（stdlib/gui.p）要用到系统头文件。只在 import 了 gui 的程序里打开，
   否则普通程序会被迫依赖 X11 的开发包 */
#ifdef P_HAS_GUI
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include <X11/Xft/Xft.h>
#endif
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#include <setjmp.h>
/* 文件库里 remove / make_dir 用到的平台差异，集中在这儿 */
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <io.h>
#include <direct.h>
#define P_REMOVE(p) _unlink(p)
#define P_MKDIR(p)  _mkdir(p)
#else
#include <unistd.h>
#include <sys/stat.h>
#define P_REMOVE(p) unlink(p)
#define P_MKDIR(p)  mkdir((p), 0777)
#endif

/* TLS 客户端（stdlib/tls.p）跑在 OpenSSL 上。只在 import 了 tls / httpc 的
   程序里打开，其他程序不必装 libssl-dev */
#ifdef P_HAS_TLS
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/x509v3.h>
static SSL_CTX *p_tls_ctx;
static char p_tls_err[512];
static char p_tls_ca[512];
static int p_tls_verify = 1;
static int p_tls_loaded_ca;
/* 找得到就打勾：文件和目录都可能，load_verify_locations 自己会判断 */
static int p_tls_try_ca(SSL_CTX *ctx, const char *path) {
    if (!path || !path[0]) return 0;
    return SSL_CTX_load_verify_locations(ctx, path, NULL) == 1;
}
static SSL_CTX *p_tls_ctx_get(void) {
    /* OpenSSL 在 Windows 上不读系统证书库，msys2 的证书在 usr/ssl 下，
       所以除了环境变量还要挨个试几个常见位置 */
    static const char *cands[] = {
#ifdef _WIN32
        "C:\\\\msys64\\\\usr\\\\ssl\\\\certs\\\\ca-bundle.crt",
        "D:\\\\msys64\\\\usr\\\\ssl\\\\certs\\\\ca-bundle.crt",
        "C:\\\\Program Files\\\\Git\\\\usr\\\\ssl\\\\certs\\\\ca-bundle.crt",
        "C:\\\\Program Files\\\\Git\\\\mingw64\\\\etc\\\\ssl\\\\certs\\\\ca-bundle.crt",
#else
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/pki/tls/certs/ca-bundle.crt",
        "/etc/ssl/cert.pem",
        "/usr/local/etc/openssl/cert.pem",
#endif
        NULL
    };
    int i;
    if (p_tls_ctx) return p_tls_ctx;
    p_tls_ctx = SSL_CTX_new(TLS_client_method());
    if (!p_tls_ctx) {
        snprintf(p_tls_err, sizeof(p_tls_err), "SSL_CTX_new 失败");
        return NULL;
    }
    SSL_CTX_set_min_proto_version(p_tls_ctx, TLS1_2_VERSION);
    SSL_CTX_set_verify(p_tls_ctx, p_tls_verify ? SSL_VERIFY_PEER : SSL_VERIFY_NONE, NULL);
    /* 显式指定了 CA 就必须能用，用不了直接报错，不悄悄退回系统证书 */
    if (p_tls_ca[0]) {
        if (!p_tls_try_ca(p_tls_ctx, p_tls_ca)) {
            snprintf(p_tls_err, sizeof(p_tls_err), "CA 文件读不进来：%s", p_tls_ca);
            SSL_CTX_free(p_tls_ctx);
            p_tls_ctx = NULL;
            return NULL;
        }
        p_tls_loaded_ca = 1;
    }
    if (!p_tls_loaded_ca) p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, getenv("SSL_CERT_FILE"));
    if (!p_tls_loaded_ca) p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, getenv("CURL_CA_BUNDLE"));
    if (!p_tls_loaded_ca) SSL_CTX_set_default_verify_paths(p_tls_ctx);
    for (i = 0; !p_tls_loaded_ca && cands[i]; i++)
        p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, cands[i]);
    return p_tls_ctx;
}
/* ---- 服务端：造上下文、接一个连接 ----
   证书和私钥都是 PEM 文件路径；上下文可以长期复用，一个站点造一个就够了 */
static char p_tls_srv_err[512];
static SSL_CTX *p_tls_srv_new(const char *cert, const char *key) {
    SSL_CTX *c;
    p_tls_srv_err[0] = 0;
    if (!cert || !cert[0]) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "证书路径是空的");
        return NULL;
    }
    if (!key || !key[0]) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "私钥路径是空的");
        return NULL;
    }
    c = SSL_CTX_new(TLS_server_method());
    if (!c) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "SSL_CTX_new(TLS_server_method) 失败");
        return NULL;
    }
    SSL_CTX_set_min_proto_version(c, TLS1_2_VERSION);
    if (SSL_CTX_use_certificate_chain_file(c, cert) != 1) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "证书读不进来：%s", cert);
        SSL_CTX_free(c);
        return NULL;
    }
    if (SSL_CTX_use_PrivateKey_file(c, key, SSL_FILETYPE_PEM) != 1) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "私钥读不进来：%s", key);
        SSL_CTX_free(c);
        return NULL;
    }
    if (SSL_CTX_check_private_key(c) != 1) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "私钥和证书不配对");
        SSL_CTX_free(c);
        return NULL;
    }
    ERR_clear_error();
    return c;
}
static void p_tls_srv_free(SSL_CTX *c) {
    if (c) SSL_CTX_free(c);
}
/* 接一个已经 accept 出来的明文 socket，握手成功后返回 SSL* 会话 */
static SSL *p_tls_srv_accept(SSL_CTX *c, long long fd) {
    SSL *s;
    int r;
    p_tls_srv_err[0] = 0;
    if (!c) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "TLS 上下文是空的");
        return NULL;
    }
    s = SSL_new(c);
    if (!s) {
        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "SSL_new 失败");
        return NULL;
    }
    SSL_set_fd(s, (int)fd);
    r = SSL_accept(s);
    if (r != 1) {
        unsigned long e = ERR_get_error();
        if (e) {
            ERR_error_string_n(e, p_tls_srv_err, sizeof(p_tls_srv_err));
        } else {
            snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), "握手中断（SSL_error=%d）",
                     SSL_get_error(s, r));
        }
        SSL_free(s);
        return NULL;
    }
    ERR_clear_error();
    return s;
}
/* http.p 里的收发口：明文和 TLS 走同一个 P 函数，靠这两个转 */
static long long p_tls_send_impl(SSL *s, const char *data, long long n) {
    const char *p;
    size_t total, sent = 0;
    if (!s || n <= 0) return 0;
    p = data ? data : "";
    total = (size_t)n;
    while (sent < total) {
        int k = SSL_write(s, p + sent, (int)(total - sent));
        if (k <= 0) return (sent > 0) ? (long long)sent : -1;
        sent += (size_t)k;
    }
    return (long long)sent;
}
static long long p_tls_recv_impl(SSL *s, char *buf, long long n) {
    int k;
    if (!s || n <= 0) return 0;
    k = SSL_read(s, buf, (int)n);
    if (k <= 0) return 0;
    return (long long)k;
}
#endif
/* 控制台编码：Windows 默认是 GBK(936)，源码里的 UTF-8 字节会被按 GBK 解释成乱码。
 * 这里进来切 65001、退出还原，把影响限制在本进程运行期间。 */
#ifdef _WIN32
static UINT p_cp_out_old, p_cp_in_old;
static void p_console_utf8(void) {
    p_cp_out_old = GetConsoleOutputCP();
    p_cp_in_old  = GetConsoleCP();
    SetConsoleOutputCP(65001); /* CP_UTF8 */
    SetConsoleCP(65001);
}
static void p_console_done(void) {
    fflush(stdout);
    if (p_cp_out_old) SetConsoleOutputCP(p_cp_out_old);
    if (p_cp_in_old)  SetConsoleCP(p_cp_in_old);
}
#else
#define p_console_utf8() ((void)0)
#define p_console_done() ((void)0)
#endif

typedef struct P_ClassInfo { const char *name; const struct P_ClassInfo *parent; } P_ClassInfo;
/* 子类构造函数继承：先在这里写自己的大小，再去调父类的构造函数 */
static size_t p_alloc_hint;

/* ---- 异常：每层 try 压一个 P_TryFrame，throw 就是 longjmp 回去 ---- */
typedef struct P_TryFrame {
    jmp_buf buf;
    struct P_TryFrame *prev;
    void *exc;
} P_TryFrame;
static P_TryFrame *p_try_top;
static void p_throw_msg(const char *msg);
static void p_uncaught(void *e);

/* 对象头上第一个字段就是类型卡，所以 void* 反过来就能当 P_ClassInfo** 用 */
static int p_is_a(void *o, const P_ClassInfo *t) {
    P_ClassInfo *c;
    if (!o) return 0;
    c = *(P_ClassInfo **)o;
    for (; c; c = (P_ClassInfo *)c->parent) if (c == t) return 1;
    return 0;
}
static void p_throw(void *e) {
    if (!p_try_top) p_uncaught(e);
    p_try_top->exc = e;
    longjmp(p_try_top->buf, 1);
}

/* ---- 值：list 的元素 ----
   一个 list 只能装同一种类型，所以每个元素自带一个小标签：
   0 数字  1 字符串  2 列表  3 对象  4 NULL */
typedef struct { int tag; union { double d; const char *s; void *o; } u; } PVal;
typedef struct { PVal *it; long long len, cap; } PList;
static char *p_class_name(void *o);
static int p_streq(const char *a, const char *b);
static char *p_dup(const char *s);
static void *p_mem_l(size_t n);
static void *p_mem_d(size_t n);
typedef struct { PVal key, val; int state; } PDSlot;   /* 0 空 1 用 2 墓碑 */
typedef struct { PDSlot *s; long long cap, len, tomb; PVal *ord; long long olen, ocap; } PDict;

/* ---------------- GC：标记-清除（保守扫描栈和寄存器） ----------------
   堆上只有三类东西：str / list / class 实例。每块前面带一个头，回收时
   先把"栈、寄存器、全局变量、以及活对象里的字段"都扫一遍，扫到谁就标记
   谁，最后把没标记的整块扔掉。字符串块里不可能有指针，列表只存 double，
   所以只有 class 实例需要继续往下扫。 */
#define P_GC_STR  0
#define P_GC_LIST 1
#define P_GC_OBJ  2
#define P_GC_DICT 3

typedef struct P_GCBlock {
    struct P_GCBlock *next;
    size_t size;      /* 用户数据字节数 */
    unsigned kind;
    unsigned mark;
} P_GCBlock;

static P_GCBlock *p_gc_all;      /* 所有块（后进先出链表，只是个登记簿） */
static size_t p_gc_since;        /* 距上次回收分配了多少 */
static size_t p_gc_live;         /* 现在堆上活着多少字节 */
static size_t p_gc_peak;
static size_t p_gc_threshold = (size_t)32 << 20;
static int p_gc_on;              /* 编译期决定：pcc 不带 --no-gc 就是 1 */
static long long p_gc_runs;
static char *p_stack_bottom;     /* main 里记下的栈底 */
static void ***p_gc_root_tab;    /* 全局变量里"可能是指针"的那些的地址表 */
static size_t p_gc_root_n;

/* 每次回收时把块按地址排好序，找"这个地址落在哪个块里"用二分 */
static P_GCBlock **p_gc_sorted;
static size_t p_gc_sorted_cap, p_gc_nblocks;

static void p_gc_collect(void);

static int p_gc_cmp(const void *a, const void *b) {
    const P_GCBlock *x = *(P_GCBlock *const *)a;
    const P_GCBlock *y = *(P_GCBlock *const *)b;
    return (x < y) ? -1 : (x > y);
}

/* 地址落在哪个块里？（允许指向块内部，宁可多留不可错杀） */
static P_GCBlock *p_gc_find(void *p) {
    char *c = (char *)p;
    size_t lo = 0, hi = p_gc_nblocks;
    P_GCBlock *best = NULL;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        char *s = (char *)(p_gc_sorted[mid] + 1);
        if (s <= c) { best = p_gc_sorted[mid]; lo = mid + 1; }
        else hi = mid;
    }
    if (best && c < (char *)(best + 1) + best->size) return best;
    return NULL;
}

static P_GCBlock **p_gc_work;
static size_t p_gc_work_n, p_gc_work_cap;

static void p_gc_push(P_GCBlock *b) {
    if (!b || b->mark) return;
    b->mark = 1;
    if (p_gc_work_n == p_gc_work_cap) {
        p_gc_work_cap = p_gc_work_cap ? p_gc_work_cap * 2 : 256;
        p_gc_work = (P_GCBlock **)realloc(p_gc_work, p_gc_work_cap * sizeof(P_GCBlock *));
        if (!p_gc_work) { fprintf(stderr, "P runtime: GC 工作栈没内存了\\n"); exit(70); }
    }
    p_gc_work[p_gc_work_n++] = b;
}

static void p_gc_mark_range(void **lo, void **hi) {
    void **p;
    for (p = lo; p < hi; p++) {
        P_GCBlock *b = p_gc_find(*p);
        if (b) p_gc_push(b);
    }
}

static void p_gc_drain(void) {
    while (p_gc_work_n) {
        P_GCBlock *b = p_gc_work[--p_gc_work_n];
        size_t i, n;
        void **w;
        if (b->kind == P_GC_LIST) {
            /* 元素可能是字符串 / 对象 / 嵌套 list，都要跟着往下标 */
            PList *gl = (PList *)(b + 1);
            long long gk;
            for (gk = 0; gk < gl->len; gk++) {
                PVal gv = gl->it[gk];
                P_GCBlock *gt;
                if (gv.tag == 0 || gv.tag == 4 || !gv.u.o) continue;
                gt = p_gc_find(gv.u.o);
                if (gt) p_gc_push(gt);
            }
            continue;
        }
        if (b->kind == P_GC_DICT) {
            PDict *gd = (PDict *)(b + 1);
            long long gi;
            for (gi = 0; gi < gd->cap; gi++) {
                P_GCBlock *gt;
                if (gd->s[gi].state != 1) continue;
                if (!(gd->s[gi].key.tag == 0 || gd->s[gi].key.tag == 4 || gd->s[gi].key.tag == 5) && gd->s[gi].key.u.o) {
                    gt = p_gc_find(gd->s[gi].key.u.o);
                    if (gt) p_gc_push(gt);
                }
                if (!(gd->s[gi].val.tag == 0 || gd->s[gi].val.tag == 4 || gd->s[gi].val.tag == 5) && gd->s[gi].val.u.o) {
                    gt = p_gc_find(gd->s[gi].val.u.o);
                    if (gt) p_gc_push(gt);
                }
            }
            continue;
        }
        if (b->kind != P_GC_OBJ) continue;   /* 字符串没指针 */
        w = (void **)(b + 1);
        n = b->size / sizeof(void *);
        for (i = 0; i < n; i++) {
            P_GCBlock *t = p_gc_find(w[i]);
            if (t) p_gc_push(t);
        }
    }
}

static void p_gc_collect(void) {
    jmp_buf regs;
    P_GCBlock *b, **pp;
    size_t i;
    char *sp, *lo, *hi, *rb;

    if (!p_gc_on) return;
    setjmp(regs);   /* 把寄存器里的活指针也抖到 jmp_buf 里 */

    /* 1. 建地址索引，顺手把标记清掉 */
    p_gc_nblocks = 0;
    for (b = p_gc_all; b; b = b->next) {
        if (p_gc_nblocks == p_gc_sorted_cap) {
            p_gc_sorted_cap = p_gc_sorted_cap ? p_gc_sorted_cap * 2 : 1024;
            p_gc_sorted = (P_GCBlock **)realloc(p_gc_sorted, p_gc_sorted_cap * sizeof(P_GCBlock *));
            if (!p_gc_sorted) { fprintf(stderr, "P runtime: GC 索引没内存了\\n"); exit(70); }
        }
        p_gc_sorted[p_gc_nblocks++] = b;
        b->mark = 0;
    }
    if (p_gc_nblocks > 1) qsort(p_gc_sorted, p_gc_nblocks, sizeof(P_GCBlock *), p_gc_cmp);

    /* 2. 根：寄存器 + 栈 + 全局变量 */
    rb = (char *)&regs;
    p_gc_mark_range((void **)rb, (void **)(rb + sizeof regs));
    sp = rb + sizeof regs;
    lo = sp;
    hi = p_stack_bottom ? p_stack_bottom : sp;
    if (lo > hi) { char *t = lo; lo = hi; hi = t; }
    p_gc_mark_range((void **)(((size_t)lo + sizeof(void *) - 1) & ~(sizeof(void *) - 1)), (void **)hi);
    for (i = 0; i < p_gc_root_n; i++) {
        void **r = p_gc_root_tab[i];
        if (r && *r) p_gc_mark_range(r, r + 1);
    }
    p_gc_drain();

    /* 3. 清扫：没标记的整块扔掉 */
    pp = &p_gc_all;
    while (*pp) {
        b = *pp;
        if (b->mark) {
            pp = &b->next;
        } else {
            *pp = b->next;
            if (b->kind == P_GC_LIST) free(((PList *)(b + 1))->it);
            if (b->kind == P_GC_DICT) { free(((PDict *)(b + 1))->s); free(((PDict *)(b + 1))->ord); }
            p_gc_live -= b->size;
            free(b);
        }
    }
    p_gc_since = 0;
    p_gc_runs++;
}

/* 唯一的分配入口。kind 决定回收时要不要继续往下扫里面的字段。 */
static void *p_gc_alloc(size_t n, unsigned kind) {
    P_GCBlock *b;
    if (p_gc_on && p_gc_since >= p_gc_threshold) p_gc_collect();
    if (n == 0) n = 1;
    b = (P_GCBlock *)malloc(sizeof(P_GCBlock) + n);
    if (!b) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    b->size = n;
    b->kind = kind;
    b->mark = 0;
    b->next = p_gc_all;
    p_gc_all = b;
    p_gc_since += sizeof(P_GCBlock) + n;
    p_gc_live += n;
    if (p_gc_live > p_gc_peak) p_gc_peak = p_gc_live;
    memset(b + 1, 0, n);
    return (void *)(b + 1);
}

static void *p_mem(size_t n) { return p_gc_alloc(n, P_GC_OBJ); }      /* 默认按"里面有指针"处理 */
static void *p_mem_s(size_t n) { return p_gc_alloc(n, P_GC_STR); }
static void *p_mem_l(size_t n) { return p_gc_alloc(n, P_GC_LIST); }
static void *p_mem_d(size_t n) { return p_gc_alloc(n, P_GC_DICT); }

/* --no-gc 时的手动释放；GC 开着就 panic（抛异常，不是 exit） */
static void p_gc_free(void *p, unsigned kind, const char *who) {
    P_GCBlock **pp, *b;
    char msg[160];
    if (!p) return;
    if (p_gc_on) {
        snprintf(msg, sizeof msg, "GC 开着的时候不能调用 free_%s()（要用 pcc --no-gc 编译）", who);
        p_throw_msg(msg);
        return;
    }
    for (pp = &p_gc_all; *pp; pp = &(*pp)->next) {
        b = *pp;
        if ((void *)(b + 1) == p) {
            if (b->kind != kind) {
                snprintf(msg, sizeof msg, "free_%s() 拿到的东西类型不对（它不是 %s）", who, who);
                p_throw_msg(msg);
                return;
            }
            if (b->kind == P_GC_LIST) free(((PList *)(b + 1))->it);
            if (b->kind == P_GC_DICT) { free(((PDict *)(b + 1))->s); free(((PDict *)(b + 1))->ord); }
            *pp = b->next;
            p_gc_live -= b->size;
            free(b);
            return;
        }
    }
    /* 不在堆登记簿里（比如 "abc" 这种静态字面量）：什么都不做 */
}

static void p_gc_set_threshold(size_t n) { p_gc_threshold = n ? n : 1; }
static int p_gc_is_on(void) { return p_gc_on ? 1 : 0; }
static long long p_gc_run_count(void) { return p_gc_runs; }
static size_t p_gc_live_bytes(void) { return p_gc_live; }
static size_t p_gc_peak_bytes(void) { return p_gc_peak; }
static char *p_dup(const char *s) {
    size_t n = strlen(s) + 1; char *r = (char *)p_mem_s(n); memcpy(r, s, n); return r;
}
static char *p_cat(const char *a, const char *b) {
    size_t la, lb;
    if (!a) a = ""; /* NULL 当作空串：input 读到 EOF 时不会炸 */
    if (!b) b = "";
    la = strlen(a); lb = strlen(b);
    char *r = (char *)p_mem_s(la + lb + 1);
    memcpy(r, a, la); memcpy(r + la, b, lb + 1);
    return r;
}
/* 对象头上第一格就是类型卡，所以随便什么实例都能问出类名 */
static char *p_class_name(void *o) {
    P_ClassInfo *c = o ? *(P_ClassInfo **)o : NULL;
    return p_dup(c && c->name ? c->name : "?");
}
static char *p_i2s(long long v) { char b[32]; snprintf(b, sizeof b, "%lld", v); return p_dup(b); }
static char *p_f2s(double v) { char b[40]; snprintf(b, sizeof b, "%g", v); return p_dup(b); }
static char *p_b2s(int v) { return p_dup(v ? "true" : "false"); }
static char *p_u2s(unsigned long long v) { char b[32]; snprintf(b, sizeof b, "%llu", v); return p_dup(b); }
static char *p_ld2s(long double v) { char b[64]; snprintf(b, sizeof b, "%Lg", v); return p_dup(b); }

/* ---- 真假：空即假 ---- */
static int p_istrue_s(const char *s) { return s && *s; }
static int p_istrue_l(PList *l) { return l && l->len > 0; }

/* ---- 内建模块 sys：宿主原语（标准库 stdio.p / stdlist.p 都建在它上面） ---- */
static void p_sys_put(const char *s) { fputs(s ? s : "NULL", stdout); }
static void p_sys_put_int(long long v) { printf("%lld", v); }
static void p_sys_put_float(double v) { printf("%g", v); }
static void p_sys_put_bool(int v) { fputs(v ? "true" : "false", stdout); }
static void p_sys_flush(void) { fflush(stdout); }
static char *p_sys_getline(void) {
    size_t cap = 64, len = 0; char *buf; int c; char *r;
    buf = (char *)malloc(cap); if (!buf) exit(70);
    while ((c = fgetc(stdin)) != EOF && c != '\\n') {
        if (len + 2 > cap) { cap *= 2; buf = (char *)realloc(buf, cap); if (!buf) exit(70); }
        buf[len++] = (char)c;
    }
    if (c == EOF && len == 0) { free(buf); return NULL; }
    buf[len] = 0;
    r = p_dup(buf); free(buf); return r;
}
static int p_args_c;
static char **p_args_v;
static void p_set_args(int c, char **v) { p_args_c = c; p_args_v = v; }
static long long p_args_count(void) { return (long long)p_args_c; }
static char *p_args_at(long long i) {
    if (i < 0 || i >= (long long)p_args_c) return p_dup("");
    return p_dup(p_args_v[i] ? p_args_v[i] : "");
}
static long long p_sys_len(PList *l) { return l ? l->len : 0; }
static void p_sys_cut(PList *l, long long n) {
    if (!l) return;
    if (n < 0) n = 0;
    if (n < l->len) l->len = n;
}

/* ---- 列表 ---- */
static PVal p_vnum(double v) { PVal x; x.tag = 0; x.u.d = v; return x; }
static PVal p_vstr(const char *s) { PVal x; x.tag = 1; x.u.s = s; return x; }
static PVal p_vlist(PList *l) { PVal x; x.tag = 2; x.u.o = (void *)l; return x; }
static PVal p_vobj(void *o) { PVal x; x.tag = 3; x.u.o = o; return x; }
static PVal p_vnull(void) { PVal x; x.tag = 4; x.u.o = NULL; return x; }
static PVal p_vbool(int b) { PVal x; x.tag = 5; x.u.d = b ? 1 : 0; return x; }
static PVal p_vdict(PDict *d) { PVal x; x.tag = 6; x.u.o = (void *)d; return x; }
static PVal p_i(long long v) { return p_vnum((double)v); }
static PVal p_f(double v) { return p_vnum(v); }
static const char *p_tag_name(int t) {
    switch (t) {
    case 0: return "数字";
    case 1: return "字符串";
    case 2: return "列表";
    case 3: return "对象";
    case 5: return "布尔";
    case 6: return "字典";
    default: return "NULL";
    }
}
/* 一个 list 只能装同一种类型；NULL 例外，进哪个 list 都行 */
static void p_lcheck(PList *l, PVal v) {
    char msg[200];
    if (!l || l->len == 0) return;
    if (l->it[0].tag == v.tag) return;
    if (l->it[0].tag == 4 || v.tag == 4) return;
    if (l->it[0].tag >= 5 && v.tag >= 5) return;   /* 布尔混数字，按数值算同一类 */
    snprintf(msg, sizeof msg, "list 里的元素必须是同一种类型：这个 list 装的是%s，现在要塞进去一个%s",
             p_tag_name(l->it[0].tag), p_tag_name(v.tag));
    p_throw_msg(msg);
}
static PList *p_lnew(void) {
    PList *l = (PList *)p_mem_l(sizeof(PList));
    l->cap = 4; l->len = 0;
    l->it = (PVal *)malloc(sizeof(PVal) * (size_t)l->cap); /* 要被 realloc，不能带头 */
    if (!l->it) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    return l;
}
static PList *p_lpush(PList *l, PVal n);
static PList *p_lcat(PList *a, PList *b) {
    PList *r = p_lnew();
    long long i;
    if (a) for (i = 0; i < a->len; i++) p_lpush(r, a->it[i]);
    if (b) for (i = 0; i < b->len; i++) p_lpush(r, b->it[i]);
    return r;
}
/* 不做同类检查：给 dict 的 keys/values 这种天生混类型的地方用 */
static PList *p_lpush_raw(PList *l, PVal n) {
    if (!l) return l;
    if (l->len + 1 > l->cap) {
        l->cap *= 2;
        l->it = (PVal *)realloc(l->it, sizeof(PVal) * (size_t)l->cap);
        if (!l->it) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    }
    l->it[l->len++] = n;
    return l;
}
static PList *p_lpush(PList *l, PVal n) {
    if (!l) return l;
    p_lcheck(l, n);
    return p_lpush_raw(l, n);
}
static PList *p_linsert(PList *l, PVal n, long long idx) {
    long long i;
    if (!l) return l;
    if (idx < 0) idx = 0;
    if (idx > l->len) idx = l->len;
    p_lpush(l, n);
    for (i = l->len - 1; i > idx; i--) l->it[i] = l->it[i - 1];
    l->it[idx] = n;
    return l;
}
static PVal p_lget(PList *l, long long idx) {
    PVal z = p_vnull();
    if (!l) return z;
    if (idx < 0) idx += l->len;
    if (idx < 0 || idx >= l->len) {
        { char b[128]; snprintf(b, sizeof b, "列表下标 %lld 越界（长度 %lld）", idx, l->len);
          p_throw_msg(b); }
        return z;
    }
    return l->it[idx];
}
static double p_lgetf(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.d; }
static long long p_lgeti(PList *l, long long idx) { PVal v = p_lget(l, idx); return (long long)v.u.d; }
static int p_lgetb(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.d != 0; }
static const char *p_lgets(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.s; }
static PList *p_lgetl(PList *l, long long idx) { PVal v = p_lget(l, idx); return (PList *)v.u.o; }
static void *p_lgeto(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.o; }
static PList *p_lset(PList *l, long long idx, PVal n) {
    if (!l) return l;
    if (idx < 0) idx += l->len;
    if (idx < 0 || idx > l->len) {
        { char b[128]; snprintf(b, sizeof b, "列表下标 %lld 越界（长度 %lld）", idx, l->len);
          p_throw_msg(b); }
        return l;
    }
    if (idx == l->len) return p_lpush(l, n);
    p_lcheck(l, n);
    l->it[idx] = n;
    return l;
}
static long long p_llen(PList *l) { return l ? l->len : 0; }
static int p_veq(PVal a, PVal b) {
    if (a.tag == 4 || b.tag == 4) return a.tag == b.tag;
    if (a.tag != b.tag) return 0;
    if (a.tag == 1) return p_streq(a.u.s, b.u.s);
    if (a.tag == 0 || a.tag == 5) return a.u.d == b.u.d;
    return a.u.o == b.u.o;
}
static int p_lremove(PList *l, PVal v, long long start) {
    long long i;
    if (!l) return 0;
    if (start < 0) start = 0;
    for (i = start; i < l->len; i++) {
        if (p_veq(l->it[i], v)) {
            long long k;
            for (k = i; k < l->len - 1; k++) l->it[k] = l->it[k + 1];
            l->len--;
            return 1;
        }
    }
    return 0;
}
static int p_vlt(PVal a, PVal b) {
    if (a.tag == 1) return strcmp(a.u.s ? a.u.s : "", b.u.s ? b.u.s : "") < 0;
    if (a.tag == 0 || a.tag == 5) return a.u.d < b.u.d;
    return a.u.o < b.u.o;
}
static void p_lsort(PList *l, const char *order) {
    int up = !(order && !strcmp(order, "down"));
    long long i;
    if (!l) return;
    for (i = 1; i < l->len; i++) {
        PVal key = l->it[i];
        long long j = i - 1;
        while (j >= 0 && (up ? p_vlt(key, l->it[j]) : p_vlt(l->it[j], key))) {
            l->it[j + 1] = l->it[j];
            j--;
        }
        l->it[j + 1] = key;
    }
}
/* 列表 -> 文本：数字 %g、字符串带引号、嵌套递归、NULL 照写 */
static void p_sb_add(char **b, size_t *n, size_t *c, const char *t) {
    size_t m = strlen(t);
    if (*n + m + 1 > *c) {
        while (*n + m + 1 > *c) *c = *c ? *c * 2 : 64;
        *b = (char *)realloc(*b, *c);
        if (!*b) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    }
    memcpy(*b + *n, t, m + 1);
    *n += m;
}
static void p_val_str(PVal v, char **b, size_t *n, size_t *c);
static void p_dict_str(PDict *d, char **b, size_t *n, size_t *c);
static void p_list_str(PList *l, char **b, size_t *n, size_t *c) {
    long long i;
    p_sb_add(b, n, c, "[");
    if (l) for (i = 0; i < l->len; i++) {
        if (i) p_sb_add(b, n, c, ", ");
        p_val_str(l->it[i], b, n, c);
    }
    p_sb_add(b, n, c, "]");
}
static void p_val_str(PVal v, char **b, size_t *n, size_t *c) {
    char tmp[64];
    switch (v.tag) {
    case 0:
        snprintf(tmp, sizeof tmp, "%g", v.u.d);
        p_sb_add(b, n, c, tmp);
        break;
    case 1: {
        const char *s = v.u.s ? v.u.s : "";
        p_sb_add(b, n, c, "\\"");
        for (; *s; s++) {
            char one[8];
            if (*s == '\\\\' || *s == '"') { one[0] = '\\\\'; one[1] = *s; one[2] = 0; }
            else if (*s == '\\n') { one[0] = '\\\\'; one[1] = 'n'; one[2] = 0; }
            else if (*s == '\\t') { one[0] = '\\\\'; one[1] = 't'; one[2] = 0; }
            else { one[0] = *s; one[1] = 0; }
            p_sb_add(b, n, c, one);
        }
        p_sb_add(b, n, c, "\\"");
        break;
    }
    case 5: p_sb_add(b, n, c, v.u.d != 0 ? "true" : "false"); break;
    case 2: p_list_str((PList *)v.u.o, b, n, c); break;
    case 6: p_dict_str((PDict *)v.u.o, b, n, c); break;
    case 3: p_sb_add(b, n, c, p_class_name(v.u.o)); break;
    default: p_sb_add(b, n, c, "NULL"); break;
    }
}
static char *p_lstr(PList *l) {
    char *b = NULL; size_t n = 0, c = 0;
    p_list_str(l, &b, &n, &c);
    if (!b) b = p_dup("[]");
    return b;
}

/* ---- 字典 ---- */
/* 键：str 或数字（bool 按数字存）；值：任意 PVal。
   开放寻址哈希表，装到 3/4 就翻倍。 */
static unsigned long long p_khash(PVal k) {
    unsigned long long h = 1469598103934665603ULL;
    if (k.tag == 1) {
        const unsigned char *s = (const unsigned char *)(k.u.s ? k.u.s : "");
        while (*s) { h ^= (unsigned long long)*s++; h *= 1099511628211ULL; }
    } else {
        unsigned long long b;
        memcpy(&b, &k.u.d, 8);
        h ^= b;
        h *= 1099511628211ULL;
    }
    h ^= h >> 33;
    h *= 0xff51afd7ed558ccdULL;
    h ^= h >> 33;
    return h;
}

static PVal p_dkey(PVal k) {
    if (k.tag == 5) return p_vnum(k.u.d);
    if (k.tag != 0 && k.tag != 1) {
        char b[220];
        char *t = NULL; size_t n = 0, c = 0;
        p_val_str(k, &t, &n, &c);
        snprintf(b, sizeof b, "字典的键只能是 str 或数字，这里是%s（%s）", p_tag_name(k.tag), t ? t : "");
        free(t);
        p_throw_msg(b);
    }
    return k;
}

/* 插入顺序单独记一份，跟 Python 一样：keys() / 打印都按插入顺序来 */
static void p_ord_add(PDict *d, PVal k) {
    if (d->olen + 1 > d->ocap) {
        d->ocap = d->ocap ? d->ocap * 2 : 8;
        d->ord = (PVal *)realloc(d->ord, sizeof(PVal) * (size_t)d->ocap);
        if (!d->ord) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    }
    d->ord[d->olen++] = k;
}

static void p_ord_del(PDict *d, PVal k) {
    long long i, j;
    for (i = 0; i < d->olen; i++) {
        if (p_veq(d->ord[i], k)) {
            for (j = i; j < d->olen - 1; j++) d->ord[j] = d->ord[j + 1];
            d->olen--;
            return;
        }
    }
}

static PDict *p_dnew(void) {
    PDict *d = (PDict *)p_mem_d(sizeof(PDict));
    d->cap = 8; d->len = 0; d->tomb = 0;
    d->olen = 0; d->ocap = 0; d->ord = NULL;
    d->s = (PDSlot *)malloc(sizeof(PDSlot) * (size_t)d->cap);
    if (!d->s) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    memset(d->s, 0, sizeof(PDSlot) * (size_t)d->cap);
    return d;
}

static long long p_dslot(PDict *d, PVal k) {
    unsigned long long mask, i;
    long long probes;
    if (!d || d->cap <= 0) return -1;
    mask = (unsigned long long)d->cap - 1;
    i = p_khash(k) & mask;
    for (probes = 0; probes < d->cap; probes++) {
        PDSlot *sl = &d->s[i];
        if (sl->state == 0) return -1;
        if (sl->state == 1 && p_veq(sl->key, k)) return (long long)i;
        i = (i + 1) & mask;
    }
    return -1;
}

static PDict *p_dset(PDict *d, PVal k, PVal v);

static void p_dgrow(PDict *d) {
    long long oc = d->cap, i;
    PDSlot *os = d->s;
    d->cap = oc * 2;
    d->s = (PDSlot *)malloc(sizeof(PDSlot) * (size_t)d->cap);
    if (!d->s) { fprintf(stderr, "P runtime: out of memory\\n"); exit(70); }
    memset(d->s, 0, sizeof(PDSlot) * (size_t)d->cap);
    d->len = 0; d->tomb = 0;
    for (i = 0; i < oc; i++)
        if (os[i].state == 1) p_dset(d, os[i].key, os[i].val);
    free(os);
}

static PDict *p_dset(PDict *d, PVal k, PVal v) {
    unsigned long long mask, i;
    long long probes, first_tomb = -1;
    if (!d) { p_throw_msg("这个 dict 还是 NULL（没 new 过）"); return d; }
    k = p_dkey(k);
    if ((d->len + d->tomb + 1) * 4 >= d->cap * 3) p_dgrow(d);
    mask = (unsigned long long)d->cap - 1;
    i = p_khash(k) & mask;
    for (probes = 0; probes < d->cap; probes++) {
        PDSlot *sl = &d->s[i];
        if (sl->state == 1 && p_veq(sl->key, k)) { sl->val = v; return d; }
        if (sl->state == 2 && first_tomb < 0) first_tomb = (long long)i;
        if (sl->state == 0) {
            long long at = (first_tomb >= 0) ? first_tomb : (long long)i;
            d->s[at].key = k; d->s[at].val = v; d->s[at].state = 1;
            if (first_tomb >= 0) d->tomb--;
            d->len++;
            p_ord_add(d, k);
            return d;
        }
        i = (i + 1) & mask;
    }
    if (first_tomb >= 0) {
        d->s[first_tomb].key = k; d->s[first_tomb].val = v; d->s[first_tomb].state = 1;
        d->tomb--; d->len++;
        p_ord_add(d, k);
    }
    return d;
}

static PVal p_dget(PDict *d, PVal k) {
    long long at;
    if (!d) p_throw_msg("这个 dict 还是 NULL（没 new 过）");
    k = p_dkey(k);
    at = p_dslot(d, k);
    if (at < 0) {
        char msg[240];
        char *t = NULL; size_t n = 0, c = 0;
        p_val_str(k, &t, &n, &c);
        snprintf(msg, sizeof msg, "字典里没有这个键：%s", t ? t : "");
        free(t);
        p_throw_msg(msg);
        return p_vnull();
    }
    return d->s[at].val;
}

static int p_dhas(PDict *d, PVal k) {
    if (!d) return 0;
    return p_dslot(d, p_dkey(k)) >= 0;
}

static PVal p_dgetdef(PDict *d, PVal k, PVal def) {
    long long at;
    if (!d) return def;
    at = p_dslot(d, p_dkey(k));
    return at < 0 ? def : d->s[at].val;
}

static long long p_dlen(PDict *d) { return d ? d->len : 0; }

static const char *p_dgets(PDict *d, PVal k) { return p_dget(d, k).u.s; }
static long long p_dgeti(PDict *d, PVal k) { return (long long)p_dget(d, k).u.d; }
static double p_dgetn(PDict *d, PVal k) { return p_dget(d, k).u.d; }
static int p_dgetb(PDict *d, PVal k) { return p_dget(d, k).u.d != 0; }
static PList *p_dgetl(PDict *d, PVal k) { return (PList *)p_dget(d, k).u.o; }
static PDict *p_dgetd(PDict *d, PVal k) { return (PDict *)p_dget(d, k).u.o; }
static void *p_dgeto(PDict *d, PVal k) { return p_dget(d, k).u.o; }

static int p_dremove(PDict *d, PVal k) {
    long long at;
    if (!d) return 0;
    at = p_dslot(d, p_dkey(k));
    if (at < 0) return 0;
    k = p_dkey(k);
    d->s[at].state = 2;
    d->s[at].key = p_vnull();
    d->s[at].val = p_vnull();
    d->len--;
    d->tomb++;
    p_ord_del(d, k);
    return 1;
}

static PList *p_dkeys(PDict *d) {
    PList *r = p_lnew();
    long long i;
    if (!d) return r;
    for (i = 0; i < d->olen; i++) p_lpush_raw(r, d->ord[i]);
    return r;
}

static PList *p_dvals(PDict *d) {
    PList *r = p_lnew();
    long long i;
    if (!d) return r;
    for (i = 0; i < d->olen; i++) {
        long long at = p_dslot(d, d->ord[i]);
        if (at >= 0) p_lpush_raw(r, d->s[at].val);
    }
    return r;
}

static int p_dclear(PDict *d) {
    long long i;
    if (!d) return 0;
    for (i = 0; i < d->cap; i++) {
        d->s[i].state = 0;
        d->s[i].key = p_vnull();
        d->s[i].val = p_vnull();
    }
    d->len = 0; d->tomb = 0; d->olen = 0;
    return 1;
}

static int p_istrue_d(PDict *d) { return d && d->len > 0; }

static void p_dict_str(PDict *d, char **b, size_t *n, size_t *c) {
    long long i;
    p_sb_add(b, n, c, "{");
    if (d) for (i = 0; i < d->olen; i++) {
        long long at = p_dslot(d, d->ord[i]);
        if (at < 0) continue;
        if (i) p_sb_add(b, n, c, ", ");
        p_val_str(d->ord[i], b, n, c);
        p_sb_add(b, n, c, ": ");
        p_val_str(d->s[at].val, b, n, c);
    }
    p_sb_add(b, n, c, "}");
}

static char *p_dstr(PDict *d) {
    char *b = NULL; size_t n = 0, c = 0;
    p_dict_str(d, &b, &n, &c);
    if (!b) b = p_dup("{}");
    return b;
}
/* ---- 运算 ---- */
static void p_zdiv(const char *who) {
    char b[64];
    snprintf(b, sizeof b, "除数为 0（运算符 %s）", who);
    p_throw_msg(b);
}
static long long p_idiv(long long a, long long b) {
    long long q;
    if (b == 0) p_zdiv("//");
    q = a / b;
    if (a % b != 0 && ((a < 0) != (b < 0))) q--;
    return q;
}
static long long p_imod(long long a, long long b) { if (b == 0) p_zdiv("%"); return a % b; }
static double p_fdiv(double a, double b) { if (b == 0) p_zdiv("/"); return a / b; }
static double p_fmod2(double a, double b) { if (b == 0) p_zdiv("%"); return fmod(a, b); }
static long long p_fldiv(double a, double b) { if (b == 0) p_zdiv("//"); return (long long)floor(a / b); }
static unsigned long long p_udiv(unsigned long long a, unsigned long long b) {
    if (b == 0) p_zdiv("//");
    return a / b;
}
static unsigned long long p_umod(unsigned long long a, unsigned long long b) { if (b == 0) p_zdiv("%"); return a % b; }
static long double p_fdivl(long double a, long double b) { if (b == 0) p_zdiv("/"); return a / b; }
static long double p_fmodl(long double a, long double b) { if (b == 0) p_zdiv("%"); return fmodl(a, b); }
static long double p_powl(long double a, long double b) { return powl(a, b); }
static long long p_fldivl(long double a, long double b) { if (b == 0) p_zdiv("//"); return (long long)floorl(a / b); }

/* 比较 */
static int p_streq(const char *a, const char *b) {
    if (!a || !b) return a == b;
    return strcmp(a, b) == 0;
}
static int p_scmp(const char *a, const char *b) { return strcmp(a ? a : "", b ? b : ""); }
""";

# ============================================================================
#  5. 驱动：调 cc、跑程序、把退出码带回来
# ============================================================================

def bool on_windows(){
    RunC("#ifdef _WIN32\n    return 1;\n#else\n    return 0;\n#endif", : : : );
}

def int64 uniq_id(){
    RunC("static long long n = 0;\n    n++;\n    return (long long)((long long)time(NULL) * 1000 + n);", : : : "memory");
}

def int64 sys_rc(str cmd){
    RunC("#ifdef _WIN32\n    int st = system(%[cmd]);\n#else\n    int raw = system(%[cmd]);\n    int st = (raw < 0) ? raw : (raw >> 8);\n#endif\n    return (long long)st;", : : "r" cmd : "memory");
}

def str shq(str s){
    return "\"" + s + "\"";
}

# cmd.exe 的老毛病：system() 把整条命令交给它时，如果命令**以引号开头**，
# cmd 会把首尾那一对引号当成"包整条命令的引号"给剥掉：
#     "gcc" -o "x.exe" "y.c"   ->   gcc" -o "x.exe" "y.c"
# 于是程序名变成一坨带引号的东西，报"文件名、目录名或卷标语法不正确"。
# C 版没这问题：它是 spawn，根本不过 shell。
# 所以：程序名里没空格就不加引号；真加了引号，就把整条命令再包一层。
def str argv0(str p){
    int64 i = 0;
    bool bad = false;
    while (i < ss.len(p)) {
        if (ss.sub(p, i, i + 1) == " ") { bad = true; i = ss.len(p); }
        i = i + 1;
    }
    if (bad == true) { return "\"" + p + "\""; }
    return p;
}

def str win_cmd(str cmd){
    if (on_windows() == false) { return cmd; }
    if (ss.starts_with(cmd, "\"") == true) { return "\"" + cmd + "\""; }
    return cmd;
}

def bool have_cmd(str name){
    str cmd = "";
    if (on_windows() == true) { cmd = "where " + name + " >nul 2>nul"; }
    else { cmd = "command -v " + name + " >/dev/null 2>&1"; }
    return sys_rc(cmd) == 0;
}

def str find_cc(){
    str env = sy.getenv("PCC_CC");
    if (env != "") { return env; }
    if (on_windows() == true) {
        if (have_cmd("gcc") == true) { return "gcc"; }
        if (have_cmd("clang") == true) { return "clang"; }
        if (have_cmd("cc") == true) { return "cc"; }
        return "gcc";
    }
    if (have_cmd("cc") == true) { return "cc"; }
    if (have_cmd("gcc") == true) { return "gcc"; }
    if (have_cmd("clang") == true) { return "clang"; }
    return "cc";
}

def str temp_base(){
    str t = sy.getenv("TEMP");
    if (t != "") { return t; }
    t = sy.getenv("TMPDIR");
    if (t != "") { return t; }
    if (on_windows() == true) { return "C:\\Windows\\Temp"; }
    return "/tmp";
}

def str sep_of(){
    if (on_windows() == true) { return "\\"; }
    return "/";
}

# 把生成出来的 C 交给 cc：没给 -o 就顺带跑一遍，把程序的退出码带回来
def int64 build_c(str code, str out){
    str dir = "";
    str sep = sep_of();
    int64 i = 0;
    while (i < 100) {
        str cand = temp_base() + sep + "pcc_" + uniq_id() + "_" + i;
        if (sf.make_dir(cand) == true) { dir = cand; i = 100; }
        i = i + 1;
    }
    if (dir == "") {
        io.eprint("pccp: 建不了临时目录（试过 " + temp_base() + " 下面）");
        return -1;
    }

    str cpath = dir + sep + "prog.c";
    str xpath = out;
    if (xpath == "") {
        xpath = dir + sep + "prog";
        if (on_windows() == true) { xpath = xpath + ".exe"; }
    }

    sf.write_file(cpath, code);

    str cc = find_cc();
    str flags = sy.getenv("PCC_FLAGS");
    if (flags == "") { flags = "-std=c11 -O2 -w"; }
    str cmd = win_cmd(argv0(cc) + " " + flags + " -o " + shq(xpath) + " " + shq(cpath) + " -lm");
    # 用了 GUI 库就补上窗口系统那几个库：Windows 是 gdi32/user32，X11 是 X11/Xft
    if (has_txt(code, "#define P_HAS_GUI 1") == true) {
        if (on_windows() == true) {
            cmd = cmd + " -lgdi32 -luser32";
        }
        else {
            # Xft.h 会拉 ft2build.h，而 freetype 的头不在默认搜索路径里
            if (sf.exists("/usr/include/freetype2") == true) { cmd = cmd + " -I/usr/include/freetype2"; }
            cmd = cmd + " -lX11 -lXft -lfontconfig";
        }
    }
    # 用了网络库就补上套接字库：Windows 是 ws2_32，POSIX 在 libc 里
    if (has_txt(code, "#define P_HAS_NET 1") == true) {
        if (on_windows() == true) { cmd = cmd + " -lws2_32"; }
    }
    # 用了 TLS 就挂 OpenSSL；Windows 的 libssl 还要 crypt32 才能验证书
    if (has_txt(code, "#define P_HAS_TLS 1") == true) {
        cmd = cmd + " -lssl -lcrypto";
        if (on_windows() == true) { cmd = cmd + " -lcrypt32"; }
    }
    int64 st = sys_rc(cmd);
    if (st != 0) {
        io.eprint("pccp: 后端 C 编译器没能编过这段代码（上面是它的输出）");
        io.eprint("pccp: 生成的 C 代码保留在 " + cpath);
        return -1;
    }
    sf.remove(cpath);
    if (out != "") {
        return 0;
    }

    st = sys_rc(win_cmd(argv0(xpath)));
    if (st < 0) { io.eprint("pccp: 编出来的程序没能启动：" + xpath); }
    sf.remove(xpath);
    return st;
}

def str usage_text(){
    return "用法: pccp [选项] <源文件.p>\n"
         + "  -c, --emit-c      只生成 C 代码（配合 -o 存盘，不给 -o 就打到标准输出）\n"
         + "  -o <文件>         指定输出文件名\n"
         + "  --no-gc           关掉 GC，纯手动内存管理\n"
         + "  --dump-tokens     只做词法，按 行号<TAB>种类<TAB>文本 打出来\n"
         + "  --dump-ast        词法 + 语法，把语法树按固定格式打出来\n"
         + "  --dump-syms       词法 + 语法 + 模块加载 + 符号表，把类型表打出来\n"
         + "  -h, --help        看这份帮助\n"
         + "  -v, --version     版本\n"
         + "不给选项时：生成 C -> 调 cc -> 跑一遍，退出码就是程序的退出码";
}

int64 nargs = sy.argc();
str path_s = "";
str out_s = "";
int64 mode = 0;
bool help = false;
bool bad = false;
str bad_opt = "";

int64 ai = 1;
while (ai < nargs) {
    str a = sy.argv(ai);
    if (a == "-c" or a == "--emit-c") { mode = 4; }
    elif (a == "--dump-tokens") { mode = 1; }
    elif (a == "--dump-ast") { mode = 2; }
    elif (a == "--dump-syms") { mode = 3; }
    elif (a == "--no-gc") { g_gc_on = 0; }
    elif (a == "-o") {
        if (ai + 1 >= nargs) { io.eprint("pccp: -o 后面要跟输出文件名"); sy.quit(2); }
        else { ai = ai + 1; out_s = sy.argv(ai); }
    }
    elif (a == "-h" or a == "--help") { help = true; }
    elif (a == "-v" or a == "--version") { io.print("pccp 1.0 (P 自举版)"); ai = nargs; }
    elif (ss.starts_with(a, "-") == true and ss.len(a) > 1) {
        bad = true;
        bad_opt = a;
        ai = nargs;
    }
    else { path_s = a; }
    ai = ai + 1;
}

if (bad == true) {
    if (bad_opt != "") { io.eprint("pccp: 未知选项 " + bad_opt + "（用 -h 看帮助）"); }
}
elif (help == true) {
    io.print(usage_text());
}
elif (path_s == "") {
    io.print(usage_text());
    sy.quit(2);
}
elif (sf.exists(path_s) == false) {
    io.eprint("pccp: 打不开 '" + path_s + "'");
    sy.quit(2);
}
elif (mode == 3) {
    try {
        dump_syms_file(path_s);
    }
    except Exception as e {
        io.eprint("" + path_s + ":" + e.message);
        sy.quit(1);
    }
}
elif (mode == 1 or mode == 2) {
    str text = sf.read_file(path_s);
    Lex lx = Lex();
    try {
        lex_init(lx, text);
        lex_run(lx);
        if (mode == 1) {
            Tok q = lx.head;
            while (q != NULL) {
                str body = "";
                if (q.kind == T_STR_LIT) {
                    body = dump_escape(q.text);
                }
                elif (q.kind == T_INT_LIT or q.kind == T_FLOAT_LIT or q.kind == T_IDENT) {
                    body = dump_escape(ss.sub(text, q.off, q.end));
                }
                io.print("" + q.line + "\t" + tok_name(q.kind) + "\t" + body);
                q = q.next;
            }
        }
        else {
            Tok list toks = [];
            Tok q = lx.head;
            int64 ntok = 0;
            while (q != NULL) {
                toks[ntok] = q;
                ntok = ntok + 1;
                q = q.next;
            }
            Par pp = Par();
            pp.src = text;
            pp.toks = toks;
            pp.i = 0;
            Nd prog = p_program(pp);
            nd_dump(prog, 0);
        }
    }
    except Exception as e {
        io.eprint("" + path_s + ":" + e.message);
        sy.quit(1);
    }
}
else {
    str text = sf.read_file(path_s);
    try {
        Nd prog = build_tables(text, path_s, NULL);
        str code = emit_program(prog, path_s);
        if (mode == 4) {
            if (out_s != "") { sf.write_file(out_s, code); }
            else { sy.put(code); }
        }
        else {
            int64 st = build_c(code, out_s);
            if (st < 0) { sy.quit(1); }
            if (out_s != "") { sy.quit(0); }
            sy.quit(st);
        }
    }
    except Exception as e {
        io.eprint("" + path_s + ":" + e.message);
        sy.quit(1);
    }
}
