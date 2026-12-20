/* ============================================================================
 *  pcc.c —— P 语言编译器（单文件，C11 实现）
 *
 *  流水线：
 *     源码(.p)  --词法-->  token 流  --语法-->  AST  --语义/类型-->  生成 C 代码
 *                                                                    |
 *                                                    run_c() 落地成 .c 文件
 *                                                                    |
 *                                                          cc 编译 -> 执行 -> 返回 main 返回值
 *
 *  设计要点：
 *    1. 没有虚拟机、没有解释器。P 程序被翻译成等价 C 代码，
 *       由 run_c(const char *c_code) 编译并运行，返回值就是 C 里 main 的返回值。
 *    2. 库函数（io.print / sl.append ...）不是特殊黑盒，全部由「run_c + 关键字 + 运算符」
 *       的同一套机制描述：编译器只负责把调用点改写成运行时 C 函数调用。
 *    3. 静态类型：int/float/str/bool/list/void，编译期就能报类型错误。
 *
 *  构建：  cc -std=c11 -O2 -o pcc pcc.c -lm
 *  用法：  ./pcc prog.p          # 编译并运行，退出码 = P 程序 main 的返回值
 *          ./pcc -c prog.p       # 只输出生成的 C 代码
 * ========================================================================== */

#define _POSIX_C_SOURCE 200809L

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#ifdef _WIN32
/* Windows：没有 fork/exec/wait，起子进程用 _spawnvp（不经过 shell），
   只有"探测编译器在不在"这种一次性命令才用 system()；目录和临时文件用下划线版本 */
#  define WIN32_LEAN_AND_MEAN
#  define NOMINMAX
#  include <direct.h>
#  include <io.h>
#  include <process.h>
#  include <windows.h>
#  define PCC_PATH_SEP ";"
#  define pcc_unlink   _unlink
#  define pcc_rmdir    _rmdir
#  define pcc_mkdir(p) _mkdir(p)
#  define pcc_getpid   _getpid
#  define strtok_r     strtok_s
#else
#  include <sys/wait.h>
#  include <unistd.h>
#  define PCC_PATH_SEP ":"
#  define pcc_unlink   unlink
#  define pcc_rmdir    rmdir
#  define pcc_mkdir(p) mkdir(p, 0700)
#  define pcc_getpid   getpid
#endif

#include "pcc.h"

/* 路径分隔符 */
#ifdef _WIN32
#  define PCC_DIRSEP '\\'
#else
#  define PCC_DIRSEP '/'
#endif

/* ==========================================================================
 * 0. 基础设施：内存、字符串缓冲、报错
 * ======================================================================== */

static const char *g_file = "<source>";

static void *xmalloc(size_t n) {
    void *p = malloc(n);
    if (!p) {
        fprintf(stderr, "pcc: out of memory\n");
        exit(70);
    }
    memset(p, 0, n); /* AST 结点默认全 0，省一堆初始化 */
    return p;
}

static char *xstrdup(const char *s) {
    size_t n = strlen(s) + 1;
    char *p = (char *)xmalloc(n);
    memcpy(p, s, n);
    return p;
}

static void *xcalloc(size_t n, size_t sz) {
    void *p = calloc(n, sz);
    if (!p) { fprintf(stderr, "pcc: 内存不够了\n"); exit(2); }
    return p;
}

static void *xrealloc(void *p, size_t n) {
    void *q = realloc(p, n);
    if (!q) {
        fprintf(stderr, "pcc: out of memory\n");
        exit(70);
    }
    return q;
}

static int g_cur_line = 1;

static void die_at(int line, const char *fmt, ...) {
    va_list ap;
    if (line <= 0) line = g_cur_line;
    fprintf(stderr, "%s:%d: error: ", g_file, line);
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
    exit(1);
}

/* 可变长字符串缓冲，代码生成全程往里面贴文本 */
typedef struct {
    char *data;
    size_t len, cap;
} StrBuf;

static void sb_init(StrBuf *b) {
    b->cap = 256;
    b->len = 0;
    b->data = (char *)xmalloc(b->cap);
    b->data[0] = '\0';
}

static void sb_reserve(StrBuf *b, size_t extra) {
    if (b->cap == 0) b->cap = 256;   /* 忘了 sb_init 的全局缓冲也能用 */
    if (b->len + extra + 1 <= b->cap) return;
    while (b->len + extra + 1 > b->cap) b->cap *= 2;
    b->data = (char *)xrealloc(b->data, b->cap);
}

static void sb_putc(StrBuf *b, char c) {
    sb_reserve(b, 1);
    b->data[b->len++] = c;
    b->data[b->len] = '\0';
}

static void sb_puts(StrBuf *b, const char *s) {
    size_t n = strlen(s);
    sb_reserve(b, n);
    memcpy(b->data + b->len, s, n + 1);
    b->len += n;
}

static void sb_printf(StrBuf *b, const char *fmt, ...) {
    va_list ap;
    char tmp[1024];
    int n;
    va_start(ap, fmt);
    n = vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if ((size_t)n < sizeof tmp) {
        sb_puts(b, tmp);
    } else {
        char *big = (char *)xmalloc((size_t)n + 1);
        va_start(ap, fmt);
        vsnprintf(big, (size_t)n + 1, fmt, ap);
        va_end(ap);
        sb_puts(b, big);
        free(big);
    }
}

/* 把一段任意字节串写成 C 字符串字面量（UTF-8 原样保留） */
static void emit_c_string(StrBuf *out, const char *s) {
    const unsigned char *p;
    sb_putc(out, '"');
    for (p = (const unsigned char *)s; *p; p++) {
        switch (*p) {
        case '"':  sb_puts(out, "\\\""); break;
        case '\\': sb_puts(out, "\\\\"); break;
        case '\n': sb_puts(out, "\\n");  break;
        case '\t': sb_puts(out, "\\t");  break;
        case '\r': sb_puts(out, "\\r");  break;
        default:
            if (*p < 0x20) sb_printf(out, "\\%03o", (unsigned)*p);
            else sb_putc(out, (char)*p);
        }
    }
    sb_putc(out, '"');
}

/* 浮点字面量必须以 double 的形式出现在 C 里 */
static void emit_float(StrBuf *out, double v) {
    char buf[64];
    snprintf(buf, sizeof buf, "%.17g", v);
    if (!strpbrk(buf, ".eEnN")) strcat(buf, ".0");
    sb_puts(out, buf);
}

/* ==========================================================================
 * 1. 词法分析
 * ======================================================================== */

typedef enum {
    T_EOF = 0,
    T_INT_LIT, T_FLOAT_LIT, T_STR_LIT, T_IDENT,

    /* 关键字 */
    T_KW_IMPORT, T_KW_AS, T_KW_DEF, T_KW_RETURN,
    T_KW_IF, T_KW_ELIF, T_KW_ELSE, T_KW_WHILE,
    T_KW_TRUE, T_KW_FALSE, T_KW_NULL,
    T_KW_NOT, T_KW_AND, T_KW_OR,
    T_KW_INT, T_KW_FLOAT, T_KW_STR, T_KW_BOOL, T_KW_LIST, T_KW_DICT, T_KW_VOID,
    /* 整数宽度 / 符号修饰 */
    T_KW_I8, T_KW_I16, T_KW_I32, T_KW_I64,
    T_KW_U8, T_KW_U16, T_KW_U32, T_KW_U64,
    T_KW_CHAR, T_KW_SHORT, T_KW_LONG, T_KW_DOUBLE,
    T_KW_UNSIGNED, T_KW_SIGNED,
    T_KW_BREAK, T_KW_CONTINUE, T_KW_RUNC, T_KW_VOLATILE,
    T_KW_CLASS, T_KW_STATIC, T_KW_DEFINE,
    T_KW_TRY, T_KW_EXCEPT, T_KW_FINALLY, T_KW_RAISE,

    /* 运算符与分隔符 */
    T_PLUS, T_MINUS, T_STAR, T_SLASH, T_DSLASH, T_PERCENT, T_POW,
    T_ASSIGN, T_EQ, T_NE, T_LT, T_LE, T_GT, T_GE,
    T_LPAREN, T_RPAREN, T_LBRACE, T_RBRACE, T_LBRACKET, T_RBRACKET,
    T_COMMA, T_SEMI, T_DOT, T_BANG, T_COLON
} TokKind;

typedef struct {
    TokKind kind;
    int line;
    char *text;      /* 标识符 / 字符串字面量（已解转义） */
    long long ival;
    double fval;
    int u64;         /* 整数字面量超过 2^63-1，按无符号 64 位看 */
    int off, end;    /* 在源码里的字节区间（只看 --dump-tokens 用） */
} Token;

static const char *tok_desc(TokKind k) {
    switch (k) {
    case T_EOF: return "文件结尾";
    case T_INT_LIT: return "整数";
    case T_FLOAT_LIT: return "浮点数";
    case T_STR_LIT: return "字符串";
    case T_IDENT: return "标识符";
    case T_KW_IMPORT: return "'import'";
    case T_KW_AS: return "'as'";
    case T_KW_DEF: return "'def'";
    case T_KW_RETURN: return "'return'";
    case T_KW_IF: return "'if'";
    case T_KW_ELIF: return "'elif'";
    case T_KW_ELSE: return "'else'";
    case T_KW_WHILE: return "'while'";
    case T_KW_TRUE: return "'true'";
    case T_KW_FALSE: return "'false'";
    case T_KW_NULL: return "'NULL'";
    case T_KW_NOT: return "'not'";
    case T_KW_AND: return "'and'";
    case T_KW_OR: return "'or'";
    case T_KW_INT: return "'int'";
    case T_KW_FLOAT: return "'float'";
    case T_KW_STR: return "'str'";
    case T_KW_BOOL: return "'bool'";
    case T_KW_LIST: return "'list'";
    case T_KW_DICT: return "'dict'";
    case T_KW_VOID: return "'void'";
    case T_KW_I8: return "'int8'";
    case T_KW_I16: return "'int16'";
    case T_KW_I32: return "'int32'";
    case T_KW_I64: return "'int64'";
    case T_KW_U8: return "'uint8'";
    case T_KW_U16: return "'uint16'";
    case T_KW_U32: return "'uint32'";
    case T_KW_U64: return "'uint64'";
    case T_KW_CHAR: return "'char'";
    case T_KW_SHORT: return "'short'";
    case T_KW_LONG: return "'long'";
    case T_KW_DOUBLE: return "'double'";
    case T_KW_UNSIGNED: return "'unsigned'";
    case T_KW_SIGNED: return "'signed'";
    case T_KW_BREAK: return "'break'";
    case T_KW_CONTINUE: return "'continue'";
    case T_KW_RUNC: return "'RunC'";
    case T_KW_VOLATILE: return "'volatile'";
    case T_KW_CLASS: return "'class'";
    case T_KW_STATIC: return "'static'";
    case T_KW_DEFINE: return "'define'";
    case T_KW_TRY: return "'try'";
    case T_KW_EXCEPT: return "'except'";
    case T_KW_FINALLY: return "'finally'";
    case T_KW_RAISE: return "'raise'";
    case T_PLUS: return "'+'";
    case T_MINUS: return "'-'";
    case T_STAR: return "'*'";
    case T_SLASH: return "'/'";
    case T_DSLASH: return "'//'";
    case T_PERCENT: return "'%'";
    case T_POW: return "'**'";
    case T_ASSIGN: return "'='";
    case T_EQ: return "'=='";
    case T_NE: return "'!='";
    case T_LT: return "'<'";
    case T_LE: return "'<='";
    case T_GT: return "'>'";
    case T_GE: return "'>='";
    case T_LPAREN: return "'('";
    case T_RPAREN: return "')'";
    case T_LBRACE: return "'{'";
    case T_RBRACE: return "'}'";
    case T_LBRACKET: return "'['";
    case T_RBRACKET: return "']'";
    case T_COMMA: return "','";
    case T_SEMI: return "';'";
    case T_DOT: return "'.'";
    case T_BANG: return "'!'";
    case T_COLON: return "':'";
    }
    return "?";
}

typedef struct {
    const char *src;
    size_t len, pos;
    int line;
    Token *toks;
    size_t ntoks, cap;
} Lexer;

static void tok_push(Lexer *L, Token t) {
    if (L->ntoks == L->cap) {
        L->cap = L->cap ? L->cap * 2 : 128;
        L->toks = (Token *)xrealloc(L->toks, L->cap * sizeof(Token));
    }
    L->toks[L->ntoks++] = t;
}

static char lx_peek2(Lexer *L) { return L->pos + 1 < L->len ? L->src[L->pos + 1] : '\0'; }

static const struct {
    const char *word;
    TokKind kind;
} KEYWORDS[] = {
    {"import", T_KW_IMPORT},   {"as", T_KW_AS},
    {"def", T_KW_DEF},         {"return", T_KW_RETURN},
    {"if", T_KW_IF},           {"elif", T_KW_ELIF},
    {"else", T_KW_ELSE},       {"while", T_KW_WHILE},
    {"true", T_KW_TRUE},       {"false", T_KW_FALSE},
    {"NULL", T_KW_NULL},
    {"not", T_KW_NOT},
    {"and", T_KW_AND},         {"or", T_KW_OR},
    {"int", T_KW_INT},         {"float", T_KW_FLOAT},
    {"str", T_KW_STR},         {"bool", T_KW_BOOL},
    {"list", T_KW_LIST},       {"dict", T_KW_DICT},
    {"void", T_KW_VOID},
    {"int8", T_KW_I8},         {"int16", T_KW_I16},
    {"int32", T_KW_I32},       {"int64", T_KW_I64},
    {"uint8", T_KW_U8},        {"uint16", T_KW_U16},
    {"uint32", T_KW_U32},      {"uint64", T_KW_U64},
    {"char", T_KW_CHAR},       {"short", T_KW_SHORT},
    {"long", T_KW_LONG},       {"double", T_KW_DOUBLE},
    {"unsigned", T_KW_UNSIGNED}, {"signed", T_KW_SIGNED},
    {"break", T_KW_BREAK},     {"continue", T_KW_CONTINUE},
    {"RunC", T_KW_RUNC},       {"volatile", T_KW_VOLATILE},
    {"class", T_KW_CLASS},     {"static", T_KW_STATIC},
    {"define", T_KW_DEFINE},
    {"try", T_KW_TRY},         {"except", T_KW_EXCEPT},
    {"finally", T_KW_FINALLY}, {"raise", T_KW_RAISE},
    {NULL, T_EOF}
};

/* 读一个转义序列，L->pos 指向反斜杠之后 */
static void lx_escape(Lexer *L, StrBuf *b) {
    char c;
    if (L->pos >= L->len) die_at(L->line, "字符串写在末尾的 '\\' 后面没有字符了");
    c = L->src[L->pos++];
    switch (c) {
    case 'n':  sb_putc(b, '\n'); break;
    case 't':  sb_putc(b, '\t'); break;
    case 'r':  sb_putc(b, '\r'); break;
    case '0':  sb_putc(b, '\0'); break;
    case 'a':  sb_putc(b, '\a'); break;
    case 'b':  sb_putc(b, '\b'); break;
    case 'f':  sb_putc(b, '\f'); break;
    case 'v':  sb_putc(b, '\v'); break;
    case '\\': sb_putc(b, '\\'); break;
    case '\'': sb_putc(b, '\''); break;
    case '"':  sb_putc(b, '"');  break;
    default:
        die_at(L->line, "未知转义符 '\\%c'（支持 \\n \\t \\r \\0 \\\\ \\\" \\'）", c);
    }
}

/* triple != 0 表示 """...""" 多行字符串 */
static char *lx_string(Lexer *L, int triple) {
    StrBuf b;
    sb_init(&b);
    for (;;) {
        char c;
        if (L->pos >= L->len) {
            free(b.data);
            die_at(L->line, "%s字符串没有闭合", triple ? "多行" : "");
        }
        c = L->src[L->pos];
        if (triple) {
            if (c == '"' && L->pos + 2 < L->len &&
                L->src[L->pos + 1] == '"' && L->src[L->pos + 2] == '"') {
                L->pos += 3;
                break;
            }
        } else if (c == '"') {
            L->pos++;
            break;
        }
        if (c == '\n') {
            if (!triple) {
                free(b.data);
                die_at(L->line, "单行字符串不能直接换行（要用多行字符串 \"\"\"...\"\"\"，或写成 \\n）");
            }
            L->line++;
            sb_putc(&b, '\n');
            L->pos++;
            continue;
        }
        if (c == '\\') {
            L->pos++;
            lx_escape(L, &b);
            continue;
        }
        sb_putc(&b, c);
        L->pos++;
    }
    return b.data;
}

static void lex_all(Lexer *L) {
    /* 跳过 UTF-8 BOM（Windows 记事本存的文件常带） */
    if (L->len >= 3 && (unsigned char)L->src[0] == 0xEF &&
        (unsigned char)L->src[1] == 0xBB && (unsigned char)L->src[2] == 0xBF)
        L->pos = 3;
    while (L->pos < L->len) {
        char c = L->src[L->pos];

        /* 空白 */
        if (c == ' ' || c == '\t' || c == '\r') { L->pos++; continue; }
        if (c == '\n') { L->line++; L->pos++; continue; }

        /* 注释：# 单行，/ * * / 多行 */
        if (c == '#') {
            while (L->pos < L->len && L->src[L->pos] != '\n') L->pos++;
            continue;
        }
        if (c == '/' && lx_peek2(L) == '*') {
            int start = L->line;
            L->pos += 2;
            for (;;) {
                if (L->pos + 1 >= L->len)
                    die_at(start, "多行注释 /* 没有闭合");
                if (L->src[L->pos] == '*' && L->src[L->pos + 1] == '/') {
                    L->pos += 2;
                    break;
                }
                if (L->src[L->pos] == '\n') L->line++;
                L->pos++;
            }
            continue;
        }

        /* 字符串 */
        if (c == '"') {
            Token t;
            int triple = 0;
            t.line = L->line;
            t.off = t.end = (int)L->pos;
            t.u64 = 0;
            t.text = NULL;
            t.ival = 0;
            t.fval = 0;
            if (L->pos + 2 < L->len && L->src[L->pos + 1] == '"' && L->src[L->pos + 2] == '"') {
                triple = 1;
                L->pos += 3;
            } else {
                L->pos++;
            }
            t.kind = T_STR_LIT;
            t.text = lx_string(L, triple);
            tok_push(L, t);
            continue;
        }

        /* 数字 */
        if (isdigit((unsigned char)c)) {
            Token t;
            size_t start = L->pos;
            int isfloat = 0;
            t.line = L->line;
            t.text = NULL;
            t.off = (int)start;
            t.end = (int)start;
            t.u64 = 0;
            while (L->pos < L->len && isdigit((unsigned char)L->src[L->pos])) L->pos++;
            if (L->pos + 1 < L->len && L->src[L->pos] == '.' &&
                isdigit((unsigned char)L->src[L->pos + 1])) {
                isfloat = 1;
                L->pos++;
                while (L->pos < L->len && isdigit((unsigned char)L->src[L->pos])) L->pos++;
            }
            t.end = (int)L->pos;
            {
                char *txt = (char *)xmalloc(L->pos - start + 1);
                memcpy(txt, L->src + start, L->pos - start);
                txt[L->pos - start] = '\0';
                if (isfloat) {
                    t.kind = T_FLOAT_LIT;
                    t.fval = strtod(txt, NULL);
                    t.ival = 0;
                    t.text = txt;
                } else {
                    unsigned long long uv = strtoull(txt, NULL, 10);
                    t.kind = T_INT_LIT;
                    t.ival = (long long)uv;
                    t.fval = 0;
                    t.u64 = uv > 9223372036854775807ULL;
                    free(txt);
                }
            }
            tok_push(L, t);
            continue;
        }

        /* 标识符 / 关键字 */
        if (isalpha((unsigned char)c) || c == '_') {
            Token t;
            size_t start = L->pos;
            int i;
            while (L->pos < L->len &&
                   (isalnum((unsigned char)L->src[L->pos]) || L->src[L->pos] == '_'))
                L->pos++;
            t.off = (int)start;
            t.end = (int)L->pos;
            t.u64 = 0;
            t.line = L->line;
            t.ival = 0;
            t.fval = 0;
            t.text = (char *)xmalloc(L->pos - start + 1);
            memcpy(t.text, L->src + start, L->pos - start);
            t.text[L->pos - start] = '\0';
            t.kind = T_IDENT;
            for (i = 0; KEYWORDS[i].word; i++) {
                if (!strcmp(KEYWORDS[i].word, t.text)) {
                    t.kind = KEYWORDS[i].kind;
                    break;
                }
            }
            /* 不开 Python 后门：大小写混写会让语言规则说不清，一律报错并点明正确写法 */
            if (t.kind == T_IDENT &&
                (!strcmp(t.text, "True") || !strcmp(t.text, "False") || !strcmp(t.text, "None"))) {
                die_at(t.line, "'%s' 不是 P 的关键字：布尔字面量全小写写 true / false，空值写 NULL", t.text);
            }
            tok_push(L, t);
            continue;
        }

        /* 运算符 */
        {
            Token t;
            t.line = L->line;
            t.text = NULL;
            t.ival = 0;
            t.fval = 0;
            t.off = t.end = (int)L->pos;
            t.u64 = 0;
            t.kind = T_EOF;
            switch (c) {
            case '+': t.kind = T_PLUS;  L->pos++; break;
            case '-': t.kind = T_MINUS; L->pos++; break;
            case '*':
                if (lx_peek2(L) == '*') { t.kind = T_POW; L->pos += 2; }
                else { t.kind = T_STAR; L->pos++; }
                break;
            case '/':
                if (lx_peek2(L) == '/') { t.kind = T_DSLASH; L->pos += 2; }
                else { t.kind = T_SLASH; L->pos++; }
                break;
            case '%': t.kind = T_PERCENT; L->pos++; break;
            case '=':
                if (lx_peek2(L) == '=') { t.kind = T_EQ; L->pos += 2; }
                else { t.kind = T_ASSIGN; L->pos++; }
                break;
            case '!':
                if (lx_peek2(L) == '=') { t.kind = T_NE; L->pos += 2; }
                else { t.kind = T_BANG; L->pos++; }
                break;
            case '<':
                if (lx_peek2(L) == '=') { t.kind = T_LE; L->pos += 2; }
                else { t.kind = T_LT; L->pos++; }
                break;
            case '>':
                if (lx_peek2(L) == '=') { t.kind = T_GE; L->pos += 2; }
                else { t.kind = T_GT; L->pos++; }
                break;
            case '(': t.kind = T_LPAREN; L->pos++; break;
            case ')': t.kind = T_RPAREN; L->pos++; break;
            case '{': t.kind = T_LBRACE; L->pos++; break;
            case '}': t.kind = T_RBRACE; L->pos++; break;
            case '[': t.kind = T_LBRACKET; L->pos++; break;
            case ']': t.kind = T_RBRACKET; L->pos++; break;
            case ',': t.kind = T_COMMA; L->pos++; break;
            case ';': t.kind = T_SEMI; L->pos++; break;
            case '.': t.kind = T_DOT; L->pos++; break;
            case ':': t.kind = T_COLON; L->pos++; break;
            default:
                die_at(L->line, "不认识的字符 '%c' (0x%02x)", c, (unsigned char)c);
            }
            tok_push(L, t);
        }
    }
    {
        Token t;
        t.kind = T_EOF;
        t.line = L->line;
        t.text = NULL;
        t.ival = 0;
        t.fval = 0;
        tok_push(L, t);
    }
}

static char *read_file(const char *path);

/* --dump-tokens：词法器自查。名字跟 C 里的枚举一模一样，方便和 P 版逐行对拍 */
static const char *tok_name(TokKind k) {
    switch (k) {
    case T_EOF: return "T_EOF";
    case T_INT_LIT: return "T_INT_LIT";
    case T_FLOAT_LIT: return "T_FLOAT_LIT";
    case T_STR_LIT: return "T_STR_LIT";
    case T_IDENT: return "T_IDENT";
    case T_KW_IMPORT: return "T_KW_IMPORT";
    case T_KW_AS: return "T_KW_AS";
    case T_KW_DEF: return "T_KW_DEF";
    case T_KW_RETURN: return "T_KW_RETURN";
    case T_KW_IF: return "T_KW_IF";
    case T_KW_ELIF: return "T_KW_ELIF";
    case T_KW_ELSE: return "T_KW_ELSE";
    case T_KW_WHILE: return "T_KW_WHILE";
    case T_KW_TRUE: return "T_KW_TRUE";
    case T_KW_FALSE: return "T_KW_FALSE";
    case T_KW_NULL: return "T_KW_NULL";
    case T_KW_NOT: return "T_KW_NOT";
    case T_KW_AND: return "T_KW_AND";
    case T_KW_OR: return "T_KW_OR";
    case T_KW_INT: return "T_KW_INT";
    case T_KW_FLOAT: return "T_KW_FLOAT";
    case T_KW_STR: return "T_KW_STR";
    case T_KW_BOOL: return "T_KW_BOOL";
    case T_KW_LIST: return "T_KW_LIST";
    case T_KW_DICT: return "T_KW_DICT";
    case T_KW_VOID: return "T_KW_VOID";
    case T_KW_I8: return "T_KW_I8";
    case T_KW_I16: return "T_KW_I16";
    case T_KW_I32: return "T_KW_I32";
    case T_KW_I64: return "T_KW_I64";
    case T_KW_U8: return "T_KW_U8";
    case T_KW_U16: return "T_KW_U16";
    case T_KW_U32: return "T_KW_U32";
    case T_KW_U64: return "T_KW_U64";
    case T_KW_CHAR: return "T_KW_CHAR";
    case T_KW_SHORT: return "T_KW_SHORT";
    case T_KW_LONG: return "T_KW_LONG";
    case T_KW_DOUBLE: return "T_KW_DOUBLE";
    case T_KW_UNSIGNED: return "T_KW_UNSIGNED";
    case T_KW_SIGNED: return "T_KW_SIGNED";
    case T_KW_BREAK: return "T_KW_BREAK";
    case T_KW_CONTINUE: return "T_KW_CONTINUE";
    case T_KW_RUNC: return "T_KW_RUNC";
    case T_KW_VOLATILE: return "T_KW_VOLATILE";
    case T_KW_CLASS: return "T_KW_CLASS";
    case T_KW_STATIC: return "T_KW_STATIC";
    case T_KW_DEFINE: return "T_KW_DEFINE";
    case T_KW_TRY: return "T_KW_TRY";
    case T_KW_EXCEPT: return "T_KW_EXCEPT";
    case T_KW_FINALLY: return "T_KW_FINALLY";
    case T_KW_RAISE: return "T_KW_RAISE";
    case T_PLUS: return "T_PLUS";
    case T_MINUS: return "T_MINUS";
    case T_STAR: return "T_STAR";
    case T_SLASH: return "T_SLASH";
    case T_DSLASH: return "T_DSLASH";
    case T_PERCENT: return "T_PERCENT";
    case T_POW: return "T_POW";
    case T_ASSIGN: return "T_ASSIGN";
    case T_EQ: return "T_EQ";
    case T_NE: return "T_NE";
    case T_LT: return "T_LT";
    case T_LE: return "T_LE";
    case T_GT: return "T_GT";
    case T_GE: return "T_GE";
    case T_LPAREN: return "T_LPAREN";
    case T_RPAREN: return "T_RPAREN";
    case T_LBRACE: return "T_LBRACE";
    case T_RBRACE: return "T_RBRACE";
    case T_LBRACKET: return "T_LBRACKET";
    case T_RBRACKET: return "T_RBRACKET";
    case T_COMMA: return "T_COMMA";
    case T_SEMI: return "T_SEMI";
    case T_DOT: return "T_DOT";
    case T_BANG: return "T_BANG";
    case T_COLON: return "T_COLON";
    }
    return "T_UNKNOWN";
}

/* 把 token 文本按"看得见的写法"转义，控制字符写成 \n \t \r \xNN，其余原样 */
static void dump_escaped(FILE *f, const char *s, int n) {
    int i;
    for (i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        switch (c) {
        case '\\': fputs("\\\\", f); break;
        case '\n': fputs("\\n", f); break;
        case '\t': fputs("\\t", f); break;
        case '\r': fputs("\\r", f); break;
        default:
            if (c < 0x20 || c == 0x7f) fprintf(f, "\\x%02x", c);
            else fputc(c, f);
        }
    }
}

static void dump_tokens(const char *path) {
    char *src = read_file(path);
    Lexer L;
    size_t i;
    memset(&L, 0, sizeof L);
    L.src = src;
    L.len = strlen(src);
    L.line = 1;
    g_file = path;
    lex_all(&L);
    for (i = 0; i < L.ntoks; i++) {
        Token *t = &L.toks[i];
        printf("%d\t%s\t", t->line, tok_name(t->kind));
        if (t->kind == T_STR_LIT) dump_escaped(stdout, t->text ? t->text : "", (int)strlen(t->text ? t->text : ""));
        else if (t->kind == T_INT_LIT || t->kind == T_FLOAT_LIT || t->kind == T_IDENT)
            dump_escaped(stdout, src + t->off, t->end - t->off);
        printf("\n");
    }
}

/* ==========================================================================
 * 2. 类型
 * ======================================================================== */

typedef enum {
    TY_VOID = 0,
    /* 整数：宽度和符号分开，宽度按位算 */
    TY_I8, TY_I16, TY_I32, TY_I64,
    TY_U8, TY_U16, TY_U32, TY_U64,
    /* 浮点：单精度 / 双精度 / x87 80 位 */
    TY_F32, TY_F64, TY_F80,
    TY_STR,
    TY_BOOL,
    TY_LIST,
    TY_DICT,
    TY_NULL,  /* NULL 字面量的类型：可以变成任何类型的零值 */
    TY_ERROR
} Type;

/* 列表字面量的"期望元素类型"：外层声明/赋值/return 塞进来，
   E_LIST 取一次就清掉，所以只有顶层那个字面量吃得到 */
static Type g_hint_ty = TY_VOID;

#define TY_INT TY_I64   /* 内部默认整数：64 位 */
#define TY_FLOAT TY_F64 /* 内部默认浮点：double */

/* 用户定义的 class 占用 TY_CLASS_BASE 以上的编号，一个类一个编号 */
#define TY_CLASS_BASE 1000
#define TY_CLASS_LIMIT (TY_CLASS_BASE + 900)

static int is_class_ty(Type t) { return t >= TY_CLASS_BASE && t < TY_CLASS_LIMIT; }

/* 复合类型（带元素类型的 list / 带值类型的 dict）用编号表来管：
   `int list` 和在 `int dict` 都是"kind + 参数"的一对，登记一次拿一个号。
   这样 list 套 dict、dict 套 list 套多少层都不会撞号（以前用 100000+ 的偏移，
   套两层就越界了）。 */
#define TY_COMP_BASE 400000
typedef struct { unsigned char kind; Type arg; } TyComp;   /* kind: 1 = list, 2 = dict */
static TyComp *g_comp;
static int g_ncomp, g_ccomp;

static int is_comp(Type t) { return t >= TY_COMP_BASE && (int)t < TY_COMP_BASE + g_ncomp; }
static int comp_kind(Type t) { return g_comp[t - TY_COMP_BASE].kind; }
static Type comp_arg(Type t) { return g_comp[t - TY_COMP_BASE].arg; }

static Type ty_make(int kind, Type arg) {
    int i;
    for (i = 0; i < g_ncomp; i++)
        if (g_comp[i].kind == kind && g_comp[i].arg == arg) return TY_COMP_BASE + i;
    if (g_ncomp == g_ccomp) {
        g_ccomp = g_ccomp ? g_ccomp * 2 : 16;
        g_comp = (TyComp *)xrealloc(g_comp, sizeof(TyComp) * (size_t)g_ccomp);
    }
    g_comp[g_ncomp].kind = (unsigned char)kind;
    g_comp[g_ncomp].arg = arg;
    g_ncomp++;
    return TY_COMP_BASE + g_ncomp - 1;
}

static int is_list_ty(Type t) {
    return t == TY_LIST || (is_comp(t) && comp_kind(t) == 1);
}
static Type list_of(Type elem) {
    if (elem == TY_LIST) return TY_LIST;   /* list of list（没写元素）还是 list */
    return ty_make(1, elem);
}
static Type list_elem(Type t) {
    if (t == TY_LIST) return TY_F64;       /* 裸 list 的元素按数字看 */
    return comp_arg(t);
}

static int is_dict_ty(Type t) {
    return t == TY_DICT || (is_comp(t) && comp_kind(t) == 2);
}
static Type dict_of(Type val) {
    if (val == TY_DICT) return TY_DICT;
    return ty_make(2, val);
}
static Type dict_val(Type t) {
    if (t == TY_DICT) return TY_F64;
    return comp_arg(t);
}

/* 定义在后面（类表要等 Func 结构出现），这里先给原型 */
typedef struct Class Class;
static const char *class_c_type(Type t);
static const char *class_type_name(Type t);
static Type class_ty_ref(const char *name, int line);

static int is_int_ty(Type t)  { return t >= TY_I8 && t <= TY_U64; }
static int is_uint_ty(Type t) { return t >= TY_U8 && t <= TY_U64; }
static int is_float_ty(Type t){ return t >= TY_F32 && t <= TY_F80; }
static int is_numeric(Type t) { return is_int_ty(t) || is_float_ty(t) || t == TY_BOOL; }

/* 整数宽度（位）；不是整数返回 0 */
static int int_bits(Type t) {
    switch (t) {
    case TY_I8: case TY_U8:   return 8;
    case TY_I16: case TY_U16: return 16;
    case TY_I32: case TY_U32: return 32;
    case TY_I64: case TY_U64: return 64;
    default: return 0;
    }
}

static const char *type_name(Type t) {
    static char lbuf[8][90];
    static int li = 0;
    if (is_list_ty(t) && t != TY_LIST) {
        char *b = lbuf[li];
        li = (li + 1) & 7;
        snprintf(b, 90, "%s list", type_name(list_elem(t)));
        return b;
    }
    if (is_dict_ty(t) && t != TY_DICT) {
        char *b = lbuf[li];
        li = (li + 1) & 7;
        snprintf(b, 90, "%s dict", type_name(dict_val(t)));
        return b;
    }
    switch (t) {
    case TY_VOID:  return "void";
    case TY_I8:    return "int8";
    case TY_I16:   return "int16";
    case TY_I32:   return "int";
    case TY_I64:   return "long long";
    case TY_U8:    return "uint8";
    case TY_U16:   return "uint16";
    case TY_U32:   return "unsigned int";
    case TY_U64:   return "unsigned long long";
    case TY_F32:   return "float";
    case TY_F64:   return "double";
    case TY_F80:   return "long double";
    case TY_STR:   return "str";
    case TY_BOOL:  return "bool";
    case TY_LIST:  return "list";
    case TY_DICT:  return "dict";
    case TY_NULL:  return "NULL";
    default:
        if (is_class_ty(t)) return class_type_name(t);
        return "<error>";
    }
}

/* 生成的 C 代码里对应的类型 */
static const char *c_type(Type t) {
    if (is_list_ty(t)) return "PList *";
    if (is_dict_ty(t)) return "PDict *";
    switch (t) {
    case TY_I8:    return "signed char";
    case TY_I16:   return "short";
    case TY_I32:   return "int";
    case TY_I64:   return "long long";
    case TY_U8:    return "unsigned char";
    case TY_U16:   return "unsigned short";
    case TY_U32:   return "unsigned int";
    case TY_U64:   return "unsigned long long";
    case TY_F32:   return "float";
    case TY_F64:   return "double";
    case TY_F80:   return "long double";
    case TY_STR:   return "const char *";
    case TY_BOOL:  return "int";
    case TY_LIST:  return "PList *";
    case TY_VOID:  return "void";
    default:
        if (is_class_ty(t)) return class_c_type(t);
        return "void *";
    }
}

static const char *zero_of(Type t) {
    if (is_list_ty(t) || is_dict_ty(t)) return "NULL";
    switch (t) {
    case TY_F32: case TY_F64: case TY_F80: return "0.0";
    case TY_STR:  return "NULL";
    case TY_LIST: return "NULL";
    case TY_VOID: return "NULL";
    default:
        if (is_class_ty(t)) return "NULL";
        return "0";
    }
}

/* ==========================================================================
 * 3. 抽象语法树
 * ======================================================================== */

typedef struct Expr Expr;
typedef struct Stmt Stmt;

typedef enum {
    E_INT, E_FLOAT, E_STR, E_BOOL, E_NULL,
    E_IDENT, E_LIST, E_DICT, E_BIN, E_UN, E_CALL, E_INDEX, E_CHAIN, E_MEMBER
} ExprKind;

typedef struct {
    char *name; /* NULL 表示位置参数 */
    Expr *val;
} Arg;

struct Expr {
    ExprKind kind;
    int line;
    long long ival;
    double fval;
    char *sval;   /* 字符串字面量 / 标识符名 / 点号名 "io.print" */
    int bval;     /* bool 字面量 */
    int ulit;     /* 这个整数/浮点字面量前面写了 unsigned */
    char *raw;    /* 数字字面量在源码里的原文（--dump-ast 用，保住 007 / 2.50 这种写法） */

    TokKind op;   /* E_BIN / E_UN */
    Expr *a, *b;  /* 二元 / 一元 / 索引 */
    Expr *callee; /* E_CALL */
    Arg *args;
    int nargs;
    Expr **items; /* E_LIST 元素 / E_CHAIN 操作数 / E_DICT 的键 */
    int nitems;
    Expr **vals;  /* E_DICT 的值，跟 items 一一对应 */
    int nvals;
    TokKind *ops; /* E_CHAIN 比较符 */
    int nops;
};

typedef enum {
    S_IMPORT, S_DECL, S_ASSIGN, S_EXPR, S_IF, S_WHILE,
    S_RETURN, S_DEF, S_BLOCK, S_BREAK, S_CONTINUE, S_RUNC,
    S_CLASS, S_TRY, S_RAISE
} StmtKind;

/* class 的一个字段：int64 x;  或者  str name = "x"; */
typedef struct {
    char *name;
    Type type;
    Expr *init;   /* 没写初始化就是 NULL */
    int line;
    int is_static; /* static 字段：整个类共享一份，不占实例内存 */
} Field;

/* RunC 的一个操作数：约束串 + 符号名 + 绑定的 P 表达式
   "=r" x        —— 输出，块写完再把 p_rc_x 抄回 x
   "+r" x        —— 读写，进来先抄一份、写完再抄回
   "r"  x        —— 输入，只读副本
   [name] "r" (x) —— GCC 原生写法，两种都认 */
typedef struct {
    char *name;      /* 占位符里用的名字：%[name] */
    char *constr;    /* 约束串 */
    Expr *value;     /* 绑定的表达式 */
    int line;
    int section;     /* 1 = 输出段，2 = 输入段（--dump-ast 要看） */
} Operand;

struct Stmt {
    StmtKind kind;
    int line;

    char *mod, *alias;                 /* import */

    Type decl_type;                    /* decl */
    char **dnames;
    Expr **dinits;
    int ndecl;

    Expr *target, *value;              /* assign */
    Expr *expr;                        /* expr / return */

    Expr **conds;                      /* if */
    Stmt **bodies;
    int nbranch;
    Stmt *els;

    Expr *cond;                        /* while */
    Stmt *body;

    Type ret_type;                     /* def */
    char *fname;
    Type *ptypes;
    char **pnames;
    Expr **pdefaults;                  /* 每个参数的默认值，NULL 表示没有 */
    unsigned char *pkinds;             /* 每个形参的 PK_*（见文件上方） */
    int vararg;                        /* *args 的下标，没有是 -1 */
    int nparams;
    Stmt *fbody;

    Stmt **stmts;                      /* block */
    int nstmts;

    char *ccode;                       /* RunC 的 C 代码模板 */
    Operand *ops;                      /* 输出/输入操作数，按出现顺序 */
    int nops;
    char **clobbers;                   /* 破坏项，如 "memory" / "cc" */
    int nclobbers;
    int is_volatile;                   /* 结尾写了 volatile */

    /* class */
    char *cls_name;
    Field *fields;
    int nfields;
    Stmt **methods;                    /* 里面的 S_DEF */
    int nmethods;
    int is_ctor;                       /* 这一个 def 是构造函数（名字等于类名） */

    char *cls_parent;                  /* class B(A) 里的 A；NULL 表示没有父类 */

    /* try / except / finally / raise */
    Stmt *try_body;
    char **catch_types;                /* 每个 except 的类型名；NULL = 裸 except */
    char **catch_vars;                 /* as e 的 e；NULL = 不绑定 */
    Stmt **catch_bodies;
    int ncatches;
    Stmt *finally_body;
};

/* 注意：这里必须 calloc。parser 里很多字段是"用到才填"（items / nargs / nops …），
   没填的那些就指望是 0。用 malloc 拿到的是上一手的脏内存：Linux 上新页本来就是 0，
   看不出来；Windows 上会偶发 0xC0000005。 */
static Expr *new_expr(ExprKind k, int line) {
    Expr *e = (Expr *)xcalloc(1, sizeof(Expr));
    e->kind = k;
    e->line = line;
    e->ulit = 0;
    e->raw = NULL;
    return e;
}

static Stmt *new_stmt(StmtKind k, int line) {
    Stmt *s = (Stmt *)xcalloc(1, sizeof(Stmt));
    s->kind = k;
    s->line = line;
    return s;
}

static Expr *mk_bin(TokKind op, Expr *a, Expr *b, int line) {
    Expr *e = new_expr(E_BIN, line);
    e->op = op;
    e->a = a;
    e->b = b;
    return e;
}

static Expr *mk_un(TokKind op, Expr *a, int line) {
    Expr *e = new_expr(E_UN, line);
    e->op = op;
    e->a = a;
    return e;
}

/* ==========================================================================
 * 4. 语法分析（递归下降）
 *
 *   优先级（由低到高）：
 *       or  <  and  <  not  <  比较(可连写)  <  + -  <  * / // %  <  一元 + - !
 *       <  **  <  后缀 (调用/下标)  <  原子
 * ======================================================================== */

typedef struct {
    Token *t;
    size_t i, n;
    const char *src;   /* 这批 token 来自哪份源码（token 的 off/end 都指向它） */
} Parser;

static Token *cur(Parser *p) { return &p->t[p->i]; }
static Token *peek(Parser *p, int k) {
    size_t j = p->i + (size_t)k;
    return j < p->n ? &p->t[j] : &p->t[p->n - 1];
}
static Token *adv(Parser *p) {
    Token *t = &p->t[p->i];
    if (p->i + 1 < p->n) p->i++;
    return t;
}
static int check(Parser *p, TokKind k) { return cur(p)->kind == k; }
static int accept(Parser *p, TokKind k) {
    if (check(p, k)) { adv(p); return 1; }
    return 0;
}
static Token *expect(Parser *p, TokKind k, const char *where) {
    if (!check(p, k)) {
        if (k == T_IDENT && p->i > 0 && p->t[p->i - 1].kind == T_KW_DEFINE)
            die_at(cur(p)->line, "%s 这里应该是 标识符，实际是 %s（define 后面要一个名字）",
                   where, tok_desc(cur(p)->kind));
        if (k == T_IDENT)
            die_at(cur(p)->line, "%s 这里应该是 标识符，实际是 %s"
                   "（如果本来写的是个名字，看看它是不是被 define 换掉了）",
                   where, tok_desc(cur(p)->kind));
        die_at(cur(p)->line, "%s 这里应该是 %s，实际是 %s",
               where, tok_desc(k), tok_desc(cur(p)->kind));
    }
    return adv(p);
}

static int is_type_tok(TokKind k) {
    switch (k) {
    case T_KW_INT: case T_KW_FLOAT: case T_KW_STR: case T_KW_BOOL:
    case T_KW_LIST: case T_KW_DICT: case T_KW_VOID:
    case T_KW_I8:  case T_KW_I16: case T_KW_I32: case T_KW_I64:
    case T_KW_U8:  case T_KW_U16: case T_KW_U32: case T_KW_U64:
    case T_KW_CHAR: case T_KW_SHORT: case T_KW_LONG: case T_KW_DOUBLE:
    case T_KW_UNSIGNED: case T_KW_SIGNED:
        return 1;
    default:
        return 0;
    }
}

/* 从当前位置的第 off 个 token 起试着读一个类型名。
   读到了返回消耗的 token 数并写 *out；读不到返回 0。
   返回 0 的典型情况：`unsigned 42` 里的 unsigned 是字面量修饰，不是类型。 */
static int scan_type_(Parser *p, int off, Type *out);

/* 基础类型读完，后面每跟一个 `list` / `dict` 就套一层 */
static int scan_type(Parser *p, int off, Type *out) {
    int used = scan_type_(p, off, out);
    if (used <= 0) return used;
    for (;;) {
        TokKind k = peek(p, off + used)->kind;
        if (k == T_KW_LIST) { if (out) *out = list_of(*out); used++; continue; }
        if (k == T_KW_DICT) { if (out) *out = dict_of(*out); used++; continue; }
        break;
    }
    return used;
}

static int scan_type_(Parser *p, int off, Type *out) {
    int i = off;
    int uns = 0, sgnd = 0;
    TokKind k;

    while (peek(p, i)->kind == T_KW_UNSIGNED || peek(p, i)->kind == T_KW_SIGNED) {
        if (peek(p, i)->kind == T_KW_UNSIGNED) uns = 1;
        else sgnd = 1;
        i++;
    }
    k = peek(p, i)->kind;

    if (k == T_KW_STR || k == T_KW_BOOL || k == T_KW_LIST || k == T_KW_DICT || k == T_KW_VOID) {
        if (uns || sgnd) return 0;
        if (out) *out = (k == T_KW_STR) ? TY_STR : (k == T_KW_BOOL) ? TY_BOOL
                     : (k == T_KW_LIST) ? TY_LIST : (k == T_KW_DICT) ? TY_DICT : TY_VOID;
        return i - off + 1;
    }
    if (k == T_KW_FLOAT) {
        if (uns || sgnd) return 0;
        if (out) *out = TY_F32;
        return i - off + 1;
    }
    if (k == T_KW_DOUBLE) {
        if (uns || sgnd) return 0;
        if (out) *out = TY_F64;
        return i - off + 1;
    }
    if (k == T_KW_LONG) {
        i++;
        if (peek(p, i)->kind == T_KW_DOUBLE) {     /* long double */
            if (uns || sgnd) return 0;
            if (out) *out = TY_F80;
            return i - off + 1;
        }
        if (peek(p, i)->kind == T_KW_LONG) i++;    /* long long */
        if (peek(p, i)->kind == T_KW_INT) i++;     /* long long int */
        if (out) *out = uns ? TY_U64 : TY_I64;
        return i - off;
    }
    if (k == T_KW_SHORT) {
        i++;
        if (peek(p, i)->kind == T_KW_INT) i++;
        if (out) *out = uns ? TY_U16 : TY_I16;
        return i - off;
    }
    if (k == T_KW_CHAR) {
        i++;
        if (out) *out = uns ? TY_U8 : TY_I8;
        return i - off;
    }
    if (k == T_KW_INT) {
        i++;
        if (out) *out = uns ? TY_U32 : TY_I32;
        return i - off;
    }
    if (k >= T_KW_I8 && k <= T_KW_U64) {
        static const Type fixed_i[4] = { TY_I8, TY_I16, TY_I32, TY_I64 };
        static const Type fixed_u[4] = { TY_U8, TY_U16, TY_U32, TY_U64 };
        int isu = (k >= T_KW_U8);
        int idx = isu ? (int)(k - T_KW_U8) : (int)(k - T_KW_I8);
        if (uns && isu) return 0;      /* unsigned uint8 说不通 */
        if (sgnd && !isu) return 0;    /* signed int8 也多余 */
        if (out) *out = isu ? fixed_u[idx] : fixed_i[idx];
        return i - off + 1;
    }
    /* 用户定义的类型：class 的名字。后面必须跟一个变量名，才算类型，
       避免把 `a.b = 1` 里的 a 当成类型 */
    if (!uns && !sgnd && k == T_IDENT &&
        (peek(p, i + 1)->kind == T_IDENT || peek(p, i + 1)->kind == T_KW_LIST ||
         peek(p, i + 1)->kind == T_KW_DICT)) {
        if (out) *out = class_ty_ref(peek(p, i)->text, peek(p, i)->line);
        return i - off + 1;
    }
    if (uns || sgnd) {
        /* 只有 unsigned / signed，后面直接跟变量名：当 unsigned int / int 用 */
        if (peek(p, i)->kind == T_IDENT) {
            if (out) *out = uns ? TY_U32 : TY_I32;
            return i - off;
        }
        return 0;
    }
    return 0;
}

static Type parse_type(Parser *p, const char *where) {
    Type t;
    int used = scan_type(p, 0, &t);
    if (used <= 0)
        die_at(cur(p)->line, "%s 这里需要一个类型（int / long / double / uint8 … str / bool / list / dict / void），实际是 %s",
               where, tok_desc(cur(p)->kind));
    while (used-- > 0) adv(p);
    return t;
}

static Expr *parse_expr(Parser *p);
static Stmt *parse_stmt(Parser *p);
static Stmt *parse_block(Parser *p);

/* 把 token 在源码里占的那段原文抄出来（浮点字面量要保留原始写法）。
   源码指针从 Parser 里拿：不能用一个全局变量，因为扫描 import 的模块时
   会临时去词法分析别的文件（那些源码缓冲区后面就被 free 了）。 */
static char *src_slice(const Parser *p, const Token *t) {
    size_t n = (size_t)(t->end - t->off);
    char *b = (char *)xmalloc(n + 1);
    if (!p->src) {
        b[0] = '\0';
        return b;
    }
    if (n) memcpy(b, p->src + t->off, n);
    b[n] = '\0';
    return b;
}

/* ---- 原子 ---- */

static Expr *parse_primary(Parser *p) {
    Token *t = cur(p);
    switch (t->kind) {
    case T_INT_LIT: {
        Expr *e = new_expr(E_INT, t->line);
        e->ival = t->ival;
        e->ulit = t->u64;
        adv(p);
        return e;
    }
    case T_FLOAT_LIT: {
        Expr *e = new_expr(E_FLOAT, t->line);
        e->fval = t->fval;
        e->raw = src_slice(p, t);
        adv(p);
        return e;
    }
    case T_STR_LIT: {
        Expr *e = new_expr(E_STR, t->line);
        e->sval = t->text;
        adv(p);
        return e;
    }
    case T_KW_TRUE:
    case T_KW_FALSE: {
        Expr *e = new_expr(E_BOOL, t->line);
        e->bval = (t->kind == T_KW_TRUE);
        adv(p);
        return e;
    }
    case T_KW_NULL: {
        Expr *e = new_expr(E_NULL, t->line);
        adv(p);
        return e;
    }
    case T_IDENT: {
        Expr *e;
        char *name = t->text;
        adv(p);
        e = new_expr(E_IDENT, t->line);
        e->sval = name;
        return e;
    }
    case T_LPAREN: {
        Expr *e;
        adv(p);
        e = parse_expr(p);
        expect(p, T_RPAREN, "括号表达式");
        return e;
    }
    case T_LBRACKET: {
        Expr *e = new_expr(E_LIST, t->line);
        int cap = 0;
        adv(p);
        if (!check(p, T_RBRACKET)) {
            for (;;) {
                Expr *item = parse_expr(p);
                if (e->nitems == cap) {
                    cap = cap ? cap * 2 : 4;
                    e->items = (Expr **)xrealloc(e->items, (size_t)cap * sizeof(Expr *));
                }
                e->items[e->nitems++] = item;
                if (!accept(p, T_COMMA)) break;
                if (check(p, T_RBRACKET)) break; /* 允许尾逗号 */
            }
        }
        expect(p, T_RBRACKET, "列表字面量");
        return e;
    }
    case T_LBRACE: {
        Expr *e = new_expr(E_DICT, t->line);
        int cap = 0;
        adv(p);
        if (!check(p, T_RBRACE)) {
            for (;;) {
                Expr *k = parse_expr(p);
                Expr *v;
                expect(p, T_COLON, "字典的键值对（写成 键: 值）");
                v = parse_expr(p);
                if (e->nitems == cap) {
                    cap = cap ? cap * 2 : 4;
                    e->items = (Expr **)xrealloc(e->items, (size_t)cap * sizeof(Expr *));
                    e->vals = (Expr **)xrealloc(e->vals, (size_t)cap * sizeof(Expr *));
                }
                e->items[e->nitems++] = k;
                e->vals[e->nvals++] = v;
                if (!accept(p, T_COMMA)) break;
                if (check(p, T_RBRACE)) break; /* 允许尾逗号 */
            }
        }
        expect(p, T_RBRACE, "字典字面量");
        return e;
    }
    default:
        die_at(t->line, "这里需要一个表达式，实际是 %s", tok_desc(t->kind));
    }
    return NULL;
}

/* ---- 后缀：调用、下标 ---- */

static void call_add_arg(Expr *call, char *name, Expr *val) {
    call->args = (Arg *)xrealloc(call->args, (size_t)(call->nargs + 1) * sizeof(Arg));
    call->args[call->nargs].name = name;
    call->args[call->nargs].val = val;
    call->nargs++;
}

static Expr *parse_postfix(Parser *p) {
    Expr *e = parse_primary(p);
    for (;;) {
        if (check(p, T_LPAREN)) {
            Expr *call = new_expr(E_CALL, cur(p)->line);
            call->callee = e;
            adv(p);
            if (!check(p, T_RPAREN)) {
                for (;;) {
                    char *argname = NULL;
                    /* 具名参数： name=expr */
                    if (check(p, T_IDENT) && peek(p, 1)->kind == T_ASSIGN) {
                        argname = cur(p)->text;
                        adv(p);
                        adv(p);
                    }
                    call_add_arg(call, argname, parse_expr(p));
                    if (!accept(p, T_COMMA)) break;
                    if (check(p, T_RPAREN)) break;
                }
            }
            expect(p, T_RPAREN, "函数调用的参数表");
            e = call;
            continue;
        }
        if (check(p, T_DOT)) {
            /* a.b：字段或方法。左半边是"模块别名"还是"实例"，到生成阶段再看符号表 */
            Expr *mem = new_expr(E_MEMBER, cur(p)->line);
            mem->a = e;
            adv(p);
            mem->sval = expect(p, T_IDENT, "'.' 后面")->text;
            e = mem;
            continue;
        }
        if (check(p, T_LBRACKET)) {
            Expr *idx = new_expr(E_INDEX, cur(p)->line);
            idx->a = e;
            adv(p);
            idx->b = parse_expr(p);
            expect(p, T_RBRACKET, "下标");
            e = idx;
            continue;
        }
        break;
    }
    return e;
}

/* ---- 幂（右结合），比一元运算符优先级高： -2**2 == -(2**2) ---- */

static Expr *parse_unary(Parser *p);

static Expr *parse_pow(Parser *p) {
    Expr *base = parse_postfix(p);
    if (check(p, T_POW)) {
        Token *t = adv(p);
        return mk_bin(T_POW, base, parse_unary(p), t->line);
    }
    return base;
}

static Expr *parse_unary(Parser *p) {
    Token *t = cur(p);

    /* unsigned 42 / unsigned -1 / unsigned 3.14：把字面量当无符号数 */
    if (t->kind == T_KW_UNSIGNED) {
        int neg = 0;
        Token *num;
        if (peek(p, 1)->kind == T_INT_LIT || peek(p, 1)->kind == T_FLOAT_LIT) {
            adv(p);
            num = adv(p);
        } else if (peek(p, 1)->kind == T_MINUS &&
                   (peek(p, 2)->kind == T_INT_LIT || peek(p, 2)->kind == T_FLOAT_LIT)) {
            adv(p); adv(p); adv(p);
            num = &p->t[p->i - 1];
            neg = 1;
        } else {
            die_at(t->line, "unsigned 后面要跟一个数字字面量（unsigned 42 / unsigned -1 / unsigned 3.14）；"
                            "当类型用请写 unsigned int x = ...");
            return NULL;
        }
        if (num->kind == T_INT_LIT) {
            Expr *e = new_expr(E_INT, num->line);
            e->ival = neg ? -num->ival : num->ival;
            e->ulit = 1;
            return e;
        } else {
            Expr *e = new_expr(E_FLOAT, num->line);
            e->fval = num->fval;
            if (e->fval < 0) e->fval = -e->fval;   /* 无符号：小数取绝对值 */
            e->raw = src_slice(p, num);
            return e;
        }
    }

    if (t->kind == T_MINUS || t->kind == T_PLUS || t->kind == T_BANG) {
        adv(p);
        return mk_un(t->kind, parse_unary(p), t->line);
    }
    return parse_pow(p);
}

static Expr *parse_mul(Parser *p) {
    Expr *left = parse_unary(p);
    for (;;) {
        TokKind k = cur(p)->kind;
        if (k == T_STAR || k == T_SLASH || k == T_DSLASH || k == T_PERCENT) {
            Token *t = adv(p);
            left = mk_bin(k, left, parse_unary(p), t->line);
        } else {
            break;
        }
    }
    return left;
}

static Expr *parse_add(Parser *p) {
    Expr *left = parse_mul(p);
    for (;;) {
        TokKind k = cur(p)->kind;
        if (k == T_PLUS || k == T_MINUS) {
            Token *t = adv(p);
            left = mk_bin(k, left, parse_mul(p), t->line);
        } else {
            break;
        }
    }
    return left;
}

static int is_cmp(TokKind k) {
    return k == T_LT || k == T_LE || k == T_GT || k == T_GE || k == T_EQ || k == T_NE;
}

/* 比较，支持连写： 1 < x <= 10 */
static Expr *parse_cmp(Parser *p) {
    Expr *first = parse_add(p);
    if (!is_cmp(cur(p)->kind)) return first;
    {
        Expr *e = new_expr(E_CHAIN, cur(p)->line);
        int cap = 4;
        e->items = (Expr **)xmalloc((size_t)cap * sizeof(Expr *));
        e->ops = (TokKind *)xmalloc((size_t)cap * sizeof(TokKind));
        e->items[e->nitems++] = first;
        while (is_cmp(cur(p)->kind)) {
            TokKind op = adv(p)->kind;
            if (e->nitems == cap) {
                cap *= 2;
                e->items = (Expr **)xrealloc(e->items, (size_t)cap * sizeof(Expr *));
                e->ops = (TokKind *)xrealloc(e->ops, (size_t)cap * sizeof(TokKind));
            }
            e->ops[e->nops++] = op;
            e->items[e->nitems++] = parse_add(p);
        }
        e->line = e->items[0]->line;
        /* 只有一个比较符就是普通二元运算，不必套一层链式结构 */
        if (e->nops == 1) return mk_bin(e->ops[0], e->items[0], e->items[1], e->line);
        return e;
    }
}

/* not 比 and 高，比比较低 */
static Expr *parse_not(Parser *p) {
    if (check(p, T_KW_NOT)) {
        Token *t = adv(p);
        return mk_un(T_KW_NOT, parse_not(p), t->line);
    }
    return parse_cmp(p);
}

static Expr *parse_and(Parser *p) {
    Expr *left = parse_not(p);
    for (;;) {
        if (check(p, T_KW_AND)) {
            Token *t = adv(p);
            left = mk_bin(T_KW_AND, left, parse_not(p), t->line);
        } else if (check(p, T_KW_NOT)) {
            /* 两个操作数之间必须有运算符：`a not b` 猜不出用户要 and 还是 or，直接报错 */
            die_at(cur(p)->line, "两个操作数之间缺少运算符：`not` 前面要写 and 或 or（「并且不是」写 and not）");
        } else {
            break;
        }
    }
    return left;
}

static Expr *parse_or(Parser *p) {
    Expr *left = parse_and(p);
    while (check(p, T_KW_OR)) {
        Token *t = adv(p);
        left = mk_bin(T_KW_OR, left, parse_and(p), t->line);
    }
    return left;
}

static Expr *parse_expr(Parser *p) { return parse_or(p); }

/* ---- 语句 ---- */

static void stmt_list_push(Stmt ***arr, int *n, int *cap, Stmt *s) {
    if (*n == *cap) {
        *cap = *cap ? *cap * 2 : 8;
        *arr = (Stmt **)xrealloc(*arr, (size_t)(*cap) * sizeof(Stmt *));
    }
    (*arr)[(*n)++] = s;
}

static Stmt *parse_block(Parser *p) {
    Stmt *blk = new_stmt(S_BLOCK, cur(p)->line);
    int cap = 0;
    expect(p, T_LBRACE, "语句块");
    while (!check(p, T_RBRACE)) {
        if (check(p, T_EOF)) die_at(cur(p)->line, "语句块 { 没有闭合");
        stmt_list_push(&blk->stmts, &blk->nstmts, &cap, parse_stmt(p));
    }
    expect(p, T_RBRACE, "语句块");
    return blk;
}

static Stmt *parse_import(Parser *p) {
    Stmt *s = new_stmt(S_IMPORT, cur(p)->line);
    adv(p); /* import */
    s->mod = expect(p, T_IDENT, "import 后面")->text;
    if (accept(p, T_KW_AS)) s->alias = expect(p, T_IDENT, "as 后面")->text;
    else s->alias = s->mod;
    return s;
}

static Stmt *parse_decl(Parser *p) {
    Stmt *s = new_stmt(S_DECL, cur(p)->line);
    int cap = 0;
    s->decl_type = parse_type(p, "变量声明");
    if (s->decl_type == TY_VOID) die_at(s->line, "不能声明 void 类型的变量");
    for (;;) {
        Token *name = expect(p, T_IDENT, "变量声明");
        Expr *init = NULL;
        if (accept(p, T_ASSIGN)) init = parse_expr(p);
        if (s->ndecl == cap) {
            cap = cap ? cap * 2 : 2;
            s->dnames = (char **)xrealloc(s->dnames, (size_t)cap * sizeof(char *));
            s->dinits = (Expr **)xrealloc(s->dinits, (size_t)cap * sizeof(Expr *));
        }
        s->dnames[s->ndecl] = name->text;
        s->dinits[s->ndecl] = init;
        s->ndecl++;
        if (!accept(p, T_COMMA)) break;
    }
    return s;
}

static int is_literal(Expr *e) {
    if (e->kind == E_UN && (e->op == T_MINUS || e->op == T_PLUS))
        return e->a && (e->a->kind == E_INT || e->a->kind == E_FLOAT);
    return e->kind == E_INT || e->kind == E_FLOAT || e->kind == E_STR ||
           e->kind == E_BOOL || e->kind == E_NULL;
}

/* 形参的四种身份（对齐 Python 的 / 和 * 那套） */
#define PK_POS     0   /* 普通参数：位置、关键字都行 */
#define PK_POSONLY 1   /* '/' 前面的：只能按位置传 */
#define PK_KWONLY  2   /* '*' 后面的：只能按关键字传 */
#define PK_VARARGS 3   /* *args：把多余的位置实参收成一个 list */

static Stmt *parse_def(Parser *p, const char *ctor_name) {
    Stmt *s = new_stmt(S_DEF, cur(p)->line);
    adv(p); /* def */

    /* 构造函数：def Point(...) —— 名字等于类名、返回类型省略（等价于 def void Point(...)） */
    if (ctor_name && check(p, T_IDENT) && !strcmp(cur(p)->text, ctor_name) &&
        peek(p, 1)->kind == T_LPAREN) {
        s->ret_type = TY_VOID;
        s->is_ctor = 1;
        s->fname = adv(p)->text;
    } else {
        s->ret_type = parse_type(p, "def 的返回类型");
        s->fname = expect(p, T_IDENT, "def 的函数名")->text;
        if (ctor_name && !strcmp(s->fname, ctor_name)) {
            if (s->ret_type != TY_VOID)
                die_at(s->line, "构造函数 '%s' 不能有返回类型（写成 def %s(...) 或 def void %s(...)）",
                       ctor_name, ctor_name, ctor_name);
            s->is_ctor = 1;
        }
    }
    expect(p, T_LPAREN, "函数参数表");
    s->vararg = -1;
    if (!check(p, T_RPAREN)) {
        int cap = 0;
        int konly = 0, slash_done = 0, seen_default_pos = 0;
        for (;;) {
            /* '/'：它前面的形参只能按位置传 */
            if (check(p, T_SLASH)) {
                Token *tk = adv(p);
                int q;
                if (slash_done) die_at(tk->line, "'/' 只能写一次");
                if (konly) die_at(tk->line, "'/' 要写在 '*' 前面");
                if (s->nparams == 0) die_at(tk->line, "'/' 前面至少要有一个参数（它标的是它前面那些）");
                for (q = 0; q < s->nparams; q++) s->pkinds[q] = PK_POSONLY;
                slash_done = 1;
                if (!accept(p, T_COMMA)) break;
                continue;
            }
            /* '*'：单独的 * 表示后面全是强制关键字参数；*args 收多余的位置实参 */
            if (check(p, T_STAR)) {
                Token *tk = adv(p);
                if (konly) die_at(tk->line, "'*' 只能写一次");
                konly = 1;
                if (check(p, T_IDENT) && (peek(p, 1)->kind == T_COMMA || peek(p, 1)->kind == T_RPAREN)) {
                    Token *pn = adv(p);
                    if (s->vararg >= 0) die_at(pn->line, "只能有一个 *args");
                    if (s->nparams == cap) {
                        cap = cap ? cap * 2 : 4;
                        s->ptypes = (Type *)xrealloc(s->ptypes, (size_t)cap * sizeof(Type));
                        s->pnames = (char **)xrealloc(s->pnames, (size_t)cap * sizeof(char *));
                        s->pdefaults = (Expr **)xrealloc(s->pdefaults, (size_t)cap * sizeof(Expr *));
                        s->pkinds = (unsigned char *)xrealloc(s->pkinds, (size_t)cap);
                    }
                    s->ptypes[s->nparams] = TY_LIST;
                    s->pnames[s->nparams] = pn->text;
                    s->pdefaults[s->nparams] = NULL;
                    s->pkinds[s->nparams] = PK_VARARGS;
                    s->vararg = s->nparams;
                    s->nparams++;
                } else if (!check(p, T_COMMA) && !check(p, T_RPAREN)) {
                    die_at(tk->line, "'*' 后面要么直接跟 ',' 或 ')'（表示后面全是强制关键字参数），"
                                     "要么跟一个名字（*args 收多余的位置实参）；不要写类型");
                }
                if (!accept(p, T_COMMA)) break;
                continue;
            }
            if (check(p, T_POW)) {
                die_at(cur(p)->line, "**kwargs 还不支持：P 没有字典类型，装不下\"名字 -> 值\"。"
                                    "要收多余的关键字实参，只能把参数名一个个写出来");
            }
            {
                Type pt = parse_type(p, "参数类型");
                Token *pn = expect(p, T_IDENT, "参数名");
                Expr *def = NULL;
                if (pt == TY_VOID) die_at(pn->line, "参数不能是 void 类型");
                if (accept(p, T_ASSIGN)) {
                    def = parse_expr(p);
                    if (!is_literal(def))
                        die_at(def->line, "参数的默认值只能是字面量（数字 / 字符串 / true / false / NULL）");
                }
                if (!konly) {
                    if (def) seen_default_pos = 1;
                    else if (seen_default_pos)
                        die_at(pn->line, "参数 '%s' 没有默认值，但它前面已经有带默认值的参数了"
                                        "（位置参数的默认值只能从右往左连续给；想随便给就放到 '*' 后面）", pn->text);
                }
                if (s->nparams == cap) {
                    cap = cap ? cap * 2 : 4;
                    s->ptypes = (Type *)xrealloc(s->ptypes, (size_t)cap * sizeof(Type));
                    s->pnames = (char **)xrealloc(s->pnames, (size_t)cap * sizeof(char *));
                    s->pdefaults = (Expr **)xrealloc(s->pdefaults, (size_t)cap * sizeof(Expr *));
                    s->pkinds = (unsigned char *)xrealloc(s->pkinds, (size_t)cap);
                }
                s->ptypes[s->nparams] = pt;
                s->pnames[s->nparams] = pn->text;
                s->pdefaults[s->nparams] = def;
                s->pkinds[s->nparams] = konly ? PK_KWONLY : PK_POS;
                s->nparams++;
            }
            if (!accept(p, T_COMMA)) break;
        }
    }
    expect(p, T_RPAREN, "函数参数表");
    s->fbody = parse_block(p);
    return s;
}

static void field_push(Stmt *s, const char *name, Type t, Expr *init, int line) {
    s->fields = (Field *)xrealloc(s->fields, (size_t)(s->nfields + 1) * sizeof(Field));
    s->fields[s->nfields].name = (char *)name;
    s->fields[s->nfields].type = t;
    s->fields[s->nfields].init = init;
    s->fields[s->nfields].line = line;
    s->nfields++;
}

/* class Point { int64 x; int64 y; def Point(int64 x, int64 y){...} def int64 len(){...} } */
static Stmt *parse_class(Parser *p) {
    Stmt *s = new_stmt(S_CLASS, cur(p)->line);
    int cap = 0;
    adv(p); /* class */
    s->cls_name = expect(p, T_IDENT, "class 后面")->text;
    if (accept(p, T_LPAREN)) {
        s->cls_parent = expect(p, T_IDENT, "class 的父类名")->text;
        if (accept(p, T_COMMA))
            die_at(s->line, "P 只支持单继承：class %s(%s) 这样写一个父类就够了", s->cls_name, s->cls_parent);
        expect(p, T_RPAREN, "class 的父类后面的 ')'");
    }
    expect(p, T_LBRACE, "class 的 {");
    while (!check(p, T_RBRACE)) {
        if (check(p, T_EOF)) die_at(cur(p)->line, "class '%s' 的 { 没有闭合", s->cls_name);
        if (check(p, T_KW_DEF)) {
            Stmt *m = parse_def(p, s->cls_name);
            if (s->nmethods == cap) {
                cap = cap ? cap * 2 : 4;
                s->methods = (Stmt **)xrealloc(s->methods, (size_t)cap * sizeof(Stmt *));
            }
            s->methods[s->nmethods++] = m;
            continue;
        }
        /* 字段： [static] 类型 名字 [= 初值] [, 名字 [= 初值]] ... */
        {
            int is_static = 0;
            if (check(p, T_KW_STATIC)) {
                adv(p);
                is_static = 1;
            }
            if (is_type_tok(cur(p)->kind) ||
                (check(p, T_IDENT) && (peek(p, 1)->kind == T_IDENT || peek(p, 1)->kind == T_KW_LIST ||
                                       peek(p, 1)->kind == T_KW_DICT))) {
                Type ft;
                int used = scan_type(p, 0, &ft);
                if (used <= 0)
                    die_at(cur(p)->line, "class 的字段这里需要一个类型，实际是 %s", tok_desc(cur(p)->kind));
                while (used-- > 0) adv(p);
                if (ft == TY_VOID) die_at(cur(p)->line, "字段不能是 void 类型");
                for (;;) {
                    Token *nm = expect(p, T_IDENT, "字段名");
                    Expr *init = NULL;
                    if (accept(p, T_ASSIGN)) init = parse_expr(p);
                    field_push(s, nm->text, ft, init, nm->line);
                    s->fields[s->nfields - 1].is_static = is_static;
                    if (!accept(p, T_COMMA)) break;
                }
                while (check(p, T_SEMI)) adv(p);
                continue;
            }
            if (is_static)
                die_at(cur(p)->line, "static 后面要跟一个字段声明（static double PI = 3.14;）");
        }
        die_at(cur(p)->line, "class '%s' 里只能写字段（int64 x;）和方法（def ...），实际是 %s",
               s->cls_name, tok_desc(cur(p)->kind));
    }
    expect(p, T_RBRACE, "class 的 }");
    return s;
}

static Stmt *parse_try(Parser *p) {
    Stmt *s = new_stmt(S_TRY, cur(p)->line);
    int ccap = 0;
    int i;

    adv(p); /* try */
    s->try_body = parse_block(p);

    while (check(p, T_KW_EXCEPT)) {
        char *ty = NULL, *var = NULL;
        adv(p); /* except */
        if (!check(p, T_LBRACE)) {
            ty = expect(p, T_IDENT, "except 后面")->text;
            if (accept(p, T_KW_AS)) var = expect(p, T_IDENT, "as 后面")->text;
        }
        if (s->ncatches == ccap) {
            ccap = ccap ? ccap * 2 : 4;
            s->catch_types = (char **)xrealloc(s->catch_types, (size_t)ccap * sizeof(char *));
            s->catch_vars = (char **)xrealloc(s->catch_vars, (size_t)ccap * sizeof(char *));
            s->catch_bodies = (Stmt **)xrealloc(s->catch_bodies, (size_t)ccap * sizeof(Stmt *));
        }
        s->catch_types[s->ncatches] = ty;
        s->catch_vars[s->ncatches] = var;
        s->catch_bodies[s->ncatches] = parse_block(p);
        s->ncatches++;
    }

    if (check(p, T_KW_FINALLY)) {
        adv(p);
        s->finally_body = parse_block(p);
    }

    if (s->ncatches == 0 && !s->finally_body)
        die_at(s->line, "try 后面至少要有一个 except 或 finally");
    for (i = 0; i + 1 < s->ncatches; i++)
        if (!s->catch_types[i])
            die_at(s->line, "裸 except { } 要写在最后一个（它接住所有剩下的异常）");
    return s;
}

static Stmt *parse_if(Parser *p) {
    Stmt *s = new_stmt(S_IF, cur(p)->line);
    int cap = 0;
    adv(p); /* if */
    expect(p, T_LPAREN, "if 后面");
    {
        Expr *c = parse_expr(p);
        expect(p, T_RPAREN, "if 条件");
        if (s->nbranch == cap) {
            cap = cap ? cap * 2 : 2;
            s->conds = (Expr **)xrealloc(s->conds, (size_t)cap * sizeof(Expr *));
            s->bodies = (Stmt **)xrealloc(s->bodies, (size_t)cap * sizeof(Stmt *));
        }
        s->conds[s->nbranch] = c;
        s->bodies[s->nbranch] = parse_block(p);
        s->nbranch++;
    }
    while (check(p, T_KW_ELIF)) {
        adv(p);
        expect(p, T_LPAREN, "elif 后面");
        {
            Expr *c = parse_expr(p);
            expect(p, T_RPAREN, "elif 条件");
            if (s->nbranch == cap) {
                cap = cap ? cap * 2 : 2;
                s->conds = (Expr **)xrealloc(s->conds, (size_t)cap * sizeof(Expr *));
                s->bodies = (Stmt **)xrealloc(s->bodies, (size_t)cap * sizeof(Stmt *));
            }
            s->conds[s->nbranch] = c;
            s->bodies[s->nbranch] = parse_block(p);
            s->nbranch++;
        }
    }
    if (accept(p, T_KW_ELSE)) {
        if (check(p, T_KW_IF)) s->els = parse_if(p); /* else if (...) */
        else s->els = parse_block(p);                /* else { ... } */
    }
    return s;
}

static Stmt *parse_while(Parser *p) {
    Stmt *s = new_stmt(S_WHILE, cur(p)->line);
    adv(p); /* while */
    expect(p, T_LPAREN, "while 后面");
    if (check(p, T_RPAREN)) die_at(cur(p)->line, "while 的条件不能为空；要写死循环请显式写 while(true)");
    s->cond = parse_expr(p);
    expect(p, T_RPAREN, "while 条件");
    s->body = parse_block(p);
    return s;
}

/* ---- RunC：照着 GCC 内联汇编的写法，把 C 代码塞进当前函数体 ----

     RunC("printf(\"%lld\", %[v]);", : : "r" v);

   段结构（和 GCC 的 asm 一模一样）：
     RunC( 模板 , : 输出 , : 输入 , : 破坏项 ) [volatile] ;

   约束串： "=r" 只写 / "+r" 读写 / "r" 输入 / "m" 内存 / "g" 通用
   操作数两种写法都认："r" x   或   [x] "r" (x)
*/
static void runc_push_operand(Stmt *s, const char *name, const char *constr, Expr *v, int line, int section) {
    int i;
    char prefix;
    if (!name || !*name)
        die_at(line, "RunC 的操作数缺符号名：模板里的 %%[名字] 要引用它");
    if (!constr || !*constr)
        die_at(line, "RunC 的约束串不能是空字符串");
    prefix = constr[0];
    if (section == 1 && prefix != '=' && prefix != '+')
        die_at(line, "RunC 第一段是输出，约束串要用 \"=...\" 或 \"+...\" 开头，实际写的是 \"%s\"", constr);
    if (section == 2 && (prefix == '=' || prefix == '+'))
        die_at(line, "RunC 第二段是输入，%s 这种写回约束只能放第一段", constr);
    if (prefix == '=' || prefix == '+') {
        if (v->kind != E_IDENT)
            die_at(line, "RunC 的输出 %s 必须绑一个变量（要能赋值），表达式不行", name);
    }
    for (i = 0; i < s->nops; i++)
        if (strcmp(s->ops[i].name, name) == 0)
            die_at(line, "RunC 里符号名 '%s' 出现了两次，%%[%s] 指向哪份副本说不清", name, name);
    s->ops = (Operand *)xrealloc(s->ops, sizeof(Operand) * (size_t)(s->nops + 1));
    s->ops[s->nops].name = xstrdup(name);
    s->ops[s->nops].constr = xstrdup(constr);
    s->ops[s->nops].value = v;
    s->ops[s->nops].line = line;
    s->ops[s->nops].section = section;
    s->nops++;
}

/* 一个 ':' 段后面的操作数（输出段或输入段） */
static void runc_parse_operands(Parser *p, Stmt *s, int section) {
    while (!check(p, T_COLON) && !check(p, T_RPAREN) && !check(p, T_EOF)) {
        int line = cur(p)->line;
        char *name = NULL;
        char *constr;
        Expr *v;
        if (check(p, T_LBRACKET)) {
            /* GCC 原生写法：[名字] "约束" (表达式) */
            adv(p);
            if (!check(p, T_IDENT)) die_at(line, "RunC 的 '[' 后面要写符号名");
            name = adv(p)->text;
            expect(p, T_RBRACKET, "RunC 的符号名");
            if (!check(p, T_STR_LIT)) die_at(line, "RunC 的 [名字] 后面要紧跟约束串，比如 \"r\"");
            constr = adv(p)->text;
            if (!check(p, T_LPAREN)) die_at(line, "RunC 的 [名字] \"约束\" 后面要跟 (表达式)");
            adv(p);
            v = parse_expr(p);
            expect(p, T_RPAREN, "RunC 的操作数表达式");
        } else {
            if (!check(p, T_STR_LIT)) die_at(line, "RunC 的操作数要以约束串开头，比如 \"r\" x");
            constr = adv(p)->text;
            if (!check(p, T_IDENT))
                die_at(line, "RunC 的约束串后面要写变量名（表达式先赋值给一个变量再绑）");
            name = adv(p)->text;
            v = new_expr(E_IDENT, line);
            v->sval = name;
        }
        runc_push_operand(s, name, constr, v, line, section);
        if (!accept(p, T_COMMA)) break;
    }
}

static Stmt *parse_runc(Parser *p) {
    int section = 0;
    Stmt *s = new_stmt(S_RUNC, cur(p)->line);
    adv(p); /* RunC */
    expect(p, T_LPAREN, "RunC 后面");
    if (!check(p, T_STR_LIT))
        die_at(cur(p)->line, "RunC 的第一个参数必须是字符串字面量（C 代码模板），编译期就要拿到原文");
    s->ccode = adv(p)->text;
    accept(p, T_COMMA); /* GCC 原版模板后面不写逗号，这里两种都容忍 */
    while (check(p, T_COLON)) {
        adv(p);
        section++;
        if (section > 3)
            die_at(s->line, "RunC 最多三段（输出 : 输入 : 破坏项），这一段不知道该算什么");
        if (section == 3) {
            while (check(p, T_STR_LIT)) {
                s->clobbers = (char **)xrealloc(s->clobbers, sizeof(char *) * (size_t)(s->nclobbers + 1));
                s->clobbers[s->nclobbers++] = adv(p)->text;
                if (!accept(p, T_COMMA)) break;
            }
            if (check(p, T_COLON))
                die_at(s->line, "RunC 的破坏项是最后一段，后面不能再有 ':'");
        } else {
            runc_parse_operands(p, s, section);
        }
    }
    expect(p, T_RPAREN, "RunC 的小括号");
    if (check(p, T_KW_VOLATILE)) {
        s->is_volatile = 1;
        adv(p);
    }
    return s;
}

static Stmt *parse_stmt(Parser *p) {
    Token *t = cur(p);
    Stmt *s;

    /* 语句末尾的分号可有可无，统一在这里吃掉 */
    switch (t->kind) {
    case T_SEMI:
        adv(p);
        return new_stmt(S_BLOCK, t->line); /* 空语句 */

    case T_KW_IMPORT:
        s = parse_import(p);
        break;
    case T_KW_DEF:
        s = parse_def(p, NULL);
        return s; /* 函数体后面不跟分号也无所谓 */
    case T_KW_CLASS:
        s = parse_class(p);
        return s;
    case T_KW_IF:
        s = parse_if(p);
        return s;
    case T_KW_WHILE:
        s = parse_while(p);
        return s;
    case T_KW_TRY:
        s = parse_try(p);
        return s;
    case T_KW_RAISE:
        s = new_stmt(S_RAISE, t->line);
        adv(p);
        if (!check(p, T_SEMI) && !check(p, T_RBRACE) && !check(p, T_EOF))
            s->expr = parse_expr(p);
        break;
    case T_KW_RETURN: {
        s = new_stmt(S_RETURN, t->line);
        adv(p);
        if (!check(p, T_SEMI) && !check(p, T_RBRACE) && !check(p, T_EOF))
            s->expr = parse_expr(p);
        break;
    }
    case T_KW_BREAK:
        s = new_stmt(S_BREAK, t->line);
        adv(p);
        break;
    case T_KW_CONTINUE:
        s = new_stmt(S_CONTINUE, t->line);
        adv(p);
        break;
    case T_KW_RUNC:
        s = parse_runc(p);
        break;

    case T_LBRACE:
        return parse_block(p);
    default:
        if (is_type_tok(t->kind) ||
            (t->kind == T_IDENT && (peek(p, 1)->kind == T_IDENT || peek(p, 1)->kind == T_KW_LIST ||
                                    peek(p, 1)->kind == T_KW_DICT))) {
            Type dt;
            int used = scan_type(p, 0, &dt);
            if (used > 0 && peek(p, used)->kind == T_IDENT) {
                s = parse_decl(p);
                break;
            }
        }
        /* 类型不能写成 "模块.类名"：P 的类名在整个程序里唯一，直接裸用 */
        if (t->kind == T_IDENT && peek(p, 1)->kind == T_DOT &&
            peek(p, 2)->kind == T_IDENT && peek(p, 3)->kind == T_IDENT)
            die_at(t->line, "类型不要写成 '%s.%s'：类名 import 进来之后直接写 '%s'（P 的类名整个程序唯一）",
                   t->text, peek(p, 2)->text, peek(p, 2)->text);

        /* 赋值或表达式语句 */
        {
            Expr *e = parse_expr(p);
            if (accept(p, T_ASSIGN)) {
                s = new_stmt(S_ASSIGN, t->line);
                s->target = e;
                s->value = parse_expr(p);
            } else {
                s = new_stmt(S_EXPR, t->line);
                s->expr = e;
            }
        }
        break;
    }
    while (check(p, T_SEMI)) adv(p);
    return s;
}

static Stmt *parse_program(Parser *p) {
    Stmt *prog = new_stmt(S_BLOCK, 1);
    int cap = 0;
    while (!check(p, T_EOF))
        stmt_list_push(&prog->stmts, &prog->nstmts, &cap, parse_stmt(p));
    return prog;
}


/* ==========================================================================
 * 4b. --dump-ast：把语法树按固定格式打出来
 *
 * 这是自举对拍用的"标准答案"：pcc --dump-ast 和 pccp --dump-ast 的输出
 * 必须一字不差。格式只在这一个地方定义，改格式两边一起改。
 *
 * 一行一个节点，缩进 2 个空格一层，格式是：
 *     KIND [a] [b] [c] [n]
 *   a / b / c 是字符串字段（空就不打），n 是整数字段（-1 就不打），
 *   再下面缩进一层是它的子节点。
 * ======================================================================== */

static void d_pad(FILE *f, int ind) {
    int i;
    for (i = 0; i < ind; i++) fputc(' ', f);
}

static void d_ty(FILE *f, Type t) { fputs(type_name(t), f); }

static const char *pk_tag(int k) {
    switch (k) {
    case PK_POS:     return "pos";
    case PK_POSONLY: return "posonly";
    case PK_KWONLY:  return "kwonly";
    default:         return "varargs";
    }
}

static void d_expr(FILE *f, Expr *e, int ind);
static void d_stmt(FILE *f, Stmt *s, int ind);

static void d_esc(FILE *f, const char *s) {
    dump_escaped(f, s ? s : "", (int)strlen(s ? s : ""));
}

static void d_expr(FILE *f, Expr *e, int ind) {
    int i;
    d_pad(f, ind);
    if (!e) { fputs("E_NONE\n", f); return; }
    switch (e->kind) {
    case E_INT:
        fprintf(f, "E_INT %lld", e->ival);
        if (e->ulit) fputs(" u", f);
        fputc('\n', f);
        break;
    case E_FLOAT:
        fputs("E_FLOAT ", f);
        fputs(e->raw ? e->raw : "0", f);
        fputc('\n', f);
        break;
    case E_STR:
        if (e->sval && e->sval[0]) { fputs("E_STR ", f); d_esc(f, e->sval); }
        else fputs("E_STR", f);
        fputc('\n', f);
        break;
    case E_BOOL:
        fprintf(f, "E_BOOL %d\n", e->bval ? 1 : 0);
        break;
    case E_NULL:
        fputs("E_NULL\n", f);
        break;
    case E_IDENT:
        fprintf(f, "E_IDENT %s\n", e->sval);
        break;
    case E_MEMBER:
        fprintf(f, "E_MEMBER %s\n", e->sval);
        d_expr(f, e->a, ind + 2);
        break;
    case E_BIN:
        fprintf(f, "E_BIN %s\n", tok_name(e->op));
        d_expr(f, e->a, ind + 2);
        d_expr(f, e->b, ind + 2);
        break;
    case E_UN:
        fprintf(f, "E_UN %s\n", tok_name(e->op));
        d_expr(f, e->a, ind + 2);
        break;
    case E_INDEX:
        fputs("E_INDEX\n", f);
        d_expr(f, e->a, ind + 2);
        d_expr(f, e->b, ind + 2);
        break;
    case E_CALL:
        fprintf(f, "E_CALL %d\n", e->nargs);
        d_expr(f, e->callee, ind + 2);
        for (i = 0; i < e->nargs; i++) {
            d_pad(f, ind + 2);
            fprintf(f, "E_ARG %s\n", e->args[i].name ? e->args[i].name : "-");
            d_expr(f, e->args[i].val, ind + 4);
        }
        break;
    case E_CHAIN:
        fprintf(f, "E_CHAIN %d\n", e->nops);
        for (i = 0; i < e->nitems; i++) {
            d_expr(f, e->items[i], ind + 2);
            if (i < e->nops) {
                d_pad(f, ind + 2);
                fprintf(f, "E_OP %s\n", tok_name(e->ops[i]));
            }
        }
        break;
    case E_LIST:
        fprintf(f, "E_LIST %d\n", e->nitems);
        for (i = 0; i < e->nitems; i++) d_expr(f, e->items[i], ind + 2);
        break;
    case E_DICT:
        fprintf(f, "E_DICT %d\n", e->nitems);
        for (i = 0; i < e->nitems; i++) {
            d_pad(f, ind + 2);
            fputs("E_PAIR\n", f);
            d_expr(f, e->items[i], ind + 4);
            d_expr(f, e->vals[i], ind + 4);
        }
        break;
    }
}

static void d_stmt(FILE *f, Stmt *s, int ind) {
    int i;
    d_pad(f, ind);
    if (!s) { fputs("S_NONE\n", f); return; }
    switch (s->kind) {
    case S_BLOCK:
        fprintf(f, "S_BLOCK %d\n", s->nstmts);
        for (i = 0; i < s->nstmts; i++) d_stmt(f, s->stmts[i], ind + 2);
        break;
    case S_IMPORT:
        fprintf(f, "S_IMPORT %s %s\n", s->mod ? s->mod : "-", s->alias ? s->alias : "-");
        break;
    case S_DECL:
        fputs("S_DECL ", f);
        d_ty(f, s->decl_type);
        fputc('\n', f);
        for (i = 0; i < s->ndecl; i++) {
            d_pad(f, ind + 2);
            fprintf(f, "S_NAME %s\n", s->dnames[i]);
            if (s->dinits[i]) d_expr(f, s->dinits[i], ind + 4);
        }
        break;
    case S_ASSIGN:
        fputs("S_ASSIGN\n", f);
        d_expr(f, s->target, ind + 2);
        d_expr(f, s->value, ind + 2);
        break;
    case S_EXPR:
        fputs("S_EXPR\n", f);
        d_expr(f, s->expr, ind + 2);
        break;
    case S_IF:
        fprintf(f, "S_IF %d\n", s->nbranch);
        for (i = 0; i < s->nbranch; i++) {
            d_pad(f, ind + 2);
            fputs("S_COND\n", f);
            d_expr(f, s->conds[i], ind + 4);
            d_stmt(f, s->bodies[i], ind + 2);
        }
        if (s->els) {
            d_pad(f, ind + 2);
            fputs("S_ELSE\n", f);
            d_stmt(f, s->els, ind + 4);
        }
        break;
    case S_WHILE:
        fputs("S_WHILE\n", f);
        d_expr(f, s->cond, ind + 2);
        d_stmt(f, s->body, ind + 2);
        break;
    case S_RETURN:
        fputs("S_RETURN\n", f);
        if (s->expr) d_expr(f, s->expr, ind + 2);
        break;
    case S_BREAK:
        fputs("S_BREAK\n", f);
        break;
    case S_CONTINUE:
        fputs("S_CONTINUE\n", f);
        break;
    case S_DEF:
        fputs("S_DEF ", f);
        d_ty(f, s->ret_type);
        fprintf(f, " %s", s->fname ? s->fname : "-");
        if (s->is_ctor) fputs(" ctor", f);
        if (s->vararg >= 0) fprintf(f, " %d", s->vararg);
        fputc('\n', f);
        for (i = 0; i < s->nparams; i++) {
            d_pad(f, ind + 2);
            fputs("S_PARAM ", f);
            fputs(pk_tag(s->pkinds[i]), f);
            fputc(' ', f);
            d_ty(f, s->ptypes[i]);
            fprintf(f, " %s\n", s->pnames[i]);
            if (s->pdefaults[i]) d_expr(f, s->pdefaults[i], ind + 4);
        }
        d_stmt(f, s->fbody, ind + 2);
        break;
    case S_RUNC:
        fprintf(f, "S_RUNC %d\n", s->is_volatile);
        d_pad(f, ind + 2);
        fputs("S_CCODE ", f);
        d_esc(f, s->ccode);
        fputc('\n', f);
        for (i = 0; i < s->nops; i++) {
            d_pad(f, ind + 2);
            fprintf(f, "S_OP %s %s %d\n", s->ops[i].constr,
                    s->ops[i].name, s->ops[i].section);
            d_expr(f, s->ops[i].value, ind + 4);
        }
        for (i = 0; i < s->nclobbers; i++) {
            d_pad(f, ind + 2);
            fprintf(f, "S_CLOBBER %s\n", s->clobbers[i]);
        }
        break;
    case S_CLASS:
        fprintf(f, "S_CLASS %s %s %d\n", s->cls_name,
                s->cls_parent ? s->cls_parent : "-", s->nfields);
        for (i = 0; i < s->nfields; i++) {
            d_pad(f, ind + 2);
            fprintf(f, "S_FIELD %d ", s->fields[i].is_static);
            d_ty(f, s->fields[i].type);
            fprintf(f, " %s\n", s->fields[i].name);
            if (s->fields[i].init) d_expr(f, s->fields[i].init, ind + 4);
        }
        for (i = 0; i < s->nmethods; i++) d_stmt(f, s->methods[i], ind + 2);
        break;
    case S_TRY:
        fputs("S_TRY\n", f);
        d_pad(f, ind + 2);
        fputs("S_TRYBODY\n", f);
        d_stmt(f, s->try_body, ind + 4);
        for (i = 0; i < s->ncatches; i++) {
            d_pad(f, ind + 2);
            fprintf(f, "S_EXCEPT %s %s\n", s->catch_types[i] ? s->catch_types[i] : "-",
                    s->catch_vars[i] ? s->catch_vars[i] : "-");
            d_stmt(f, s->catch_bodies[i], ind + 4);
        }
        if (s->finally_body) {
            d_pad(f, ind + 2);
            fputs("S_FINALLY\n", f);
            d_stmt(f, s->finally_body, ind + 4);
        }
        break;
    case S_RAISE:
        fputs("S_RAISE\n", f);
        if (s->expr) d_expr(f, s->expr, ind + 2);
        break;
    }
}

/* 只做词法 + 语法，不展开 define、不加载 import：
   这一层只管"同样的 token 应该长出同样的树" */
static void dump_ast(const char *path) {
    char *src = read_file(path);
    Lexer L;
    Parser p;
    Stmt *prog;

    memset(&L, 0, sizeof L);
    L.src = src;
    L.len = strlen(src);
    L.line = 1;
    g_file = path;
    lex_all(&L);

    memset(&p, 0, sizeof p);
    p.t = L.toks;
    p.n = L.ntoks;
    p.i = 0;
    p.src = src;
    prog = parse_program(&p);
    d_stmt(stdout, prog, 0);
}

/* ==========================================================================
 * 5. 作用域与函数表
 * ======================================================================== */

typedef struct Var Var;
typedef struct Scope Scope;

struct Var {
    char *name;
    Type type;
    struct Var *next;
};

struct Scope {
    Var *vars;
    struct Scope *parent;
};

typedef struct Func Func;
typedef struct Module Module;

struct Func {
    char *name;
    Module *module;
    char *cname;      /* 生成的 C 符号名 */
    Type ret;
    Type *ptypes;
    char **pnames;
    Expr **pdefaults; /* 没有默认值就是 NULL */
    unsigned char *pkinds; /* 每个形参的 PK_* */
    int vararg;       /* *args 在形参表里的下标，没有就是 -1 */
    int nparams;
    Stmt *body;       /* NULL 表示内建函数（实现直接写在运行时 C 里） */
    char *path;       /* 定义所在的源文件，报错用 */
    int line;
    Class *owner;     /* 方法所属的类；普通函数是 NULL */
    int is_ctor;      /* 是不是构造函数 */
    Class *ctor_from; /* 继承来的构造函数：转发给这个祖先的构造函数 */
};

typedef struct {
    char *alias;
    Module *mod;
} Import;

struct Module {
    char *name;       /* 模块名，主程序是 "__main" */
    char *path;       /* 源文件路径；内建模块为 NULL */
    Func **funcs;
    int nfuncs;
    Import *imports;
    int nimports;
    Class **classes;
    int nclasses;
    int state;        /* 0 未加载 / 1 正在加载 / 2 加载完成 */
    Module *next;
};

/* ---------------------------------------------------------------- 类
 *
 *  类型编号 TY_CLASS_BASE + i 指向 g_slot_cls[i]。解析阶段只登记名字
 *（class_ty_ref），等整个程序（含 import 进来的库）都解析完了，
 *  add_class 才把编号绑到真正的类上；没绑上的，最后统一报"这个类型不存在"。
 */

struct Class {
    char *name;
    Module *mod;
    Type ty;
    Field *fields;    /* 实例字段 */
    int nfields;
    Field *statics;   /* static 字段：整个类共享一份 */
    int nstatics;
    Func **methods;   /* 不含构造函数，同名的按参数类型重载 */
    int nmethods;
    Func *ctor;       /* 构造函数：用户写的，或者从父类继承来的，或者默认的 */
    char *parent_name; /* class B(A) 里写的那个 A；解析完就绑到 parent */
    struct Class *parent;
    int ctor_synth;    /* 构造函数是从父类继承来的（只做一层转发） */
    int rtti_done;     /* 类型卡已经发过了（发射顺序用） */
    char *path;
    int line;
    struct Class *next;
};

static Class *g_classes = NULL;
static int g_nty_slots = 0;
static Class **g_slot_cls = NULL;
static char **g_slot_name = NULL;
static int *g_slot_line = NULL;
static const char **g_slot_file = NULL;

/* 解析阶段遇到一个类型名：已有就复用，没有就占个编号等后面绑定 */
static Type class_ty_ref(const char *name, int line) {
    int i;
    for (i = 0; i < g_nty_slots; i++)
        if (!strcmp(g_slot_name[i], name)) return (Type)(TY_CLASS_BASE + i);
    if (g_nty_slots >= TY_CLASS_LIMIT - TY_CLASS_BASE)
        die_at(line, "类太多了（上限 %d 个）", TY_CLASS_LIMIT - TY_CLASS_BASE);
    g_slot_cls = (Class **)xrealloc(g_slot_cls, (size_t)(g_nty_slots + 1) * sizeof(Class *));
    g_slot_name = (char **)xrealloc(g_slot_name, (size_t)(g_nty_slots + 1) * sizeof(char *));
    g_slot_line = (int *)xrealloc(g_slot_line, (size_t)(g_nty_slots + 1) * sizeof(int));
    g_slot_file = (const char **)xrealloc(g_slot_file, (size_t)(g_nty_slots + 1) * sizeof(const char *));
    g_slot_cls[g_nty_slots] = NULL;
    g_slot_name[g_nty_slots] = xstrdup(name);
    g_slot_line[g_nty_slots] = line;
    g_slot_file[g_nty_slots] = g_file;
    return (Type)(TY_CLASS_BASE + g_nty_slots++);
}

static Class *class_by_ty(Type t) {
    int i = (int)(t - TY_CLASS_BASE);
    if (i < 0 || i >= g_nty_slots) return NULL;
    return g_slot_cls[i];
}

static Class *find_class(const char *name) {
    Class *c;
    for (c = g_classes; c; c = c->next)
        if (!strcmp(c->name, name)) return c;
    return NULL;
}

/* 生成的 C 里类就是 struct P_<类名>，实例一律用指针（引用语义） */
static const char *class_c_type(Type t) {
    static char bufs[8][96];
    static int k = 0;
    Class *c = class_by_ty(t);
    k = (k + 1) % 8;
    snprintf(bufs[k], sizeof bufs[k], "struct P_%s *", c ? c->name : "unknown");
    return bufs[k];
}

static const char *class_type_name(Type t) {
    static char bufs[8][96];
    static int k = 0;
    Class *c = class_by_ty(t);
    const char *nm = NULL;
    /* 只做了语法、还没跑建类那一趟时（比如 --dump-ast），类定义槽里已经有名字了 */
    if (!c && t >= TY_CLASS_BASE && (int)(t - TY_CLASS_BASE) < (int)g_nty_slots)
        nm = g_slot_name[t - TY_CLASS_BASE];
    k = (k + 1) % 8;
    snprintf(bufs[k], sizeof bufs[k], "%s", c ? c->name : (nm ? nm : "<未知的类>"));
    return bufs[k];
}

/* 类没写构造函数时，编译器给一个"全零"的默认构造函数，名字固定是这个 */
static const char *no_arg_ctor_name(Class *c) {
    static char bufs[8][160];
    static int k = 0;
    k = (k + 1) % 8;
    snprintf(bufs[k], sizeof bufs[k], "f_%s_%s_ctor_v",
             c->mod->name[0] == '_' ? "main" : c->mod->name, c->name);
    return bufs[k];
}

static Field *class_static(Class *c, const char *name) {
    int i;
    for (i = 0; i < c->nstatics; i++)
        if (!strcmp(c->statics[i].name, name)) return &c->statics[i];
    return NULL;
}

static Field *class_field(Class *c, const char *name) {
    int i;
    for (; c; c = c->parent) {
        for (i = 0; i < c->nfields; i++)
            if (!strcmp(c->fields[i].name, name)) return &c->fields[i];
    }
    return NULL;
}

/* 在类（含父类）里找方法，返回第一个匹配名字的候选 */
static Func *class_method(Class *c, const char *name) {
    int i;
    for (; c; c = c->parent) {
        for (i = 0; i < c->nmethods; i++)
            if (!strcmp(c->methods[i]->name, name)) return c->methods[i];
    }
    return NULL;
}

/* a 是不是 b 或者 b 的子孙（向上转型是否成立） */
static int class_is_sub(Class *a, Class *b) {
    for (; a; a = a->parent)
        if (a == b) return 1;
    return 0;
}

/* 沿父链找最近的、有构造函数的祖先（不含自己） */
static Class *class_ancestor_ctor(Class *c) {
    Class *q;
    for (q = c->parent; q; q = q->parent)
        if (q->ctor) return q;
    return NULL;
}

/* 把 c 一直到根的字段按"根在前、自己在后"收集起来（C 结构体就按这个顺序铺） */
static void class_collect_fields(Class *c, Field ***arr, int *n, int *cap) {
    int i;
    if (c->parent) class_collect_fields(c->parent, arr, n, cap);
    for (i = 0; i < c->nfields; i++) {
        if (*n == *cap) {
            *cap = *cap ? *cap * 2 : 8;
            *arr = (Field **)xrealloc(*arr, (size_t)*cap * sizeof(Field *));
        }
        (*arr)[(*n)++] = &c->fields[i];
    }
}

static Scope *g_scope = NULL;
static Module *g_modules = NULL;
static Module *g_cur_module = NULL; /* 正在生成代码的模块 */

static void scope_push(void) {
    Scope *s = (Scope *)xmalloc(sizeof(Scope));
    s->parent = g_scope;
    g_scope = s;
}

static void scope_pop(void) { g_scope = g_scope->parent; }

static Var *scope_find_here(const char *name) {
    Var *v;
    for (v = g_scope->vars; v; v = v->next)
        if (!strcmp(v->name, name)) return v;
    return NULL;
}

static Var *find_var(const char *name) {
    Scope *s;
    for (s = g_scope; s; s = s->parent) {
        Var *v;
        for (v = s->vars; v; v = v->next)
            if (!strcmp(v->name, name)) return v;
    }
    return NULL;
}

static Var *declare_var(const char *name, Type t, int line) {
    Var *v = scope_find_here(name);
    if (v) die_at(line, "变量 '%s' 在当前作用域里已经声明过了", name);
    v = (Var *)xmalloc(sizeof(Var));
    v->name = (char *)name;
    v->type = t;
    v->next = g_scope->vars;
    g_scope->vars = v;
    return v;
}

/* ---------------------------------------------------------------- 模块 */

static Module *find_module(const char *name) {
    Module *m;
    for (m = g_modules; m; m = m->next)
        if (!strcmp(m->name, name)) return m;
    return NULL;
}

static Module *new_module(const char *name, const char *path) {
    Module *m = (Module *)xmalloc(sizeof(Module));
    m->name = (char *)name;
    m->path = (char *)path;
    m->next = g_modules;
    g_modules = m;
    return m;
}

/* 参数类型串，用来给重载函数编 C 符号名。
 *
 * 以前这里用的是类型编号（l400000 / z3 / u400001），编号是运行期递增的槽位，
 * 换个实现就不可能一样。自举之后两边必须生成一模一样的 C，所以改成"按类型名编码"：
 *   整数 a b c d e f g h（宽度从小到大，有符号在前）、float j、double k、long double m
 *   str s、bool o、裸 list l、裸 dict u、类 "z"+类名
 *   带元素的 list = "L" + 元素编码 + "_"，带值类型的 dict = "D" + 值编码 + "_"
 * 每个复合编码自带结尾的 '_'，所以拼起来不会有歧义（int,list 是 "d_l"，int list 是 "Ld_"）。
 */
static void type_code(Type t, StrBuf *o) {
    switch (t) {
    case TY_I8:  sb_puts(o, "a"); return;
    case TY_I16: sb_puts(o, "b"); return;
    case TY_I32: sb_puts(o, "c"); return;
    case TY_I64: sb_puts(o, "d"); return;
    case TY_U8:  sb_puts(o, "e"); return;
    case TY_U16: sb_puts(o, "f"); return;
    case TY_U32: sb_puts(o, "g"); return;
    case TY_U64: sb_puts(o, "h"); return;
    case TY_F32: sb_puts(o, "j"); return;
    case TY_F64: sb_puts(o, "k"); return;
    case TY_F80: sb_puts(o, "m"); return;
    case TY_STR: sb_puts(o, "s"); return;
    case TY_BOOL: sb_puts(o, "o"); return;
    case TY_LIST: sb_puts(o, "l"); return;
    case TY_DICT: sb_puts(o, "u"); return;
    default:
        if (is_list_ty(t)) { sb_puts(o, "L"); type_code(list_elem(t), o); sb_puts(o, "_"); return; }
        if (is_dict_ty(t)) { sb_puts(o, "D"); type_code(dict_val(t), o); sb_puts(o, "_"); return; }
        if (is_class_ty(t)) {
            /* 类型编号是先登记名字、后绑定 Class 的；add_def 里算函数名后缀时
               类可能还没登记完（前面就先引用了它），这时只能靠槽里的名字，
               否则会写出一堆 zunknown。 */
            int k = (int)(t - TY_CLASS_BASE);
            Class *c = class_by_ty(t);
            const char *nm = c ? c->name
                              : ((k >= 0 && k < g_nty_slots) ? g_slot_name[k] : "unknown");
            sb_puts(o, "z");
            sb_puts(o, nm);
            return;
        }
        sb_puts(o, "x");
        return;
    }
}

static void type_suffix(Type *pt, int n, char *buf, size_t cap) {
    StrBuf b;
    int i;
    sb_init(&b);
    if (n == 0) sb_puts(&b, "v");
    for (i = 0; i < n; i++) {
        if (i) sb_puts(&b, "_");
        type_code(pt[i], &b);
    }
    snprintf(buf, cap, "%s", b.data ? b.data : "v");
    free(b.data);
}

static int same_types(Type *a, int na, Type *b, int nb) {
    int i;
    if (na != nb) return 0;
    for (i = 0; i < na; i++)
        if (a[i] != b[i]) return 0;
    return 1;
}

/* 把一条 def 注册进模块（同名同参数算重复定义，同名不同参数就是重载） */
static Func *add_def(Module *m, Stmt *d, Class *owner) {
    Func *f;
    int i;
    char suffix[256];
    size_t n;

    if (owner) {
        for (i = 0; i < owner->nmethods; i++) {
            Func *o = owner->methods[i];
            if (!strcmp(o->name, d->fname) && same_types(o->ptypes, o->nparams, d->ptypes, d->nparams))
                die_at(d->line, "类 '%s' 的方法 '%s' 参数类型组合重复定义了", owner->name, d->fname);
        }
        if (d->is_ctor) {
            if (owner->ctor)
                die_at(d->line, "类 '%s' 已经有构造函数了（一个类只能有一个构造函数）", owner->name);
        }
        for (i = 0; i < d->nparams; i++)
            if (!strcmp(d->pnames[i], "self"))
                die_at(d->line, "方法 '%s' 的参数里不要写 self；self 是自动的", d->fname);
    } else {
        for (i = 0; i < m->nfuncs; i++) {
            Func *o = m->funcs[i];
            if (!strcmp(o->name, d->fname) && same_types(o->ptypes, o->nparams, d->ptypes, d->nparams))
                die_at(d->line, "函数 '%s' 的参数类型组合重复定义了（P 用参数类型区分重载）", d->fname);
        }
    }
    for (i = 0; i < d->nparams; i++) {
        int j;
        for (j = i + 1; j < d->nparams; j++)
            if (!strcmp(d->pnames[i], d->pnames[j]))
                die_at(d->line, "函数 '%s' 的参数 '%s' 重名", d->fname, d->pnames[i]);
    }

    type_suffix(d->ptypes, d->nparams, suffix, sizeof suffix);
    f = (Func *)xmalloc(sizeof(Func));
    f->name = d->fname;
    f->module = m;
    f->ret = d->ret_type;
    if (owner && !d->is_ctor) {
        /* 方法：形参表前面补一个 self（类型就是这个类），调用点也按第 0 个实参传 */
        int k;
        Type *pt = (Type *)xmalloc(sizeof(Type) * (size_t)(d->nparams + 1));
        char **pn = (char **)xmalloc(sizeof(char *) * (size_t)(d->nparams + 1));
        Expr **pd = (Expr **)xmalloc(sizeof(Expr *) * (size_t)(d->nparams + 1));
        unsigned char *pk = (unsigned char *)xmalloc((size_t)(d->nparams + 1));
        pt[0] = owner->ty;
        pn[0] = "self";
        pd[0] = NULL;
        pk[0] = PK_POS;
        for (k = 0; k < d->nparams; k++) {
            pt[k + 1] = d->ptypes[k];
            pn[k + 1] = d->pnames[k];
            pd[k + 1] = d->pdefaults ? d->pdefaults[k] : NULL;
            pk[k + 1] = d->pkinds ? d->pkinds[k] : PK_POS;
        }
        f->ptypes = pt;
        f->pnames = pn;
        f->pdefaults = pd;
        f->pkinds = pk;
        f->vararg = (d->vararg >= 0) ? d->vararg + 1 : -1;
        f->nparams = d->nparams + 1;
    } else {
        f->ptypes = d->ptypes;
        f->pnames = d->pnames;
        f->pdefaults = d->pdefaults;
        f->pkinds = d->pkinds;
        f->vararg = d->vararg;
        f->nparams = d->nparams;
    }
    f->body = d->fbody;
    f->path = (char *)g_file;
    f->line = d->line;
    f->owner = owner;
    f->is_ctor = d->is_ctor;

    if (owner) {
        /* 方法：f_<模块>_<类>_<方法>_<参数后缀>；构造函数统一叫 ctor */
        n = strlen(m->name) + strlen(owner->name) + strlen(d->fname) + strlen(suffix) + 16;
        f->cname = (char *)xmalloc(n);
        snprintf(f->cname, n, "f_%s_%s_%s_%s", m->name[0] == '_' ? "main" : m->name,
                 owner->name, d->is_ctor ? "ctor" : d->fname, suffix);
        if (d->is_ctor) {
            owner->ctor = f;
        } else {
            owner->methods = (Func **)xrealloc(owner->methods,
                                               (size_t)(owner->nmethods + 1) * sizeof(Func *));
            owner->methods[owner->nmethods++] = f;
        }
        return f;
    }

    n = strlen(m->name) + strlen(d->fname) + strlen(suffix) + 8;
    f->cname = (char *)xmalloc(n);
    if (m->name[0] == '_') /* 主程序 */
        snprintf(f->cname, n, "f_%s_%s", d->fname, suffix);
    else
        snprintf(f->cname, n, "f_%s_%s_%s", m->name, d->fname, suffix);

    m->funcs = (Func **)xrealloc(m->funcs, (size_t)(m->nfuncs + 1) * sizeof(Func *));
    m->funcs[m->nfuncs++] = f;
    return f;
}

/* 登记一个 class：绑类型编号、收字段、收方法 */
static void add_class(Module *m, Stmt *cls) {
    Class *c;
    Class *old = find_class(cls->cls_name);
    int i;

    if (old)
        die_at(cls->line, "类 '%s' 已经在 %s 里定义过了（P 的类名在整个程序里唯一）",
               cls->cls_name, old->path ? old->path : "别的地方");

    c = (Class *)xmalloc(sizeof(Class));
    c->name = cls->cls_name;
    c->mod = m;
    c->path = (char *)g_file;
    c->line = cls->line;
    c->ty = class_ty_ref(cls->cls_name, cls->line);
    c->parent_name = cls->cls_parent; /* class B(A) 的 A，真正绑上要等全程序都登记完 */

    /* 字段：名字不能重复（实例字段和 static 字段共用一套名字） */
    for (i = 0; i < cls->nfields; i++) {
        int k;
        for (k = 0; k < i; k++)
            if (!strcmp(cls->fields[i].name, cls->fields[k].name))
                die_at(cls->fields[i].line, "类 '%s' 的字段 '%s' 重复声明",
                       cls->cls_name, cls->fields[i].name);
        if (cls->fields[i].is_static && (is_list_ty(cls->fields[i].type) || is_dict_ty(cls->fields[i].type)))
            die_at(cls->fields[i].line, "static 字段不能是 list（静态区没法调用运行时的分配函数）");
        if (cls->fields[i].init && !is_literal(cls->fields[i].init))
            die_at(cls->fields[i].line, "%s '%s' 的初始值只能是字面量（数字 / 字符串 / true / false / NULL）",
                   cls->fields[i].is_static ? "static 字段" : "字段", cls->fields[i].name);
        if (cls->fields[i].is_static) {
            c->statics = (Field *)xrealloc(c->statics, (size_t)(c->nstatics + 1) * sizeof(Field));
            c->statics[c->nstatics++] = cls->fields[i];
        } else {
            c->fields = (Field *)xrealloc(c->fields, (size_t)(c->nfields + 1) * sizeof(Field));
            c->fields[c->nfields++] = cls->fields[i];
        }
    }

    g_slot_cls[c->ty - TY_CLASS_BASE] = c;
    c->next = g_classes;
    g_classes = c;

    m->classes = (Class **)xrealloc(m->classes, (size_t)(m->nclasses + 1) * sizeof(Class *));
    m->classes[m->nclasses++] = c;

    for (i = 0; i < cls->nmethods; i++) add_def(m, cls->methods[i], c);
}

/* 所有 class 都登记完之后，把 class B(A) 里的 A 绑上去；顺带把构造函数沿父链继承下去 */
static void resolve_class_parents(void) {
    Class *c, *q;
    int i, round;

    /* 没写父类的类，父类就是内建的 object（object 自己除外），
       所以"任何实例都能当 object 用"，手动 free 才有地方落笔 */
    {
        Class *root = find_class("object");
        if (root)
            for (c = g_classes; c; c = c->next)
                if (!c->parent_name && c != root) c->parent_name = (char *)"object";
    }

    for (c = g_classes; c; c = c->next) {
        if (!c->parent_name) continue;
        q = find_class(c->parent_name);
        if (!q)
            die_at(c->line, "类 '%s' 的父类 '%s' 不存在（P 的类名整个程序唯一，父类也要先定义好）",
                   c->name, c->parent_name);
        if (q == c)
            die_at(c->line, "类 '%s' 不能继承自己", c->name);
        c->parent = q;
    }

    /* 环检测：沿父链最多走 nclasses 步 */
    {
        int ncl = 0;
        for (c = g_classes; c; c = c->next) ncl++;
        for (c = g_classes; c; c = c->next) {
            int steps = 0;
            for (q = c; q; q = q->parent) {
                if (++steps > ncl)
                    die_at(c->line, "类的继承关系成环了（%s 一路往上又绕回自己）", c->name);
            }
        }
    }

    /* 字段不能和父类的字段重名 */
    for (c = g_classes; c; c = c->next) {
        if (!c->parent) continue;
        for (i = 0; i < c->nfields; i++) {
            Field *pf = class_field(c->parent, c->fields[i].name);
            if (pf)
                die_at(c->fields[i].line, "类 '%s' 的字段 '%s' 和父类 '%s' 的字段重名了",
                       c->name, c->fields[i].name, c->parent->name);
        }
    }

    /* 没有自己构造函数的类：把最近祖先的构造函数继承过来（参数表照抄，实现是转发） */
    for (c = g_classes; c; c = c->next) {
        Class *src;
        Func *f;
        char suffix[256];
        size_t n;
        if (c->ctor) continue;
        src = class_ancestor_ctor(c);
        if (!src) continue;
        f = src->ctor;
        type_suffix(f->ptypes, f->nparams, suffix, sizeof suffix);
        {
            Func *nf = (Func *)xmalloc(sizeof(Func));
            *nf = *f;
            nf->owner = c;
            nf->name = c->name;
            nf->is_ctor = 1;
            nf->body = NULL;
            nf->ctor_from = src;
            n = strlen(c->mod->name) + strlen(c->name) + strlen(suffix) + 16;
            nf->cname = (char *)xmalloc(n);
            snprintf(nf->cname, n, "f_%s_%s_ctor_%s",
                     c->mod->name[0] == '_' ? "main" : c->mod->name, c->name, suffix);
            c->ctor = nf;
        }
    }

    (void)round;
}

static void add_import(Module *m, const char *alias, Module *mod, int line) {
    int i;
    for (i = 0; i < m->nimports; i++)
        if (!strcmp(m->imports[i].alias, alias))
            die_at(line, "模块别名 '%s' 在同一个文件里已经用过了", alias);
    m->imports = (Import *)xrealloc(m->imports, (size_t)(m->nimports + 1) * sizeof(Import));
    m->imports[m->nimports].alias = (char *)alias;
    m->imports[m->nimports].mod = mod;
    m->nimports++;
}

static Module *resolve_module(Module *from, const char *alias) {
    int i;
    for (i = 0; i < from->nimports; i++)
        if (!strcmp(from->imports[i].alias, alias)) return from->imports[i].mod;
    return NULL;
}

/* ------------------------------------------------- 模块文件查找与加载 */

static int file_exists(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    fclose(f);
    return 1;
}

static char *exe_dir(void) {
    static char buf[1024];
    char *slash;
#ifdef _WIN32
    DWORD n = GetModuleFileNameA(NULL, buf, (DWORD)sizeof buf);
    if (n == 0 || n >= sizeof buf) return ".";
    buf[n] = 0;
    slash = strrchr(buf, '\\');
    if (!slash) slash = strrchr(buf, '/');
#else
    ssize_t n = readlink("/proc/self/exe", buf, sizeof buf - 1);
    if (n <= 0) return ".";
    buf[n] = 0;
    slash = strrchr(buf, '/');
#endif
    if (!slash) return ".";
    *slash = 0;
    return buf;
}

static char *try_dir(const char *dir, const char *name) {
    size_t n = strlen(dir) + strlen(name) + 8;
    char *p = (char *)xmalloc(n);
    snprintf(p, n, "%s/%s.p", dir, name);
    if (file_exists(p)) return p;
    free(p);
    return NULL;
}

/* ============================================================
 *  define：C 风格的文本替换
 *
 *  define NAME 值         ← 名字后面的整行（同 T_KW_DEFINE 那一行的 token）
 *  之后任何地方出现 NAME（除了紧跟 '.' 的位置）都会被换成那些 token。
 *  完全在词法之后、语法之前做，所以对类型系统透明：
 *  define PI 3.14159 之后 io.print(PI) 就是 io.print(3.14159)。
 * ============================================================ */

typedef struct Macro {
    char *name;
    Token *body;
    int nbody;
    int line;
    char *file;
    struct Macro *next;
} Macro;

static Macro *g_macros;

static Macro *macro_find(const char *name) {
    Macro *m;
    for (m = g_macros; m; m = m->next)
        if (!strcmp(m->name, name)) return m;
    return NULL;
}

static void macro_flatten(Token **pb, int *pn, int line);

static void macro_add(const char *name, Token *body, int nbody, int line, const char *file) {
    Macro *m = macro_find(name);
    if (m)
        die_at(line, "define '%s' 已经在 %s:%d 里定义过了（define 是全局文本替换，一个程序里只能有一份）",
               name, m->file ? m->file : "?", m->line);
    macro_flatten(&body, &nbody, line);   /* 一条 define 只展开这一次 */
    m = (Macro *)xcalloc(1, sizeof(Macro));
    m->name = xstrdup(name);
    m->body = body;
    m->nbody = nbody;
    m->line = line;
    m->file = xstrdup(file ? file : "?");
    m->next = g_macros;
    g_macros = m;
}

static void tk_push(Token **o, size_t *n, size_t *cap, Token t) {
    if (*n == *cap) {
        *cap = *cap ? *cap * 2 : 128;
        *o = (Token *)xrealloc(*o, *cap * sizeof(Token));
    }
    (*o)[(*n)++] = t;
}

/* 把 body 里的宏名就地换掉一次。不递归：已登记的 body 本身已经是压平的，
   所以"换一次"就等于"换到底"，换完 body 里不可能再藏着别的宏名。 */
static void macro_flatten(Token **pb, int *pn, int line) {
    Token *in = *pb, *o = NULL;
    size_t n = 0, cap = 0;
    int i, prev = 0;

    for (i = 0; i < *pn; i++) {
        Token t = in[i];
        t.line = line;
        if (t.kind == T_IDENT && prev != T_DOT) {
            Macro *m = macro_find(t.text);
            if (m) {
                int k;
                for (k = 0; k < m->nbody; k++) {
                    Token u = m->body[k];
                    u.line = line;
                    tk_push(&o, &n, &cap, u);
                }
                prev = m->nbody ? m->body[m->nbody - 1].kind : 0;
                continue;
            }
        }
        tk_push(&o, &n, &cap, t);
        prev = t.kind;
    }
    free(in);
    *pb = o;
    *pn = (int)n;
}


/* 把一份 token 里的宏名换掉，define 那一行本身丢掉 */
static void expand_tokens(Lexer *L) {
    Token *o = NULL;
    size_t n = 0, cap = 0, i;
    int pk = 0;
    for (i = 0; i < L->ntoks; i++) {
        Token t = L->toks[i];
        if (t.kind == T_KW_DEFINE) {
            while (i + 1 < L->ntoks && L->toks[i + 1].line == t.line) i++;
            continue;
        }
        if (t.kind == T_IDENT && pk != T_DOT) {
            Macro *m = macro_find(t.text);
            if (m) {
                int k;
                Token pk2 = t;
                /* 直接粘贴：登记时已经展开过一次，这里不再回头查表。
                   万一 body 里还躺着宏名，说明它是"定义时还不存在"（前向引用 / 自引用 / 互相引用） */
                for (k = 0; k < m->nbody; k++) {
                    Token u = m->body[k];
                    u.line = t.line;
                    if (u.kind == T_IDENT && pk2.kind != T_DOT && macro_find(u.text)) {
                        if (!strcmp(u.text, m->name))
                            die_at(t.line, "define '%s' 的值里又出现了 '%s' 自己（define 只在定义那一行展开一次，套不出结果）",
                                   m->name, u.text);
                        die_at(t.line, "define '%s' 用到了 '%s'，但 '%s' 在 '%s' 定义的那一行还没定义"
                                       "（define 只在定义时展开一次，被引用的要写在前面）",
                               m->name, u.text, u.text, m->name);
                    }
                    tk_push(&o, &n, &cap, u);
                    pk2 = u;
                }
                pk = pk2.kind;
                continue;
            }
        }
        tk_push(&o, &n, &cap, t);
        pk = t.kind;
    }
    free(L->toks);
    L->toks = o;
    L->ntoks = n;
}

static char *dir_of(const char *path);
static char *find_module_file(const char *name, const char *from_dir);
static char *read_file(const char *path);

/* 扫一遍 token：登记 define，递归扫 import 进来的模块（在真正语法分析之前跑） */
static void scan_defines(Lexer *L, const char *path) {
    typedef struct Vis { char *path; struct Vis *next; } Vis;
    static Vis *visited;
    Vis *v;
    size_t i;
    int depth = 0;

    for (v = visited; v; v = v->next)
        if (!strcmp(v->path, path)) return;
    v = (Vis *)xcalloc(1, sizeof(Vis));
    v->path = xstrdup(path);
    v->next = visited;
    visited = v;

    for (i = 0; i < L->ntoks; i++) {
        Token *t = &L->toks[i];
        if (t->kind == T_LBRACE) { depth++; continue; }
        if (t->kind == T_RBRACE) { depth--; continue; }
        if (depth > 0) {
            if (t->kind == T_KW_DEFINE)
                die_at(t->line, "define 只能写在文件最外层（不写在函数或 class 里）");
            continue;
        }
        if (t->kind == T_KW_IMPORT && i + 1 < L->ntoks && L->toks[i + 1].kind == T_IDENT) {
            char *dir = dir_of(path);
            char *mpath = find_module_file(L->toks[i + 1].text, dir);
            free(dir);
            if (mpath) {
                char *msrc = read_file(mpath);
                Lexer ML;
                const char *saved = g_file;
                memset(&ML, 0, sizeof ML);
                ML.src = msrc;
                ML.len = strlen(msrc);
                ML.line = 1;
                g_file = mpath;
                lex_all(&ML);
                scan_defines(&ML, mpath);
                g_file = saved;
                free(ML.toks);
                free(msrc);
                free(mpath);
            }
            continue;
        }
        if (t->kind == T_KW_DEFINE) {
            size_t j, end;
            int nbody;
            Token *body;
            char *name;
            int line = t->line;
            if (i + 1 >= L->ntoks || L->toks[i + 1].kind != T_IDENT)
                die_at(line, "define 后面要一个名字（例如 define PI 3.14159）");
            name = L->toks[i + 1].text;
            end = i + 2;
            while (end < L->ntoks && L->toks[end].line == line) end++;
            nbody = (int)(end - (i + 2));
            if (nbody > 0 && L->toks[end - 1].kind == T_SEMI) nbody--; /* 末尾允许写 ; */
            if (nbody <= 0)
                die_at(line, "define '%s' 后面要一个值（例如 define %s 3.14159）", name, name);
            body = (Token *)xcalloc((size_t)nbody, sizeof(Token));
            for (j = 0; j < (size_t)nbody; j++) body[j] = L->toks[i + 2 + j];
            macro_add(name, body, nbody, line, path);
            i = end - 1;
        }
    }
}

static char *dir_of(const char *path) {
    const char *slash = strrchr(path, '/');
    char *d;
    size_t n;
#ifdef _WIN32
    {   /* Windows 的路径是 \\ 分隔的，两种分隔符都得认 */
        const char *bs = strrchr(path, '\\');
        if (bs && (!slash || bs > slash)) slash = bs;
    }
#endif
    if (!slash) {
        d = (char *)xmalloc(2);
        d[0] = '.';
        d[1] = 0;
        return d;
    }
    n = (size_t)(slash - path);
    d = (char *)xmalloc(n + 1);
    memcpy(d, path, n);
    d[n] = 0;
    return d;
}

static char *find_module_file(const char *name, const char *from_dir) {
    const char *env = getenv("P_PATH");
    char *hit;

    if (from_dir && *from_dir && (hit = try_dir(from_dir, name))) return hit;
    if (from_dir && *from_dir) {
        /* 也允许从源文件旁边的 stdlib/ 里找 */
        size_t n = strlen(from_dir) + 16;
        char *sub = (char *)xmalloc(n);
        snprintf(sub, n, "%s/stdlib", from_dir);
        hit = try_dir(sub, name);
        free(sub);
        if (hit) return hit;
    }
    if (env && *env) {
        char *copy = (char *)xmalloc(strlen(env) + 1);
        char *tok, *save = NULL;
        strcpy(copy, env);
        for (tok = strtok_r(copy, PCC_PATH_SEP, &save); tok; tok = strtok_r(NULL, PCC_PATH_SEP, &save))
            if ((hit = try_dir(tok, name))) return hit;
    }
    if ((hit = try_dir("stdlib", name))) return hit;
    {
        size_t n = strlen(exe_dir()) + 16;
        char *sub = (char *)xmalloc(n);
        snprintf(sub, n, "%s/stdlib", exe_dir());
        hit = try_dir(sub, name);
        free(sub);
        if (hit) return hit;
    }
    {
        size_t n = strlen("/usr/local/lib/p") + strlen(name) + 8;
        char *sub = (char *)xmalloc(n);
        snprintf(sub, n, "/usr/local/lib/p/%s.p", name);
        if (file_exists(sub)) return sub;
        free(sub);
    }
    return NULL;
}

static void collect_defs(Module *m, Stmt *prog, int line_of_import);
static void load_imports_of(Module *m, Stmt *prog);
static char *read_file(const char *path);
static char *dir_of(const char *path);

static Module *load_module(const char *name, const char *from_dir, int line) {
    Module *m = find_module(name);
    char *path;
    char *src;
    Lexer L;
    Parser P;
    Stmt *prog;

    if (m) {
        if (m->state == 1) die_at(line, "检测到循环导入：模块 '%s' 还在加载中，又被 import 了一次", name);
        return m;
    }

    path = find_module_file(name, from_dir);
    if (!path)
        die_at(line, "找不到模块 '%s'（要找 %s.p；搜索路径：源文件目录、源文件旁的 stdlib/、$P_PATH、./stdlib、可执行文件旁的 stdlib、/usr/local/lib/p）", name, name);

    m = new_module(name, path);
    m->state = 1;

    src = read_file(path);
    memset(&L, 0, sizeof L);
    L.src = src;
    L.len = strlen(src);
    L.line = 1;
    g_file = path;
    lex_all(&L);
    expand_tokens(&L);
    P.t = L.toks;
    P.i = 0;
    P.n = L.ntoks;
    P.src = src;
    prog = parse_program(&P);

    collect_defs(m, prog, line);
    load_imports_of(m, prog);
    m->state = 2;
    return m;
}

static void collect_main_defs(Module *m, Stmt *prog) {
    int i;
    for (i = 0; i < prog->nstmts; i++) {
        if (prog->stmts[i]->kind == S_DEF) add_def(m, prog->stmts[i], NULL);
        else if (prog->stmts[i]->kind == S_CLASS) add_class(m, prog->stmts[i]);
    }
}

/* 库文件里只允许函数定义和 import */
static void collect_defs(Module *m, Stmt *prog, int line_of_import) {
    int i;
    for (i = 0; i < prog->nstmts; i++) {
        Stmt *s = prog->stmts[i];
        if (s->kind == S_DEF) {
            add_def(m, s, NULL);
        } else if (s->kind == S_CLASS) {
            add_class(m, s);
        } else if (s->kind == S_IMPORT) {
            /* 下一趟统一处理 */
        } else if (s->kind == S_BLOCK && s->nstmts == 0) {
            /* 空语句，忽略 */
        } else {
            die_at(s->line, "库文件里只能写 def、class 和 import（%s 不允许）", m->path ? m->path : "内建模块");
        }
    }
    (void)line_of_import;
}

static void load_imports_of(Module *m, Stmt *prog) {
    char *dir = m->path ? dir_of(m->path) : NULL;
    int i;
    for (i = 0; i < prog->nstmts; i++) {
        Stmt *s = prog->stmts[i];
        if (s->kind != S_IMPORT) continue;
        {
            Module *dep = load_module(s->mod, dir, s->line);
            add_import(m, s->alias, dep, s->line);
        }
    }
    if (dir) free(dir);
}

/* ==========================================================================
 * 6. 运行时（会被原样贴进生成的 C 文件）
 * ======================================================================== */

static const char *RUNTIME =
"/* ===== P 运行时（pcc 自动生成） ===== */\n"
"/* MinGW 默认走 msvcrt 的 printf，它不认 %llu / %Lg；强制用 mingw 自己的实现 */\n"
"#if defined(__MINGW32__) && !defined(__USE_MINGW_ANSI_STDIO)\n"
"#define __USE_MINGW_ANSI_STDIO 1\n"
"#endif\n"
"/* 网络库（stdlib/net.p）要用到套接字头文件。Windows 上 winsock2.h 必须先于\n"
"   windows.h，所以这一段放在 GUI 块之前 */\n"
"#ifdef P_HAS_NET\n"
"#ifdef _WIN32\n"
"#define WIN32_LEAN_AND_MEAN\n"
"#define NOMINMAX\n"
"#ifndef FD_SETSIZE\n"
"#define FD_SETSIZE 4096\n"
"#endif\n"
"#include <winsock2.h>\n"
"#include <ws2tcpip.h>\n"
"typedef SOCKET p_sock;\n"
"typedef int p_socklen;\n"
"#define P_INV_SOCK INVALID_SOCKET\n"
"#else\n"
"/* -std=c11 会让 glibc 进入严格 ISO 模式，getaddrinfo / addrinfo 被藏起来，\n"
"   所以这里补上 POSIX 2008 的特性宏（必须在任何系统头文件之前） */\n"
"#ifndef _POSIX_C_SOURCE\n"
"#define _POSIX_C_SOURCE 200809L\n"
"#endif\n"
"#ifndef _DEFAULT_SOURCE\n"
"#define _DEFAULT_SOURCE 1\n"
"#endif\n"
"#include <unistd.h>\n"
"#include <fcntl.h>\n"
"#include <errno.h>\n"
"#include <sys/types.h>\n"
"#include <sys/socket.h>\n"
"#include <sys/select.h>\n"
"#include <netinet/in.h>\n"
"#include <netinet/tcp.h>\n"
"#include <arpa/inet.h>\n"
"#include <netdb.h>\n"
"typedef int p_sock;\n"
"typedef socklen_t p_socklen;\n"
"#define P_INV_SOCK (-1)\n"
"#endif\n"
"/* select 事件循环的暂存区：stdlib/net.p 的 poll / poll_at 读写它 */\n"
"static long long p_sel_fd[FD_SETSIZE];\n"
"static long long p_sel_n;\n"
"/* http.p 要在同一个函数里同时发明文和 TLS。程序 import 了 tls 就是用真实现，\n"
"   没 import 就是永远返回 -1 的桩，这样明文服务器不必链接 OpenSSL */\n"
"#ifdef P_HAS_TLS\n"
"#define P_TLS_SEND(ssl, data, len) p_tls_send_impl((SSL *)(ssl), (data), (len))\n"
"#define P_TLS_RECV(ssl, buf, len)  p_tls_recv_impl((SSL *)(ssl), (buf), (len))\n"
"#else\n"
"static long long p_tls_io_stub(long long s, const char *b, long long n) { (void)s; (void)b; (void)n; return -1; }\n"
"#define P_TLS_SEND(ssl, data, len) p_tls_io_stub((ssl), (data), (len))\n"
"#define P_TLS_RECV(ssl, buf, len)  p_tls_io_stub((ssl), (buf), (len))\n"
"#endif\n"
"#endif\n"
"/* GUI 库（stdlib/gui.p）要用到系统头文件。只在 import 了 gui 的程序里打开，\n"
"   否则普通程序会被迫依赖 X11 的开发包 */\n"
"#ifdef P_HAS_GUI\n"
"#ifdef _WIN32\n"
"#define WIN32_LEAN_AND_MEAN\n"
"#define NOMINMAX\n"
"#include <windows.h>\n"
"#else\n"
"#include <X11/Xlib.h>\n"
"#include <X11/Xutil.h>\n"
"#include <X11/keysym.h>\n"
"#include <X11/Xft/Xft.h>\n"
"#endif\n"
"#endif\n"
"#include <stdio.h>\n"
"#include <stdlib.h>\n"
"#include <string.h>\n"
"#include <math.h>\n"
"#include <time.h>\n"
"#include <setjmp.h>\n"
"/* 文件库里 remove / make_dir 用到的平台差异，集中在这儿 */\n"
"#ifdef _WIN32\n"
"#define WIN32_LEAN_AND_MEAN\n"
"#define NOMINMAX\n"
"#include <windows.h>\n"
"#include <io.h>\n"
"#include <direct.h>\n"
"#define P_REMOVE(p) _unlink(p)\n"
"#define P_MKDIR(p)  _mkdir(p)\n"
"#else\n"
"#include <unistd.h>\n"
"#include <sys/stat.h>\n"
"#define P_REMOVE(p) unlink(p)\n"
"#define P_MKDIR(p)  mkdir((p), 0777)\n"
"#endif\n"
"\n"
    "/* TLS 客户端（stdlib/tls.p）跑在 OpenSSL 上。只在 import 了 tls / httpc 的\n"
    "   程序里打开，其他程序不必装 libssl-dev */\n"
    "#ifdef P_HAS_TLS\n"
    "#include <openssl/ssl.h>\n"
    "#include <openssl/err.h>\n"
    "#include <openssl/x509v3.h>\n"
    "static SSL_CTX *p_tls_ctx;\n"
    "static char p_tls_err[512];\n"
    "static char p_tls_ca[512];\n"
    "static int p_tls_verify = 1;\n"
    "static int p_tls_loaded_ca;\n"
    "/* 找得到就打勾：文件和目录都可能，load_verify_locations 自己会判断 */\n"
    "static int p_tls_try_ca(SSL_CTX *ctx, const char *path) {\n"
    "    if (!path || !path[0]) return 0;\n"
    "    return SSL_CTX_load_verify_locations(ctx, path, NULL) == 1;\n"
    "}\n"
    "static SSL_CTX *p_tls_ctx_get(void) {\n"
    "    /* OpenSSL 在 Windows 上不读系统证书库，msys2 的证书在 usr/ssl 下，\n"
    "       所以除了环境变量还要挨个试几个常见位置 */\n"
    "    static const char *cands[] = {\n"
    "#ifdef _WIN32\n"
    "        \"C:\\\\msys64\\\\usr\\\\ssl\\\\certs\\\\ca-bundle.crt\",\n"
    "        \"D:\\\\msys64\\\\usr\\\\ssl\\\\certs\\\\ca-bundle.crt\",\n"
    "        \"C:\\\\Program Files\\\\Git\\\\usr\\\\ssl\\\\certs\\\\ca-bundle.crt\",\n"
    "        \"C:\\\\Program Files\\\\Git\\\\mingw64\\\\etc\\\\ssl\\\\certs\\\\ca-bundle.crt\",\n"
    "#else\n"
    "        \"/etc/ssl/certs/ca-certificates.crt\",\n"
    "        \"/etc/pki/tls/certs/ca-bundle.crt\",\n"
    "        \"/etc/ssl/cert.pem\",\n"
    "        \"/usr/local/etc/openssl/cert.pem\",\n"
    "#endif\n"
    "        NULL\n"
    "    };\n"
    "    int i;\n"
    "    if (p_tls_ctx) return p_tls_ctx;\n"
    "    p_tls_ctx = SSL_CTX_new(TLS_client_method());\n"
    "    if (!p_tls_ctx) {\n"
    "        snprintf(p_tls_err, sizeof(p_tls_err), \"SSL_CTX_new 失败\");\n"
    "        return NULL;\n"
    "    }\n"
    "    SSL_CTX_set_min_proto_version(p_tls_ctx, TLS1_2_VERSION);\n"
    "    SSL_CTX_set_verify(p_tls_ctx, p_tls_verify ? SSL_VERIFY_PEER : SSL_VERIFY_NONE, NULL);\n"
    "    /* 显式指定了 CA 就必须能用，用不了直接报错，不悄悄退回系统证书 */\n"
    "    if (p_tls_ca[0]) {\n"
    "        if (!p_tls_try_ca(p_tls_ctx, p_tls_ca)) {\n"
    "            snprintf(p_tls_err, sizeof(p_tls_err), \"CA 文件读不进来：%s\", p_tls_ca);\n"
    "            SSL_CTX_free(p_tls_ctx);\n"
    "            p_tls_ctx = NULL;\n"
    "            return NULL;\n"
    "        }\n"
    "        p_tls_loaded_ca = 1;\n"
    "    }\n"
    "    if (!p_tls_loaded_ca) p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, getenv(\"SSL_CERT_FILE\"));\n"
    "    if (!p_tls_loaded_ca) p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, getenv(\"CURL_CA_BUNDLE\"));\n"
    "    if (!p_tls_loaded_ca) SSL_CTX_set_default_verify_paths(p_tls_ctx);\n"
    "    for (i = 0; !p_tls_loaded_ca && cands[i]; i++)\n"
    "        p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, cands[i]);\n"
    "    return p_tls_ctx;\n"
    "}\n"
    "/* ---- 服务端：造上下文、接一个连接 ----\n"
    "   证书和私钥都是 PEM 文件路径；上下文可以长期复用，一个站点造一个就够了 */\n"
    "static char p_tls_srv_err[512];\n"
    "static SSL_CTX *p_tls_srv_new(const char *cert, const char *key) {\n"
    "    SSL_CTX *c;\n"
    "    p_tls_srv_err[0] = 0;\n"
    "    if (!cert || !cert[0]) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"证书路径是空的\");\n"
    "        return NULL;\n"
    "    }\n"
    "    if (!key || !key[0]) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"私钥路径是空的\");\n"
    "        return NULL;\n"
    "    }\n"
    "    c = SSL_CTX_new(TLS_server_method());\n"
    "    if (!c) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"SSL_CTX_new(TLS_server_method) 失败\");\n"
    "        return NULL;\n"
    "    }\n"
    "    SSL_CTX_set_min_proto_version(c, TLS1_2_VERSION);\n"
    "    if (SSL_CTX_use_certificate_chain_file(c, cert) != 1) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"证书读不进来：%s\", cert);\n"
    "        SSL_CTX_free(c);\n"
    "        return NULL;\n"
    "    }\n"
    "    if (SSL_CTX_use_PrivateKey_file(c, key, SSL_FILETYPE_PEM) != 1) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"私钥读不进来：%s\", key);\n"
    "        SSL_CTX_free(c);\n"
    "        return NULL;\n"
    "    }\n"
    "    if (SSL_CTX_check_private_key(c) != 1) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"私钥和证书不配对\");\n"
    "        SSL_CTX_free(c);\n"
    "        return NULL;\n"
    "    }\n"
    "    ERR_clear_error();\n"
    "    return c;\n"
    "}\n"
    "static void p_tls_srv_free(SSL_CTX *c) {\n"
    "    if (c) SSL_CTX_free(c);\n"
    "}\n"
    "/* 接一个已经 accept 出来的明文 socket，握手成功后返回 SSL* 会话 */\n"
    "static SSL *p_tls_srv_accept(SSL_CTX *c, long long fd) {\n"
    "    SSL *s;\n"
    "    int r;\n"
    "    p_tls_srv_err[0] = 0;\n"
    "    if (!c) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"TLS 上下文是空的\");\n"
    "        return NULL;\n"
    "    }\n"
    "    s = SSL_new(c);\n"
    "    if (!s) {\n"
    "        snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"SSL_new 失败\");\n"
    "        return NULL;\n"
    "    }\n"
    "    SSL_set_fd(s, (int)fd);\n"
    "    r = SSL_accept(s);\n"
    "    if (r != 1) {\n"
    "        unsigned long e = ERR_get_error();\n"
    "        if (e) {\n"
    "            ERR_error_string_n(e, p_tls_srv_err, sizeof(p_tls_srv_err));\n"
    "        } else {\n"
    "            snprintf(p_tls_srv_err, sizeof(p_tls_srv_err), \"握手中断（SSL_error=%d）\",\n"
    "                     SSL_get_error(s, r));\n"
    "        }\n"
    "        SSL_free(s);\n"
    "        return NULL;\n"
    "    }\n"
    "    ERR_clear_error();\n"
    "    return s;\n"
    "}\n"
    "/* http.p 里的收发口：明文和 TLS 走同一个 P 函数，靠这两个转 */\n"
    "static long long p_tls_send_impl(SSL *s, const char *data, long long n) {\n"
    "    const char *p;\n"
    "    size_t total, sent = 0;\n"
    "    if (!s || n <= 0) return 0;\n"
    "    p = data ? data : \"\";\n"
    "    total = (size_t)n;\n"
    "    while (sent < total) {\n"
    "        int k = SSL_write(s, p + sent, (int)(total - sent));\n"
    "        if (k <= 0) return (sent > 0) ? (long long)sent : -1;\n"
    "        sent += (size_t)k;\n"
    "    }\n"
    "    return (long long)sent;\n"
    "}\n"
    "static long long p_tls_recv_impl(SSL *s, char *buf, long long n) {\n"
    "    int k;\n"
    "    if (!s || n <= 0) return 0;\n"
    "    k = SSL_read(s, buf, (int)n);\n"
    "    if (k <= 0) return 0;\n"
    "    return (long long)k;\n"
    "}\n"
    "#endif\n"
"/* 控制台编码：Windows 默认是 GBK(936)，源码里的 UTF-8 字节会被按 GBK 解释成乱码。\n"
" * 这里进来切 65001、退出还原，把影响限制在本进程运行期间。 */\n"
"#ifdef _WIN32\n"
"static UINT p_cp_out_old, p_cp_in_old;\n"
"static void p_console_utf8(void) {\n"
"    p_cp_out_old = GetConsoleOutputCP();\n"
"    p_cp_in_old  = GetConsoleCP();\n"
"    SetConsoleOutputCP(65001); /* CP_UTF8 */\n"
"    SetConsoleCP(65001);\n"
"}\n"
"static void p_console_done(void) {\n"
"    fflush(stdout);\n"
"    if (p_cp_out_old) SetConsoleOutputCP(p_cp_out_old);\n"
"    if (p_cp_in_old)  SetConsoleCP(p_cp_in_old);\n"
"}\n"
"#else\n"
"#define p_console_utf8() ((void)0)\n"
"#define p_console_done() ((void)0)\n"
"#endif\n"
"\n"
"typedef struct P_ClassInfo { const char *name; const struct P_ClassInfo *parent; } P_ClassInfo;\n"
"/* 子类构造函数继承：先在这里写自己的大小，再去调父类的构造函数 */\n"
"static size_t p_alloc_hint;\n"
"\n"
"/* ---- 异常：每层 try 压一个 P_TryFrame，throw 就是 longjmp 回去 ---- */\n"
"typedef struct P_TryFrame {\n"
"    jmp_buf buf;\n"
"    struct P_TryFrame *prev;\n"
"    void *exc;\n"
"} P_TryFrame;\n"
"static P_TryFrame *p_try_top;\n"
"static void p_throw_msg(const char *msg);\n"
"static void p_uncaught(void *e);\n"
"\n"
"/* 对象头上第一个字段就是类型卡，所以 void* 反过来就能当 P_ClassInfo** 用 */\n"
"static int p_is_a(void *o, const P_ClassInfo *t) {\n"
"    P_ClassInfo *c;\n"
"    if (!o) return 0;\n"
"    c = *(P_ClassInfo **)o;\n"
"    for (; c; c = (P_ClassInfo *)c->parent) if (c == t) return 1;\n"
"    return 0;\n"
"}\n"
"static void p_throw(void *e) {\n"
"    if (!p_try_top) p_uncaught(e);\n"
"    p_try_top->exc = e;\n"
"    longjmp(p_try_top->buf, 1);\n"
"}\n"
"\n"
"/* ---- 值：list 的元素 ----\n"
"   一个 list 只能装同一种类型，所以每个元素自带一个小标签：\n"
"   0 数字  1 字符串  2 列表  3 对象  4 NULL */\n"
"typedef struct { int tag; union { double d; const char *s; void *o; } u; } PVal;\n"
"typedef struct { PVal *it; long long len, cap; } PList;\n"
"static char *p_class_name(void *o);\n"
"static int p_streq(const char *a, const char *b);\n"
"static char *p_dup(const char *s);\n"
"static void *p_mem_l(size_t n);\n"
"static void *p_mem_d(size_t n);\n"
"typedef struct { PVal key, val; int state; } PDSlot;   /* 0 空 1 用 2 墓碑 */\n"
"typedef struct { PDSlot *s; long long cap, len, tomb; PVal *ord; long long olen, ocap; } PDict;\n"
"\n"
"/* ---------------- GC：标记-清除（保守扫描栈和寄存器） ----------------\n"
"   堆上只有三类东西：str / list / class 实例。每块前面带一个头，回收时\n"
"   先把\"栈、寄存器、全局变量、以及活对象里的字段\"都扫一遍，扫到谁就标记\n"
"   谁，最后把没标记的整块扔掉。字符串块里不可能有指针，列表只存 double，\n"
"   所以只有 class 实例需要继续往下扫。 */\n"
"#define P_GC_STR  0\n"
"#define P_GC_LIST 1\n"
"#define P_GC_OBJ  2\n"
"#define P_GC_DICT 3\n"
"\n"
"typedef struct P_GCBlock {\n"
"    struct P_GCBlock *next;\n"
"    size_t size;      /* 用户数据字节数 */\n"
"    unsigned kind;\n"
"    unsigned mark;\n"
"} P_GCBlock;\n"
"\n"
"static P_GCBlock *p_gc_all;      /* 所有块（后进先出链表，只是个登记簿） */\n"
"static size_t p_gc_since;        /* 距上次回收分配了多少 */\n"
"static size_t p_gc_live;         /* 现在堆上活着多少字节 */\n"
"static size_t p_gc_peak;\n"
"static size_t p_gc_threshold = (size_t)32 << 20;\n"
"static int p_gc_on;              /* 编译期决定：pcc 不带 --no-gc 就是 1 */\n"
"static long long p_gc_runs;\n"
"static char *p_stack_bottom;     /* main 里记下的栈底 */\n"
"static void ***p_gc_root_tab;    /* 全局变量里\"可能是指针\"的那些的地址表 */\n"
"static size_t p_gc_root_n;\n"
"\n"
"/* 每次回收时把块按地址排好序，找\"这个地址落在哪个块里\"用二分 */\n"
"static P_GCBlock **p_gc_sorted;\n"
"static size_t p_gc_sorted_cap, p_gc_nblocks;\n"
"\n"
"static void p_gc_collect(void);\n"
"\n"
"static int p_gc_cmp(const void *a, const void *b) {\n"
"    const P_GCBlock *x = *(P_GCBlock *const *)a;\n"
"    const P_GCBlock *y = *(P_GCBlock *const *)b;\n"
"    return (x < y) ? -1 : (x > y);\n"
"}\n"
"\n"
"/* 地址落在哪个块里？（允许指向块内部，宁可多留不可错杀） */\n"
"static P_GCBlock *p_gc_find(void *p) {\n"
"    char *c = (char *)p;\n"
"    size_t lo = 0, hi = p_gc_nblocks;\n"
"    P_GCBlock *best = NULL;\n"
"    while (lo < hi) {\n"
"        size_t mid = (lo + hi) / 2;\n"
"        char *s = (char *)(p_gc_sorted[mid] + 1);\n"
"        if (s <= c) { best = p_gc_sorted[mid]; lo = mid + 1; }\n"
"        else hi = mid;\n"
"    }\n"
"    if (best && c < (char *)(best + 1) + best->size) return best;\n"
"    return NULL;\n"
"}\n"
"\n"
"static P_GCBlock **p_gc_work;\n"
"static size_t p_gc_work_n, p_gc_work_cap;\n"
"\n"
"static void p_gc_push(P_GCBlock *b) {\n"
"    if (!b || b->mark) return;\n"
"    b->mark = 1;\n"
"    if (p_gc_work_n == p_gc_work_cap) {\n"
"        p_gc_work_cap = p_gc_work_cap ? p_gc_work_cap * 2 : 256;\n"
"        p_gc_work = (P_GCBlock **)realloc(p_gc_work, p_gc_work_cap * sizeof(P_GCBlock *));\n"
"        if (!p_gc_work) { fprintf(stderr, \"P runtime: GC 工作栈没内存了\\n\"); exit(70); }\n"
"    }\n"
"    p_gc_work[p_gc_work_n++] = b;\n"
"}\n"
"\n"
"static void p_gc_mark_range(void **lo, void **hi) {\n"
"    void **p;\n"
"    for (p = lo; p < hi; p++) {\n"
"        P_GCBlock *b = p_gc_find(*p);\n"
"        if (b) p_gc_push(b);\n"
"    }\n"
"}\n"
"\n"
"static void p_gc_drain(void) {\n"
"    while (p_gc_work_n) {\n"
"        P_GCBlock *b = p_gc_work[--p_gc_work_n];\n"
"        size_t i, n;\n"
"        void **w;\n"
"        if (b->kind == P_GC_LIST) {\n"
"            /* 元素可能是字符串 / 对象 / 嵌套 list，都要跟着往下标 */\n"
"            PList *gl = (PList *)(b + 1);\n"
"            long long gk;\n"
"            for (gk = 0; gk < gl->len; gk++) {\n"
"                PVal gv = gl->it[gk];\n"
"                P_GCBlock *gt;\n"
"                if (gv.tag == 0 || gv.tag == 4 || !gv.u.o) continue;\n"
"                gt = p_gc_find(gv.u.o);\n"
"                if (gt) p_gc_push(gt);\n"
"            }\n"
"            continue;\n"
"        }\n"
"        if (b->kind == P_GC_DICT) {\n"
"            PDict *gd = (PDict *)(b + 1);\n"
"            long long gi;\n"
"            for (gi = 0; gi < gd->cap; gi++) {\n"
"                P_GCBlock *gt;\n"
"                if (gd->s[gi].state != 1) continue;\n"
"                if (!(gd->s[gi].key.tag == 0 || gd->s[gi].key.tag == 4 || gd->s[gi].key.tag == 5) && gd->s[gi].key.u.o) {\n"
"                    gt = p_gc_find(gd->s[gi].key.u.o);\n"
"                    if (gt) p_gc_push(gt);\n"
"                }\n"
"                if (!(gd->s[gi].val.tag == 0 || gd->s[gi].val.tag == 4 || gd->s[gi].val.tag == 5) && gd->s[gi].val.u.o) {\n"
"                    gt = p_gc_find(gd->s[gi].val.u.o);\n"
"                    if (gt) p_gc_push(gt);\n"
"                }\n"
"            }\n"
"            continue;\n"
"        }\n"
"        if (b->kind != P_GC_OBJ) continue;   /* 字符串没指针 */\n"
"        w = (void **)(b + 1);\n"
"        n = b->size / sizeof(void *);\n"
"        for (i = 0; i < n; i++) {\n"
"            P_GCBlock *t = p_gc_find(w[i]);\n"
"            if (t) p_gc_push(t);\n"
"        }\n"
"    }\n"
"}\n"
"\n"
"static void p_gc_collect(void) {\n"
"    jmp_buf regs;\n"
"    P_GCBlock *b, **pp;\n"
"    size_t i;\n"
"    char *sp, *lo, *hi, *rb;\n"
"\n"
"    if (!p_gc_on) return;\n"
"    setjmp(regs);   /* 把寄存器里的活指针也抖到 jmp_buf 里 */\n"
"\n"
"    /* 1. 建地址索引，顺手把标记清掉 */\n"
"    p_gc_nblocks = 0;\n"
"    for (b = p_gc_all; b; b = b->next) {\n"
"        if (p_gc_nblocks == p_gc_sorted_cap) {\n"
"            p_gc_sorted_cap = p_gc_sorted_cap ? p_gc_sorted_cap * 2 : 1024;\n"
"            p_gc_sorted = (P_GCBlock **)realloc(p_gc_sorted, p_gc_sorted_cap * sizeof(P_GCBlock *));\n"
"            if (!p_gc_sorted) { fprintf(stderr, \"P runtime: GC 索引没内存了\\n\"); exit(70); }\n"
"        }\n"
"        p_gc_sorted[p_gc_nblocks++] = b;\n"
"        b->mark = 0;\n"
"    }\n"
"    if (p_gc_nblocks > 1) qsort(p_gc_sorted, p_gc_nblocks, sizeof(P_GCBlock *), p_gc_cmp);\n"
"\n"
"    /* 2. 根：寄存器 + 栈 + 全局变量 */\n"
"    rb = (char *)&regs;\n"
"    p_gc_mark_range((void **)rb, (void **)(rb + sizeof regs));\n"
"    sp = rb + sizeof regs;\n"
"    lo = sp;\n"
"    hi = p_stack_bottom ? p_stack_bottom : sp;\n"
"    if (lo > hi) { char *t = lo; lo = hi; hi = t; }\n"
"    p_gc_mark_range((void **)(((size_t)lo + sizeof(void *) - 1) & ~(sizeof(void *) - 1)), (void **)hi);\n"
"    for (i = 0; i < p_gc_root_n; i++) {\n"
"        void **r = p_gc_root_tab[i];\n"
"        if (r && *r) p_gc_mark_range(r, r + 1);\n"
"    }\n"
"    p_gc_drain();\n"
"\n"
"    /* 3. 清扫：没标记的整块扔掉 */\n"
"    pp = &p_gc_all;\n"
"    while (*pp) {\n"
"        b = *pp;\n"
"        if (b->mark) {\n"
"            pp = &b->next;\n"
"        } else {\n"
"            *pp = b->next;\n"
"            if (b->kind == P_GC_LIST) free(((PList *)(b + 1))->it);\n"
"            if (b->kind == P_GC_DICT) { free(((PDict *)(b + 1))->s); free(((PDict *)(b + 1))->ord); }\n"
"            p_gc_live -= b->size;\n"
"            free(b);\n"
"        }\n"
"    }\n"
"    p_gc_since = 0;\n"
"    p_gc_runs++;\n"
"}\n"
"\n"
"/* 唯一的分配入口。kind 决定回收时要不要继续往下扫里面的字段。 */\n"
"static void *p_gc_alloc(size_t n, unsigned kind) {\n"
"    P_GCBlock *b;\n"
"    if (p_gc_on && p_gc_since >= p_gc_threshold) p_gc_collect();\n"
"    if (n == 0) n = 1;\n"
"    b = (P_GCBlock *)malloc(sizeof(P_GCBlock) + n);\n"
"    if (!b) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    b->size = n;\n"
"    b->kind = kind;\n"
"    b->mark = 0;\n"
"    b->next = p_gc_all;\n"
"    p_gc_all = b;\n"
"    p_gc_since += sizeof(P_GCBlock) + n;\n"
"    p_gc_live += n;\n"
"    if (p_gc_live > p_gc_peak) p_gc_peak = p_gc_live;\n"
"    memset(b + 1, 0, n);\n"
"    return (void *)(b + 1);\n"
"}\n"
"\n"
"static void *p_mem(size_t n) { return p_gc_alloc(n, P_GC_OBJ); }      /* 默认按\"里面有指针\"处理 */\n"
"static void *p_mem_s(size_t n) { return p_gc_alloc(n, P_GC_STR); }\n"
"static void *p_mem_l(size_t n) { return p_gc_alloc(n, P_GC_LIST); }\n"
"static void *p_mem_d(size_t n) { return p_gc_alloc(n, P_GC_DICT); }\n"
"\n"
"/* --no-gc 时的手动释放；GC 开着就 panic（抛异常，不是 exit） */\n"
"static void p_gc_free(void *p, unsigned kind, const char *who) {\n"
"    P_GCBlock **pp, *b;\n"
"    char msg[160];\n"
"    if (!p) return;\n"
"    if (p_gc_on) {\n"
"        snprintf(msg, sizeof msg, \"GC 开着的时候不能调用 free_%s()（要用 pcc --no-gc 编译）\", who);\n"
"        p_throw_msg(msg);\n"
"        return;\n"
"    }\n"
"    for (pp = &p_gc_all; *pp; pp = &(*pp)->next) {\n"
"        b = *pp;\n"
"        if ((void *)(b + 1) == p) {\n"
"            if (b->kind != kind) {\n"
"                snprintf(msg, sizeof msg, \"free_%s() 拿到的东西类型不对（它不是 %s）\", who, who);\n"
"                p_throw_msg(msg);\n"
"                return;\n"
"            }\n"
"            if (b->kind == P_GC_LIST) free(((PList *)(b + 1))->it);\n"
"            if (b->kind == P_GC_DICT) { free(((PDict *)(b + 1))->s); free(((PDict *)(b + 1))->ord); }\n"
"            *pp = b->next;\n"
"            p_gc_live -= b->size;\n"
"            free(b);\n"
"            return;\n"
"        }\n"
"    }\n"
"    /* 不在堆登记簿里（比如 \"abc\" 这种静态字面量）：什么都不做 */\n"
"}\n"
"\n"
"static void p_gc_set_threshold(size_t n) { p_gc_threshold = n ? n : 1; }\n"
"static int p_gc_is_on(void) { return p_gc_on ? 1 : 0; }\n"
"static long long p_gc_run_count(void) { return p_gc_runs; }\n"
"static size_t p_gc_live_bytes(void) { return p_gc_live; }\n"
"static size_t p_gc_peak_bytes(void) { return p_gc_peak; }\n"
"static char *p_dup(const char *s) {\n"
"    size_t n = strlen(s) + 1; char *r = (char *)p_mem_s(n); memcpy(r, s, n); return r;\n"
"}\n"
"static char *p_cat(const char *a, const char *b) {\n"
"    size_t la, lb;\n"
"    if (!a) a = \"\"; /* NULL 当作空串：input 读到 EOF 时不会炸 */\n"
"    if (!b) b = \"\";\n"
"    la = strlen(a); lb = strlen(b);\n"
"    char *r = (char *)p_mem_s(la + lb + 1);\n"
"    memcpy(r, a, la); memcpy(r + la, b, lb + 1);\n"
"    return r;\n"
"}\n"
"/* 对象头上第一格就是类型卡，所以随便什么实例都能问出类名 */\n"
"static char *p_class_name(void *o) {\n"
"    P_ClassInfo *c = o ? *(P_ClassInfo **)o : NULL;\n"
"    return p_dup(c && c->name ? c->name : \"?\");\n"
"}\n"
"static char *p_i2s(long long v) { char b[32]; snprintf(b, sizeof b, \"%lld\", v); return p_dup(b); }\n"
"static char *p_f2s(double v) { char b[40]; snprintf(b, sizeof b, \"%g\", v); return p_dup(b); }\n"
"static char *p_b2s(int v) { return p_dup(v ? \"true\" : \"false\"); }\n"
"static char *p_u2s(unsigned long long v) { char b[32]; snprintf(b, sizeof b, \"%llu\", v); return p_dup(b); }\n"
"static char *p_ld2s(long double v) { char b[64]; snprintf(b, sizeof b, \"%Lg\", v); return p_dup(b); }\n"
"\n"
"/* ---- 真假：空即假 ---- */\n"
"static int p_istrue_s(const char *s) { return s && *s; }\n"
"static int p_istrue_l(PList *l) { return l && l->len > 0; }\n"
"\n"
"/* ---- 内建模块 sys：宿主原语（标准库 stdio.p / stdlist.p 都建在它上面） ---- */\n"
"static void p_sys_put(const char *s) { fputs(s ? s : \"NULL\", stdout); }\n"
"static void p_sys_put_int(long long v) { printf(\"%lld\", v); }\n"
"static void p_sys_put_float(double v) { printf(\"%g\", v); }\n"
"static void p_sys_put_bool(int v) { fputs(v ? \"true\" : \"false\", stdout); }\n"
"static void p_sys_flush(void) { fflush(stdout); }\n"
"static char *p_sys_getline(void) {\n"
"    size_t cap = 64, len = 0; char *buf; int c; char *r;\n"
"    buf = (char *)malloc(cap); if (!buf) exit(70);\n"
"    while ((c = fgetc(stdin)) != EOF && c != '\\n') {\n"
"        if (len + 2 > cap) { cap *= 2; buf = (char *)realloc(buf, cap); if (!buf) exit(70); }\n"
"        buf[len++] = (char)c;\n"
"    }\n"
"    if (c == EOF && len == 0) { free(buf); return NULL; }\n"
"    buf[len] = 0;\n"
"    r = p_dup(buf); free(buf); return r;\n"
"}\n"
"static int p_args_c;\n"
"static char **p_args_v;\n"
"static void p_set_args(int c, char **v) { p_args_c = c; p_args_v = v; }\n"
"static long long p_args_count(void) { return (long long)p_args_c; }\n"
"static char *p_args_at(long long i) {\n"
"    if (i < 0 || i >= (long long)p_args_c) return p_dup(\"\");\n"
"    return p_dup(p_args_v[i] ? p_args_v[i] : \"\");\n"
"}\n"
"static long long p_sys_len(PList *l) { return l ? l->len : 0; }\n"
"static void p_sys_cut(PList *l, long long n) {\n"
"    if (!l) return;\n"
"    if (n < 0) n = 0;\n"
"    if (n < l->len) l->len = n;\n"
"}\n"
"\n"
"/* ---- 列表 ---- */\n"
"static PVal p_vnum(double v) { PVal x; x.tag = 0; x.u.d = v; return x; }\n"
"static PVal p_vstr(const char *s) { PVal x; x.tag = 1; x.u.s = s; return x; }\n"
"static PVal p_vlist(PList *l) { PVal x; x.tag = 2; x.u.o = (void *)l; return x; }\n"
"static PVal p_vobj(void *o) { PVal x; x.tag = 3; x.u.o = o; return x; }\n"
"static PVal p_vnull(void) { PVal x; x.tag = 4; x.u.o = NULL; return x; }\n"
"static PVal p_vbool(int b) { PVal x; x.tag = 5; x.u.d = b ? 1 : 0; return x; }\n"
"static PVal p_vdict(PDict *d) { PVal x; x.tag = 6; x.u.o = (void *)d; return x; }\n"
"static PVal p_i(long long v) { return p_vnum((double)v); }\n"
"static PVal p_f(double v) { return p_vnum(v); }\n"
"static const char *p_tag_name(int t) {\n"
"    switch (t) {\n"
"    case 0: return \"数字\";\n"
"    case 1: return \"字符串\";\n"
"    case 2: return \"列表\";\n"
"    case 3: return \"对象\";\n"
"    case 5: return \"布尔\";\n"
"    case 6: return \"字典\";\n"
"    default: return \"NULL\";\n"
"    }\n"
"}\n"
"/* 一个 list 只能装同一种类型；NULL 例外，进哪个 list 都行 */\n"
"static void p_lcheck(PList *l, PVal v) {\n"
"    char msg[200];\n"
"    if (!l || l->len == 0) return;\n"
"    if (l->it[0].tag == v.tag) return;\n"
"    if (l->it[0].tag == 4 || v.tag == 4) return;\n"
"    if (l->it[0].tag >= 5 && v.tag >= 5) return;   /* 布尔混数字，按数值算同一类 */\n"
"    snprintf(msg, sizeof msg, \"list 里的元素必须是同一种类型：这个 list 装的是%s，现在要塞进去一个%s\",\n"
"             p_tag_name(l->it[0].tag), p_tag_name(v.tag));\n"
"    p_throw_msg(msg);\n"
"}\n"
"static PList *p_lnew(void) {\n"
"    PList *l = (PList *)p_mem_l(sizeof(PList));\n"
"    l->cap = 4; l->len = 0;\n"
"    l->it = (PVal *)malloc(sizeof(PVal) * (size_t)l->cap); /* 要被 realloc，不能带头 */\n"
"    if (!l->it) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    return l;\n"
"}\n"
"static PList *p_lpush(PList *l, PVal n);\n"
"static PList *p_lcat(PList *a, PList *b) {\n"
"    PList *r = p_lnew();\n"
"    long long i;\n"
"    if (a) for (i = 0; i < a->len; i++) p_lpush(r, a->it[i]);\n"
"    if (b) for (i = 0; i < b->len; i++) p_lpush(r, b->it[i]);\n"
"    return r;\n"
"}\n"
"/* 不做同类检查：给 dict 的 keys/values 这种天生混类型的地方用 */\n"
"static PList *p_lpush_raw(PList *l, PVal n) {\n"
"    if (!l) return l;\n"
"    if (l->len + 1 > l->cap) {\n"
"        l->cap *= 2;\n"
"        l->it = (PVal *)realloc(l->it, sizeof(PVal) * (size_t)l->cap);\n"
"        if (!l->it) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    }\n"
"    l->it[l->len++] = n;\n"
"    return l;\n"
"}\n"
"static PList *p_lpush(PList *l, PVal n) {\n"
"    if (!l) return l;\n"
"    p_lcheck(l, n);\n"
"    return p_lpush_raw(l, n);\n"
"}\n"
"static PList *p_linsert(PList *l, PVal n, long long idx) {\n"
"    long long i;\n"
"    if (!l) return l;\n"
"    if (idx < 0) idx = 0;\n"
"    if (idx > l->len) idx = l->len;\n"
"    p_lpush(l, n);\n"
"    for (i = l->len - 1; i > idx; i--) l->it[i] = l->it[i - 1];\n"
"    l->it[idx] = n;\n"
"    return l;\n"
"}\n"
"static PVal p_lget(PList *l, long long idx) {\n"
"    PVal z = p_vnull();\n"
"    if (!l) return z;\n"
"    if (idx < 0) idx += l->len;\n"
"    if (idx < 0 || idx >= l->len) {\n"
"        { char b[128]; snprintf(b, sizeof b, \"列表下标 %lld 越界（长度 %lld）\", idx, l->len);\n"
"          p_throw_msg(b); }\n"
"        return z;\n"
"    }\n"
"    return l->it[idx];\n"
"}\n"
"static double p_lgetf(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.d; }\n"
"static long long p_lgeti(PList *l, long long idx) { PVal v = p_lget(l, idx); return (long long)v.u.d; }\n"
"static int p_lgetb(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.d != 0; }\n"
"static const char *p_lgets(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.s; }\n"
"static PList *p_lgetl(PList *l, long long idx) { PVal v = p_lget(l, idx); return (PList *)v.u.o; }\n"
"static void *p_lgeto(PList *l, long long idx) { PVal v = p_lget(l, idx); return v.u.o; }\n"
"static PList *p_lset(PList *l, long long idx, PVal n) {\n"
"    if (!l) return l;\n"
"    if (idx < 0) idx += l->len;\n"
"    if (idx < 0 || idx > l->len) {\n"
"        { char b[128]; snprintf(b, sizeof b, \"列表下标 %lld 越界（长度 %lld）\", idx, l->len);\n"
"          p_throw_msg(b); }\n"
"        return l;\n"
"    }\n"
"    if (idx == l->len) return p_lpush(l, n);\n"
"    p_lcheck(l, n);\n"
"    l->it[idx] = n;\n"
"    return l;\n"
"}\n"
"static long long p_llen(PList *l) { return l ? l->len : 0; }\n"
"static int p_veq(PVal a, PVal b) {\n"
"    if (a.tag == 4 || b.tag == 4) return a.tag == b.tag;\n"
"    if (a.tag != b.tag) return 0;\n"
"    if (a.tag == 1) return p_streq(a.u.s, b.u.s);\n"
"    if (a.tag == 0 || a.tag == 5) return a.u.d == b.u.d;\n"
"    return a.u.o == b.u.o;\n"
"}\n"
"static int p_lremove(PList *l, PVal v, long long start) {\n"
"    long long i;\n"
"    if (!l) return 0;\n"
"    if (start < 0) start = 0;\n"
"    for (i = start; i < l->len; i++) {\n"
"        if (p_veq(l->it[i], v)) {\n"
"            long long k;\n"
"            for (k = i; k < l->len - 1; k++) l->it[k] = l->it[k + 1];\n"
"            l->len--;\n"
"            return 1;\n"
"        }\n"
"    }\n"
"    return 0;\n"
"}\n"
"static int p_vlt(PVal a, PVal b) {\n"
"    if (a.tag == 1) return strcmp(a.u.s ? a.u.s : \"\", b.u.s ? b.u.s : \"\") < 0;\n"
"    if (a.tag == 0 || a.tag == 5) return a.u.d < b.u.d;\n"
"    return a.u.o < b.u.o;\n"
"}\n"
"static void p_lsort(PList *l, const char *order) {\n"
"    int up = !(order && !strcmp(order, \"down\"));\n"
"    long long i;\n"
"    if (!l) return;\n"
"    for (i = 1; i < l->len; i++) {\n"
"        PVal key = l->it[i];\n"
"        long long j = i - 1;\n"
"        while (j >= 0 && (up ? p_vlt(key, l->it[j]) : p_vlt(l->it[j], key))) {\n"
"            l->it[j + 1] = l->it[j];\n"
"            j--;\n"
"        }\n"
"        l->it[j + 1] = key;\n"
"    }\n"
"}\n"
"/* 列表 -> 文本：数字 %g、字符串带引号、嵌套递归、NULL 照写 */\n"
"static void p_sb_add(char **b, size_t *n, size_t *c, const char *t) {\n"
"    size_t m = strlen(t);\n"
"    if (*n + m + 1 > *c) {\n"
"        while (*n + m + 1 > *c) *c = *c ? *c * 2 : 64;\n"
"        *b = (char *)realloc(*b, *c);\n"
"        if (!*b) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    }\n"
"    memcpy(*b + *n, t, m + 1);\n"
"    *n += m;\n"
"}\n"
"static void p_val_str(PVal v, char **b, size_t *n, size_t *c);\n""static void p_dict_str(PDict *d, char **b, size_t *n, size_t *c);\n"
"static void p_list_str(PList *l, char **b, size_t *n, size_t *c) {\n"
"    long long i;\n"
"    p_sb_add(b, n, c, \"[\");\n"
"    if (l) for (i = 0; i < l->len; i++) {\n"
"        if (i) p_sb_add(b, n, c, \", \");\n"
"        p_val_str(l->it[i], b, n, c);\n"
"    }\n"
"    p_sb_add(b, n, c, \"]\");\n"
"}\n"
"static void p_val_str(PVal v, char **b, size_t *n, size_t *c) {\n"
"    char tmp[64];\n"
"    switch (v.tag) {\n"
"    case 0:\n"
"        snprintf(tmp, sizeof tmp, \"%g\", v.u.d);\n"
"        p_sb_add(b, n, c, tmp);\n"
"        break;\n"
"    case 1: {\n"
"        const char *s = v.u.s ? v.u.s : \"\";\n"
"        p_sb_add(b, n, c, \"\\\"\");\n"
"        for (; *s; s++) {\n"
"            char one[8];\n"
"            if (*s == '\\\\' || *s == '\"') { one[0] = '\\\\'; one[1] = *s; one[2] = 0; }\n"
"            else if (*s == '\\n') { one[0] = '\\\\'; one[1] = 'n'; one[2] = 0; }\n"
"            else if (*s == '\\t') { one[0] = '\\\\'; one[1] = 't'; one[2] = 0; }\n"
"            else { one[0] = *s; one[1] = 0; }\n"
"            p_sb_add(b, n, c, one);\n"
"        }\n"
"        p_sb_add(b, n, c, \"\\\"\");\n"
"        break;\n"
"    }\n"
"    case 5: p_sb_add(b, n, c, v.u.d != 0 ? \"true\" : \"false\"); break;\n"
"    case 2: p_list_str((PList *)v.u.o, b, n, c); break;\n"
"    case 6: p_dict_str((PDict *)v.u.o, b, n, c); break;\n"
"    case 3: p_sb_add(b, n, c, p_class_name(v.u.o)); break;\n"
"    default: p_sb_add(b, n, c, \"NULL\"); break;\n"
"    }\n"
"}\n"
"static char *p_lstr(PList *l) {\n"
"    char *b = NULL; size_t n = 0, c = 0;\n"
"    p_list_str(l, &b, &n, &c);\n"
"    if (!b) b = p_dup(\"[]\");\n"
"    return b;\n"
"}\n"
"\n"
"/* ---- 字典 ---- */\n"
"/* 键：str 或数字（bool 按数字存）；值：任意 PVal。\n"
"   开放寻址哈希表，装到 3/4 就翻倍。 */\n"
"static unsigned long long p_khash(PVal k) {\n"
"    unsigned long long h = 1469598103934665603ULL;\n"
"    if (k.tag == 1) {\n"
"        const unsigned char *s = (const unsigned char *)(k.u.s ? k.u.s : \"\");\n"
"        while (*s) { h ^= (unsigned long long)*s++; h *= 1099511628211ULL; }\n"
"    } else {\n"
"        unsigned long long b;\n"
"        memcpy(&b, &k.u.d, 8);\n"
"        h ^= b;\n"
"        h *= 1099511628211ULL;\n"
"    }\n"
"    h ^= h >> 33;\n"
"    h *= 0xff51afd7ed558ccdULL;\n"
"    h ^= h >> 33;\n"
"    return h;\n"
"}\n"
"\n"
"static PVal p_dkey(PVal k) {\n"
"    if (k.tag == 5) return p_vnum(k.u.d);\n"
"    if (k.tag != 0 && k.tag != 1) {\n"
"        char b[220];\n"
"        char *t = NULL; size_t n = 0, c = 0;\n"
"        p_val_str(k, &t, &n, &c);\n"
"        snprintf(b, sizeof b, \"字典的键只能是 str 或数字，这里是%s（%s）\", p_tag_name(k.tag), t ? t : \"\");\n"
"        free(t);\n"
"        p_throw_msg(b);\n"
"    }\n"
"    return k;\n"
"}\n"
"\n"
"/* 插入顺序单独记一份，跟 Python 一样：keys() / 打印都按插入顺序来 */\n"
"static void p_ord_add(PDict *d, PVal k) {\n"
"    if (d->olen + 1 > d->ocap) {\n"
"        d->ocap = d->ocap ? d->ocap * 2 : 8;\n"
"        d->ord = (PVal *)realloc(d->ord, sizeof(PVal) * (size_t)d->ocap);\n"
"        if (!d->ord) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    }\n"
"    d->ord[d->olen++] = k;\n"
"}\n"
"\n"
"static void p_ord_del(PDict *d, PVal k) {\n"
"    long long i, j;\n"
"    for (i = 0; i < d->olen; i++) {\n"
"        if (p_veq(d->ord[i], k)) {\n"
"            for (j = i; j < d->olen - 1; j++) d->ord[j] = d->ord[j + 1];\n"
"            d->olen--;\n"
"            return;\n"
"        }\n"
"    }\n"
"}\n"
"\n"
"static PDict *p_dnew(void) {\n"
"    PDict *d = (PDict *)p_mem_d(sizeof(PDict));\n"
"    d->cap = 8; d->len = 0; d->tomb = 0;\n"
"    d->olen = 0; d->ocap = 0; d->ord = NULL;\n"
"    d->s = (PDSlot *)malloc(sizeof(PDSlot) * (size_t)d->cap);\n"
"    if (!d->s) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    memset(d->s, 0, sizeof(PDSlot) * (size_t)d->cap);\n"
"    return d;\n"
"}\n"
"\n"
"static long long p_dslot(PDict *d, PVal k) {\n"
"    unsigned long long mask, i;\n"
"    long long probes;\n"
"    if (!d || d->cap <= 0) return -1;\n"
"    mask = (unsigned long long)d->cap - 1;\n"
"    i = p_khash(k) & mask;\n"
"    for (probes = 0; probes < d->cap; probes++) {\n"
"        PDSlot *sl = &d->s[i];\n"
"        if (sl->state == 0) return -1;\n"
"        if (sl->state == 1 && p_veq(sl->key, k)) return (long long)i;\n"
"        i = (i + 1) & mask;\n"
"    }\n"
"    return -1;\n"
"}\n"
"\n"
"static PDict *p_dset(PDict *d, PVal k, PVal v);\n"
"\n"
"static void p_dgrow(PDict *d) {\n"
"    long long oc = d->cap, i;\n"
"    PDSlot *os = d->s;\n"
"    d->cap = oc * 2;\n"
"    d->s = (PDSlot *)malloc(sizeof(PDSlot) * (size_t)d->cap);\n"
"    if (!d->s) { fprintf(stderr, \"P runtime: out of memory\\n\"); exit(70); }\n"
"    memset(d->s, 0, sizeof(PDSlot) * (size_t)d->cap);\n"
"    d->len = 0; d->tomb = 0;\n"
"    for (i = 0; i < oc; i++)\n"
"        if (os[i].state == 1) p_dset(d, os[i].key, os[i].val);\n"
"    free(os);\n"
"}\n"
"\n"
"static PDict *p_dset(PDict *d, PVal k, PVal v) {\n"
"    unsigned long long mask, i;\n"
"    long long probes, first_tomb = -1;\n"
"    if (!d) { p_throw_msg(\"这个 dict 还是 NULL（没 new 过）\"); return d; }\n"
"    k = p_dkey(k);\n"
"    if ((d->len + d->tomb + 1) * 4 >= d->cap * 3) p_dgrow(d);\n"
"    mask = (unsigned long long)d->cap - 1;\n"
"    i = p_khash(k) & mask;\n"
"    for (probes = 0; probes < d->cap; probes++) {\n"
"        PDSlot *sl = &d->s[i];\n"
"        if (sl->state == 1 && p_veq(sl->key, k)) { sl->val = v; return d; }\n"
"        if (sl->state == 2 && first_tomb < 0) first_tomb = (long long)i;\n"
"        if (sl->state == 0) {\n"
"            long long at = (first_tomb >= 0) ? first_tomb : (long long)i;\n"
"            d->s[at].key = k; d->s[at].val = v; d->s[at].state = 1;\n"
"            if (first_tomb >= 0) d->tomb--;\n"
"            d->len++;\n"
"            p_ord_add(d, k);\n"
"            return d;\n"
"        }\n"
"        i = (i + 1) & mask;\n"
"    }\n"
"    if (first_tomb >= 0) {\n"
"        d->s[first_tomb].key = k; d->s[first_tomb].val = v; d->s[first_tomb].state = 1;\n"
"        d->tomb--; d->len++;\n"
"        p_ord_add(d, k);\n"
"    }\n"
"    return d;\n"
"}\n"
"\n"
"static PVal p_dget(PDict *d, PVal k) {\n"
"    long long at;\n"
"    if (!d) p_throw_msg(\"这个 dict 还是 NULL（没 new 过）\");\n"
"    k = p_dkey(k);\n"
"    at = p_dslot(d, k);\n"
"    if (at < 0) {\n"
"        char msg[240];\n"
"        char *t = NULL; size_t n = 0, c = 0;\n"
"        p_val_str(k, &t, &n, &c);\n"
"        snprintf(msg, sizeof msg, \"字典里没有这个键：%s\", t ? t : \"\");\n"
"        free(t);\n"
"        p_throw_msg(msg);\n"
"        return p_vnull();\n"
"    }\n"
"    return d->s[at].val;\n"
"}\n"
"\n"
"static int p_dhas(PDict *d, PVal k) {\n"
"    if (!d) return 0;\n"
"    return p_dslot(d, p_dkey(k)) >= 0;\n"
"}\n"
"\n"
"static PVal p_dgetdef(PDict *d, PVal k, PVal def) {\n"
"    long long at;\n"
"    if (!d) return def;\n"
"    at = p_dslot(d, p_dkey(k));\n"
"    return at < 0 ? def : d->s[at].val;\n"
"}\n"
"\n"
"static long long p_dlen(PDict *d) { return d ? d->len : 0; }\n"
"\n"
"static const char *p_dgets(PDict *d, PVal k) { return p_dget(d, k).u.s; }\n"
"static long long p_dgeti(PDict *d, PVal k) { return (long long)p_dget(d, k).u.d; }\n"
"static double p_dgetn(PDict *d, PVal k) { return p_dget(d, k).u.d; }\n"
"static int p_dgetb(PDict *d, PVal k) { return p_dget(d, k).u.d != 0; }\n"
"static PList *p_dgetl(PDict *d, PVal k) { return (PList *)p_dget(d, k).u.o; }\n"
"static PDict *p_dgetd(PDict *d, PVal k) { return (PDict *)p_dget(d, k).u.o; }\n"
"static void *p_dgeto(PDict *d, PVal k) { return p_dget(d, k).u.o; }\n"
"\n"
"static int p_dremove(PDict *d, PVal k) {\n"
"    long long at;\n"
"    if (!d) return 0;\n"
"    at = p_dslot(d, p_dkey(k));\n"
"    if (at < 0) return 0;\n"
"    k = p_dkey(k);\n"
"    d->s[at].state = 2;\n"
"    d->s[at].key = p_vnull();\n"
"    d->s[at].val = p_vnull();\n"
"    d->len--;\n"
"    d->tomb++;\n"
"    p_ord_del(d, k);\n"
"    return 1;\n"
"}\n"
"\n"
"static PList *p_dkeys(PDict *d) {\n"
"    PList *r = p_lnew();\n"
"    long long i;\n"
"    if (!d) return r;\n"
"    for (i = 0; i < d->olen; i++) p_lpush_raw(r, d->ord[i]);\n"
"    return r;\n"
"}\n"
"\n"
"static PList *p_dvals(PDict *d) {\n"
"    PList *r = p_lnew();\n"
"    long long i;\n"
"    if (!d) return r;\n"
"    for (i = 0; i < d->olen; i++) {\n"
"        long long at = p_dslot(d, d->ord[i]);\n"
"        if (at >= 0) p_lpush_raw(r, d->s[at].val);\n"
"    }\n"
"    return r;\n"
"}\n"
"\n"
"static int p_dclear(PDict *d) {\n"
"    long long i;\n"
"    if (!d) return 0;\n"
"    for (i = 0; i < d->cap; i++) {\n"
"        d->s[i].state = 0;\n"
"        d->s[i].key = p_vnull();\n"
"        d->s[i].val = p_vnull();\n"
"    }\n"
"    d->len = 0; d->tomb = 0; d->olen = 0;\n"
"    return 1;\n"
"}\n"
"\n"
"static int p_istrue_d(PDict *d) { return d && d->len > 0; }\n"
"\n"
"static void p_dict_str(PDict *d, char **b, size_t *n, size_t *c) {\n"
"    long long i;\n"
"    p_sb_add(b, n, c, \"{\");\n"
"    if (d) for (i = 0; i < d->olen; i++) {\n"
"        long long at = p_dslot(d, d->ord[i]);\n"
"        if (at < 0) continue;\n"
"        if (i) p_sb_add(b, n, c, \", \");\n"
"        p_val_str(d->ord[i], b, n, c);\n"
"        p_sb_add(b, n, c, \": \");\n"
"        p_val_str(d->s[at].val, b, n, c);\n"
"    }\n"
"    p_sb_add(b, n, c, \"}\");\n"
"}\n"
"\n"
"static char *p_dstr(PDict *d) {\n"
"    char *b = NULL; size_t n = 0, c = 0;\n"
"    p_dict_str(d, &b, &n, &c);\n"
"    if (!b) b = p_dup(\"{}\");\n"
"    return b;\n"
"}\n"
"/* ---- 运算 ---- */\n"
"static void p_zdiv(const char *who) {\n"
"    char b[64];\n"
"    snprintf(b, sizeof b, \"除数为 0（运算符 %s）\", who);\n"
"    p_throw_msg(b);\n"
"}\n"
"static long long p_idiv(long long a, long long b) {\n"
"    long long q;\n"
"    if (b == 0) p_zdiv(\"//\");\n"
"    q = a / b;\n"
"    if (a % b != 0 && ((a < 0) != (b < 0))) q--;\n"
"    return q;\n"
"}\n"
"static long long p_imod(long long a, long long b) { if (b == 0) p_zdiv(\"%\"); return a % b; }\n"
"static double p_fdiv(double a, double b) { if (b == 0) p_zdiv(\"/\"); return a / b; }\n"
"static double p_fmod2(double a, double b) { if (b == 0) p_zdiv(\"%\"); return fmod(a, b); }\n"
"static long long p_fldiv(double a, double b) { if (b == 0) p_zdiv(\"//\"); return (long long)floor(a / b); }\n"
"static unsigned long long p_udiv(unsigned long long a, unsigned long long b) {\n"
"    if (b == 0) p_zdiv(\"//\");\n"
"    return a / b;\n"
"}\n"
"static unsigned long long p_umod(unsigned long long a, unsigned long long b) { if (b == 0) p_zdiv(\"%\"); return a % b; }\n"
"static long double p_fdivl(long double a, long double b) { if (b == 0) p_zdiv(\"/\"); return a / b; }\n"
"static long double p_fmodl(long double a, long double b) { if (b == 0) p_zdiv(\"%\"); return fmodl(a, b); }\n"
"static long double p_powl(long double a, long double b) { return powl(a, b); }\n"
"static long long p_fldivl(long double a, long double b) { if (b == 0) p_zdiv(\"//\"); return (long long)floorl(a / b); }\n"
"\n"
"/* 比较 */\n"
"static int p_streq(const char *a, const char *b) {\n"
"    if (!a || !b) return a == b;\n"
"    return strcmp(a, b) == 0;\n"
"}\n"
"static int p_scmp(const char *a, const char *b) { return strcmp(a ? a : \"\", b ? b : \"\"); }\n"
;


/* ==========================================================================
 * 7. 代码生成
 * ======================================================================== */

static StrBuf g_clsdefs; /* 类的 struct 定义 */
static StrBuf g_globals;   /* 全局变量 */
static StrBuf g_gcroots;   /* 全局变量里"可能握着堆指针"的那些的地址 */
static size_t g_gcroot_n = 0;
static int g_gc_on = 1;    /* --no-gc 时关掉，是编译期决定，运行时改不了 */
static StrBuf g_protos;  /* 函数原型 */
static StrBuf g_fnbody;  /* 函数体 */
static StrBuf g_main;    /* main 函数体 */

static int g_indent = 1;
static int g_top_level = 0;
static Type g_cur_ret = TY_VOID;

typedef struct {
    Type ty;
    char name[16];
} Aux;

static Aux g_aux[64];
static int g_naux = 0;
static int g_loop_depth = 0;

/* 正在套着的 finally 块：return / break / continue 跳出之前要先把它们跑一遍 */
static Stmt *g_fin[32];
static int g_fin_loop[32];
static char g_fin_frame[32][24]; /* 对应那层 try 的 P_TryFrame 变量名，跳出前要还原 p_try_top */
static int g_fin_n = 0;
static int g_try_seq = 0;

/* 当前 except 块里的异常对象（C 表达式文本），裸 raise 用它重抛 */
static const char *g_cur_exc[16];
static int g_n_cur_exc = 0;

static void ind(StrBuf *o) {
    int i;
    for (i = 0; i < g_indent; i++) sb_puts(o, "  ");
}

static Type gen_expr(Expr *e, StrBuf *out);

/* 把 from 类型的表达式文本转成 to 类型写进 out */
static void emit_cast(StrBuf *out, Type from, Type to, const char *text) {
    if (from == to) {
        sb_puts(out, text);
        return;
    }
    if (is_dict_ty(to) && is_dict_ty(from)) {
        if (from != TY_DICT && to != TY_DICT) {
            Type va = dict_val(from), vb = dict_val(to);
            if (va != vb) {
                if (is_float_ty(va) && is_int_ty(vb))
                    die_at(0, "不能把 %s 当成 %s：字典里的小数会被截断成整数",
                           type_name(from), type_name(to));
                if (is_float_ty(va) && is_float_ty(vb) && va > vb)
                    die_at(0, "不能把 %s 直接当成 %s：运行时的 dict 不做逐元素转换", 
                           type_name(from), type_name(to));
                if ((va == TY_BOOL) != (vb == TY_BOOL))
                    die_at(0, "布尔 dict 和数字 dict 是两种东西：不能把 %s 当成 %s",
                           type_name(from), type_name(to));
                if (!(is_numeric(va) && is_numeric(vb)))
                    die_at(0, "不能把 %s 当成 %s", type_name(from), type_name(to));
            }
        }
        sb_puts(out, text);
        return;
    }
    if (is_list_ty(to) && is_list_ty(from)) {
        /* 运行时都是 PList*；元素类型对不对在编译期判 */
        if (from != TY_LIST && to != TY_LIST) {
            Type ea = list_elem(from), eb = list_elem(to);
            if (ea != eb) {
                if (is_float_ty(ea) && is_int_ty(eb))
                    die_at(0, "不能把 %s 当成 %s：列表里的小数会被截断成整数。"
                              "要小数就把左边改成 float list / double list，"
                              "要整数就把元素都写成整数（或对每个元素写 int(...)）",
                           type_name(from), type_name(to));
                if (is_float_ty(ea) && is_float_ty(eb) && ea > eb)
                    die_at(0, "不能把 %s 直接当成 %s：运行时的 list 不做逐元素转换，"
                              "精度会悄悄丢掉。写个循环把元素一个个搬过去",
                           type_name(from), type_name(to));
                if ((ea == TY_BOOL) != (eb == TY_BOOL))
                    die_at(0, "布尔 list 和数字 list 是两种东西：不能把 %s 当成 %s",
                           type_name(from), type_name(to));
                if (!(is_numeric(ea) && is_numeric(eb)))
                    die_at(0, "不能把 %s 当成 %s", type_name(from), type_name(to));
            }
        }
        sb_puts(out, text);
        return;
    }
    if (is_class_ty(to) && is_class_ty(from)) {
        if (class_is_sub(class_by_ty(from), class_by_ty(to))) {
            sb_printf(out, "((%s)%s)", c_type(to), text); /* 布局是拍平的，向上转就是换个指针类型 */
            return;
        }
        die_at(0, "不能把 %s 当成 %s（只有子类能当父类用，反过来不行）",
               type_name(from), type_name(to));
    }
    if (is_class_ty(to)) {
        if (from == TY_NULL) { sb_puts(out, "NULL"); return; }
        die_at(0, "不能把 %s 当成 %s", type_name(from), type_name(to));
    }
    if (is_class_ty(from)) {
        if (to == TY_BOOL) { sb_printf(out, "((%s) != NULL)", text); return; }
        die_at(0, "类的实例 %s 不能转成 %s", type_name(from), type_name(to));
    }
    if (from == TY_NULL) {
        sb_puts(out, zero_of(to));
        return;
    }
    if (to == TY_BOOL) {
        if (is_numeric(from)) sb_printf(out, "((%s) != 0)", text);
        else if (from == TY_STR) sb_printf(out, "p_istrue_s(%s)", text);
        else if (is_list_ty(from)) sb_printf(out, "p_istrue_l(%s)", text);
        else if (is_dict_ty(from)) sb_printf(out, "p_istrue_d(%s)", text);
        else die_at(0, "不能把 %s 当成 bool", type_name(from));
        return;
    }
    if (to == TY_STR) {
        if (from == TY_U64) sb_printf(out, "p_u2s((unsigned long long)(%s))", text);
        else if (from == TY_F80) sb_printf(out, "p_ld2s((long double)(%s))", text);
        else if (is_int_ty(from)) sb_printf(out, "p_i2s((long long)(%s))", text);
        else if (from == TY_BOOL) sb_printf(out, "p_b2s((int)(%s))", text);
        else if (is_float_ty(from)) sb_printf(out, "p_f2s((double)(%s))", text);
        else die_at(0, "不能把 %s 转成 str", type_name(from));
        return;
    }
    if (to == TY_VOID) {
        sb_puts(out, text);
        return;
    }
    if (is_numeric(from) && is_numeric(to)) {
        sb_printf(out, "((%s)(%s))", c_type(to), text);
        return;
    }
    die_at(0, "不能把 %s 转成 %s", type_name(from), type_name(to));
}

/* 常规算术转换：C 那一套（整数提升 + 有符号/无符号规则） */
static Type usual_arith(Type a, Type b) {
    if (a == TY_BOOL) a = TY_I32;
    if (b == TY_BOOL) b = TY_I32;
    if (is_float_ty(a) || is_float_ty(b)) {
        if (a == TY_F80 || b == TY_F80) return TY_F80;
        if (a == TY_F64 || b == TY_F64) return TY_F64;
        return TY_F32;
    }
    if (int_bits(a) < 32) a = TY_I32;
    if (int_bits(b) < 32) b = TY_I32;
    if (a == b) return a;
    {
        int ua = is_uint_ty(a), ub = is_uint_ty(b);
        int ba = int_bits(a), bb = int_bits(b);
        if (ua == ub) return ba >= bb ? a : b;
        if (ua) return ba >= bb ? a : b;
        return bb >= ba ? b : a;
    }
}

/* 生成表达式并转换到 want 类型 */
static void gen_expr_as(Expr *e, Type want, StrBuf *out) {
    StrBuf tmp;
    Type t;
    if (e->kind == E_NULL) {
        sb_puts(out, zero_of(want));
        return;
    }
    if ((is_list_ty(want) && e->kind == E_LIST) ||
        (is_dict_ty(want) && e->kind == E_DICT)) g_hint_ty = want;
    sb_init(&tmp);
    t = gen_expr(e, &tmp);
    if (t == TY_VOID) {
        free(tmp.data);
        die_at(e->line, "这里是 void 表达式，没有值可以用");
    }
    emit_cast(out, t, want, tmp.data);
    free(tmp.data);
}

/* 这个表达式本身就已经是 0/1 结果（比较/逻辑运算），不需要再 != 0 */
static int is_bool_expr(Expr *e) {
    if (e->kind == E_CHAIN || e->kind == E_BOOL) return 1;
    if (e->kind == E_UN) return e->op == T_KW_NOT || e->op == T_BANG;
    if (e->kind == E_BIN) return is_cmp(e->op) || e->op == T_KW_AND || e->op == T_KW_OR;
    return 0;
}

/* 条件表达式：任何类型都按「非 0 / 非 NULL 为真」来解释 */
static void gen_cond(Expr *e, StrBuf *out) {
    StrBuf tmp;
    Type t;
    if (is_bool_expr(e)) {
        /* gen_bin / gen_chain 自己就带括号，这里不用再包 */
        gen_expr(e, out);
        return;
    }
    sb_init(&tmp);
    t = gen_expr(e, &tmp);
    if (t == TY_NULL) {
        sb_puts(out, "0");
    } else if (is_numeric(t)) {
        sb_printf(out, "((%s) != 0)", tmp.data);
    } else if (t == TY_STR) {
        sb_printf(out, "p_istrue_s(%s)", tmp.data);   /* NULL 或 "" 都是假 */
    } else if (is_list_ty(t)) {
        sb_printf(out, "p_istrue_l(%s)", tmp.data);   /* NULL 或空列表都是假 */
    } else if (is_dict_ty(t)) {
        sb_printf(out, "p_istrue_d(%s)", tmp.data);   /* NULL 或空字典都是假 */
    } else if (is_class_ty(t)) {
        sb_printf(out, "((%s) != NULL)", tmp.data);   /* 没构造出来的实例是假 */
    } else {
        free(tmp.data);
        die_at(e->line, "void 不能作为条件");
    }
    free(tmp.data);
}

/* 把表达式变成 str（用于 + 号拼接） */

/* 表达式里有没有函数调用（调用是 P 里唯一的副作用来源） */
static int expr_has_call(Expr *e) {
    int i;
    if (!e) return 0;
    if (e->kind == E_CALL) return 1;
    if (expr_has_call(e->a)) return 1;
    if (expr_has_call(e->b)) return 1;
    for (i = 0; i < e->nitems; i++) if (expr_has_call(e->items[i])) return 1;
    for (i = 0; i < e->nargs; i++) if (expr_has_call(e->args[i].val)) return 1;
    if (e->callee && expr_has_call(e->callee)) return 1;
    return 0;
}

/* 要一个临时变量，声明会落在当前函数（或 main）的开头 */
static Aux *aux_tmp(Type ty, int line) {
    Aux *a;
    if (g_naux >= (int)(sizeof g_aux / sizeof g_aux[0]))
        die_at(line, "表达式太复杂：临时变量用完了");
    a = &g_aux[g_naux++];
    a->ty = ty;
    snprintf(a->name, sizeof a->name, "_pk%d", g_naux);
    return a;
}

/* 已经有文本的情况下的“转成字符串”，不重复求值 */
static void gen_as_str_ty(Type t, const char *txt, int line, StrBuf *out) {
    if (t == TY_STR) { sb_puts(out, txt); return; }
    if (t == TY_U64) { sb_printf(out, "p_u2s((unsigned long long)(%s))", txt); return; }
    if (t == TY_F80) { sb_printf(out, "p_ld2s((long double)(%s))", txt); return; }
    if (is_int_ty(t)) { sb_printf(out, "p_i2s((long long)(%s))", txt); return; }
    if (t == TY_BOOL) { sb_printf(out, "p_b2s((int)(%s))", txt); return; }
    if (is_float_ty(t)) { sb_printf(out, "p_f2s((double)(%s))", txt); return; }
    if (t == TY_NULL) { sb_puts(out, "\"NULL\""); return; }
    die_at(line, "list/void 不能和字符串拼接");
}



/* 列表字面量里单个元素往目标元素类型上转。
   跟普通 cast 的区别：浮点往 float 上收是允许的（明摆着要截断），
   但小数往整数上放不行 —— 那是把内容丢了，直接报错。 */
static void emit_lit_elem_(Type from, Type to, const char *txt, int line, const char *what, StrBuf *out) {
    if (from == to) { sb_puts(out, txt); return; }
    if (is_float_ty(from) && is_int_ty(to))
        die_at(line, "%s 的元素类型是 %s，装不下小数（%s）：要小数就把左边改成 float/double 版本",
               what, type_name(to), txt);
    if ((is_list_ty(from) && is_list_ty(to)) || (is_dict_ty(from) && is_dict_ty(to)))
        die_at(line, "%s 里的元素必须是同一种类型：这个是 %s，%s 的元素类型是 %s",
               what, type_name(from), what, type_name(to));
    if ((from == TY_BOOL) != (to == TY_BOOL))
        die_at(line, "布尔和数字不能混在同一个 %s 里（元素类型是 %s，这个是 %s）",
               what, type_name(to), type_name(from));
    if (!(is_numeric(from) && is_numeric(to)))
        die_at(line, "%s 里的元素必须是同一种类型：这个是 %s，%s 的元素类型是 %s",
               what, type_name(from), what, type_name(to));
    emit_cast(out, from, to, txt);
}

static void emit_lit_elem(Type from, Type to, const char *txt, int line, StrBuf *out) {
    emit_lit_elem_(from, to, txt, line, "list", out);
}

/* 已知类型和文本，发射一个带标签的列表元素 */
static void gen_pval_ty(Type t, const char *txt, int line, StrBuf *out) {
    if (t == TY_BOOL) sb_printf(out, "p_vbool(%s)", txt);
    else if (is_int_ty(t)) sb_printf(out, "p_vnum((double)(long long)(%s))", txt);
    else if (is_float_ty(t)) sb_printf(out, "p_vnum((double)(%s))", txt);
    else if (t == TY_STR) sb_printf(out, "p_vstr(%s)", txt);
    else if (is_list_ty(t)) sb_printf(out, "p_vlist(%s)", txt);
    else if (is_dict_ty(t)) sb_printf(out, "p_vdict(%s)", txt);
    else if (is_class_ty(t)) sb_printf(out, "p_vobj((void *)(%s))", txt);
    else if (t == TY_NULL) sb_puts(out, "p_vnull()");
    else die_at(line, "这种值不能放进 list：%s", type_name(t));
}

/* 比较运算：输出一个 C 的 0/1 表达式 */
static void emit_cmp(StrBuf *out, TokKind op, Type ta, const char *a,
                     Type tb, const char *b) {
    const char *cs = "==";
    switch (op) {
    case T_EQ: cs = "=="; break;
    case T_NE: cs = "!="; break;
    case T_LT: cs = "<";  break;
    case T_LE: cs = "<="; break;
    case T_GT: cs = ">";  break;
    case T_GE: cs = ">="; break;
    default:
        die_at(0, "内部错误：不是比较运算符");
    }

    if (op != T_EQ && op != T_NE && (ta == TY_NULL || tb == TY_NULL))
        die_at(0, "NULL 只能做 == / != 比较");

    if (ta == TY_NULL || tb == TY_NULL) {
        if (ta == TY_NULL && tb == TY_NULL) {
            sb_printf(out, "(1 %s 1)", cs); /* NULL == NULL */
            return;
        }
        if (op == T_EQ) { sb_printf(out, "((%s) == NULL)", ta == TY_NULL ? b : a); return; }
        sb_printf(out, "((%s) != NULL)", ta == TY_NULL ? b : a);
        return;
    }

    if (is_class_ty(ta) || is_class_ty(tb)) {
        if (op != T_EQ && op != T_NE)
            die_at(0, "类的实例只能比较 == / !=，不能用 %s", tok_desc(op));
        if (is_class_ty(ta) && is_class_ty(tb) && ta != tb)
            die_at(0, "不能拿 %s 和 %s 比较", type_name(ta), type_name(tb));
        sb_printf(out, "((%s) %s (%s))", a, cs, b);
        return;
    }

    if (ta == TY_STR || tb == TY_STR) {
        if (ta != TY_STR || tb != TY_STR)
            die_at(0, "str 只能和 str 比较，不能和 %s 比",
                   type_name(ta == TY_STR ? tb : ta));
        if (op == T_EQ) { sb_printf(out, "p_streq(%s, %s)", a, b); return; }
        if (op == T_NE) { sb_printf(out, "(!p_streq(%s, %s))", a, b); return; }
        sb_printf(out, "(p_scmp(%s, %s) %s 0)", a, b, cs);
        return;
    }

    if (is_list_ty(ta) || is_list_ty(tb)) {
        if (op != T_EQ && op != T_NE)
            die_at(0, "list 只能做 == / != 比较");
        if (!(is_list_ty(ta) || ta == TY_NULL) || !(is_list_ty(tb) || tb == TY_NULL))
            die_at(0, "list 只能和 list / NULL 比较");
        sb_printf(out, "((%s) %s (%s))", a, cs, b);
        return;
    }

    if (is_numeric(ta) && is_numeric(tb)) {
        Type r = usual_arith(ta, tb);
        sb_puts(out, "(");
        emit_cast(out, ta, r, a);
        sb_printf(out, " %s ", cs);
        emit_cast(out, tb, r, b);
        sb_puts(out, ")");
        return;
    }
    die_at(0, "不能比较 %s 和 %s", type_name(ta), type_name(tb));
}

/* 二元运算 */
static const char *op_text(TokKind k) {
    switch (k) {
    case T_PLUS: return "+";
    case T_MINUS: return "-";
    case T_STAR: return "*";
    case T_SLASH: return "/";
    case T_DSLASH: return "//";
    case T_PERCENT: return "%";
    case T_POW: return "**";
    default: return "?";
    }
}

static Type gen_bin_apply(Expr *e, Type ta, Type tb, const char *A, const char *B, StrBuf *out);

static Type gen_bin(Expr *e, StrBuf *out) {
    TokKind op = e->op;
    StrBuf A, B;
    Type ta, tb, rt;

    g_cur_line = e->line;

    /* 逻辑运算先做短路 */
    if (op == T_KW_AND || op == T_KW_OR) {
        sb_puts(out, "(");
        gen_cond(e->a, out);
        sb_puts(out, op == T_KW_AND ? " && " : " || ");
        gen_cond(e->b, out);
        sb_puts(out, ")");
        return TY_BOOL;
    }

    sb_init(&A);
    sb_init(&B);
    ta = gen_expr(e->a, &A);
    tb = gen_expr(e->b, &B);

    if (ta == TY_VOID || tb == TY_VOID) {
        free(A.data); free(B.data);
        die_at(e->line, "void 不能参与运算");
    }

    /* list 只和 list 拼，别的组合一律说清楚 */
    if (op == T_PLUS && is_list_ty(ta) != is_list_ty(tb)) {
        free(A.data); free(B.data);
        die_at(e->line, "list 只能和 list 拼（list + list），不能和 %s 拼；要拼成一行文字请把元素逐个转成字符串",
               type_name(is_list_ty(ta) ? tb : ta));
    }

    /* C 不保证二元运算符先算左边。两边都有函数调用时，先用逗号表达式把左边
       存进临时变量，算完左边再算右边——顺序就是源码里的顺序。 */
    if (ta != TY_NULL && tb != TY_NULL && expr_has_call(e->a) && expr_has_call(e->b)) {
        Aux *ax = aux_tmp(ta, e->line);
        StrBuf res;
        sb_init(&res);
        rt = gen_bin_apply(e, ta, tb, ax->name, B.data, &res);
        sb_printf(out, "(%s = %s, %s)", ax->name, A.data, res.data);
        free(A.data); free(B.data); free(res.data);
        return rt;
    }

    rt = gen_bin_apply(e, ta, tb, A.data, B.data, out);
    free(A.data);
    free(B.data);
    return rt;
}

/* 二元运算的发射部分：A、B 是已经生成好的文本 */
static Type gen_bin_apply(Expr *e, Type ta, Type tb, const char *A, const char *B, StrBuf *out) {
    TokKind op = e->op;

    /* 同类型拼接：list + list 生成新列表 */
    if (op == T_PLUS && is_list_ty(ta) && is_list_ty(tb)) {
        Type r = TY_LIST;
        if (ta != TY_LIST && tb != TY_LIST) {
            Type ea = list_elem(ta), eb = list_elem(tb);
            if (ea == eb) r = ta;
            else if (is_numeric(ea) && is_numeric(eb)) r = list_of(TY_F64);
            else die_at(e->line, "%s 和 %s 不能拼在一起（元素类型不一样）", type_name(ta), type_name(tb));
        }
        sb_printf(out, "p_lcat(%s, %s)", A, B);
        return r;
    }

    /* 字符串拼接 */
    if (op == T_PLUS && (ta == TY_STR || tb == TY_STR)) {
        sb_puts(out, "p_cat(");
        gen_as_str_ty(ta, A, e->line, out);
        sb_puts(out, ", ");
        gen_as_str_ty(tb, B, e->line, out);
        sb_puts(out, ")");
        return TY_STR;
    }

    /* 比较 */
    if (is_cmp(op)) {
        emit_cmp(out, op, ta, A, tb, B);
        return TY_BOOL;
    }

    if (!is_numeric(ta) || !is_numeric(tb)) {
        die_at(e->line, "运算符 %s 不能用在 %s 和 %s 上",
               tok_desc(op), type_name(ta), type_name(tb));
    }

    {
        Type r = usual_arith(ta, tb);

        switch (op) {
        case T_PLUS:
        case T_MINUS:
        case T_STAR:
            sb_printf(out, "((%s)(", c_type(r));
            emit_cast(out, ta, r, A);
            sb_printf(out, " %s ", op_text(op));
            emit_cast(out, tb, r, B);
            sb_puts(out, "))");
            return r;

        case T_SLASH:   /* / 永远是真除法；有 long double 参与就按 long double 算 */
            if (r == TY_F80) {
                sb_puts(out, "p_fdivl(");
                emit_cast(out, ta, TY_F80, A);
                sb_puts(out, ", ");
                emit_cast(out, tb, TY_F80, B);
                sb_puts(out, ")");
                return TY_F80;
            }
            sb_puts(out, "p_fdiv(");
            emit_cast(out, ta, TY_F64, A);
            sb_puts(out, ", ");
            emit_cast(out, tb, TY_F64, B);
            sb_puts(out, ")");
            return TY_F64;

        case T_DSLASH:
            if (!is_float_ty(r)) {
                if (is_uint_ty(r)) {
                    sb_printf(out, "((%s)p_udiv(", c_type(r));
                    emit_cast(out, ta, TY_U64, A);
                    sb_puts(out, ", ");
                    emit_cast(out, tb, TY_U64, B);
                    sb_puts(out, "))");
                } else {
                    sb_printf(out, "((%s)p_idiv(", c_type(r));
                    emit_cast(out, ta, TY_I64, A);
                    sb_puts(out, ", ");
                    emit_cast(out, tb, TY_I64, B);
                    sb_puts(out, "))");
                }
                return r;
            }
            if (r == TY_F80) {
                sb_puts(out, "p_fldivl(");
                emit_cast(out, ta, TY_F80, A);
                sb_puts(out, ", ");
                emit_cast(out, tb, TY_F80, B);
                sb_puts(out, ")");
            } else {
                sb_puts(out, "p_fldiv(");
                emit_cast(out, ta, TY_F64, A);
                sb_puts(out, ", ");
                emit_cast(out, tb, TY_F64, B);
                sb_puts(out, ")");
            }
            return TY_I64;

        case T_PERCENT:
            if (!is_float_ty(r)) {
                if (is_uint_ty(r)) {
                    sb_printf(out, "((%s)p_umod(", c_type(r));
                    emit_cast(out, ta, TY_U64, A);
                    sb_puts(out, ", ");
                    emit_cast(out, tb, TY_U64, B);
                    sb_puts(out, "))");
                } else {
                    sb_printf(out, "((%s)p_imod(", c_type(r));
                    emit_cast(out, ta, TY_I64, A);
                    sb_puts(out, ", ");
                    emit_cast(out, tb, TY_I64, B);
                    sb_puts(out, "))");
                }
                return r;
            }
            if (r == TY_F80) {
                sb_puts(out, "p_fmodl(");
                emit_cast(out, ta, TY_F80, A);
                sb_puts(out, ", ");
                emit_cast(out, tb, TY_F80, B);
                sb_puts(out, ")");
                return TY_F80;
            }
            sb_puts(out, "p_fmod2(");
            emit_cast(out, ta, TY_F64, A);
            sb_puts(out, ", ");
            emit_cast(out, tb, TY_F64, B);
            sb_puts(out, ")");
            return TY_F64;

        case T_POW:
            if (r == TY_F80) {
                sb_puts(out, "p_powl(");
                emit_cast(out, ta, TY_F80, A);
                sb_puts(out, ", ");
                emit_cast(out, tb, TY_F80, B);
                sb_puts(out, ")");
                return TY_F80;
            }
            sb_puts(out, "pow(");
            emit_cast(out, ta, TY_F64, A);
            sb_puts(out, ", ");
            emit_cast(out, tb, TY_F64, B);
            sb_puts(out, ")");
            return TY_F64;

        default:
            break;
        }
    }
    die_at(e->line, "内部错误：没处理的运算符 %s", tok_desc(op));
    return TY_ERROR;
}

/* 一元运算 */
static Type gen_un(Expr *e, StrBuf *out) {
    StrBuf A;
    Type t;
    sb_init(&A);
    t = gen_expr(e->a, &A);

    if (e->op == T_BANG || e->op == T_KW_NOT) {
        sb_puts(out, "(!");
        gen_cond(e->a, out);
        sb_puts(out, ")");
        free(A.data);
        return TY_BOOL;
    }
    if (e->op == T_MINUS) {
        if (is_float_ty(t)) {
            sb_printf(out, "(-(%s)(%s))", c_type(t), A.data);
            free(A.data);
            return t;
        }
        if (is_int_ty(t)) {
            Type r = int_bits(t) < 32 ? TY_I32 : t;
            sb_printf(out, "((%s)(-(%s)(%s)))", c_type(r), c_type(t), A.data);
            free(A.data);
            return r;
        }
        free(A.data);
        die_at(e->line, "负号不能用在 %s 上", type_name(t));
    }
    if (e->op == T_PLUS) {
        if (!is_numeric(t)) {
            free(A.data);
            die_at(e->line, "正号不能用在 %s 上", type_name(t));
        }
        if (is_int_ty(t) && int_bits(t) < 32) {
            sb_printf(out, "((int)(%s))", A.data);
            free(A.data);
            return TY_I32;
        }
        sb_puts(out, A.data);
        free(A.data);
        return t;
    }
    free(A.data);
    die_at(e->line, "内部错误：没处理的一元运算符");
    return TY_ERROR;
}

/* 链式比较： 1 < x <= 10  =>  (1 < x) && (x <= 10)，中间值存临时变量避免重复求值 */
static Type gen_chain(Expr *e, StrBuf *out) {
    int n = e->nitems;
    int i;
    char **txt = (char **)xmalloc((size_t)n * sizeof(char *));
    Type *ty = (Type *)xmalloc((size_t)n * sizeof(Type));
    const char **use = (const char **)xmalloc((size_t)n * sizeof(char *));

    for (i = 0; i < n; i++) {
        StrBuf b;
        sb_init(&b);
        ty[i] = gen_expr(e->items[i], &b);
        txt[i] = b.data;
        use[i] = txt[i];
    }

    sb_puts(out, "(");
    for (i = 1; i < n - 1; i++) {
        Aux *a;
        if (g_naux >= (int)(sizeof g_aux / sizeof g_aux[0]))
            die_at(e->line, "链式比较太长");
        a = &g_aux[g_naux++];
        a->ty = ty[i];
        snprintf(a->name, sizeof a->name, "_pk%d", g_naux);
        sb_printf(out, "(%s = (%s)), ", a->name, txt[i]);
        use[i] = a->name;
    }
    sb_puts(out, "(");
    for (i = 0; i + 1 < n; i++) {
        if (i) sb_puts(out, " && ");
        emit_cmp(out, e->ops[i], ty[i], use[i], ty[i + 1], use[i + 1]);
    }
    sb_puts(out, "))");

    for (i = 0; i < n; i++) free(txt[i]);
    free(txt);
    free(ty);
    free(use);
    return TY_BOOL;
}

static Type func_ret_type(Func *f);

/* ---- 调用：重载解析 + 默认参数 + 具名实参 ---- */

/* 实参类型能不能塞进形参：2 = 完全一致，1 = 允许的隐式转换，0 = 不行 */
static int conv_score(Type arg, Type param) {
    if (arg == param) return 4;
    if (arg == TY_NULL) return 1;
    if (is_class_ty(arg) && is_class_ty(param))    /* 子类可以当父类用（单继承） */
        return class_is_sub(class_by_ty(arg), class_by_ty(param)) ? 2 : 0;
    if (is_class_ty(arg) || is_class_ty(param)) return 0;
    if (is_dict_ty(arg) && is_dict_ty(param)) {
        if (param == TY_DICT) return 3;
        if (arg == TY_DICT) return 1;
        {
            Type va = dict_val(arg), vb = dict_val(param);
            if (va == vb) return 4;
            if (is_float_ty(va) && is_int_ty(vb)) return 0;
            if (is_float_ty(va) && is_float_ty(vb) && va > vb) return 0;
            if ((va == TY_BOOL) != (vb == TY_BOOL)) return 0;
            if (is_numeric(va) && is_numeric(vb)) return 2;
        }
        return 0;
    }
    if (is_list_ty(arg) && is_list_ty(param)) {
        if (param == TY_LIST) return 3;        /* 什么 list 都能当"列表"传 */
        if (arg == TY_LIST) return 1;          /* 裸 list 往带元素的形参上塞，信他一次 */
        {
            Type ea = list_elem(arg), eb = list_elem(param);
            if (ea == eb) return 4;
            /* 小数进整数 list 会丢内容，算不可行，别让重载挑中它 */
            if (is_float_ty(ea) && is_int_ty(eb)) return 0;
            if (is_float_ty(ea) && is_float_ty(eb) && ea > eb) return 0;
            if ((ea == TY_BOOL) != (eb == TY_BOOL)) return 0;
            if (is_numeric(ea) && is_numeric(eb)) return 2;
        }
        return 0;
    }
    if (arg == TY_BOOL) arg = TY_I32;
    if (!is_numeric(arg) || !is_numeric(param)) return 0;
    if (param == TY_BOOL) return 1;
    if (is_int_ty(arg) && is_int_ty(param)) {
        int ba = int_bits(arg), bb = int_bits(param);
        int ua = is_uint_ty(arg), ub = is_uint_ty(param);
        if (ua == ub) return bb > ba ? 3 : 1;
        if (bb > ba) return 2;      /* 符号变了但更宽 */
        return 1;
    }
    if (is_float_ty(arg) && is_float_ty(param)) {
        if (arg == TY_F32 && param == TY_F64) return 3;
        if (arg == TY_F32 && param == TY_F80) return 2;
        if (arg == TY_F64 && param == TY_F80) return 3;
        return 1;
    }
    if (is_int_ty(arg) && is_float_ty(param)) return param == TY_F32 ? 1 : 2;
    return 1;
}

static int module_has_func(Module *m, const char *name) {
    int i;
    if (!m) return 0;
    for (i = 0; i < m->nfuncs; i++)
        if (!strcmp(m->funcs[i]->name, name)) return 1;
    return 0;
}

/* 把实参按名字/位置对到形参槽上；返回 1 表示这个重载结构上可行 */
/* 上一次 bind_args 失败的原因（只在"只有一个同名定义"时拿来报错，避免混淆） */
static char g_bind_msg[256];

/* 把一次调用的实参摊到形参上：
   slot_of_arg[k] = 第几个实参给了第 k 个形参（-1 表示该用默认值）
   extra[0..nextra) = 多出来、塞进 *args 的那些实参下标 */
static int bind_args(Func *f, int nargs, char **anames,
                     int *slot_of_arg, int *npos, int *extra, int *nextra) {
    int i, pos = 0, nposparams = 0;

    g_bind_msg[0] = 0;
    for (i = 0; i < f->nparams; i++) {
        slot_of_arg[i] = -1;
        if (f->pkinds[i] == PK_POS || f->pkinds[i] == PK_POSONLY) nposparams++;
    }
    *npos = nposparams;
    *nextra = 0;

    for (i = 0; i < nargs; i++) {
        if (anames[i]) {
            int k, idx = -1;
            for (k = 0; k < f->nparams; k++)
                if (f->pkinds[k] != PK_VARARGS && !strcmp(f->pnames[k], anames[i])) { idx = k; break; }
            if (idx < 0) {
                snprintf(g_bind_msg, sizeof g_bind_msg, "它没有名叫 '%s' 的参数", anames[i]);
                return 0;
            }
            if (f->pkinds[idx] == PK_POSONLY) {
                snprintf(g_bind_msg, sizeof g_bind_msg,
                         "参数 '%s' 只能按位置传（它写在 '/' 前面）", anames[i]);
                return 0;
            }
            if (slot_of_arg[idx] >= 0) {
                snprintf(g_bind_msg, sizeof g_bind_msg, "参数 '%s' 给了两次", anames[i]);
                return 0;
            }
            slot_of_arg[idx] = i;
        } else {
            /* 位置实参：跳过强制关键字槽，按序填 */
            while (pos < f->nparams &&
                   (f->pkinds[pos] == PK_KWONLY || f->pkinds[pos] == PK_VARARGS)) pos++;
            if (pos < f->nparams && (f->pkinds[pos] == PK_POS || f->pkinds[pos] == PK_POSONLY)) {
                slot_of_arg[pos] = i;
                pos++;
            } else if (f->vararg >= 0) {
                extra[(*nextra)++] = i;
            } else {
                if (nposparams == 0)
                    snprintf(g_bind_msg, sizeof g_bind_msg, "它不收位置实参");
                else
                    snprintf(g_bind_msg, sizeof g_bind_msg,
                             "位置实参最多 %d 个，给了 %d 个", nposparams, i + 1);
                return 0;
            }
        }
    }
    for (i = 0; i < f->nparams; i++) {
        if (f->pkinds[i] == PK_VARARGS) continue;
        if (slot_of_arg[i] >= 0) continue;
        if (f->pdefaults && f->pdefaults[i]) continue;
        if (f->pkinds[i] == PK_KWONLY)
            snprintf(g_bind_msg, sizeof g_bind_msg,
                     "强制关键字参数 '%s' 没给（它只能写成 %s=...）", f->pnames[i], f->pnames[i]);
        else
            snprintf(g_bind_msg, sizeof g_bind_msg, "少了参数 '%s'", f->pnames[i]);
        return 0;
    }
    return 1;
}

static void print_candidates(Func **flist, int nflist, const char *name, int has_class_arg) {
    int i, n = 0;
    Class *cls = find_class(name);
    if (cls)
        fprintf(stderr, "%s:%d: error: 类 '%s' 的构造函数不接受这组实参，现有的定义：\n",
                g_file, g_cur_line, name);
    else
        fprintf(stderr, "%s:%d: error: '%s' 没有能匹配这次调用的重载，现有定义：\n",
                g_file, g_cur_line, name);
    if (has_class_arg)
        fprintf(stderr, "    提示：类的实例不能自动变成别的类型；要打印它，给类写一个返回 str 的方法（比如 tostr），再 print(p.tostr())\n");
    for (i = 0; i < nflist; i++) {
        Func *f = flist[i];
        int k;
        if (strcmp(f->name, name)) continue;
        fprintf(stderr, "    ");
        if (f->is_ctor) fprintf(stderr, "%s(", f->name);
        else fprintf(stderr, "%s %s(", type_name(f->ret), f->name);
        {
            int start = (f->owner && !f->is_ctor) ? 1 : 0; /* 方法第 0 个形参是隐式 self */
            int q, slash_after = -1, star_before = -1;
            for (q = start; q < f->nparams; q++) {
                if (f->pkinds[q] == PK_POSONLY) slash_after = q;
                if (star_before < 0 && f->pkinds[q] == PK_KWONLY) star_before = q;
            }
            for (k = start; k < f->nparams; k++) {
                if (k > start) fprintf(stderr, ", ");
                if (k == star_before) fprintf(stderr, "*, ");
                if (f->pkinds[k] == PK_VARARGS) {
                    fprintf(stderr, "*%s", f->pnames[k]);
                } else {
                    fprintf(stderr, "%s %s", type_name(f->ptypes[k]), f->pnames[k]);
                    if (f->pdefaults && f->pdefaults[k]) fprintf(stderr, " = ...");
                }
                if (k == slash_after) fprintf(stderr, ", /");
            }
        }
        fprintf(stderr, ")\n");
        n++;
    }
    if (!n) fprintf(stderr, "    （这里没有叫 '%s' 的函数）\n", name);
    exit(1);
}

typedef struct {
    Func *f;
    int score;
    int *slot_of_arg;
} Cand;

static Type gen_resolved_call(Expr *e, Func **flist, int nflist, const char *name,
                              Expr *self_arg, char *self_text, Type self_ty, StrBuf *out) {
    int nself = self_arg ? 1 : 0;
    int n = (int)e->nargs + nself;
    g_cur_line = e->line;
    Expr **args = (Expr **)xmalloc(sizeof(Expr *) * (size_t)(n ? n : 1));
    char **text = (char **)xmalloc(sizeof(char *) * (size_t)(n ? n : 1));
    char **anames = (char **)xmalloc(sizeof(char *) * (size_t)(n ? n : 1));
    Type *atypes = (Type *)xmalloc(sizeof(Type) * (size_t)(n ? n : 1));
    Cand *cands = (Cand *)xmalloc(sizeof(Cand) * 32);
    int *extra = (int *)xmalloc(sizeof(int) * (size_t)(n ? n : 1));
    int nextra = 0;
    int npos = -1;
    int ncand = 0, capcand = 32;
    int i, best = -1;
    int ordered;
    Type ret;

    /* 实参只生成一次，后面按选中的重载类型做转换；
       self 的文本是调用点已经生成好的，不能再算一遍（可能有副作用） */
    for (i = 0; i < n; i++) {
        StrBuf b;
        Expr *a = (i < nself) ? self_arg : e->args[i - nself].val;
        sb_init(&b);
        args[i] = a;
        anames[i] = (i < nself) ? NULL : e->args[i - nself].name;
        if (i < nself) {
            atypes[i] = self_ty;
            text[i] = self_text;
        } else {
            atypes[i] = gen_expr(a, &b);
            text[i] = b.data;
        }
        if (atypes[i] == TY_VOID) die_at(a->line, "void 不能作为实参");
    }

    for (i = 0; i < nflist; i++) {
        Func *f = flist[i];
        int *slots;
        int npos, score = 0, k, ok = 1;
        if (strcmp(f->name, name)) continue;
        slots = (int *)xmalloc(sizeof(int) * (size_t)(f->nparams ? f->nparams : 1));
        if (!bind_args(f, n, anames, slots, &npos, extra, &nextra)) { free(slots); continue; }
        for (k = 0; k < f->nparams; k++) {
            int ai = slots[k];
            if (ai < 0) continue;
            {
                int sc = conv_score(atypes[ai], f->ptypes[k]);
                if (!sc) { ok = 0; break; }
                score += sc;
            }
        }
        /* *args 是 list，只装数字：多余的实参不是数字就直接判这个候选不匹配 */
        if (ok) {
            int q;
            for (q = 0; q < nextra; q++)
                if (!is_numeric(atypes[extra[q]])) { ok = 0; break; }
        }
        if (!ok) { free(slots); continue; }
        if (ncand == capcand) { capcand *= 2; cands = (Cand *)xrealloc(cands, sizeof(Cand) * (size_t)capcand); }
        cands[ncand].f = f;
        cands[ncand].score = score;
        cands[ncand].slot_of_arg = slots;
        ncand++;
    }

    if (ncand == 0) {
        int k, has_class_arg = 0, same = 0;
        for (k = 0; k < nflist; k++) if (!strcmp(flist[k]->name, name)) same++;
        /* self 本身就是类实例，别让它触发"类不能当别的类型"那条提示 */
        for (k = nself; k < n; k++) if (is_class_ty(atypes[k])) has_class_arg = 1;
        if (same == 1 && g_bind_msg[0])
            fprintf(stderr, "%s:%d: error: 调用 '%s' 的参数对不上：%s\n",
                    g_file, e->line, name, g_bind_msg);
        print_candidates(flist, nflist, name, has_class_arg);
    }

    best = 0;
    for (i = 1; i < ncand; i++)
        if (cands[i].score > cands[best].score) best = i;
    for (i = 0; i < ncand; i++)
        if (i != best && cands[i].score == cands[best].score)
            die_at(e->line, "调用 '%s' 有歧义：'%s' 和 '%s' 都能匹配", name,
                   cands[best].f->cname, cands[i].f->cname);

    /* 多个实参里都有函数调用：按源码顺序先全算出来，再一次性调用 */
    ordered = 0;
    if (n >= 2) {
        int ncall = 0, k;
        for (k = 0; k < n; k++)
            if (text[k] && atypes[k] != TY_NULL && expr_has_call(args[k])) ncall++;
        if (ncall >= 2) {
            StrBuf pre;
            sb_init(&pre);
            for (k = 0; k < n; k++) {
                Aux *ax;
                if (!text[k] || atypes[k] == TY_NULL || !expr_has_call(args[k])) continue;
                ax = aux_tmp(atypes[k], e->line);
                sb_printf(&pre, "%s = %s, ", ax->name, text[k]);
                free(text[k]);
                text[k] = xstrdup(ax->name);
            }
            sb_puts(out, "(");
            sb_puts(out, pre.data);
            free(pre.data);
            ordered = 1;
        }
    }

    /* extra[] 是共用的缓冲，上面按候选轮过一遍，最后一遍不一定是最优的那个：重绑一次 */
    nextra = 0;
    bind_args(cands[best].f, n, anames, cands[best].slot_of_arg, &npos, extra, &nextra);

    sb_printf(out, "%s(", cands[best].f->cname);
    {
        Func *f = cands[best].f;
        int *slots = cands[best].slot_of_arg;
        int ne = nextra;
        for (i = 0; i < f->nparams; i++) {
            if (i) sb_puts(out, ", ");
            if (f->pkinds[i] == PK_VARARGS) {
                StrBuf acc;
                int q;
                sb_init(&acc);
                sb_puts(&acc, "p_lnew()");
                for (q = 0; q < ne; q++) {
                    int ai = extra[q];
                    StrBuf nb;
                    Type at = atypes[ai];
                    if (!is_numeric(at))
                        die_at(args[ai]->line,
                               "*args 收到的是 P 的 list，而 list 只存数字；第 %d 个多余实参是 %s。"
                               "要收字符串就把参数一个个写出来", q + 1, type_name(at));
                    sb_init(&nb);
                    if (at == TY_F64 || at == TY_F32 || at == TY_F80)
                        sb_printf(&nb, "p_lpush(%s, p_f((double)(%s)))", acc.data, text[ai]);
                    else
                        sb_printf(&nb, "p_lpush(%s, p_i((long long)(%s)))", acc.data, text[ai]);
                    free(acc.data);
                    acc = nb;
                }
                sb_puts(out, acc.data);
                free(acc.data);
            } else if (slots[i] >= 0) {
                emit_cast(out, atypes[slots[i]], f->ptypes[i], text[slots[i]]);
            } else {
                gen_expr_as(f->pdefaults[i], f->ptypes[i], out); /* 用默认值 */
            }
        }
        ret = func_ret_type(f); /* 构造函数返回的虽然是 void 声明，实际给的是这个类的实例 */
    }
    sb_puts(out, ")");
    if (ordered) sb_puts(out, ")");

    for (i = 0; i < n; i++) free(text[i]);
    for (i = 0; i < ncand; i++) free(cands[i].slot_of_arg);
    free(args); free(text); free(anames); free(atypes); free(cands); free(extra);
    return ret;
}

/* 构造一个实例：Point(1, 2) —— 类名直接当函数用 */
static Type gen_ctor_call(Expr *e, Class *c, StrBuf *out) {
    if (c->ctor) {
        Func *one[1];
        one[0] = c->ctor;
        return gen_resolved_call(e, one, 1, c->name, NULL, NULL, TY_VOID, out);
    }
    if (e->nargs != 0)
        die_at(e->line, "类 '%s' 没有构造函数，只能写 %s()（不带参数）；要带参数请写 def %s(...) { }",
               c->name, c->name, c->name);
    sb_printf(out, "%s()", no_arg_ctor_name(c));
    return c->ty;
}

/* 生成"哪个实例的哪个方法"：接收者先算一次，再把它的 C 文本当第 0 个实参传 */
static Type gen_method_call(Expr *e, Class *cls, const char *member,
                            char *recv_text, Type rt, StrBuf *out) {
    Class *q;
    Func **cands = NULL;
    int n = 0, cap = 0, i;
    Type ret;

    for (q = cls; q; q = q->parent) {
        for (i = 0; i < q->nmethods; i++) {
            if (strcmp(q->methods[i]->name, member)) continue;
            if (n == cap) {
                cap = cap ? cap * 2 : 4;
                cands = (Func **)xrealloc(cands, (size_t)cap * sizeof(Func *));
            }
            cands[n++] = q->methods[i];
        }
    }
    if (n == 0) {
        if (class_field(cls, member))
            die_at(e->line, "类 '%s' 的字段 '%s' 不是方法，不能这样调用", cls->name, member);
        die_at(e->line, "类 '%s' 没有方法 '%s'", cls->name, member);
    }
    ret = gen_resolved_call(e, cands, n, member, e->callee->a, recv_text, rt, out);
    free(cands);
    return ret;
}

static Type gen_call(Expr *e, StrBuf *out) {
    Module *m;
    Module *main_mod = find_module("__main");

    if (!e->callee)
        die_at(e->line, "这里不能调用");

    /* x.m(...)：x 是 import 的别名就调模块函数，x 是实例就调方法 */
    if (e->callee->kind == E_MEMBER) {
        Expr *recv = e->callee->a;
        const char *member = e->callee->sval;

        if (recv->kind == E_IDENT && !find_var(recv->sval)) {
            m = resolve_module(g_cur_module, recv->sval);
            if (!m) {
                if (strchr(recv->sval, '.'))
                    die_at(e->line, "'%s' 这条路径不成立，用不了 .%s", recv->sval, member);
                die_at(e->line, "模块别名 '%s' 没有被 import（在文件顶部写 import ... as %s;），"
                                "也没有叫 '%s' 的变量", recv->sval, recv->sval, recv->sval);
            }
            return gen_resolved_call(e, m->funcs, m->nfuncs, member, NULL, NULL, TY_VOID, out);
        }
        {
            StrBuf probe;
            Type rt;
            sb_init(&probe);
            rt = gen_expr(recv, &probe); /* 接收者只算一次 */
            if (!is_class_ty(rt)) {
                free(probe.data);
                die_at(e->line, "只有类的实例能调用 .%s（这里左边是 %s）", member, type_name(rt));
            }
            return gen_method_call(e, class_by_ty(rt), member, probe.data, rt, out);
        }
    }

    if (e->callee->kind != E_IDENT)
        die_at(e->line, "只能调用函数名");

    /* 类名当构造函数用 */
    {
        Class *cls = find_class(e->callee->sval);
        if (cls) return gen_ctor_call(e, cls, out);
    }

    /* 不带模块前缀：先找当前模块，再找主程序 */
    if (g_cur_module && module_has_func(g_cur_module, e->callee->sval)) m = g_cur_module;
    else if (main_mod && module_has_func(main_mod, e->callee->sval)) m = main_mod;
    else m = g_cur_module;
    return gen_resolved_call(e, m->funcs, m->nfuncs, e->callee->sval, NULL, NULL, TY_VOID, out);
}

static Type gen_expr(Expr *e, StrBuf *out) {
    Type hint = g_hint_ty;
    g_hint_ty = TY_VOID;
    g_cur_line = e->line;
    switch (e->kind) {
    case E_INT:
        if (e->ulit) {
            sb_printf(out, "%lluULL", (unsigned long long)e->ival);
            return TY_U64;
        }
        if (e->ival >= -2147483648LL && e->ival <= 2147483647LL) {
            sb_printf(out, "%lld", e->ival);
            return TY_I32;
        }
        sb_printf(out, "%lldLL", e->ival);
        return TY_I64;

    case E_FLOAT:
        emit_float(out, e->fval);
        return TY_F64;

    case E_STR:
        emit_c_string(out, e->sval);
        return TY_STR;

    case E_BOOL:
        sb_puts(out, e->bval ? "1" : "0");
        return TY_BOOL;

    case E_NULL:
        sb_puts(out, "NULL");
        return TY_NULL;

    case E_MEMBER: {
        /* 实例的字段： (接收者)->字段名 */
        StrBuf recv;
        Type rt;
        Class *c;
        Field *fl;

        /* 类名.静态字段 —— 左边是 class 名（不是变量） */
        if (e->a->kind == E_IDENT && !find_var(e->a->sval)) {
            Class *sc = find_class(e->a->sval);
            if (sc) {
                Field *sf = class_static(sc, e->sval);
                if (!sf) {
                    if (class_field(sc, e->sval))
                        die_at(e->line, "'%s.%s' 是实例字段，得先有实例：p.%s", sc->name, e->sval, e->sval);
                    die_at(e->line, "类 '%s' 没有 static 字段 '%s'", sc->name, e->sval);
                }
                sb_printf(out, "v_%s_%s", sc->name, sf->name);
                return sf->type;
            }
            if (resolve_module(g_cur_module, e->a->sval))
                die_at(e->line, "模块 '%s' 里的成员不能当值用（要调用就写 %s.%s(...)）",
                       e->a->sval, e->a->sval, e->sval);
        }

        sb_init(&recv);
        rt = gen_expr(e->a, &recv);
        if (!is_class_ty(rt)) {
            free(recv.data);
            die_at(e->line, "只有类的实例能用 .%s（这里左边是 %s）", e->sval, type_name(rt));
        }
        c = class_by_ty(rt);
        fl = class_field(c, e->sval);
        if (!fl) {
            if (class_static(c, e->sval))
                die_at(e->line, "类 '%s' 的 '%s' 是 static 字段，不跟着实例走：写 %s.%s",
                       c->name, e->sval, c->name, e->sval);
            if (class_method(c, e->sval))
                die_at(e->line, "类 '%s' 的方法 '%s' 不能当值用（要调用就写 .%s(...)）",
                       c->name, e->sval, e->sval);
            die_at(e->line, "类 '%s' 没有字段 '%s'", c->name, e->sval);
        }
        sb_printf(out, "(%s)->%s", recv.data, e->sval);
        free(recv.data);
        return fl->type;
    }

    case E_IDENT: {
        Var *v;
        v = find_var(e->sval);
        if (!v) {
            if (!strcmp(e->sval, "self"))
                die_at(e->line, "self 只能在 class 的方法里用");
            if ((g_cur_module && module_has_func(g_cur_module, e->sval)) ||
                module_has_func(find_module("__main"), e->sval))
                die_at(e->line, "函数 '%s' 不能当值使用（要调用就写 %s(...)）", e->sval, e->sval);
            die_at(e->line, "变量 '%s' 没有声明", e->sval);
        }
        sb_printf(out, "v_%s", v->name);
        return v->type;
    }

    case E_LIST: {
        int i, n = e->nitems, nsz = n ? n : 1;
        if (is_list_ty(hint) && hint != TY_LIST) {
            /* 左边写了元素类型：照它来，每个元素单独往这个类型上转 */
            Type et2 = list_elem(hint);
            StrBuf acc2;
            sb_init(&acc2);
            sb_puts(&acc2, "p_lnew()");
            for (i = 0; i < n; i++) {
                StrBuf one, cast, wrap;
                Type ti;
                sb_init(&one);
                sb_init(&cast);
                sb_init(&wrap);
                if (is_list_ty(et2)) g_hint_ty = et2;   /* 嵌套字面量也照这个元素类型走 */
                ti = gen_expr(e->items[i], &one);
                if (ti == TY_VOID) die_at(e->items[i]->line, "void 不能放进 list");
                sb_puts(&wrap, "p_lpush(");
                sb_puts(&wrap, acc2.data);
                sb_puts(&wrap, ", ");
                if (ti == TY_NULL) sb_puts(&wrap, "p_vnull()");
                else {
                    emit_lit_elem(ti, et2, one.data, e->items[i]->line, &cast);
                    gen_pval_ty(et2, cast.data, e->items[i]->line, &wrap);
                }
                sb_puts(&wrap, ")");
                free(cast.data);
                free(one.data);
                free(acc2.data);
                acc2 = wrap;
            }
            sb_puts(out, acc2.data);
            free(acc2.data);
            return hint;
        }
        StrBuf *txt = (StrBuf *)xmalloc(sizeof(StrBuf) * (size_t)nsz);
        Type *ty = (Type *)xmalloc(sizeof(Type) * (size_t)nsz);
        Type et = TY_NULL;
        StrBuf acc;
        for (i = 0; i < n; i++) {
            sb_init(&txt[i]);
            ty[i] = gen_expr(e->items[i], &txt[i]);
            if (ty[i] == TY_VOID) die_at(e->line, "void 不能放进 list");
            if (i == 0 || et == TY_NULL) { et = ty[i]; continue; }
            if (ty[i] == TY_NULL) continue;
            if (et == ty[i]) continue;
            if (is_numeric(et) && is_numeric(ty[i])) { et = TY_F64; continue; }
            die_at(e->line, "list 里的元素必须是同一种类型：第 1 个是 %s，第 %d 个是 %s",
                   type_name(et), i + 1, type_name(ty[i]));
        }
        sb_init(&acc);
        sb_puts(&acc, "p_lnew()");
        for (i = 0; i < n; i++) {
            StrBuf wrap, cast;
            Type use = (et == TY_NULL || ty[i] == TY_NULL) ? ty[i] : et;
            sb_init(&wrap);
            sb_init(&cast);
            sb_puts(&wrap, "p_lpush(");
            sb_puts(&wrap, acc.data);
            sb_puts(&wrap, ", ");
            emit_cast(&cast, ty[i], use, txt[i].data);
            gen_pval_ty(use, cast.data, e->line, &wrap);
            sb_puts(&wrap, ")");
            free(cast.data);
            free(txt[i].data);
            free(acc.data);
            acc = wrap;
        }
        free(txt);
        free(ty);
        sb_puts(out, acc.data);
        free(acc.data);
        return n ? list_of(et) : TY_LIST;
    }

    case E_INDEX: {
        StrBuf L, I;
        Type tl;
        sb_init(&L);
        sb_init(&I);
        tl = gen_expr(e->a, &L);
        if (is_dict_ty(tl)) {
            StrBuf K;
            Type vt;
            Type kt;
            sb_init(&K);
            kt = gen_expr(e->b, &K);
            if (!(kt == TY_STR || is_int_ty(kt) || is_float_ty(kt) || kt == TY_BOOL)) {
                free(L.data); free(K.data);
                die_at(e->line, "字典的键只能是 str 或数字，这里是 %s", type_name(kt));
            }
            vt = dict_val(tl);
            {
                StrBuf kb;
                sb_init(&kb);
                if (kt == TY_STR) sb_printf(&kb, "p_vstr((const char *)(%s))", K.data);
                else sb_printf(&kb, "p_vnum((double)(%s))", K.data);
                if (vt == TY_STR) sb_printf(out, "p_dgets(%s, %s)", L.data, kb.data);
                else if (vt == TY_BOOL) sb_printf(out, "p_dgetb(%s, %s)", L.data, kb.data);
                else if (is_int_ty(vt)) sb_printf(out, "p_dgeti(%s, %s)", L.data, kb.data);
                else if (is_float_ty(vt)) sb_printf(out, "p_dgetn(%s, %s)", L.data, kb.data);
                else if (is_list_ty(vt)) sb_printf(out, "p_dgetl(%s, %s)", L.data, kb.data);
                else if (is_dict_ty(vt)) sb_printf(out, "p_dgetd(%s, %s)", L.data, kb.data);
                else if (is_class_ty(vt)) sb_printf(out, "((%s)p_dgeto(%s, %s))", c_type(vt), L.data, kb.data);
                else { vt = TY_F64; sb_printf(out, "p_dgetn(%s, %s)", L.data, kb.data); }
                free(kb.data);
            }
            free(L.data);
            free(K.data);
            return vt;
        }
        if (!is_list_ty(tl)) {
            free(L.data);
            free(I.data);
            die_at(e->line, "只有 list / dict 能下标访问，这里是 %s", type_name(tl));
        }
        gen_expr_as(e->b, TY_I64, &I);
        {
            Type et = list_elem(tl);
            if (et == TY_STR) sb_printf(out, "p_lgets(%s, %s)", L.data, I.data);
            else if (et == TY_BOOL) sb_printf(out, "p_lgetb(%s, %s)", L.data, I.data);
            else if (is_int_ty(et)) sb_printf(out, "p_lgeti(%s, %s)", L.data, I.data);
            else if (is_float_ty(et)) sb_printf(out, "p_lgetf(%s, %s)", L.data, I.data);
            else if (is_list_ty(et)) sb_printf(out, "p_lgetl(%s, %s)", L.data, I.data);
            else if (is_dict_ty(et)) sb_printf(out, "((PDict *)p_lgeto(%s, %s))", L.data, I.data);
            else if (is_class_ty(et)) sb_printf(out, "((%s)p_lgeto(%s, %s))", c_type(et), L.data, I.data);
            else { et = TY_F64; sb_printf(out, "p_lgetf(%s, %s)", L.data, I.data); }
            free(L.data);
            free(I.data);
            return et;
        }
    }

    case E_DICT: {
        int i, n = e->nitems;
        Type vt = TY_NULL;
        StrBuf acc;
        Type *vtys = (Type *)xmalloc(sizeof(Type) * (size_t)(n ? n : 1));
        StrBuf *vtx = (StrBuf *)xmalloc(sizeof(StrBuf) * (size_t)(n ? n : 1));
        int has_hint = is_dict_ty(hint) && hint != TY_DICT;
        if (has_hint) vt = dict_val(hint);
        sb_init(&acc);
        sb_puts(&acc, "p_dnew()");
        for (i = 0; i < n; i++) {
            StrBuf K, V, kb, vb, wrap;
            Type kt, ti;
            sb_init(&K); sb_init(&V); sb_init(&kb); sb_init(&vb); sb_init(&wrap);
            kt = gen_expr(e->items[i], &K);
            if (!(kt == TY_STR || is_int_ty(kt) || is_float_ty(kt) || kt == TY_BOOL)) {
                free(K.data); free(V.data);
                die_at(e->items[i]->line, "字典的键只能是 str 或数字，这里是 %s", type_name(kt));
            }
            if (is_dict_ty(vt) || is_list_ty(vt)) g_hint_ty = vt;  /* 嵌套字面量照值类型走 */
            ti = gen_expr(e->vals[i], &V);
            if (ti == TY_VOID) die_at(e->vals[i]->line, "void 不能当字典的值");
            vtys[i] = ti;
            vtx[i] = V;
            if (kt == TY_STR) sb_printf(&kb, "p_vstr((const char *)(%s))", K.data);
            else sb_printf(&kb, "p_vnum((double)(%s))", K.data);
            sb_printf(&wrap, "p_dset(%s, %s, @)", acc.data, kb.data);
            free(K.data); free(kb.data);
            free(acc.data);
            acc = wrap;
            (void)vb;
        }
        /* 值类型：有 hint 就听声明的，没有就在字面量里统一 */
        if (!has_hint) {
            for (i = 0; i < n; i++) {
                if (vtys[i] == TY_NULL) continue;
                if (vt == TY_NULL) { vt = vtys[i]; continue; }
                if (vt == vtys[i]) continue;
                if (is_numeric(vt) && is_numeric(vtys[i])) { vt = TY_F64; continue; }
                die_at(e->line, "dict 里的值必须是同一种类型：第 1 个是 %s，第 %d 个是 %s",
                       type_name(vt), i + 1, type_name(vtys[i]));
            }
        }
        if (vt == TY_NULL) {
            /* 空字典 */
            sb_puts(out, acc.data);
            free(acc.data); free(vtx); free(vtys);
            return TY_DICT;
        }
        /* 把 @ 占位换成真正的值（要按最终 vt 转） */
        {
            StrBuf fin;
            sb_init(&fin);
            sb_puts(&fin, "p_dnew()");
            for (i = 0; i < n; i++) {
                StrBuf K2, kb2, cast, wrap2;
                Type kt2;
                sb_init(&K2); sb_init(&kb2); sb_init(&cast); sb_init(&wrap2);
                kt2 = gen_expr(e->items[i], &K2);
                if (kt2 == TY_STR) sb_printf(&kb2, "p_vstr((const char *)(%s))", K2.data);
                else sb_printf(&kb2, "p_vnum((double)(%s))", K2.data);
                sb_printf(&wrap2, "p_dset(%s, %s, ", fin.data, kb2.data);
                if (vtys[i] == TY_NULL) sb_puts(&wrap2, "p_vnull()");
                else {
                    emit_lit_elem_(vtys[i], vt, vtx[i].data, e->vals[i]->line, "dict", &cast);
                    gen_pval_ty(vt, cast.data, e->vals[i]->line, &wrap2);
                }
                sb_puts(&wrap2, ")");
                free(K2.data); free(kb2.data); free(cast.data);
                free(fin.data);
                fin = wrap2;
            }
            sb_puts(out, fin.data);
            free(fin.data);
        }
        for (i = 0; i < n; i++) free(vtx[i].data);
        free(vtx); free(vtys);
        return dict_of(vt);
    }

    case E_BIN:
        return gen_bin(e, out);

    case E_UN:
        return gen_un(e, out);

    case E_CHAIN:
        return gen_chain(e, out);

    case E_CALL:
        return gen_call(e, out);
    }
    die_at(e->line, "内部错误：未知表达式");
    return TY_ERROR;
}

/* ---- 语句 ---- */

static void gen_body(Stmt *blk, StrBuf *out); /* 生成 { } 里的内容 */

/* 把 RunC 的模板写出去：%[名字] 换成该操作数对应的 C 副本 p_rc_<名字> */
static void emit_runc_code(StrBuf *out, Stmt *s) {
    const char *c = s->ccode;
    while (*c) {
        if (c[0] == '%' && c[1] == '[') {
            const char *q = c + 2;
            const char *e = q;
            char nm[128];
            int len, i;
            Operand *hit = NULL;
            while (*e && *e != ']') e++;
            if (!*e) die_at(s->line, "RunC 的模板里 '%[' 没找到配对的 ']'");
            len = (int)(e - q);
            if (len <= 0) die_at(s->line, "RunC 的模板里写了 '%[]'，方括号中间是空的");
            if (len >= (int)sizeof nm) die_at(s->line, "RunC 的符号名太长了（最多 127 字节）");
            memcpy(nm, q, (size_t)len);
            nm[len] = 0;
            for (i = 0; i < s->nops; i++)
                if (strcmp(s->ops[i].name, nm) == 0) { hit = &s->ops[i]; break; }
            if (!hit)
                die_at(s->line, "RunC 的模板里引用了 %%%s，但约束表里没绑这个名字", nm);
            sb_printf(out, "p_rc_%s", nm);
            c = e + 1;
            continue;
        }
        sb_putc(out, *c++);
    }
}

/* return / break / continue 之前，把这一路上套着的 finally 跑掉
   for_break=1 时只跑"和外层循环同一层"的那些（循环外的 finally 不算） */
/* 这一路上有没有真正要跑的 finally（没有的话 return 就不必先存临时变量） */
static int pending_has_finally(void) {
    int i;
    for (i = 0; i < g_fin_n; i++)
        if (g_fin[i]) return 1;
    return 0;
}

static void emit_pending_finally(StrBuf *out, int for_break) {
    int i;
    for (i = g_fin_n - 1; i >= 0; i--) {
        if (for_break && g_fin_loop[i] < g_loop_depth) continue;
        ind(out);
        sb_printf(out, "p_try_top = %s.prev;\n", g_fin_frame[i]);
        if (!g_fin[i]) continue;
        ind(out);
        sb_puts(out, "{\n");
        g_indent++;
        gen_body(g_fin[i], out);
        g_indent--;
        ind(out);
        sb_puts(out, "}\n");
    }
}

/* if / elif / else 链。注意 else 后面若又是一个 if（写成了 else if），
   它的 Statement 是 S_IF、nstmts 为 0，不能当块来展开，必须递归 */
static void gen_if_chain(Stmt *s, StrBuf *out) {
    int i;
    for (i = 0; i < s->nbranch; i++) {
        if (i > 0) ind(out);
        sb_puts(out, i == 0 ? "if (" : "else if (");
        gen_cond(s->conds[i], out);
        sb_puts(out, ") {\n");
        g_indent++;
        gen_body(s->bodies[i], out);
        g_indent--;
        ind(out);
        sb_puts(out, "}\n");
    }
    if (s->els) {
        ind(out);
        if (s->els->kind == S_IF) {
            sb_puts(out, "else ");
            gen_if_chain(s->els, out);
        } else {
            sb_puts(out, "else {\n");
            g_indent++;
            gen_body(s->els, out);
            g_indent--;
            ind(out);
            sb_puts(out, "}\n");
        }
    }
}

static void gen_stmt(Stmt *s, StrBuf *out) {
    g_cur_line = s->line;
    switch (s->kind) {
    case S_IMPORT:
        die_at(s->line, "import 只能写在文件最外层（不能写在函数或语句块里）");
        return;

    case S_DECL: {
        int i;
        for (i = 0; i < s->ndecl; i++) {
            if (g_top_level) {
                /* 全局变量声明已经由 emit_global_decls 产出，
                   这里只把初始化语句按源码顺序放进 main */
                Var *v = scope_find_here(s->dnames[i]);
                if (!v) die_at(s->line, "内部错误：全局变量 '%s' 没登记", s->dnames[i]);
                if (s->dinits[i]) {
                    ind(&g_main);
                    sb_printf(&g_main, "v_%s = ", v->name);
                    gen_expr_as(s->dinits[i], v->type, &g_main);
                    sb_puts(&g_main, ";\n");
                }
            } else {
                Var *v = declare_var(s->dnames[i], s->decl_type, s->line);
                ind(out);
                sb_printf(out, "%s v_%s", c_type(v->type), v->name);
                if (s->dinits[i]) {
                    sb_puts(out, " = ");
                    gen_expr_as(s->dinits[i], v->type, out);
                } else {
                    sb_printf(out, " = %s", zero_of(v->type));
                }
                sb_puts(out, ";\n");
            }
        }
        return;
    }

    case S_ASSIGN: {
        Expr *t = s->target;
        if (t->kind == E_MEMBER) {
            StrBuf L;
            Type lt;
            sb_init(&L);
            lt = gen_expr(t, &L);
            ind(out);
            sb_printf(out, "%s = ", L.data);
            gen_expr_as(s->value, lt, out);
            sb_puts(out, ";\n");
            free(L.data);
            return;
        }
        if (t->kind == E_IDENT) {
            Var *v = find_var(t->sval);
            if (!v) die_at(s->line, "变量 '%s' 没有声明", t->sval);
            ind(out);
            sb_printf(out, "v_%s = ", v->name);
            gen_expr_as(s->value, v->type, out);
            sb_puts(out, ";\n");
            return;
        }
        if (t->kind == E_INDEX) {
            StrBuf L, V;
            Type tl, tv, et;
            sb_init(&L);
            sb_init(&V);
            tl = gen_expr(t->a, &L);
            if (is_dict_ty(tl)) {
                /* d[k] = v ：键照字面量规则来，值按 dict 的值类型转 */
                StrBuf K, kb, cast;
                Type kt;
                sb_init(&K); sb_init(&kb); sb_init(&cast);
                kt = gen_expr(t->b, &K);
                if (!(kt == TY_STR || is_int_ty(kt) || is_float_ty(kt) || kt == TY_BOOL)) {
                    free(L.data); free(K.data); free(V.data);
                    die_at(s->line, "字典的键只能是 str 或数字，这里是 %s", type_name(kt));
                }
                if (kt == TY_STR) sb_printf(&kb, "p_vstr((const char *)(%s))", K.data);
                else sb_printf(&kb, "p_vnum((double)(%s))", K.data);
                et = dict_val(tl);
                tv = gen_expr(s->value, &V);
                ind(out);
                sb_printf(out, "p_dset(%s, %s, ", L.data, kb.data);
                if (tv == TY_NULL) sb_puts(out, "p_vnull()");
                else {
                    emit_lit_elem_(tv, et, V.data, s->line, "dict", &cast);
                    gen_pval_ty(et, cast.data, s->line, out);
                }
                sb_puts(out, ");\n");
                free(K.data); free(kb.data); free(cast.data);
                free(L.data); free(V.data);
                return;
            }
            if (!is_list_ty(tl)) {
                free(L.data);
                die_at(s->line, "只有 list 能按下标赋值，这里是 %s", type_name(tl));
            }
            et = list_elem(tl);
            tv = gen_expr(s->value, &V);
            ind(out);
            sb_puts(out, "p_lset(");
            sb_puts(out, L.data);
            sb_puts(out, ", ");
            gen_expr_as(t->b, TY_I64, out);
            sb_puts(out, ", ");
            {
                StrBuf cast;
                Type use = (tv == TY_NULL) ? tv : et;
                sb_init(&cast);
                if (tv == TY_NULL) sb_puts(&cast, V.data);
                else emit_lit_elem(tv, use, V.data, s->line, &cast);
                if (tv == TY_NULL) sb_puts(out, "p_vnull()");
                else gen_pval_ty(use, cast.data, s->line, out);
                free(cast.data);
            }
            sb_puts(out, ");\n");
            free(L.data);
            free(V.data);
            return;
        }
        die_at(s->line, "赋值号左边必须是变量、list 下标或 dict 键");
        return;
    }

    case S_EXPR:
        ind(out);
        gen_expr(s->expr, out);
        sb_puts(out, ";\n");
        return;

    case S_RUNC: {
        /* RunC(模板, : 输出, : 输入, : 破坏项)：每个操作数先抄成一份 C 局部副本，
           模板里用 %[名字] 引用；"=r"/"+r" 的把副本在块尾抄回原变量 */
        int i;
        Operand *o;
        ind(out);
        sb_puts(out, "{\n");
        g_indent++;
        for (i = 0; i < s->nops; i++) {
            StrBuf v;
            Type t;
            o = &s->ops[i];
            sb_init(&v);
            t = gen_expr(o->value, &v);
            if (t == TY_VOID) {
                free(v.data);
                die_at(o->line, "RunC 的操作数 %s 是 void，没有值可绑", o->name);
            }
            ind(out);
            if (o->constr[0] == '=') {
                sb_printf(out, "%s p_rc_%s = (%s)0;\n", c_type(t), o->name, c_type(t));
            } else {
                sb_printf(out, "%s p_rc_%s = (%s)(%s);\n", c_type(t), o->name, c_type(t), v.data);
            }
            free(v.data);
        }
        if (s->is_volatile) {
            ind(out);
            sb_puts(out, "__asm__ __volatile__(\"\" ::: \"memory\");\n");
        }
        ind(out);
        emit_runc_code(out, s);
        sb_puts(out, "\n");
        if (s->is_volatile) {
            ind(out);
            sb_puts(out, "__asm__ __volatile__(\"\" ::: \"memory\");\n");
        }
        for (i = 0; i < s->nops; i++) {
            StrBuf v;
            o = &s->ops[i];
            if (o->constr[0] != '=' && o->constr[0] != '+') continue;
            sb_init(&v);
            gen_expr(o->value, &v);
            ind(out);
            sb_printf(out, "%s = p_rc_%s;\n", v.data, o->name);
            free(v.data);
        }
        g_indent--;
        ind(out);
        sb_puts(out, "}\n");
        return;
    }

    case S_IF: {
        ind(out);
        gen_if_chain(s, out);
        return;
    }

    case S_WHILE:
        ind(out);
        if (s->cond) {
            sb_puts(out, "while (");
            gen_cond(s->cond, out);
            sb_puts(out, ") {\n");
        } else {
            sb_puts(out, "while (1) {\n"); /* while() 就是死循环 */
        }
        g_indent++;
        g_loop_depth++;
        gen_body(s->body, out);
        g_loop_depth--;
        g_indent--;
        ind(out);
        sb_puts(out, "}\n");
        return;

    case S_RETURN: {
        int any_try = (g_fin_n > 0);       /* 有 try 就得还原 p_try_top */
        int need_fin = pending_has_finally(); /* 有真 finally 才值得先存返回值 */
        char tmp[24];
        tmp[0] = 0;
        if (need_fin && g_cur_ret != TY_VOID && s->expr && s->expr->kind != E_NULL) {
            /* Python 的语义：先把返回值算出来，再跑 finally，最后才真的返回 */
            Aux *a = aux_tmp(g_cur_ret, s->line);
            ind(out);
            sb_printf(out, "%s = ", a->name);
            gen_expr_as(s->expr, g_cur_ret, out);
            sb_puts(out, ";\n");
            snprintf(tmp, sizeof tmp, "%s", a->name);
        }
        if (any_try) emit_pending_finally(out, 0);
        ind(out);
        if (tmp[0]) {
            sb_printf(out, "return %s;\n", tmp);
        } else if (g_cur_ret == TY_VOID) {
            sb_puts(out, "return;\n");
        } else if (!s->expr || s->expr->kind == E_NULL) {
            sb_printf(out, "return %s;\n", zero_of(g_cur_ret));
        } else {
            sb_puts(out, "return ");
            gen_expr_as(s->expr, g_cur_ret, out);
            sb_puts(out, ";\n");
        }
        return;
    }

    case S_BREAK:
        if (g_loop_depth == 0) die_at(s->line, "break 只能写在 while 里面");
        emit_pending_finally(out, 1);
        ind(out);
        sb_puts(out, "break;\n");
        return;

    case S_CONTINUE:
        if (g_loop_depth == 0) die_at(s->line, "continue 只能写在 while 里面");
        emit_pending_finally(out, 1);
        ind(out);
        sb_puts(out, "continue;\n");
        return;

    case S_BLOCK:
        if (s->nstmts == 0) return; /* 空语句块，不生成 */
        ind(out);
        sb_puts(out, "{\n");
        g_indent++;
        gen_body(s, out);
        g_indent--;
        ind(out);
        sb_puts(out, "}\n");
        return;

    case S_DEF:
        die_at(s->line, "函数只能在最外层定义（P 暂不支持嵌套函数/闭包）");
        return;

    case S_CLASS:
        die_at(s->line, "class 只能写在文件最外层；它已经在解析阶段被处理了");
        return;

    case S_RAISE: {
        StrBuf t;
        Type ty;
        if (!s->expr) {
            if (g_n_cur_exc == 0)
                die_at(s->line, "raise 后面要跟一个异常对象；只有 except 块里的裸 raise 才是重抛当前异常");
            ind(out);
            sb_printf(out, "p_throw((void *)%s);\n", g_cur_exc[g_n_cur_exc - 1]);
            return;
        }
        sb_init(&t);
        ty = gen_expr(s->expr, &t);
        if (!is_class_ty(ty))
            die_at(s->line, "raise 后面要一个异常对象（Exception 或它的子类），这里是 %s", type_name(ty));
        if (!class_is_sub(class_by_ty(ty), find_class("Exception")))
            die_at(s->line, "raise 的是 %s，它不是 Exception 的子类（想抛就让它 class X(Exception)）",
                   type_name(ty));
        ind(out);
        sb_printf(out, "p_throw((void *)%s);\n", t.data);
        free(t.data);
        return;
    }

    case S_TRY: {
        int i;
        int has_fin = s->finally_body && s->finally_body->nstmts > 0;
        char fa[24], fb[24];
        int seq = ++g_try_seq;

        /* 两层 setjmp：
           fa 接 try 体里抛出来的，fb 接 except 体里又抛出来的（重抛 / 处理时又出错），
           这样后者也不会把 finally 跳过去。名字带序号，嵌套时靠名字区分而不是靠遮蔽。 */
        snprintf(fa, sizeof fa, "tfa%d", seq);
        snprintf(fb, sizeof fb, "tfb%d", seq);

        ind(out);
        sb_puts(out, "{\n");
        g_indent++;
        ind(out); sb_printf(out, "P_TryFrame %s, %s;\n", fa, fb);
        ind(out); sb_puts(out, "int st, st2;\n");
        ind(out); sb_puts(out, "void *ex = NULL;\n");
        ind(out); sb_puts(out, "int caught = 0;\n");
        ind(out); sb_printf(out, "%s.prev = p_try_top; %s.exc = NULL;\n", fa, fa);
        ind(out); sb_printf(out, "p_try_top = &%s;\n", fa);
        ind(out); sb_printf(out, "st = setjmp(%s.buf);\n", fa);
        ind(out); sb_puts(out, "if (st == 0) {\n");
        g_indent++;
        if (g_fin_n >= 32) die_at(s->line, "try 套得太深了");
        g_fin[g_fin_n] = has_fin ? s->finally_body : NULL;
        g_fin_loop[g_fin_n] = g_loop_depth;
        snprintf(g_fin_frame[g_fin_n], sizeof g_fin_frame[0], "%s", fa);
        g_fin_n++;
        gen_body(s->try_body, out);
        g_fin_n--;
        ind(out); sb_printf(out, "p_try_top = %s.prev;\n", fa);
        g_indent--;
        ind(out); sb_puts(out, "} else {\n");
        g_indent++;
        ind(out); sb_printf(out, "p_try_top = %s.prev;\n", fa);
        ind(out); sb_printf(out, "ex = %s.exc;\n", fa);
        ind(out); sb_printf(out, "%s.prev = p_try_top; %s.exc = NULL;\n", fb, fb);
        ind(out); sb_printf(out, "p_try_top = &%s;\n", fb);
        ind(out); sb_printf(out, "st2 = setjmp(%s.buf);\n", fb);
        ind(out); sb_puts(out, "if (st2 == 0) {\n");
        g_indent++;

        for (i = 0; i < s->ncatches; i++) {
            const char *tyname = s->catch_types[i];
            const char *var = s->catch_vars[i];
            Class *cc = NULL;
            if (i == 0) { ind(out); sb_puts(out, "if ("); }
            else { ind(out); sb_puts(out, "} else if ("); }

            if (!tyname) {
                sb_puts(out, "1");
            } else {
                cc = find_class(tyname);
                if (!cc)
                    die_at(s->line, "except 后面的 '%s' 不是一个类（P 的类名整个程序唯一，要裸名）", tyname);
                if (!class_is_sub(cc, find_class("Exception")))
                    die_at(s->line, "except 只能接 Exception 和它的子类，'%s' 不是（自定义异常要写 class %s(Exception)）",
                           tyname, tyname);
                sb_printf(out, "p_is_a(ex, &p_cls_P_%s)", cc->name);
            }
            sb_puts(out, ") {\n");
            g_indent++;
            ind(out); sb_puts(out, "caught = 1;\n");

            scope_push();
            if (var && cc) {
                declare_var(var, cc->ty, s->line);
                ind(out);
                sb_printf(out, "struct P_%s *v_%s = (struct P_%s *)ex;\n", cc->name, var, cc->name);
            }
            if (g_n_cur_exc < 16) g_cur_exc[g_n_cur_exc++] = "ex";
            if (g_fin_n >= 32) die_at(s->line, "try 套得太深了");
            g_fin[g_fin_n] = has_fin ? s->finally_body : NULL;
            g_fin_loop[g_fin_n] = g_loop_depth;
            snprintf(g_fin_frame[g_fin_n], sizeof g_fin_frame[0], "%s", fb);
            g_fin_n++;
            gen_body(s->catch_bodies[i], out);
            g_fin_n--;
            g_n_cur_exc--;
            scope_pop();

            g_indent--;
        }
        if (s->ncatches > 0) { ind(out); sb_puts(out, "}\n"); }
        ind(out); sb_printf(out, "p_try_top = %s.prev;\n", fb);
        g_indent--;
        ind(out); sb_puts(out, "} else {\n");
        g_indent++;
        ind(out); sb_printf(out, "p_try_top = %s.prev;\n", fb);
        ind(out); sb_printf(out, "ex = %s.exc; /* except 体里又抛了：finally 跑完继续往外抛 */\n", fb);
        ind(out); sb_puts(out, "caught = 0; st = 1;\n");
        g_indent--;
        ind(out); sb_puts(out, "}\n");
        g_indent--;
        ind(out); sb_puts(out, "}\n");

        if (has_fin) {
            ind(out);
            sb_puts(out, "{\n");
            g_indent++;
            gen_body(s->finally_body, out);
            g_indent--;
            ind(out);
            sb_puts(out, "}\n");
        }
        ind(out); sb_puts(out, "if (st != 0 && !caught) p_throw(ex);\n");
        g_indent--;
        ind(out);
        sb_puts(out, "}\n");
        return;
    }
    }
}

/* 生成块里的语句序列（不输出最外层大括号），自带一层作用域 */
static void gen_body(Stmt *blk, StrBuf *out) {
    int i;
    scope_push();
    for (i = 0; i < blk->nstmts; i++) gen_stmt(blk->stmts[i], out);
    scope_pop();
}

/* 顶层声明先扫一遍，生成全局变量声明（让函数体里可以引用定义在后面的全局变量） */
static void emit_global_decls(Stmt *prog) {
    int i, k;
    for (i = 0; i < prog->nstmts; i++) {
        Stmt *s = prog->stmts[i];
        if (s->kind != S_DECL) continue;
        for (k = 0; k < s->ndecl; k++) {
            Var *v;
            if (scope_find_here(s->dnames[k]))
                die_at(s->line, "变量 '%s' 重复声明", s->dnames[k]);
            v = declare_var(s->dnames[k], s->decl_type, s->line);
            sb_printf(&g_globals, "static %s v_%s;\n", c_type(v->type), v->name);
            if (v->type == TY_STR || is_list_ty(v->type) || is_dict_ty(v->type) || is_class_ty(v->type)) {
                sb_printf(&g_gcroots, "(void **)&v_%s, ", v->name);
                g_gcroot_n++;
            }
        }
    }
}

static Type func_ret_type(Func *f) {
    return f->is_ctor ? f->owner->ty : f->ret;
}

static void gen_function(Func *f); /* 定义在后面 */

/* 生成类的 struct 定义；没写构造函数的类，顺手给一个全零的默认构造函数 */
static void emit_classes(void) {
    Class *c;
    int i;

    for (c = g_classes; c; c = c->next)
        sb_printf(&g_clsdefs, "struct P_%s;\n", c->name);
    sb_puts(&g_clsdefs, "\n");

    for (c = g_classes; c; c = c->next) {
        /* static 字段就是一个文件作用域的全局变量，名字带类名 */
        for (i = 0; i < c->nstatics; i++) {
            Field *sf = &c->statics[i];
            sb_printf(&g_globals, "static %s v_%s_%s", c_type(sf->type), c->name, sf->name);
            if (sf->init) {
                sb_puts(&g_globals, " = ");
                gen_expr_as(sf->init, sf->type, &g_globals);
            } else {
                sb_printf(&g_globals, " = %s", zero_of(sf->type));
            }
            sb_puts(&g_globals, ";\n");
            if (sf->type == TY_STR || is_list_ty(sf->type) || is_dict_ty(sf->type) || is_class_ty(sf->type)) {
                sb_printf(&g_gcroots, "(void **)&v_%s_%s, ", c->name, sf->name);
                g_gcroot_n++;
            }
        }
    }

    /* ---- RTTI：每个类一张类型卡，先父后子 ---- */
    for (c = g_classes; c; c = c->next) c->rtti_done = 0;
    for (;;) {
        int progressed = 0;
        for (c = g_classes; c; c = c->next) {
            char pbuf[160];
            if (c->rtti_done) continue;
            if (c->parent && !c->parent->rtti_done) continue;
            if (c->parent)
                snprintf(pbuf, sizeof pbuf, "&p_cls_P_%s", c->parent->name);
            else
                snprintf(pbuf, sizeof pbuf, "NULL");
            sb_printf(&g_clsdefs, "static P_ClassInfo p_cls_P_%s = { \"%s\", %s };\n",
                      c->name, c->name, pbuf);
            c->rtti_done = 1;
            progressed = 1;
        }
        if (!progressed) break;
    }
    sb_puts(&g_clsdefs, "\n");

    for (c = g_classes; c; c = c->next) {
        Field **all = NULL;
        int nall = 0, cap = 0;

        class_collect_fields(c, &all, &nall, &cap);

        sb_printf(&g_clsdefs, "/* class %s（定义在 %s）", c->name, c->path ? c->path : "?");
        if (c->parent) sb_printf(&g_clsdefs, "，继承 %s", c->parent->name);
        sb_puts(&g_clsdefs, " */\n");
        sb_printf(&g_clsdefs, "struct P_%s {\n", c->name);
        sb_puts(&g_clsdefs, "  P_ClassInfo *__cls; /* RTTI */\n");
        for (i = 0; i < nall; i++)
            sb_printf(&g_clsdefs, "  %s %s;\n", c_type(all[i]->type), all[i]->name);
        if (nall == 0) sb_puts(&g_clsdefs, "  char _empty; /* 空类，C 里不能有空 struct */\n");
        sb_puts(&g_clsdefs, "};\n\n");

        if (!c->ctor) {
            /* 自己没构造函数、祖先也没有：默认构造函数，零个参数 */
            const char *cn = no_arg_ctor_name(c);
            sb_printf(&g_protos, "static struct P_%s *%s(void);\n", c->name, cn);
            sb_printf(&g_fnbody, "static struct P_%s *%s(void) {\n", c->name, cn);
            sb_printf(&g_fnbody, "  size_t v_sz = sizeof(struct P_%s);\n", c->name);
            sb_printf(&g_fnbody, "  struct P_%s *v_self = (struct P_%s *)p_mem(v_sz);\n", c->name, c->name);
            sb_puts(&g_fnbody, "  memset(v_self, 0, v_sz);\n");
            sb_printf(&g_fnbody, "  v_self->__cls = &p_cls_P_%s;\n", c->name);
            for (i = 0; i < nall; i++) {
                if (!all[i]->init) continue;
                sb_printf(&g_fnbody, "  v_self->%s = ", all[i]->name);
                gen_expr_as(all[i]->init, all[i]->type, &g_fnbody);
                sb_puts(&g_fnbody, ";\n");
            }
            sb_puts(&g_fnbody, "  return v_self;\n}\n\n");
        } else if (c->ctor->ctor_from) {
            /* 构造函数是继承来的：开自己的大小，交给祖先的构造函数填，再把类型卡改回自己 */
            Func *f = c->ctor;
            sb_printf(&g_protos, "static struct P_%s *%s(", c->name, f->cname);
            if (f->nparams == 0) sb_puts(&g_protos, "void");
            for (i = 0; i < f->nparams; i++) {
                if (i) sb_puts(&g_protos, ", ");
                sb_printf(&g_protos, "%s v_%s", c_type(f->ptypes[i]), f->pnames[i]);
            }
            sb_puts(&g_protos, ");\n");

            sb_printf(&g_fnbody, "static struct P_%s *%s(", c->name, f->cname);
            if (f->nparams == 0) sb_puts(&g_fnbody, "void");
            for (i = 0; i < f->nparams; i++) {
                if (i) sb_puts(&g_fnbody, ", ");
                sb_printf(&g_fnbody, "%s v_%s", c_type(f->ptypes[i]), f->pnames[i]);
            }
            sb_puts(&g_fnbody, ") {\n");
            sb_printf(&g_fnbody, "  struct P_%s *v_self;\n", c->name);
            sb_printf(&g_fnbody, "  p_alloc_hint = sizeof(struct P_%s);\n", c->name);
            sb_printf(&g_fnbody, "  v_self = (struct P_%s *)%s(", c->name, f->ctor_from->ctor->cname);
            for (i = 0; i < f->nparams; i++) {
                if (i) sb_puts(&g_fnbody, ", ");
                sb_printf(&g_fnbody, "v_%s", f->pnames[i]);
            }
            sb_puts(&g_fnbody, ");\n");
            sb_printf(&g_fnbody, "  v_self->__cls = &p_cls_P_%s;\n", c->name);
            /* 字段初值：祖先里"自己没写构造函数"的那些也要补上（它们的初值没人替它们跑），
               写了构造函数的祖先就交给它的构造函数，别覆盖它算出来的值 */
            {
                Class *q, *chain[64];
                int nchain = 0, ci;
                for (q = c; q && nchain < 64; q = q->parent) chain[nchain++] = q;
                for (ci = nchain - 1; ci >= 0; ci--) {
                    q = chain[ci];
                    if (q->ctor && q->ctor->ctor_from == NULL) continue; /* 它自己写了构造函数 */
                    for (i = 0; i < q->nfields; i++) {
                        if (!q->fields[i].init) continue;
                        sb_printf(&g_fnbody, "  v_self->%s = ", q->fields[i].name);
                        gen_expr_as(q->fields[i].init, q->fields[i].type, &g_fnbody);
                        sb_puts(&g_fnbody, ";\n");
                    }
                }
            }
            sb_puts(&g_fnbody, "  return v_self;\n}\n\n");
        }
        free(all);
    }

    /* 未捕获异常的处理 + 运行时报错用的抛出器（要靠 struct P_Exception，所以只能放在类后面） */
    sb_puts(&g_fnbody,
        "static void p_uncaught(void *e) {\n"
        "    struct P_Exception *x = (struct P_Exception *)e;\n"
        "    fflush(stdout);\n"
        "    fprintf(stderr, \"\\n未捕获的异常：%s: %s\\n\",\n"
        "            (x && x->__cls) ? x->__cls->name : \"?\", (x && x->message) ? x->message : \"\");\n"
        "    exit(70);\n"
        "}\n"
        "static void p_throw_msg(const char *msg) {\n"
        "    struct P_Exception *e = (struct P_Exception *)p_mem(sizeof(struct P_Exception));\n"
        "    memset(e, 0, sizeof *e);\n"
        "    e->__cls = &p_cls_P_Exception;\n"
        "    e->message = p_dup(msg);\n"
        "    p_throw((void *)e);\n"
        "}\n\n");
}

/* 类型名登记了但没有任何 class 对上：报错 */
static void check_pending_types(void) {
    int i;
    for (i = 0; i < g_nty_slots; i++) {
        if (g_slot_cls[i]) continue;
        g_file = g_slot_file[i] ? g_slot_file[i] : g_file;
        die_at(g_slot_line[i],
               "类型 '%s' 不存在（P 里能当类型的只有内置类型和 class；用了别的模块的类要 import 那个模块）",
               g_slot_name[i]);
    }
}

/* 类名和函数名撞了：调用点会说不清，直接报错 */
static void check_name_clashes(void) {
    Class *c;
    Module *m;
    int i;
    for (c = g_classes; c; c = c->next) {
        for (m = g_modules; m; m = m->next) {
            for (i = 0; i < m->nfuncs; i++) {
                if (!strcmp(m->funcs[i]->name, c->name)) {
                    g_file = c->path ? c->path : g_file;
                    die_at(c->line, "类 '%s' 和函数 '%s' 重名了（%s 里定义了同名函数）",
                           c->name, c->name, m->path ? m->path : "模块");
                }
            }
        }
    }
}

/* 一个模块里所有要生成函数体的东西：普通函数 + 方法 + 构造函数 */
static void gen_module_bodies(Module *m, Scope *globals) {
    int i, k;
    g_cur_module = m;
    g_scope = globals;
    for (i = 0; i < m->nfuncs; i++)
        if (m->funcs[i]->body) gen_function(m->funcs[i]);
    for (i = 0; i < m->nclasses; i++) {
        Class *c = m->classes[i];
        if (c->ctor && c->ctor->body) gen_function(c->ctor);
        for (k = 0; k < c->nmethods; k++)
            if (c->methods[k]->body) gen_function(c->methods[k]);
    }
}

static void emit_prototype(Func *f) {
    int k;
    sb_printf(&g_protos, "static %s %s(", c_type(func_ret_type(f)), f->cname);
    if (f->nparams == 0) {
        sb_puts(&g_protos, "void");
    } else {
        for (k = 0; k < f->nparams; k++) {
            if (k) sb_puts(&g_protos, ", ");
            sb_printf(&g_protos, "%s v_%s", c_type(f->ptypes[k]), f->pnames[k]);
        }
    }
    sb_puts(&g_protos, ");\n");
}

static void gen_function(Func *f) {
    StrBuf body, prologue;
    int i;
    int saved_aux = g_naux;
    int saved_top = g_top_level;
    const char *saved_file = g_file;

    g_file = f->path ? f->path : g_file;
    sb_init(&body);
    sb_init(&prologue);
    g_naux = 0;
    g_indent = 1;
    g_cur_ret = f->ret;
    g_top_level = 0;
    g_cur_line = f->line;

    scope_push();
    if (f->is_ctor) declare_var("self", f->owner->ty, f->line); /* 构造函数里 self 是新做出来的 */
    for (i = 0; i < f->nparams; i++) declare_var(f->pnames[i], f->ptypes[i], f->line);

    if (f->is_ctor) {
        /* 构造函数：先在堆上要一块内存、清零，再把字段的初始值写上 */
        const char *ct = class_c_type(f->owner->ty);
        sb_printf(&prologue, "  size_t v_sz = p_alloc_hint ? p_alloc_hint : sizeof(struct P_%s);\n",
                  f->owner->name);
        sb_puts(&prologue, "  p_alloc_hint = 0;\n");
        sb_printf(&prologue, "  %s v_self = (%s)p_mem(v_sz);\n", ct, ct);
        sb_puts(&prologue, "  memset(v_self, 0, v_sz);\n");
        sb_printf(&prologue, "  v_self->__cls = &p_cls_P_%s;\n", f->owner->name);
        for (i = 0; i < f->owner->nfields; i++) {
            Field *fl = &f->owner->fields[i];
            if (!fl->init) continue;
            sb_printf(&prologue, "  v_self->%s = ", fl->name);
            gen_expr_as(fl->init, fl->type, &prologue);
            sb_puts(&prologue, ";\n");
        }
    }

    for (i = 0; i < f->body->nstmts; i++) gen_stmt(f->body->stmts[i], &body);
    scope_pop();

    sb_printf(&g_fnbody, "static %s %s(", c_type(func_ret_type(f)), f->cname);
    if (f->nparams == 0) {
        sb_puts(&g_fnbody, "void");
    } else {
        for (i = 0; i < f->nparams; i++) {
            if (i) sb_puts(&g_fnbody, ", ");
            sb_printf(&g_fnbody, "%s v_%s", c_type(f->ptypes[i]), f->pnames[i]);
        }
    }
    sb_puts(&g_fnbody, ") {\n");
    for (i = 0; i < g_naux; i++)
        sb_printf(&g_fnbody, "  %s %s;\n", c_type(g_aux[i].ty), g_aux[i].name);
    sb_puts(&g_fnbody, prologue.data);
    sb_puts(&g_fnbody, body.data);
    if (f->is_ctor)
        sb_puts(&g_fnbody, "  return v_self;\n");
    else if (f->ret != TY_VOID)
        sb_printf(&g_fnbody, "  return %s;\n", zero_of(f->ret));
    sb_puts(&g_fnbody, "}\n\n");

    free(prologue.data);
    free(body.data);
    g_naux = saved_aux;
    g_top_level = saved_top;
    g_file = saved_file;
}

/* 内建的根类 Exception：用户不用写，编译器自己塞进来 */
static const char *BUILTIN_SRC =
"class object {\n"
"    def object() { }\n"
"    def str tostr() {\n"
"        RunC(\"return p_class_name((void *)%[self]);\", : : \"r\" self : \"memory\");\n"
"    }\n"
"}\n"
"class Exception {\n"
"    str message;\n"
"    def Exception(str message) {\n"
"        self.message = message;\n"
"    }\n"
"    def str tostr() {\n"
"        return self.message;\n"
"    }\n"
"}\n";

static void load_builtin_module(void) {
    Lexer BL;
    Parser BP;
    Stmt *bprog;
    Module *bm;
    const char *saved = g_file;

    g_file = "<内建>";
    memset(&BL, 0, sizeof BL);
    BL.src = BUILTIN_SRC;
    BL.len = strlen(BUILTIN_SRC);
    BL.line = 1;
    lex_all(&BL);
    BP.t = BL.toks;
    BP.i = 0;
    BP.n = BL.ntoks;
    BP.src = BUILTIN_SRC;
    bprog = parse_program(&BP);

    bm = new_module("builtin", "<内建>");
    bm->state = 2;
    collect_defs(bm, bprog, 0);
    g_file = saved;
}

/* 词法 -> define 展开 -> 语法 -> 模块加载 -> 类绑定 -> 各种检查。
   这一段跑完，"整个程序的符号表 + 类型" 就全定了，跟后面生不生成代码无关，
   所以 --dump-syms 和真正的编译走的是同一个函数。 */
static Stmt *build_tables(const char *src, const char *filename, Module **out_main) {
    Lexer L;
    Parser P;
    Stmt *prog;
    Module *main_mod;

    g_file = filename;
    memset(&L, 0, sizeof L);
    L.src = src;
    L.len = strlen(src);
    L.line = 1;
    lex_all(&L);

    /* define 是纯文本替换：先把整个模块图里的 define 都登记好，再替换 token */
    scan_defines(&L, filename);
    expand_tokens(&L);

    P.t = L.toks;
    P.i = 0;
    P.n = L.ntoks;
    P.src = src;
    prog = parse_program(&P);

    sb_init(&g_clsdefs);
    sb_init(&g_globals);
    sb_init(&g_gcroots);
    sb_init(&g_protos);
    sb_init(&g_fnbody);
    sb_init(&g_main);

    /* 主程序本身也是一个模块，名字叫 __main */
    main_mod = new_module("__main", filename);
    main_mod->state = 2;

    g_scope = NULL;
    scope_push(); /* 主程序的全局作用域 */

    g_file = filename;
    load_builtin_module();
    collect_main_defs(main_mod, prog);
    load_imports_of(main_mod, prog); /* 递归加载 import 的 .p 模块 */

    resolve_class_parents();
    check_pending_types();
    check_name_clashes();

    if (out_main) *out_main = main_mod;
    return prog;
}

/* ==========================================================================
 * 4c. --dump-syms：把整个程序的符号表按固定格式打出来
 *
 * 这是自举第 3 段（类型与重载）的标准答案：词法、语法之后，程序里到底有
 * 哪些模块、哪些函数（含形参身份和类型）、哪些类（字段 / static / 方法 /
 * 构造函数 / 父类）、主程序有哪些全局变量，全部按固定顺序打一遍。
 * 两边的输出必须一字不差，格式只在这里定义。
 *
 * 顺序跟 C 版的链表 / 数组一模一样：
 *   模块      g_modules 的顺序（新建的在前，所以 import 进来的排在主程序前面）
 *   函数      m->funcs 的登记顺序
 *   类        m->classes 的登记顺序
 *   字段      nfields / nstatics 的顺序
 *   方法      先构造函数，再 nmethods 顺序
 *   全局变量  主程序顶层 S_DECL 的源码顺序
 * ======================================================================== */

static void ds_params(FILE *fo, Func *f) {
    static const char *KN[4] = { "pos", "posonly", "kwonly", "varargs" };
    int i;
    for (i = 0; i < f->nparams; i++) {
        int k = f->pkinds ? f->pkinds[i] : PK_POS;
        fprintf(fo, "    PARAM %d %s %s %s def=%d\n", i,
                (k >= 0 && k < 4) ? KN[k] : "pos",
                type_name(f->ptypes[i]), f->pnames[i],
                (f->pdefaults && f->pdefaults[i]) ? 1 : 0);
    }
}

static void ds_func(FILE *fo, const char *tag, Func *f, const char *extra) {
    Type ret = f->is_ctor ? f->owner->ty : f->ret;
    fprintf(fo, "  %s %s ret=%s npar=%d vararg=%d%s\n", tag,
            f->is_ctor ? f->owner->name : f->name,
            type_name(ret), f->nparams, f->vararg, extra ? extra : "");
    ds_params(fo, f);
}

static void dump_syms_to(const char *path, FILE *fo) {
    char *src = read_file(path);
    Module *main_mod = NULL;
    Stmt *prog = build_tables(src, path, &main_mod);
    Module *m;
    int i;

    for (m = g_modules; m; m = m->next) {
        fprintf(fo, "MODULE %s path=%s state=%d\n", m->name, m->path ? m->path : "-", m->state);
        for (i = 0; i < m->nimports; i++)
            fprintf(fo, "  IMPORT %s -> %s\n", m->imports[i].alias, m->imports[i].mod->name);
        if (m == main_mod) {
            int k, q;
            for (k = 0; k < prog->nstmts; k++) {
                Stmt *s = prog->stmts[k];
                if (s->kind != S_DECL) continue;
                for (q = 0; q < s->ndecl; q++)
                    fprintf(fo, "  GLOBAL %s %s\n", type_name(s->decl_type), s->dnames[q]);
            }
        }
        for (i = 0; i < m->nfuncs; i++) ds_func(fo, "FUNC", m->funcs[i], NULL);
        for (i = 0; i < m->nclasses; i++) {
            Class *c = m->classes[i];
            int q;
            fprintf(fo, "  CLASS %s parent=%s nfield=%d nstatic=%d\n", c->name,
                    c->parent ? c->parent->name : "-", c->nfields, c->nstatics);
            for (q = 0; q < c->nfields; q++)
                fprintf(fo, "    FIELD %s %s init=%d\n", type_name(c->fields[q].type),
                        c->fields[q].name, c->fields[q].init ? 1 : 0);
            for (q = 0; q < c->nstatics; q++)
                fprintf(fo, "    SFIELD %s %s init=%d\n", type_name(c->statics[q].type),
                        c->statics[q].name, c->statics[q].init ? 1 : 0);
            if (c->ctor) {
                char ex[96];
                snprintf(ex, sizeof ex, " from=%s",
                         c->ctor->ctor_from ? c->ctor->ctor_from->name : "-");
                ds_func(fo, "CTOR", c->ctor, ex);
            }
            for (q = 0; q < c->nmethods; q++) ds_func(fo, "METHOD", c->methods[q], NULL);
        }
    }
}

/* 程序里有没有 import 过网络库（net / http）。有的话要带套接字头文件，
   Windows 上还要多挂 ws2_32 */
static int has_net_module(void) {
    Module *m;
    for (m = g_modules; m; m = m->next) {
        if (strncmp(m->name, "net", 3) == 0) return 1;
        if (strncmp(m->name, "http", 4) == 0) return 1;
        if (strncmp(m->name, "tls", 3) == 0) return 1;
        if (strncmp(m->name, "websocket", 9) == 0) return 1;
    }
    return 0;
}

/* 程序里有没有 import 过 TLS（tls / httpc）。有的话要带 OpenSSL 的头，
   链接时多挂 libssl、libcrypto */
static int has_tls_module(void) {
    Module *m;
    for (m = g_modules; m; m = m->next) {
        if (strncmp(m->name, "tls", 3) == 0) return 1;
        if (strncmp(m->name, "httpc", 5) == 0) return 1;
    }
    return 0;
}

/* 把整棵 AST 编译成一份完整的 C 源文件（对外接口，见 pcc.h） */
/* 程序里有没有 import 过 GUI 库（模块名 gui 或 gui_ 开头）。
   有的话生成的 C 要带上系统的窗口头文件，链接时还要多挂几个库 */
static int has_gui_module(void) {
    Module *m;
    for (m = g_modules; m; m = m->next) {
        if (strncmp(m->name, "gui", 3) == 0) return 1;
    }
    return 0;
}

char *p_compile(const char *src, const char *filename) {
    Stmt *prog;
    StrBuf out;
    Module *main_mod;
    Module *m;
    Scope *saved_scope;
    int i;

    prog = build_tables(src, filename, &main_mod);

    /* 0) 类的 struct 定义 + 默认构造函数 */
    emit_classes();

    /* 1) 所有模块（含主程序）的函数原型：普通函数 + 方法 + 构造函数 */
    for (m = g_modules; m; m = m->next) {
        int k;
        for (i = 0; i < m->nfuncs; i++)
            if (m->funcs[i]->body) emit_prototype(m->funcs[i]);
        for (k = 0; k < m->nclasses; k++) {
            Class *c = m->classes[k];
            int q;
            if (c->ctor && c->ctor->body) emit_prototype(c->ctor);
            for (q = 0; q < c->nmethods; q++)
                if (c->methods[q]->body) emit_prototype(c->methods[q]);
        }
    }

    /* 2) 库模块的函数体：作用域互相隔离，看不到主程序的全局变量 */
    saved_scope = g_scope;
    g_scope = NULL;
    for (m = g_modules; m; m = m->next) {
        if (m == main_mod) continue;
        gen_module_bodies(m, NULL);
    }
    g_scope = saved_scope;

    /* 3) 主程序：全局变量 -> 函数体 -> main 里的语句 */
    g_cur_module = main_mod;
    g_file = filename;
    g_top_level = 1;
    emit_global_decls(prog);

    gen_module_bodies(main_mod, saved_scope);

    g_indent = 1;
    g_naux = 0;
    g_cur_ret = TY_I64; /* 顶层 return n; 就是 main 的返回值 */

    /* 只有直接挂在程序顶层的声明才是全局变量；循环/分支里的声明是 main 的局部变量 */
    g_top_level = 0;
    for (i = 0; i < prog->nstmts; i++) {
        Stmt *s = prog->stmts[i];
        if (s->kind == S_DEF || s->kind == S_IMPORT || s->kind == S_CLASS) {
            continue; /* 这三种在编译期就处理完了，不进 main */
        } else if (s->kind == S_DECL) {
            g_top_level = 1;
            gen_stmt(s, &g_main);
            g_top_level = 0;
        } else {
            gen_stmt(s, &g_main);
        }
    }

    sb_init(&out);
    if (has_gui_module()) sb_puts(&out, "#define P_HAS_GUI 1\n");
    if (has_net_module()) sb_puts(&out, "#define P_HAS_NET 1\n");
    if (has_tls_module()) sb_puts(&out, "#define P_HAS_TLS 1\n");
    sb_puts(&out, RUNTIME);
    sb_puts(&out, "\n/* ===== 类（struct 定义） ===== */\n");
    sb_puts(&out, g_clsdefs.data);
    sb_puts(&out, "\n/* ===== 全局变量 ===== */\n");
    sb_puts(&out, g_globals.data);
    sb_puts(&out, "\n/* ===== GC 根：这些全局变量里可能握着堆指针 ===== */\n");
    if (g_gcroot_n == 0) {
        sb_puts(&out, "static void **p_gc_roots[1] = { 0 };\n");
    } else {
        sb_printf(&out, "static void **p_gc_roots[%lu] = { %s };\n",
                  (unsigned long)g_gcroot_n, g_gcroots.data);
    }
    sb_puts(&out, "\n/* ===== 函数原型 ===== */\n");
    sb_puts(&out, g_protos.data);
    sb_puts(&out, "\n/* ===== 函数定义（标准库 + 你的函数） ===== */\n");
    sb_puts(&out, g_fnbody.data);
    sb_puts(&out, "\nint main(int argc, char **argv) {\n");
    sb_puts(&out, "  p_set_args(argc, argv);\n");
    sb_puts(&out, "  p_console_utf8();\n");
    sb_puts(&out, "  p_stack_bottom = (char *)&argc;\n");
    sb_printf(&out, "  p_gc_on = %d;\n", g_gc_on);
    sb_puts(&out, "  p_gc_root_tab = p_gc_roots;\n");
    sb_printf(&out, "  p_gc_root_n = %lu;\n", (unsigned long)g_gcroot_n);
    for (i = 0; i < g_naux; i++)
        sb_printf(&out, "  %s %s;\n", c_type(g_aux[i].ty), g_aux[i].name);
    sb_puts(&out, g_main.data);
    sb_puts(&out, "  p_console_done();\n  return 0;\n}\n");

    return out.data;
}

/* ==========================================================================
 * 8. run_c：把 C 代码编译并运行，返回 main 的返回值
 * ======================================================================== */

static const char *find_cc(void) {
#ifdef _WIN32
    static const char *cands[] = {"gcc", "clang", "cc", NULL};
#else
    static const char *cands[] = {"cc", "gcc", "clang", NULL};
#endif
    const char *env = getenv("PCC_CC");
    int i;
    if (env && *env) return env;
    for (i = 0; cands[i]; i++) {
        char cmd[160];
#ifdef _WIN32
        snprintf(cmd, sizeof cmd, "where %s >nul 2>nul", cands[i]);
#else
        snprintf(cmd, sizeof cmd, "command -v %s >/dev/null 2>&1", cands[i]);
#endif
        if (system(cmd) == 0) return cands[i];
    }
    return cands[0];
}

/* 临时目录的落脚点 */
static const char *temp_base(void) {
    const char *e = getenv("TMPDIR");
    if (!e || !*e) e = getenv("TEMP");
    if (!e || !*e) e = getenv("TMP");
    if (!e || !*e) e = "/tmp";
    return e;
}

/* 起一个子进程并等它结束，返回退出码。
   全程不经过 shell：参数原样传给程序，不用操心引号和空格。 */
#ifdef _WIN32
static int p_spawn(char *const argv[]) {
    intptr_t r = _spawnvp(_P_WAIT, argv[0], (const char *const *)argv);
    return (int)r;
}
#else
static int p_spawn(char *const argv[]) {
    pid_t pid = fork();
    int st;
    if (pid < 0) return -1;
    if (pid == 0) {
        execvp(argv[0], argv);
        _exit(127);
    }
    if (waitpid(pid, &st, 0) < 0) return -1;
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
#endif

/* 把 "-std=c11 -O2 -w" 这种拆成多个参数；带空格的用双引号包起来 */
static int split_flags(const char *src, char **argv, int argc, int max) {
    const char *p = src;
    while (*p && argc < max) {
        char buf[512];
        size_t k = 0;
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) break;
        if (*p == '"') {
            p++;
            while (*p && *p != '"' && k < sizeof buf - 1) buf[k++] = *p++;
            if (*p == '"') p++;
        } else {
            while (*p && *p != ' ' && *p != '\t' && k < sizeof buf - 1) buf[k++] = *p++;
        }
        buf[k] = 0;
        argv[argc] = (char *)xmalloc(k + 1);
        memcpy(argv[argc], buf, k + 1);
        argc++;
    }
    return argc;
}

/* 核心：把生成的 C 编译出来。
   out_path == NULL  -> 编到临时目录、立刻运行，返回程序退出码
   out_path != NULL  -> 编到 out_path、不运行，返回 0（成功）/ -1（失败） */
static int build_c(const char *c_code, const char *out_path) {
    char dir[512], cpath[600], xpath[600];
    const char *cc;
    const char *flags = getenv("PCC_FLAGS");
    const char *base = temp_base();
    char *argv[64];
    FILE *f;
    int st, rc, i, argc;

    /* 建临时目录；名字撞了就换一个重试 */
    dir[0] = 0;
    for (i = 0; i < 100; i++) {
        snprintf(dir, sizeof dir, "%s%cpcc_%ld_%d", base, PCC_DIRSEP, (long)pcc_getpid(), i);
        if (pcc_mkdir(dir) == 0) break;
        dir[0] = 0;
    }
    if (!dir[0]) {
        fprintf(stderr, "pcc: 建不了临时目录（试过 %s 下面）\n", base);
        return -1;
    }

    snprintf(cpath, sizeof cpath, "%s%cprog.c", dir, PCC_DIRSEP);
    if (out_path) {
        snprintf(xpath, sizeof xpath, "%s", out_path);
    } else {
#ifdef _WIN32
        snprintf(xpath, sizeof xpath, "%s%cprog.exe", dir, PCC_DIRSEP);
#else
        snprintf(xpath, sizeof xpath, "%s%cprog", dir, PCC_DIRSEP);
#endif
    }

    f = fopen(cpath, "w");
    if (!f) {
        fprintf(stderr, "pcc: 写不了临时文件 '%s'\n", cpath);
        pcc_rmdir(dir);
        return -1;
    }
    fputs(c_code, f);
    fclose(f);

    cc = find_cc();
    if (!flags) flags = "-std=c11 -O2 -w"; /* 生成代码里的 unused 警告是噪音 */

    argc = 0;
    argv[argc++] = (char *)cc;
    argc = split_flags(flags, argv, argc, 56);
    argv[argc++] = (char *)"-o";
    argv[argc++] = xpath;
    argv[argc++] = cpath;
    argv[argc++] = (char *)"-lm";
    /* 用了 GUI 库就补上窗口系统那几个库：Windows 是 gdi32/user32，X11 是 X11/Xft */
    if (strstr(c_code, "#define P_HAS_GUI 1")) {
#ifdef _WIN32
        argv[argc++] = (char *)"-lgdi32";
        argv[argc++] = (char *)"-luser32";
#else
        /* Xft.h 会拉 ft2build.h，而 freetype 的头不在默认搜索路径里 */
        if (access("/usr/include/freetype2", F_OK) == 0)
            argv[argc++] = (char *)"-I/usr/include/freetype2";
        argv[argc++] = (char *)"-lX11";
        argv[argc++] = (char *)"-lXft";
        argv[argc++] = (char *)"-lfontconfig";
#endif
    }
    /* 用了网络库就补上套接字库：Windows 是 ws2_32，POSIX 在 libc 里 */
    if (strstr(c_code, "#define P_HAS_NET 1")) {
#ifdef _WIN32
        argv[argc++] = (char *)"-lws2_32";
#endif
    }
    /* 用了 TLS 就挂 OpenSSL；Windows 的 libssl 还要 crypt32 才能验证书 */
    if (strstr(c_code, "#define P_HAS_TLS 1")) {
        argv[argc++] = (char *)"-lssl";
        argv[argc++] = (char *)"-lcrypto";
#ifdef _WIN32
        argv[argc++] = (char *)"-lcrypt32";
#endif
    }
    argv[argc] = NULL;

    st = p_spawn(argv);
    if (st != 0) {
        fprintf(stderr, "pcc: 后端 C 编译器没能编过这段代码（上面是它的输出）\n");
        fprintf(stderr, "pcc: 生成的 C 代码保留在 %s\n", cpath);
        return -1;
    }

    pcc_unlink(cpath);
    if (out_path) {
        /* 只要产物，不运行；临时目录擦掉，exe 留在原地 */
        pcc_rmdir(dir);
        return 0;
    }

    argv[0] = xpath;
    argv[1] = NULL;
    st = p_spawn(argv);
#ifdef _WIN32
    /* 刚编出来的 exe 有时被杀毒 / 索引服务按住一小会儿，_spawnvp 直接失败（返回负数，
       跟程序自己的退出码不是一回事）。等一下再试几次，别让"什么都没有"冒充正常退出。 */
    {
        int tries = 0;
        while (st < 0 && tries < 5) {
            Sleep(120);
            st = p_spawn(argv);
            tries++;
        }
    }
#endif
    rc = st;
    if (rc < 0) fprintf(stderr, "pcc: 编出来的程序没能启动：%s\n", xpath);

    pcc_unlink(xpath);
    pcc_rmdir(dir);
    return rc;
}

/* 老接口：编译并运行，返回 main 的返回值 */
int run_c(const char *c_code) {
    return build_c(c_code, NULL);
}

/* ==========================================================================
 * 9. 命令行入口
 * ======================================================================== */

static char *read_file(const char *path) {
    FILE *f = fopen(path, "rb");
    StrBuf b;
    char buf[8192];
    size_t n;
    if (!f) {
        fprintf(stderr, "pcc: 打不开文件 '%s': %s\n", path, strerror(errno));
        exit(2);
    }
    sb_init(&b);
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) {
        sb_reserve(&b, n);
        memcpy(b.data + b.len, buf, n);
        b.len += n;
        b.data[b.len] = '\0';
    }
    fclose(f);
    return b.data;
}

static void usage(const char *prog) {
    printf("pcc —— P 语言编译器\n"
           "\n"
           "用法: %s [选项] <源文件.p>\n"
           "\n"
           "选项:\n"
           "  -o <文件>        编译成可执行文件，不运行（最重要的那个）\n"
           "  -c, --emit-c     把生成的 C 代码打到标准输出\n"
           "  -c -o <文件.c>   把生成的 C 代码写进文件\n"
           "  --no-gc          这次编译出来的程序不带 GC（内存要自己 free）\n"
           "  --dump-tokens    只做词法分析，按 行号\\t种类\\t文本 打出来（给 P 版词法器对拍用）\n"
           "  --dump-ast       只做词法+语法，把语法树按固定格式打出来（给 P 版语法器对拍用）\n"
           "  --dump-syms      词法+语法+模块加载+建符号表，把整个程序的符号表和类型打出来（给 P 版类型段对拍用）\n"
           "  -v, --version    显示版本\n"
           "  -h, --help       显示帮助\n"
           "\n"
           "环境变量:\n"
           "  PCC_CC           指定后端 C 编译器（默认 cc -> gcc -> clang）\n"
           "  PCC_FLAGS        传给后端编译器的参数（默认 -std=c11 -O2）\n"
           "\n"
           "不带 -o 时：编译到临时目录里直接跑，退出码就是 P 程序 main 的返回值。\n"
           "带 -o 时：只产出可执行文件，不执行。\n",
           prog);
}

int main(int argc, char **argv) {
    const char *path = NULL;
    const char *out = NULL;
    int emit_c = 0;
    int dump = 0;
    int i;
    char *src, *code;

    for (i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-c") || !strcmp(argv[i], "--emit-c")) emit_c = 1;
        else if (!strcmp(argv[i], "--dump-tokens")) dump = 1;
        else if (!strcmp(argv[i], "--dump-ast")) dump = 2;
        else if (!strcmp(argv[i], "--dump-syms")) dump = 3;
        else if (!strcmp(argv[i], "--no-gc")) g_gc_on = 0;
        else if (!strcmp(argv[i], "-o")) {
            if (i + 1 >= argc) { fprintf(stderr, "pcc: -o 后面要跟输出文件名\n"); return 2; }
            out = argv[++i];
        }
        else if (!strcmp(argv[i], "-h") || !strcmp(argv[i], "--help")) { usage(argv[0]); return 0; }
        else if (!strcmp(argv[i], "-v") || !strcmp(argv[i], "--version")) { puts("pcc 1.0 (C11)"); return 0; }
        else if (argv[i][0] == '-' && argv[i][1]) {
            fprintf(stderr, "pcc: 未知选项 %s（用 -h 看帮助）\n", argv[i]);
            return 2;
        } else if (!path) {
            path = argv[i];
        } else {
            fprintf(stderr, "pcc: 一次只能编译一个文件\n");
            return 2;
        }
    }
    if (!path) { usage(argv[0]); return 2; }

    if (dump == 1) { dump_tokens(path); return 0; }
    if (dump == 2) { dump_ast(path); return 0; }
    if (dump == 3) { dump_syms_to(path, stdout); return 0; }

    src = read_file(path);
    code = p_compile(src, path);

    if (emit_c) {
        if (out) {
            FILE *f = fopen(out, "wb");
            if (!f) { fprintf(stderr, "pcc: 写不了 '%s': %s\n", out, strerror(errno)); return 2; }
            fputs(code, f);
            fclose(f);
        } else {
            fputs(code, stdout);
        }
        return 0;
    }

    if (out) {
        int st = build_c(code, out);
        return st < 0 ? 1 : 0;
    }

    {
        int rc = build_c(code, NULL);
        return rc < 0 ? 1 : rc;
    }
}
