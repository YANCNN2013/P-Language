#ifndef PCC_H
#define PCC_H

/*
 * pcc 对外只暴露两个函数，正好对应规范里的那句话：
 *   「编译器只需实现函数是 run_c()，里面输入 C 代码，返回就是 main 函数的返回」
 *
 * 需要嵌入自己的程序时，直接 #include "pcc.h" 并把 pcc.c 一起编译。
 */

/* 把 P 源码编译成一份完整的 C 源文件，返回 malloc 出来的字符串（调用方负责 free） */
char *p_compile(const char *src, const char *filename);

/* 把一段 C 代码写盘、调用系统 C 编译器编译、执行，返回 main 的返回值；失败返回 -1 */
int run_c(const char *c_code);

#endif /* PCC_H */
