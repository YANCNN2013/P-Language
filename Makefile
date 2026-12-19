# pcc —— P 语言编译器
#
# Linux / macOS:   make
# Windows (MinGW): mingw32-make        （或者直接 gcc -std=c11 -O2 -o pcc.exe pcc.c -lm）

CC      ?= cc
CFLAGS  ?= -std=c11 -O2 -Wall -Wextra
LDLIBS  ?= -lm

.PHONY: all test demo clean lex ast syms cdiff selfhost

all: pcc

pcc: pcc.c pcc.h
	$(CC) $(CFLAGS) -o $@ pcc.c $(LDLIBS)

test: pcc
	sh tests/run.sh

demo: pcc
	./pcc examples/fib.p

clean:
	$(RM) pcc pcc.exe

# 自举版：用 pcc 编 selfhost/pcc.p，得到 pccp（五段齐活，-c 输出跟 pcc 逐字节一致）
pccp: pcc selfhost/pcc.p
	./pcc -o pccp selfhost/pcc.p

# 三段对拍：词法 / 语法 / 符号表（都要先有 pccp）
lex: pccp
	sh selfhost/lexdiff.sh

ast: pccp
	sh selfhost/astdiff.sh

syms: pccp
	sh selfhost/symdiff.sh

cdiff: pccp
	sh selfhost/cdiff.sh

# 自举闭环：pccp 编自己 -> cc 编出来 -> 拿它再编一次，产物必须跟 pcc 的 -c 一样
selfhost: pccp
	./pccp -c selfhost/pcc.p > /tmp/pcc_gen2.c
	$(CC) $(CFLAGS) -w -o /tmp/pccp2 /tmp/pcc_gen2.c $(LDLIBS)
	./pcc -c examples/demo.p > /tmp/pcc_a.c
	/tmp/pccp2 -c examples/demo.p > /tmp/pcc_b.c
	cmp /tmp/pcc_a.c /tmp/pcc_b.c && echo "自举闭环 OK"
