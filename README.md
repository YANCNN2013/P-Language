# P 语言编译器（pcc）

P 语言编译器以 C11 实现，由 `pcc.c`（约 7000 行）与 `pcc.h`（对外声明两个入口）构成。
编译时两个文件须置于同一目录，`pcc.c` 通过 `#include "pcc.h"` 引用后者。

**标准库全部为 P 源码**。`import stdio as io;` 即把 `stdlib/stdio.p` 作为模块编译进程序，
`io.print`、`sl.sort` 乃至 `sys.put` 均为 P 函数。编译器中不含任何库函数的 C 实现，
仅提供一个底层原语 `RunC(模板, : 输出 : 输入 : 破坏项)`：该原语把一段 C 代码嵌入当前函数体，
标准库建立在其之上。

P 同时支持 `class`：字段采用 C 风格的类型前置声明，方法以 `def` 定义，`self` 隐式存在，
构造函数即名字与类名相同的那一个 `def`。类可定义在库文件中，主程序 `import` 之后可直接使用裸类名。

```
  main.p ─┐
          ├─ 词法 ─▶ 语法 ─▶ 类型/重载检查 ─▶ C 源码 ─▶ run_c() ─▶ cc ─▶ 进程
 stdlib/  │  ← 15 个 .p，均为可读可改的源码                     │
   sys.p  ┤  仅该模块直接接触 C（内部使用 RunC）   退出码 = main 返回值 ◀┘
 stdio.p  │
   ...    ┘
```

## 构建与使用

```sh
make                              # 生成 ./pcc
./pcc -o hello examples/hello.p   # 仅产出可执行文件 hello，不运行
./pcc examples/demo.p             # 编译并运行；$? 即 P 程序 main 的返回值
./pcc -c examples/demo.p          # 将生成的 C 代码输出到标准输出
./pcc -c -o demo.c examples/demo.p # 写入文件
./pcc --no-gc examples/gc.p        # 产物不带 GC，内存由程序自行 free
./pcc --dump-tokens examples/demo.p # 仅做词法，输出 行号<TAB>种类<TAB>文本（用于自举对拍）
./pcc --dump-ast examples/demo.p    # 进一步输出语法树，格式固定
./pcc --dump-syms examples/demo.p   # 进一步输出模块、函数、类、字段、参数的全表
make pccp                         # 以 pcc 编译 selfhost/pcc.p，得到自举版 pccp
make test                         # 回归测试（含自举词法对拍）
```

三种调用方式均基于同一条流水线：

| 命令 | 行为 |
|---|---|
| `pcc -o out prog.p` | 生成 C → 调用 cc 产出 `out` → **不运行**，产物保留 |
| `pcc prog.p` | 生成 C → 写入临时目录 → 调用 cc → 立即运行 → 清除临时文件；退出码为 main 返回值 |
| `pcc -c prog.p` | 仅生成 C，不调用 cc |

**该实现是编译器而非解释器**：P 代码不存在被逐行解释执行的路径，中间产物是一份完整的 C 源文件，
最终产物为 cc 生成的原生可执行文件。默认行为中“编译后顺带运行”仅为省略手动执行一步。

Linux 与 macOS 使用上述方式。**Windows**（MinGW-w64 的 gcc）可直接执行：

```powershell
gcc -std=c11 -O2 -o pcc.exe pcc.c -lm
.\pcc.exe examples\demo.p
```

`pcc.c` 与 `pcc.h` 必须位于同一目录；仅复制 `pcc.c` 将报
`fatal error: pcc.h: No such file or directory`。Windows 分支由 `#ifdef _WIN32` 控制，
不包含 `sys/wait.h`、`unistd.h` 等 POSIX 头文件。

运行不依赖 MSYS2 的 POSIX 层：子进程通过 `_spawnvp` 直接创建，不经过 shell，
因此 `PCC_CC="C:\Program Files\...\gcc.exe"` 这类含空格的路径不会因引号解析而出错。
临时文件置于 `%TEMP%`；`P_PATH` 在 Windows 上以分号分隔，在 Linux 上以冒号分隔。

回归测试在 Windows 上同样可跑（用 MSYS2 的 `sh`）：`sh tests/run.sh`。Windows 的 C 运行时
会把换行写成 `\r\n`，脚本在比对前统一去掉 `\r`，因此与 Linux 的期望文件共用一份；
需要 X11 的那项会自动跳过，其余结果与 Linux 一致。

### Windows 平台的中文输出

生成的 C 代码在 `main` 开头执行以下设置（仅影响当前进程，退出时恢复）：

```c
#ifdef _WIN32
    SetConsoleOutputCP(65001);   /* CP_UTF8 */
    SetConsoleCP(65001);
#endif
```

Windows 控制台默认代码页为 936（GBK），而 P 源码中的字符串为 UTF-8 字节。
若不切换代码页，控制台会按 GBK 解释这些字节，导致“你好”显示为乱码。
因此该设置必须由程序自身完成：`chcp 65001` 仅作用于当前 PowerShell 会话，
对子进程以及从资源管理器启动的可执行文件均无效。

编译选项 `-finput-charset=utf-8 -fexec-charset=utf-8` 只保证 gcc 将源码中的中文以 UTF-8
写入可执行文件，**不会**使控制台按 UTF-8 解释字节，二者性质不同。

另有两类非编码问题：控制台字体缺少中文字形时显示为方块（可改用 Cascadia 或微软雅黑）；
旧版 conhost 对代码页 65001 的实现存在缺陷（可改用 Windows Terminal）。

`-o` 在 Windows 上遵循 gcc 惯例自动补 `.exe`：`pcc -o hello x.p` 产出 `hello.exe`。

路径分隔符 `\` 与 `/` 均可识别，因此 `E:\Projects\pcc\tests\cases\22_class_lib.p`
中的 `import geo_lib` 可定位同目录下的 `geo_lib.p`；中文目录名同样可用。

模块搜索顺序（`import foo` 查找 `foo.p`）：

1. 源文件所在目录
2. 该目录下的 `stdlib/`
3. `$P_PATH`（分隔符分隔的目录列表）
4. 当前工作目录下的 `stdlib/`
5. `pcc` 可执行文件旁边的 `stdlib/`
6. `/usr/local/lib/p/`



## 作为库使用

```c
#include "pcc.h"

char *c = p_compile(src, "prog.p");  /* P 源码 -> C 源码（malloc，调用方 free） */
int rc  = run_c(c);                  /* C 源码 -> 编译 -> 运行 -> main 返回值 */
```

## 标准库：二十个 P 源文件

### stdlib/stdio.p

```p
import sys;

def void print(int v, str end = "\n", bool flush = false){
    sys.put_int(v);
    sys.put(end);
    if(flush){
        sys.flush();
    }
    return NULL;
}

def void print(list v, str end = "\n", bool flush = false){
    sys.put("[");
    int i = 0;
    while(i < sys.len(v)){
        if(i > 0){ sys.put(", "); }
        print(v[i], end="");        # 元素走 print(double)
        i = i + 1;
    }
    sys.put("]");
    sys.put(end);
    if(flush){ sys.flush(); }
    return NULL;
}

def str input(str prompt = ""){
    sys.put(prompt);
    sys.flush();
    return sys.getline();
}
```

`print` 通过**重载**区分类型：`print(1)` 调用 int 版本，`print("a")` 调用 str 版本，
`print([1,2])` 调用 list 版本（完整的 7 个重载见源文件）。

### stdlib/stdlist.p

```p
import sys;

def int len(list lst){
    return sys.len(lst);
}

def list append(list lst, double elem, int64 idx = -1){
    int n = sys.len(lst);
    if(idx < 0 or idx > n){ idx = n; }
    lst[n] = 0;                 # 下标 == len 就是追加
    int i = n;
    while(i > idx){
        lst[i] = lst[i - 1];
        i = i - 1;
    }
    lst[idx] = elem;
    return lst;
}
# remove：找到第一个等于 elem 的元素，左移覆盖后 sys.cut 截断
# sort  ：交给运行时的 p_lsort（数字比数值、字符串比字典序）
```

`append` 与 `remove` 为每种元素类型各提供一份重载，因此字符串列表、布尔列表、对象列表均可直接插入：

```p
def list append(str list lst, str elem, int64 idx = -1)      # 字符串
def list append(bool list lst, bool elem, int64 idx = -1)    # 布尔
def list append(object list lst, object elem, int64 idx = -1)# 任何类实例（Point list 也能匹配上）
def bool remove(str list lst, str elem, int64 start = 0)     # 字符串删除
```

数字列表共用首个 `(list, double)` 版本：数字元素在运行时具有同一种标签，无需按类型区分。

### 库一览

| 模块 | 内容 | 实现方式 |
|---|---|---|
| `sys` | `put` `put_int` `put_uint` `put_float` `put_ldouble` `put_bool` `flush` `getline` `len` `cut` | 10 个函数，全部基于 `RunC` |
| `stdio` | `print`（7 个重载：str / int64 / double / uint64 / long double / bool / list）、`input` | 纯 P |
| `stdlist` | `len` `append` `remove` `sort` `reverse` `contains` `index_of` `sum` `avg` `max` `min` `slice` | 纯 P |
| `stddict` | `len` `has` `has_int` `get` `get_int` `remove` `remove_int` `keys` `values` `clear` | 以 `RunC` 封装运行时 |
| `stdstr` | `len` `ord` `chr` `sub` `upper` `lower` `reverse` `trim` `ltrim` `rtrim` `find` `contains` `starts_with` `ends_with` `count` `repeat` `replace` `pad_left` `to_int` `to_float` | 仅 4 个基元函数使用 `RunC`，其余为纯 P |
| `stdmath` | `abs` `max` `min` `clamp` `sign` `gcd` `lcm` `pow_int` `fact` `is_prime` `isqrt` `fib` `floor` `ceil` `round` `pi` `deg2rad` `rad2deg` + `sqrt` `pow` `sin` `cos` `tan` `atan2` `log` `exp` | 整数部分为纯 P，三角与对数函数基于 libm |
| `stdrand` | `new()` `new(seed)` `next32` `next` `next30` `range` `float01` `chance` `shuffle` `pick` | 纯 P 实现的 MT19937，状态由调用方持有的单元素列表保存 |
| `stdtime` | `now` `ticks` `ticks_per_sec` `since` `year` `month` `day` `hour` `minute` `second` `weekday` `date` `clock_str` `datetime` `weekday_name` | 4 个底层函数使用 `RunC`，格式化部分为纯 P |
| `stdtest` | `eq_int` `eq_str` `eq_float` `eq_bool` `ok` `summary` | 纯 P |
| `stdbit` | `mask32` `pow2` `band` `bor` `bxor` `shl` `shr` `bnot32` `bit` `popcount` | 纯 P——P 无位运算符，按 `% 2` 与 `// 2` 逐位计算 |
| `stdhash` | `fnv1a` `djb2` `crc32` `mix32` `combine` `hash` `bucket` | 建立在 `stdbit` 之上的纯 P 实现 |
| `stdbase` | `to_base` `to_base_u` `to_bin` `to_oct` `to_hex` `to_hex_u` `to_dec` + `from_base` `from_bin` `from_oct` `from_hex` `from_dec` | 纯 P，支持 2..36 进制 |
| `mem` | `gc_collect` `gc_set_threshold` `is_gc_enabled` `gc_live_bytes` `gc_peak_bytes` `gc_runs` `free_str` `free_list` `free_obj` | 9 个函数，全部通过 `RunC` 调用运行时 |
| `stdfile` | `read_file` `write_file` `append_file` `read_bytes` `write_bytes` `exists` `size` `remove` `make_dir` `copy_file` | 一次性函数，出错即终止；9 个函数使用 `RunC`，`copy_file` 为纯 P |
| `net` | `net_start` `net_error` `listen` `accept` `connect` `recv` `send` `set_timeout` `close` `peer` `poll` `poll_at` `poll_ready` `sleep` | POSIX / WinSock 双后端，每个动作一条 `RunC`，其余无 |
| `tls` | `open` `error` `read` `write` `close` `version` `peer_subject` `set_verify` `ca_file` `ca_loaded` `ctx_new` `ctx_free` `accept` `server_error` | OpenSSL 客户端 + 服务端；每个动作一条 `RunC`，握手与证书校验在 C 里一次做完 |
| `httpc` | `get` `post` `head` `request` `follow` `hdr` `strip_credentials` `header` `status_text` `save` `parse_url` `resolve` `origin` `url_encode` `url_decode` `query` | 纯 P，跑在 `net` + `tls` 上 |
| `http` | `request` `listen` `accept` `parse_buf` `complete` `q_recv` `q_send` `response_head` `header` `param` `form` `is_get` `is_post` `respond` `send_html` `send_text` `send_json` `redirect` `not_found` `server_error` `serve_file` `mime_of` `url_decode` `query_get` `html_escape` `json_escape` `http_date` `now` `status_text` | 除 3 个 `RunC`（取日期、`FILE*` 探文件）外全为纯 P |
| `https` | `open` `wait` `finish` `version` `close` `error` | 纯 P：解析交给 `http`，加密交给 `tls`，只在两边之间搬字节 |
| `gui` | `open` `close` `alive` `begin` `end` `rect` `rrect` `frame` `line` `circle` `text` `text_w` `pump` `root` `col` `row` `panel` `scroll` `label` `title` `button` `entry` `check` `spacer` `canvas` `layout` `render` `tick` `clicked` `changed` `value_of` `checked_of` `theme_dark` `theme_light` `path` `fill_path` `fill_path_grad` `stroke_path` `pth_rect` `pth_rrect` `pth_circle` `pth_arc` `pth_star` `pth_poly` `pth_rotate` | Win32 / X11 双后端；建窗与水平段填充走 `RunC`，控件树、布局、主题、事件分发、矢量路径与光栅化全为纯 P |

`examples/libs.p` 依次调用了以上各模块的接口。各库细节如下。

### stdlib/stdstr.p —— 字符串

C 的字符串为裸指针，取长度、取单字符、取子串三项操作无法避开指针运算，因此仅 `len`、`ord`、`chr`、`sub`
四个基元函数使用 `RunC`。其上的 `upper`、`lower`、`trim`、`find`、`replace`、`to_int`、`to_float`
均为 P 循环实现，通过 `ord` 取码、`chr` 造字符、`+` 拼接字符串。

```p
def str reverse(str s){
    str out = "";
    int i = len(s) - 1;
    while(i >= 0){
        out = out + chr(ord(s, i));
        i = i - 1;
    }
    return out;
}
```

### stdlib/stdmath.p —— 数学

整数部分全部自行实现：`gcd` 采用欧几里得算法，`isqrt` 采用牛顿迭代（`y = (x + n / x) / 2`），
`is_prime` 仅试除到 `i * i <= n`，`fib` 为迭代实现，故 `fib(30)` 可立即返回。
浮点的 `sqrt`、`sin`、`log` 等无法手算，八个函数各以一行 `RunC` 调用 libm。

### stdlib/stdtime.p —— 时间

```p
import stdtime as tm;

int t = tm.now();                 # Unix 时间戳（秒）
tm.datetime(t);                   # 2026-12-06 15:04:05
tm.weekday_name(t);               # 周六
tm.since(t0);                     # 从 t0 到现在多少毫秒（CPU 时钟）
```

仅 10 个函数各含一行 `RunC`：`now`、`ticks`、`ticks_per_sec`，以及用于拆分本地时间的
`year`、`month`、`day`、`hour`、`minute`、`second`、`weekday`（均调用 `localtime_r`）。
`date`、`clock_str`、`datetime`、`since` 均由 P 代码拼接而成（`pad2` 负责补零）。

### stdlib/stdrand.p —— 随机数（MT19937）

P 的模块不允许顶层全局变量（允许的是类的 `static` 字段），因此随机状态实现为调用方持有的单元素列表：

```p
list rng = rd.new();        # 不传种子：拿时间做种子，每次跑都不一样
list fixed = rd.new(2026);  # 固定种子：可复现
rd.range(rng, 1, 6)         # 掷骰子
rd.shuffle(rng, deck)       # 原地洗牌
```

**算法为 Mersenne Twister（MT19937）**，非 LCG。周期为 2^19937−1，分布性质优于 LCG。
状态由 624 个 32 位字与一个下标构成，整体保存在该单元素列表中。核心三步：

```p
y = (x & 0x80000000) | (x1 & 0x7fffffff)     # 高位 | 低位
x = x2 ^ (y >> 1) ^ (0x9908b0df if y & 1)    # twist
y ^= y >> 11; y ^= (y << 7) & 0x9d2c5680     # temper
y ^= (y << 15) & 0xefc60000; y ^= y >> 18
```

P 不支持 `& | ^ << >>`，上述运算均通过 `stdbit.p`（以 `% 2` 与 `// 2` 逐位实现）。

**测试用例**：种子 5489 的前 5 个输出须等于官方 mt19937ar 的参考值
`3499211612 581869302 3890346734 3586334585 545404204`，该约束固定于 `tests/cases/12_rand.p`。

**种子**：`seed_from_time()` 取时间戳的**末 5 位**（`now() % 100000`，约 27 小时一轮），
再混入 CPU 时钟低位与每次调用递增的计数器（`RunC` 中的 `static` 变量），
最后乘以黄金比例常数 2654435761 分散。若直接以整秒作种子，高位数值数小时才变化一次，
同时开启两条随机流会得到相同序列。

### stdlib/stdbit.p —— 位运算

P 有意不提供 `& | ^ << >> ~`（因而无需处理优先级与符号扩展）。需要位操作时使用该库：

```p
import stdbit as b;
b.band(12, 10)     # 8
b.bxor(12, 10)     # 6
b.shl(1, 20)       # 1048576
b.popcount(255)    # 8
```

全部为纯 P，方法直接：将数拆为二进制位（`% 2` 取末位、`// 2` 右移）逐位计算，再累乘还原。
一次 32 位 `band` 需要 32 轮循环，因此不宜用于热循环；MT 每 624 个数才 twist 一次，可以承受。

### stdlib/stdhash.p —— 哈希

```p
import stdhash as hs;
hs.fnv1a("hello")    # 1335831723
hs.djb2("hello")     # 261238937
hs.crc32("hello")    # 907060870
hs.bucket("key", 8)  # 0..7
```

| 函数 | 说明 |
|---|---|
| `fnv1a(str)` | FNV-1a 32 位，`h = (h ^ c) * 16777619` |
| `djb2(str)` | `h = h * 33 + c`，初值 5381 |
| `crc32(str)` | IEEE 802.3，多项式 `0xEDB88320`，逐位计算，不查表 |
| `mix32(int)` | 整数混合器，打散低位 |
| `combine(h, v)` | 将整数混入已有哈希值，供哈希表使用 |
| `hash(str)` | 默认哈希：FNV-1a 并与长度混合 |
| `bucket(s, m)` | `hash(s) % m`，取桶下标 |

三种经典哈希的输出与 C/Python 的参考实现一致（`crc32("hello")` 即 `0x3610A686`）。

### stdlib/stdbase.p —— 进制转换

```p
import stdbase as nb;
nb.to_hex(255)          # "ff"
nb.to_hex_u(255)        # "FF"
nb.to_bin(5)            # "101"
nb.to_base(255, 36)     # "73"
nb.from_base("ff", 16)  # 255
nb.from_hex("0xFF")     # 255，认 0x 前缀
```

支持 2 至 36 进制，保留负号（`to_base(-255, 16)` 返回 `"-ff"`）。`to_base(v, 1)` 与
`to_base(v, 37)` 返回空串：越界进制不做猜测。

### stdlib/stdtest.p —— 断言

```p
import stdtest as t;

int p = 0;
p = p + t.eq_int("fib(10)", 55, fib(10));
p = p + t.eq_str("upper", "AB", upper("ab"));
t.summary(p, 2);
```

每个断言返回 1 或 0，计分方式由调用方决定；`summary(通过数, 总数)` 打印结论。

### stdlib/sys.p —— 唯一直接接触 C 的模块

`sys.p` 同为 P 文件，区别在于内部使用 `RunC`。其全部内容为十个小函数：

```p
def void put(str s){
    RunC("fputs(%[s] ? %[s] : \"\", stdout);", : : "r" s);
}

def void put_int(int64 v){
    RunC("printf(\"%lld\", %[v]);", : : "r" v);
}

def int64 len(list lst){
    RunC("return p_sys_len(%[lst]);", : : "r" lst);
}

def void cut(list lst, int64 n){
    RunC("p_sys_cut(%[lst], %[n]);", : : "r" lst, "r" n);
}
```

| 函数 | 说明 |
|---|---|
| `sys.put(str)` | 输出字符串 |
| `sys.put_int(int64)` / `sys.put_uint(uint64)` / `sys.put_float(double)` / `sys.put_ldouble(long double)` / `sys.put_bool(bool)` | 输出单个值 |
| `sys.flush()` | 刷新 stdout |
| `sys.getline()` | 读取一行，EOF 返回 `NULL` |
| `sys.len(list)` | 列表长度 |
| `sys.cut(list, int64)` | 截断到指定长度 |

其下为 C 运行时中的 `p_sys_*`（`fputs` / `printf` / `getchar` / 修改 `len` 字段）。
**该层之上不含任何 C 代码。**

### RunC：编译器唯一识别的原语

写法沿用 GCC 内联汇编：一段 C 模板，加上以冒号分段的约束表。

```p
RunC( 模板 , : 输出 , : 输入 , : 破坏项 ) [volatile] ;
```

```p
def int64 isqrt(int64 n){
    RunC("return (long long)sqrt((double)%[n]);", : : "r" n);
}

def int64 clamp(int64 v, int64 lo, int64 hi){
    RunC("if (%[v] < %[lo]) return %[lo]; if (%[v] > %[hi]) return %[hi]; return %[v];",
         : : "r" v, "r" lo, "r" hi);
}
```

| 位置 | 含义 |
|---|---|
| 模板（第一个参数） | C 代码，**必须为字符串字面量**（编译期需取得原文） |
| `%[名字]` | 引用该操作数在本块内的 C 副本，名字即操作数的符号名 |
| 第一段 | 输出：`"=r" x` 只写、`"+r" x` 读写；块尾将副本写回 `x` |
| 第二段 | 输入：`"r" x` / `"m" x`，仅提供只读副本，不能修改外部的 `x` |
| 第三段 | 破坏项：`"memory"`、`"cc"` 等 |
| 结尾 `volatile` | 前后各插入一条 `__asm__ __volatile__("" ::: "memory")`，禁止优化删除与跨块重排 |

约束串中的 `r` / `m` / `g` 沿用 GCC 的字母约定：`r` 走寄存器、`m` 走内存、`g` 由编译器选择。
由于嵌入的是 C 代码而非汇编，字母本身不改变生成代码，仅作为边界声明与自检依据。

操作数支持两种写法，第二种为 GCC 原生的符号名写法：

```p
RunC("%[out] = %[a] + %[b];", : "=r" out : "r" a, "r" b : "memory");
RunC("%[out] = %[a] + %[b];", : [out] "=r" (out) : [a] "r" (a), [b] "r" (b) : "memory");
```

生成的 C 结构如下（每个操作数先复制为 `p_rc_<名字>` 副本，块尾再写回）：

```c
{
    long long p_rc_out = (long long)0;
    long long p_rc_a = (long long)(a);
    long long p_rc_b = (long long)(b);
    __asm__ __volatile__("" ::: "memory");   /* 只有写了 volatile 才有 */
    p_rc_out = p_rc_a + p_rc_b;
    __asm__ __volatile__("" ::: "memory");
    out = p_rc_out;
}
```

`RunC` 是**语句**而非函数调用：代码被原样嵌入当前 C 函数的一个 `{ }` 块中，因此可直接 `return`，
返回的即外层 P 函数的返回值。

书写错误在编译期报出，不做猜测：

| 错误写法 | 报错 |
|---|---|
| `%[b]` 但未绑定 `b` | `RunC 的模板里引用了 %b，但约束表里没绑这个名字` |
| 输出段写 `"r" x` | `RunC 第一段是输出，约束串要用 "=..." 或 "+..." 开头` |
| 输入段写 `"=r" x` | `RunC 第二段是输入，"=r" 这种写回约束只能放第一段` |
| 输出绑定表达式 `"=r" a+1` | `RunC 的输出 x 必须绑一个变量（要能赋值），表达式不行` |
| 同一符号名绑定两次 | `RunC 里符号名 'x' 出现了两次` |
| 模板中 `%[` 未闭合 | `RunC 的模板里 '%[' 没找到配对的 ']'` |

### stdlib/stdfile.p —— 文件

一次性函数，不提供 `FILE*` 句柄：整行读取、整行写入。

```p
import stdfile as fs;

fs.write_file("a.txt", "你好\n");        # 覆盖写
fs.append_file("a.txt", "再来一行\n");   # 追加
str s = fs.read_file("a.txt");           # 整个读成字符串
```

| 函数 | 说明 |
|---|---|
| `fs.read_file(str) → str` | 整个文件读成字符串（按二进制读取，CRLF 原样保留） |
| `fs.write_file(str, str)` | 覆盖写，文件不存在则创建 |
| `fs.append_file(str, str)` | 追加写，文件不存在则创建 |
| `fs.read_bytes(str) → list` | 按字节读取，每个元素取值 0~255 |
| `fs.write_bytes(str, list)` | 将 list 中每个数按字节写入（仅取低 8 位） |
| `fs.exists(str) → bool` | 能否以 `fopen` 打开（Linux 上目录也可打开，故返回 true；Windows 上返回 false） |
| `fs.size(str) → int64` | 字节数 |
| `fs.remove(str) → bool` | 删除文件，不存在也返回 true |
| `fs.make_dir(str) → bool` | 创建目录，已存在亦视为成功 |
| `fs.copy_file(str, str)` | 纯 P 组合：`write_bytes(to, read_bytes(from))` |

**出错即终止**：读取或写入失败时向 stderr 输出一行信息，随后 `exit(1)`，调用方无需判断返回值。

```
P: 读不了文件 '/tmp/nope.txt'
```

生成程序的退出码为 1，与 P 程序 `main` 返回值的约定一致。

二进制读写方面，`list` 可精确容纳字节（0~255 在 double 中可精确表示，无精度损失）：

```p
fs.write_bytes("x.bin", [0, 1, 65, 255]);
list back = fs.read_bytes("x.bin");      # [0, 1, 65, 255]
```

空文件读出为空串，按 P 的真值规则即为假，无需额外判断 `NULL`：

```p
if (fs.read_file("empty.txt")) { io.print("有内容"); } else { io.print("空文件算假"); }
```

十个函数中有九个接触 C（`read_file`、`write_file`、`append_file`、`read_bytes`、`write_bytes`、
`exists`、`size`、`remove`、`make_dir`），各含一段 `RunC`；仅 `copy_file` 为纯 P 的一行实现。

### stdlib/gui.p —— 图形界面

`gui` 把 P 从纯命令行推进到开窗口。它与其他库同形：一个 `stdlib/gui.p`，可读可改，
**窗口里的一切（控件树、布局、主题、事件分发）都在这份 P 源码里**，不在编译器里。
C 只出现在两处：每个系统调用一条 `RunC`，以及编译器里十余行条件头文件与链接开关。

```p
import stdio as io;
import gui as g;

G ui = g.open(420, 220, "P GUI 你好");
int64 root = g.root(ui);
g.title(ui, root, "你好，P");
g.label(ui, root, "这是用 P 写的窗口。");
g.button(ui, root, "close", "关闭");

while (g.alive(ui) == true) {
    g.tick(ui);
    if (g.clicked(ui, "close") == true) { g.close(ui); }
    if (g.alive(ui) == true) {
        g.begin(ui); g.render(ui); g.end(ui);
    }
    g.sleep(12);
}
```

#### 双后端与画布

| 项目 | Win32 | X11 |
|---|---|---|
| 建窗 | `CreateWindowExA` + 自有窗口类 | `XOpenDisplay` + `XCreateSimpleWindow` |
| 画布 | `CreateDIBSection`（32bpp） | `XCreateImage` + `XCreatePixmap` + `XftDraw` |
| 送屏 | `BitBlt` | `XPutImage`（形状）+ `XftDrawStringUtf8`（文字）+ `XCopyArea` |
| 收消息 | `PeekMessageA`（**不用** `DispatchMessage`，也就没有 `WndProc`） | `XPending` / `XNextEvent` |
| 链接 | 自动补 `-lgdi32 -luser32` | 自动补 `-lX11 -lXft -lfontconfig` |

像素统一为 `0xAARRGGBB`（内存中 B、G、R、A），两端同排法，一份画布通用。
`import gui` 的程序才会打开 `P_HAS_GUI` 并补链接库；不 import 的程序不受影响，
也不会被迫依赖 X11 的开发包。Linux 上需要装开发包（Debian/Ubuntu）：
`sudo apt install libx11-dev libxft-dev`；Windows 用 MinGW，gdi32/user32 随系统自带。

P 没有函数指针与闭包，写不成 `WndProc` 回调，因此事件由 `pump` 拉取、压进队列，
再由 `tick` 逐条交给控件树 —— 这也是“保留模式”的由来。

#### 控件树

`open` 返回 `G`，`root` 给一个铺满窗口的根容器，之后用构造函数挂控件：

| 函数 | 控件 | 说明 |
|---|---|---|
| `col` / `row` | 纵向 / 横向容器 | 按 `pad` `gap` 排布，`grow` 分剩余空间 |
| `panel` | 面板 | 有底色与描边，内边距 14 |
| `scroll` | 滚动区 | 内容超出高度时可用滚轮滚动，超出部分被裁掉 |
| `label` / `named_label` | 文本 | `named_label` 带名字，之后可 `set_text` 改字 |
| `title` | 标题 | 用 `fs_title` 字号 |
| `button` | 按钮 | 悬停/按下有配色变化，`clicked` 判定 |
| `entry` | 输入框 | 点进去得焦点，可打字、退格、回车提交 |
| `check` | 复选框 | `checked_of` 读，`set_checked` 写 |
| `spacer` | 占位 | 固定高度，用来把后面的控件顶下去 |
| `canvas` | 画布 | 只占位不绘制，交给用户自绘（见“自绘控件”） |

控件属性用一组 `set_*` 修改：`set_size`（固定宽高）、`set_grow`（弹性系数）、
`set_align`（0 起 / 1 居中 / 2 末尾 / 3 填满，默认 3；给了固定尺寸的那一维不拉伸）、
`set_pad`、`set_gap`，
另有 `hide` `show` `enable` `disable`，以及按名字查节点的 `find`。

#### 布局

布局是两遍的盒子模型：`measure` 自下而上算自然尺寸（文本用字体度量），
`arrange` 自上而下分配位置，剩余空间按 `grow` 比例分给弹性子控件。
`layout` 每帧都会被 `render` 调一次，因此**改窗口尺寸无需重建控件树**，
拖边框即重排。

#### 事件与状态

`tick(ui)` 取消息并分发，一帧内可查询：

| 接口 | 含义 |
|---|---|
| `clicked(ui, 名字)` | 本帧这个按钮被按下并在同一控件上抬起 |
| `changed(ui, 名字)` | 本帧这个输入框/复选框的内容变了 |
| `submitted(ui, 名字)` | 本帧这个输入框收到回车 |
| `value_of` / `checked_of` | 读文本 / 读勾选 |
| `set_value` / `set_text` / `set_checked` | 写 |

按下后拖到别处再抬起**不算**点击（`clicked` 为假），与桌面习惯一致。
`wheel` 事件沿父链找到最近的 `scroll` 容器并滚动。

#### 主题

`theme_dark(ui)` / `theme_light(ui)` 改一组字段：`c_bg` `c_surface` `c_surface2`
`c_border` `c_text` `c_dim` `c_accent` `c_on_accent`，另有字号 `fs` `fs_title`
与圆角 `radius`。运行中随时可切，下一帧即生效。

#### 矢量绘制：任意造型

控件树决定“摆在哪”，矢量层决定“长什么样”。路径、变换、填充、描边、渐变全部是
`stdlib/gui.p` 里的 P 代码，光栅化落到两条水平原语（`span_solid` / `span_grad_a`）
与既有的 `rect` 上——也就是说，**任意轮廓都不用改 C**。

```p
Pth p = g.path();
g.move_to(p, 40, 40);
g.cubic_to(p, 40, 20, 90, 0, 120, 40);
g.line_to(p, 40, 40);
g.close_path(p);
g.fill_path_grad(ui, p, 40, 0, 40, 90, g.rgb(250, 190, 60), g.rgb(232, 78, 96));
g.stroke_path(ui, p, 2.0, g.rgb(255, 255, 255));
```

路径是一串命令：`0` move、`1` line、`2` quad（2 个点）、`3` cubic（3 个点）、`4` close。
一条路径里可以有多条子路径，扁平化时用哨兵值（1e9）分段，填充与描边都不会跨段连线。

| 分类 | 接口 |
|---|---|
| 建路径 | `path` `move_to` `line_to` `quad_to` `cubic_to` `close_path` |
| 现成形状 | `pth_rect` `pth_rrect`（圆角）`pth_circle` `pth_arc`（扇形）`pth_arc_open`（只走弧）`pth_star` `pth_poly` |
| 变换 | `pth_shift` `pth_scale` `pth_rotate`（直接改写控制点，不需要矩阵栈） |
| 填充 | `fill_path` `fill_path_aa` `fill_path_grad` |
| 描边 | `stroke_path`（每段折线扩成四边形再填） |
| 辅助 | `pth_flat`（拆成折线）、`cosd` / `sind`（角度制）、`grad_at` / `grad_t`（颜色与投影） |

曲线按 12 段（二次）/ 20 段（三次）拆成折线，再逐扫描线求交点、按奇偶规则填充。
填充与描边都**遵守 `clip()` 设的矩形裁剪**，所以放进 `scroll` 里也能正确裁掉。

#### 自绘控件：canvas + 自己画

Qt 的自定义控件靠“继承 `QWidget` 并重写 `paintEvent`”，而 P 没有虚函数表
（见 [继承（单继承）](#继承单继承)），方法按静态类型查找，这条路走不了。
P 的做法更直接：`canvas` 只占一块矩形、不绘制任何东西，用户在自己的帧循环里
把这块矩形取出来，用矢量层任意画。

```p
int64 dial = g.canvas(ui, body, "dial");     # 只占位
g.set_size(ui, dial, 260, 260);

while (g.alive(ui) == true) {
    g.tick(ui);
    g.begin(ui);
    g.render(ui);                            # 先把控件树画完

    int64 cx = g.x_of(ui, "dial") + g.w_of(ui, "dial") // 2;
    int64 cy = g.y_of(ui, "dial") + g.h_of(ui, "dial") // 2;
    g.stroke_path(ui, g.pth_arc_open(cx, cy, 90, -220, 20), 16, ui.c_accent);

    g.end(ui);
    g.pump(ui);
}
```

绘制顺序就是“后画的盖住先画的”：自绘放在 `render` 之后，天然压在控件之上；
想垫在控件之下，把它挪到 `render` 之前即可。

几何用 `node_x` / `node_y` / `node_w` / `node_h`（按下标）或 `x_of` / `y_of` / `w_of` /
`h_of`（按名字）取；自绘区域内的命中测试用 `hit_rect(ui, 名字, x, y)`。

#### 抗锯齿与代价

填充按一行 4 条子扫描线取样：每条子扫描线求交点、排序成区间，再把 4 条的区间合成
覆盖率（0、0.25……1），最后用 `span_solid` / `span_grad_a` 按覆盖率与底图混合。
边缘因此是平滑的，代价约为硬填充的 4 倍——一次实测：640×470 窗口里画一个 400 像素
直径的圆、一颗渐变五角星并给星描边，含 X11 送屏约 9 ms 一帧；换成普通控件界面，
每帧都在 1 ms 量级。

#### 首版的边界

- 文字走延迟绘制：一帧内先把形状贴上去，再逐条叠字，因此文字总在形状之上。
- X11 侧只取 `XLookupString` 的单字节结果，**中文能显示、不能输入**；Win32 侧
  `WM_CHAR` 给的是 UTF-16，要输入中文还需转码点。
- 没有滚动条滑块、没有多行文本编辑、没有列表控件；`scroll` 只有滚轮。
- 矢量层没有描边的端点/连接样式（圆头用 `fill_path` 补一个圆即可）、没有虚线、
  没有路径裁剪、没有非零环绕规则；多条子路径各自独立填充，不互相挖洞。
- 字号到基线的换算用固定比例（基线 = y + 字号，行高 ≈ 字号 × 1.4），保证两端一致，
  代价是与系统字体的真实度量有轻微偏差。

`examples/gui_hello.p` 是最小窗口，`examples/gui_form.p` 是表单（输入、勾选、
提交校验、主题切换、拉伸重排），`examples/gui_shapes.p` 是矢量造型陈列（星、心、
仪表弧、旋转方块、多边形、渐变胶囊），`examples/gui_gauge.p` 是自绘仪表盘
（`canvas` + 自绘 + 按钮改读数）。`tests/gui/layout.p` 是布局算术、命中测试与事件分发
的回归，`tests/gui/vector.p` 是路径扁平化、子路径断点、变换与渐变投影的回归。

### stdlib/net.p —— TCP 套接字

`net` 只搬字节：监听、接受、连接、收、发、关、设超时、看对端地址。
每个动作一条 `RunC`，POSIX 与 WinSock 在同一个函数里用 `#ifdef _WIN32` 分叉，
P 侧看不到差别。句柄是 `int64`，**0 表示失败**；收超时或对端关闭时 `recv` 返回空串。

```p
import net as n;

int64 srv = n.listen(8090);
while (true) {
    int64 c = n.accept(srv, 500);        # 最多等 500ms，超时给 0
    if (c == 0) { continue; }
    n.send(c, "hello\n");
    n.close(c);
}
```

要让一个线程同时伺候很多连接，用 `poll` 一次问一批句柄谁可读（内部就是 `select`）：

```p
import net as n;

int64 srv = n.listen(8090);
int64 c = n.accept(srv, 500);            # 先有一条连接

int64 list watch = [];
watch[0] = srv;                          # 监听口也要盯
watch[1] = c;                            # 已经接上的连接
int64 k = n.poll(watch, 200);            # 最多等 200ms，返回可读的个数
int64 i = 0;
while (i < k) {
    int64 fd = n.poll_at(i);             # 第 i 个可读句柄
    i = i + 1;
}
```

| 接口 | 作用 |
|---|---|
| `poll(fds, wait_ms)` | 等一批句柄可读，返回可读个数（结果暂存在运行时里） |
| `poll_at(i)` | 上一次 `poll` 里第 `i` 个可读句柄 |
| `poll_ready(fds, wait_ms)` | 上面的顺手版，直接给 `int64 list` |
| `sleep(ms)` | 睡一会儿（`select` 等 0 个句柄，两端通用） |

一次最多看 `FD_SETSIZE` 个句柄（Linux 1024，Windows 在 `net` 运行时里抬到 4096），
多出来的这一轮不管；这也是单线程事件循环的并发上限。

编译器按需开开关：程序里 `import net` / `http` 时，生成的 C 顶部会多一行
`#define P_HAS_NET 1`，运行时据此带上 `<winsock2.h>` 或 `<sys/socket.h>` 一族；
Windows 上链接时自动补 `-lws2_32`，Linux/macOS 不需要额外的库。
`-std=c11` 会让 glibc 进入严格 ISO 模式、把 `addrinfo` 藏起来，所以这一段还补了
`_POSIX_C_SOURCE=200809L` 与 `_DEFAULT_SOURCE`。

### stdlib/http.p —— HTTP 服务端

`http` 在 `net` 上搭 HTTP/1.1：解析请求行与头部、按 `Content-Length` 补请求体、
拼响应（含 `Date` / `Content-Length` / `Connection: close`）、按扩展名给 MIME。
**一个连接一个请求，响应后关闭**；单线程顺序处理，`accept` 带超时，超时就返回
`ok = false` 让主循环继续转。

```p
import http as h;
import net as n;

int64 srv = h.listen(8099);
while (true) {
    Req r = h.accept(srv, 500);
    if (r.ok == false) { continue; }
    if (r.path == "/api/echo") {
        h.send_json(r.fd, "{\"msg\": \"" + h.json_escape(h.param(r, "msg")) + "\"}");
    } else {
        h.not_found(r.fd);
    }
    n.close(r.fd);
}
```

`Req` 的字段：`fd` `ssl` `ok` `method` `target` `path` `query` `version` `head` `body`。
`ssl` 非 0 表示这条连接走 TLS（HTTP 明文时恒为 0），响应函数最后一个参数把句柄传回去即可
——所有响应接口的 `ssl` 都在末尾且默认 0，所以原来的两参数调用一个字都不用改。

`accept()` 内部是「先收字节、凑够再解析」，那套解析单独抽成了 `parse_buf(buf)` 与
`complete(buf)`：事件循环里先自己攒字节，攒够了再交给它们，不用再碰 socket。
收发字节则统一走 `q_recv` / `q_send`，明文与 TLS 在同一个函数里分叉。

配套函数：

| 用途 | 接口 |
|---|---|
| 头部 / 查询串 / 表单 | `header`（大小写不敏感）`param` `form` |
| 响应 | `respond`（自定义状态码与类型）`send_html` `send_text` `send_json` `redirect` `not_found` `server_error` |
| 静态文件 | `serve_file`（不存在则 404）`mime_of` |
| 工具 | `url_decode` `query_get` `html_escape` `json_escape` `http_date` `now` `status_text` |

`examples/serve.p` 是一个能跑的小站：首页 HTML、`/api/time`、`/api/echo`、
POST 表单 `/hello`、`/static/style.css`、其余 404；端口默认 8099，可用第一个
命令行参数覆盖。

```sh
./pcc -o serve examples/serve.p && ./serve 8099
curl -s "http://127.0.0.1:8099/api/echo?msg=%E4%BD%A0%E5%A5%BD"
# {"msg": "你好", "len": 6}
```

边界（都在 README 里写明，不藏）：

- 只有 HTTP/1.1 的请求-响应，没有分块传输（`Transfer-Encoding`）、没有 Keep-Alive 复用。
- 本模块只管明文 HTTP；要做 HTTPS 用 `stdlib/https.p`（同一个解析器，换一条加密通道）。
- 请求体与响应体都按 UTF-8 文本处理，内嵌的 0 字节会被截断；传二进制要另开一条
  `list` 版的发送原语。
- `accept()` 是「一个连接收到底再走」：慢客户端会占住这一轮（超时 5 秒兜底）。
  要并发就用 `net.poll` 自己写事件循环，`examples/serve_async.p` 是现成的样板：
  收到一半的连接不耽误别人，延迟响应记一个到期时间回头再发，全程一个线程。
- 没有 Cookie 解析、没有 multipart 文件上传、没有路由表（路由就是 `if/elif`）。

### stdlib/tls.p —— TLS（客户端 + 服务端）

`tls` 把一条 TCP 连接升级成 TLS：握手、SNI、证书链与主机名校验、收发、关闭。
底层是 OpenSSL，P 侧只看到句柄（`int64`，0 表示失败）与 `tls.error()`。

```p
import stdio as io;
import tls;

int64 s = tls.open("example.com", 443);
if (s == 0) {
    io.print("握手失败：" + tls.error() + "\n");
} else {
    io.print(tls.version(s) + " " + tls.peer_subject(s) + "\n");   # TLSv1.3 /CN=example.com
    tls.write(s, "GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n");
    io.print(tls.read(s, 4096));
    tls.close(s);        # 底层 socket 由它一并关掉
}
```

| 接口 | 作用 |
|---|---|
| `open(host, port)` | 连上并握手，返回会话句柄（客户端） |
| `read` / `write` / `close` | 收发字节、关会话（幂等），客户端与服务端共用 |
| `version` / `peer_subject` | 协商出的协议版本、对端证书主体 |
| `set_verify(0)` | 关掉证书校验（自签证书调试用，默认开） |
| `ca_file(path)` | 指定 CA 包；不指定就按环境变量与常见路径找 |
| `ca_loaded()` | 1 = 本进程装上了 CA（装不上握手会报 `unable to get local issuer certificate`） |
| `error()` | 最近一次失败原因 |
| `ctx_new(cert, key)` | 造服务端上下文（证书 + 私钥各一个 PEM 文件），0 = 失败 |
| `accept(ctx, fd)` | 在已经 accept 出来的明文 socket 上做服务端握手，返回会话句柄 |
| `ctx_free(ctx)` | 释放服务端上下文 |
| `server_error()` | 服务端最近一次失败原因（证书读不进来、私钥不配对、握手中断） |

服务端那段的样子（`stdlib/https.p` 里做的就是这个）：

```p
import tls;

int64 ctx = tls.ctx_new("cert.pem", "key.pem");   # 一个站点造一次，长期复用
int64 fd = 0;                                     # 一条已经 accept 出来的明文 socket
int64 sess = tls.accept(ctx, fd);                 # 握手成功才拿到会话
if (sess != 0) {
    tls.write(sess, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi");
    tls.close(sess);                              # 底层 socket 一并关掉
}
tls.ctx_free(ctx);
```

**校验默认是开的**，而且是两层：证书链（`SSL_VERIFY_PEER`）加主机名
（`SSL_set1_host`）。只验链不验名字等于没验，所以 `SSL_set1_host` 那行不能省。

CA 的查找顺序：`ca_file()` 指定的路径 → `SSL_CERT_FILE` → `CURL_CA_BUNDLE` →
OpenSSL 默认路径 → 常见位置（`/etc/ssl/certs/ca-certificates.crt`、
`/etc/pki/tls/certs/ca-bundle.crt`、Windows 上 msys2 / Git for Windows 的
`ca-bundle.crt`）。**显式 `ca_file` 读不进来会直接报错，不会悄悄退回系统证书** ——
否则你以为在用自己的 CA，其实在校验别人的。

编译器侧：`import tls` / `httpc` 时生成 `#define P_HAS_TLS 1`，链接时补
`-lssl -lcrypto`（Windows 再加 `-lcrypt32`）。所以要用这两个模块，机器上得有
OpenSSL 开发包：Debian/Ubuntu 是 `apt install libssl-dev`，msys2 是
`pacman -S mingw-w64-x86_64-openssl`。

### stdlib/https.p —— HTTPS 服务端

`https` 把 `http` 的解析与 `tls` 的服务端拼在一起：`open()` 起站点、`wait()` 等一个
完整请求（明文 accept → 握手 → 按 `Content-Length` 收正文）、`finish()` 收尾关连接。
请求对象、路由、响应全都复用 `http.p` 那套 —— 只是每条响应要把它给的 `ssl` 句柄
当作最后一个参数传回去。

```p
import stdio as io;
import http as h;
import https as hs;

Site site = hs.open(8443, "cert.pem", "key.pem");
if (site.fd == 0) { io.print("起不来：" + hs.error() + "\n"); }
while (true) {
    Req r = hs.wait(site, 500);
    if (r.ok == false) { continue; }
    if (r.path == "/") { h.send_html(r.fd, "<h1>你好，HTTPS</h1>", r.ssl); }
    else { h.not_found(r.fd, r.ssl); }
    hs.finish(r);                     # 加密连接必须显式关
}
```

| 接口 | 作用 |
|---|---|
| `open(port, cert, key)` | 起站点，返回 `Site`（`fd` `ctx` `cert`；`fd == 0` 表示失败） |
| `wait(site, wait_ms)` | 等一个完整请求，`ssl` 已填好 |
| `finish(r)` | 关掉这条加密连接（响应发完之后必须调） |
| `version(r)` | 这条连接协商出的协议版本，`"TLSv1.3"` 这样 |
| `close(site)` / `error()` | 关站点 / 最近一次失败原因 |

`examples/serve_tls.p` 是可运行的示例：默认 8443，用 `cert.pem` / `key.pem`，
首页、`/api/time`、`/api/tls`（回显协商版本）、`/static/style.css`。

```sh
openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem -days 30 -nodes -subj "/CN=localhost"
./pcc -o serve_tls examples/serve_tls.p && ./serve_tls 8443 cert.pem key.pem
curl -k https://127.0.0.1:8443/api/tls
# {"version": "TLSv1.3", "served": 1}
```

一处实现细节值得记：`http.p` 的收发口要在同一个函数里同时发明文和 TLS，可它又不能
`import tls`（否则所有明文服务器都得链接 OpenSSL）。所以 `net` 运行时里放了一对
`P_TLS_SEND` / `P_TLS_RECV` 宏：程序 `import tls` 时展开成真实实现，没 import 时展开成
永远返回 -1 的桩。链接依赖只跟着「谁真的用了 TLS」走。

### stdlib/httpc.p —— HTTP / HTTPS 客户端

`httpc` 是客户端那一半：拼请求、读响应、跟跳转、解 chunked。协议判断只看 URL 前缀，
`https://` 自动走 `tls`，`http://` 走明文。

```p
import stdio as io;
import stdstr as ss;
import httpc as hc;

Resp r = hc.get("https://example.com/");
if (r.ok == 1) {
    io.print(ss.from_int(r.status) + " " + r.reason + "，类型 " + hc.header(r, "content-type") + "\n");
    io.print(ss.sub(r.body, 0, 200) + "\n");
} else {
    io.print("失败：" + r.error + "\n");
}

Resp p = hc.post("https://httpbingo.org/post", "{\"a\": 1}", "application/json");
io.print(p.body);
```

`Resp` 的字段：`ok` `status` `reason` `head` `body` `url`（跟随跳转后的最终地址）`error`。

| 接口 | 作用 |
|---|---|
| `get` / `post` / `head` | 常用三件套，自动跟随跳转（最多 5 跳） |
| `request(method, url, body, ctype)` | 只发一跳，不跟随 |
| `follow(method, url, body, ctype, hop)` | 指定最多跟几跳 |
| `header(r, name)` | 取响应头，大小写不敏感 |
| `save(r, path)` | 把响应体写进文件，返回字节数 |
| `parse_url` / `resolve` / `origin` | URL 拆分、相对地址转绝对、还原成 `scheme://host:port` |
| `url_encode` / `url_decode` / `query` | 查询串转义与拼装 |

跟随跳转的规矩按浏览器来：`303` 一律转 `GET` 并丢掉请求体；`301` / `302` 遇到 `POST`
也转 `GET`；`307` / `308` 保留方法与请求体。`Location` 可以是绝对地址、`/path`、
`//host/path` 或相对路径（`../a` 这种没处理，只做同目录拼接）。

体怎么读：`Transfer-Encoding: chunked` 就一块块解；有 `Content-Length` 就读满那么多；
都没有（HTTP/1.0 风格）就一直接到对端关闭。`HEAD` 与 `204` / `304` 直接把体当空。

**`examples/crawler.p`** 是个能跑的爬虫：抓首页、抠标题、抠 `href`、同站链接入队、
一页页往下走，只跟同主机、跳过 `#` / `mailto:` / `javascript:` / `data:`。

```sh
./pcc -o crawler examples/crawler.p
./crawler https://example.com/ 3      # 起点 + 最多抓几页
# [1] 200 https://example.com/
#      标题：Example Domain
#      体积：577 字节，类型 text/html; charset=utf-8
```

**`examples/serve_async.p`** 是并发那一课：监听口和所有连接一起交给 `net.poll`,
一个线程、一个 `while` 循环，慢请求只占着它自己那条连接（`/slow?ms=800` 记一个到期
时间回头再发，不 `sleep` 阻塞循环）。`/stats` 能看到开过多少连接、服务过多少请求、
此刻还挂着几条。

```sh
./pcc -o serve_async examples/serve_async.p && ./serve_async 8100
for i in 1 2 3 4 5 6; do curl -s "http://127.0.0.1:8100/slow?ms=400" & done; wait   # 6 条约 0.5 秒一起回
```

**`examples/rawsock.p`** 演示最底下那一层：只用 `net` 的 connect / send / recv，
自己拼协议。默认查 WHOIS（43 端口），换个参数就能手写 HTTP 请求看原始字节。

```sh
./rawsock                              # whois.iana.org:43 查 example.com
./rawsock http example.com /            # 手写 GET，看服务器原样回的字节
```

边界（同样写清楚）：

- 无 HTTP/2、无 `Expect: 100-continue` 之外的协商（1xx 只做跳过）、无 Keep-Alive 复用
  —— 一次请求一条连接。
- 没有自动 Cookie 罐（不会帮你存、不会自动回填）；登录态用自定义头自己带：
  `hc.get(url, hc.hdr("Cookie", "sid=abc"))`，见下面「自定义请求头」。
- 不发 `Accept-Encoding: gzip`，服务器不会压，也就不需要解压；反过来，服务器硬发压缩体
  会读成乱码（有 `content-encoding` 时 `header()` 能看出来）。
- 不做 `HTTP_PROXY` / `HTTPS_PROXY` 代理；沙箱里那种透明代理靠系统层拦，不走这里。
- 请求体与响应体按文本处理，内嵌 0 字节会截断；下载二进制要另做字节版。
- 同步阻塞：一个请求一个连接，没有连接池，也没有超时重试（超时 15 秒兜底）。

#### 自定义请求头

`request` / `follow` / `get` / `post` / `head` 的最后一个参数是**原样的头部文本**，
用 `hdr(名字, 值)` 拼最省事（一行一个 `\r\n`，重复的名字会原样发出去）：

```p
import httpc as hc;

str extra = hc.hdr("Cookie", "sid=abc; theme=dark")
    + hc.hdr("Authorization", "Bearer token123")
    + hc.hdr("X-Extra", "hi");

Resp r = hc.get("https://httpbingo.org/headers", extra);
Resp p = hc.post("https://httpbingo.org/post", "a=1", "application/x-www-form-urlencoded", extra);
```

跟着跳转时这些头默认一起带过去，**但跨主机（或 http↔https 换协议）会先摘掉
`Authorization` / `Cookie` / `Proxy-Authorization`**，其余头照传。这条规则不用记，
`strip_credentials(extra)` 就是它本身，也可以单独调用。

| 接口 | 作用 |
|---|---|
| `hdr(name, value)` | 拼一行请求头 |
| `request/ follow / get / post / head` 的尾参 | 自定义头文本（默认空） |
| `strip_credentials(extra)` | 摘掉凭据类的头 |

### 修改标准库无需改动编译器

若需为 `stdlist` 增加 `reverse`，直接在 `stdlib/stdlist.p` 中写入：

```p
def void reverse(list lst){
    int i = 0;
    int j = sys.len(lst) - 1;
    while(i < j){
        double t = lst[i];
        lst[i] = lst[j];
        lst[j] = t;
        i = i + 1;
        j = j - 1;
    }
    return NULL;
}
```

保存即生效。自有库同理：在源文件旁放置 `mymath.p`，通过 `import mymath as m;` 即可使用。

## VS Code 中的诊断误报（C/C++ 扩展错误码 3799）

打开 `pcc.c` 时若出现大量红色波浪线，提示

```
this declaration of struct "Expr" does not declare the same type as the declaration at line 633
```

**该提示不是编译错误**：`gcc -std=c11` 下无警告，`g++ -std=c++17` 也仅报两条 `-Wwrite-strings`。
这是 VS Code 的 C/C++ 扩展（IntelliSense，错误码 3799）判断同一 struct 存在两份类型不同的声明。
其表现是把每个 struct 指回**自身所在行**，说明该扩展将同一文件解析了两遍，而非代码中存在重复定义。

处理顺序：

1. 确认仅打开一份 `pcc.c`（避免同时将 `pcc-src.tar.gz` 解出的旧版与新版加入工作区）。
2. `Ctrl+Shift+P` → **C/C++: Reset IntelliSense Database**，然后执行 `Developer: Reload Window`。
3. 确认右下角语言模式为 **C**，而非 C++。
4. 仓库已提供 `.vscode/c_cpp_properties.json`（`cStandard: c11`，`intelliSenseMode` 按平台区分）
   与 `.vscode/settings.json`（强制将 `*.c` 关联为 C），可直接沿用。

## 内存管理：GC 与手动模式

默认启用 GC；`pcc --no-gc` 编出的程序不带 GC。**该选择在编译期决定**，运行时不可更改
（`is_gc_enabled()` 全程返回同一值）。

### 归 GC 管理的对象

| 对象 | 是否归 GC |
|---|---|
| `str`（拼接、`input`、数字转字符串等在堆上产生的） | 归 |
| `list` | 归 |
| `class` 实例（含异常对象） | 归 |
| `"abc"` 这类**静态字面量串** | 不归，位于 C 的只读段，GC 不识别 |
| 文件、socket 等操作系统句柄 | 完全不归，`close()` 须自行调用 |
| `RunC` 中自行 `malloc` 的内存 | 不归 |

### 实现方式

标记-清除。每块堆内存前设有头部（大小、类型、标记位），分配统一经由 `p_gc_alloc`。
达到阈值（默认 32 MiB）即回收一次：

1. 扫描栈（自当前栈帧至 `main` 中记录的栈底）、寄存器（由 `setjmp` 取得）以及全部全局变量，
   凡“落在某个块内”的字均视为根；
2. 自根向下遍历，`class` 实例的字段继续扫描（字符串块内不含指针，列表仅存 `double`，这两类无需下探）；
3. 未被标记的块整体释放。

由于是**跟踪式**回收，循环引用（A 指向 B、B 指回 A）只要整体不可达，同样可被回收。

### stdlib/mem.p

```p
import mem as m;

io.print(m.is_gc_enabled());   # true / false，编译期就定了
m.gc_set_threshold(65536);     # 攒 64 KiB 就回收（默认 32 MiB）
m.gc_collect();                # 立刻回收一次
io.print(m.gc_live_bytes());   # 现在堆上活着多少字节
io.print(m.gc_peak_bytes());   # 峰值
io.print(m.gc_runs());         # 一共回收过多少次
```

自动回收发生在**分配的时刻**（`p_gc_alloc` 内检查阈值），无需调用方控制时机。

### 手动模式（`--no-gc`）

```sh
pcc --no-gc examples/gc.p
```

此时 `p_mem` 只记账不回收，堆持续增长，`free_str` 与 `free_list` 成为合法操作：

```p
str a = "abc" + "def";    # 堆上的新字符串
m.free_str(a);            # 立刻还回去

list l = [1, 2, 3];
m.free_list(l);
```

- **GC 开启时调用 `free_str` 或 `free_list` 会抛出 `Exception`**（非 `exit`，技术上可被捕获，
  但出现该情况说明代码有误）。
- 向 `free_*` 传入静态字面量串（`"abc"`）不会出错：它不在堆登记簿中，直接忽略。
- 类实例同样可手动释放：因存在公共父类 `object`，`mem.p` 中可直接写

  ```p
  def void free_obj(object p){
      RunC("p_gc_free((void *)%[p], 2, \"obj\");", : : "r" p : "memory");
  }
  ```

  调用 `m.free_obj(node)` 即可，无需自行编写 `RunC`。

### 代价与限制

- **保守扫描**：栈上的整数若与堆地址形似，对应内存会被多保留一轮。仅浪费内存，不会误释放。
- GC 只识别自身分配的块；`RunC` 中 `malloc` 得到的指针不在其管辖范围。
- 存于 C 静态变量中的指针不作为根（P 的全局变量均在根表中，不受影响）。
- 回收为“全停”方式：GC 运行期间程序不执行。阈值过小会明显降低性能
  （`gc_set_threshold(2048)` 即属此类）。

## 语言参考

### 注释

```
# 单行注释
/* 多行
   注释 */
```

### 导入

```p
import stdio as io;      # io.print / io.input
import stdlist as sl;    # sl.append / sl.remove / sl.sort / sl.len
import stdio;            # 不写别名，就用 stdio.print
```

库文件可包含 `def`、`class`、`import`（以及预处理阶段的 `define` 与类中的 `static` 字段）；
不允许顶层变量，写入后导入时报“库文件里只能写 def、class 和 import”。循环导入会报错。

### 类型与字面量

| 类型 | 底层 C 类型 | 范围 / 字面量 |
|---|---|---|
| `int8` / `char` | `signed char` | −128 … 127 |
| `int16` / `short` | `short` | −32768 … 32767 |
| `int` / `int32` | `int` | −2147483648 … 2147483647 |
| `int64` / `long` / `long long` | `long long` | −2^63 … 2^63−1 |
| `uint8` / `unsigned char` | `unsigned char` | 0 … 255 |
| `uint16` / `unsigned short` | `unsigned short` | 0 … 65535 |
| `uint32` / `unsigned` / `unsigned int` | `unsigned int` | 0 … 4294967295 |
| `uint64` / `unsigned long long` | `unsigned long long` | 0 … 2^64−1 |
| `float` | `float`（32 位） | `2.0`、`0.5`（`0.1` 会变成 0.100000001…） |
| `double` | `double`（64 位） | 小数默认是 `double` |
| `long double` | `long double`（x86 上 80 位） | 精度约 18 位十进制 |
| `str` | `const char *` | `"abc"`、`"""多行"""` |
| `bool` | `int` | `true` / `false`（**仅接受小写**，`True` 会报“不是 P 的关键字”） |
| `list` | 动态数组 | `[1, 2, 3]`；元素类型写在前面：`int list`、`str list`、`int list list` |
| `dict` | 字典 | `{"a": 1}`；值类型写在前面：`int dict`、`str dict`、`int dict dict`；键只能是 str 或数字 |
| `void` | `void` | 只能作函数返回类型 |

`NULL` 表示空值：赋值时自动转换为目标类型的零值。仅识别大写 `NULL`，`None` 同样报“不是 P 的关键字”。

**宽度是真实的**：每种整数在生成的 C 中对应相应的 C 类型，溢出按 C 规则回绕：

```p
int8  a = 127;  a = a + 1;    # -128（先提升成 int 算，再存回 int8 截断）
uint8 b = 255;  b = b + 1;    # 0
uint32 c = 0;   c = c - 1;    # 4294967295
```

**`unsigned` 亦可作为字面量修饰符**，将后随数字按无符号解释：

```p
unsigned 42          # 42，类型是 uint64
unsigned -1          # 18446744073709551615
unsigned -3.5        # 3.5（小数取绝对值）
```

**整数提升遵循 C**：窄于 `int` 的类型参与运算时先提升为 `int`，故 `int8 100 + int8 100 == 200`，
仅在赋值回 `int8` 时截断。有符号与无符号混合运算时按 C 规则转换为无符号
（`-1 < 4000000000u` 为假）。

P 不提供强制类型转换语法，窄化通过“存入窄类型变量”完成：

```p
int64 big = 300;
int8  small = big;    # 截断成 44
```

**浮点**：小数默认为 `double`；`float` 为 32 位，赋值时会损失精度（`1.0/3.0` 存入 `float` 后
与 `double` 不相等，此为预期行为）。`long double` 确为 80 位：`long double x = 1.0; x / 3.0`
可得 0.333333333333333333（18 位）。
`/` 恒为真除法并返回 `double`（若有 `long double` 参与则返回 `long double`）；
`//` 为向下取整的整除，返回操作数中较宽的整数类型。

### 变量

```p
str var_i;
int var = 10;
int a = 1, b = 2;
var = var + 1;
```

顶层声明的变量为全局变量，其初始化表达式按源码顺序在 `main` 中执行。

### 字符串

支持 `\n \t \r \0 \a \b \f \v \\ \" \'`；`"""..."""` 可跨行。

当任一侧为 `str` 时，`+` 表示拼接，另一侧的数字或布尔值自动转为字符串——这也是 `print`
无需变参的原因：

```p
io.print("x = " + 1 + ", y = " + 2.5 + ", ok = " + true);   # x = 1, y = 2.5, ok = true
```

`==` / `!=` 比较内容，`< > <= >=` 按字典序比较。

### 列表（list）

`list` 可容纳**任意类型**，但**单个 list 只能容纳一种类型**。元素类型写在 `list` 之前：

```p
int list    a = [1, 2, 3];
str list    s = ["a", "b"];
bool list   b = [true, false];
double list d = [1.5, 2.5];
Point list  ps = [p1, p2];        # 装类实例
int list list g = [[1, 2], [3]];  # 套一层就是 list 的 list
```

类型**逐层叠加**，自左向右阅读：`int list list` 即“（int 的 list）的 list”。层数不限。

同类型约束在三个环节生效：

| 场合 | 行为 |
|---|---|
| 字面量 `[1, "x"]` | 编译期报错：`list 里的元素必须是同一种类型：第 1 个是 int，第 2 个是 str` |
| 下标赋值 `s[0] = 1` | 先按元素类型转换再存储（`1` → `"1"`）；无法容纳则报错 |
| 运行时类型不符 | 编译期无法检查的情形（经由裸 `list` 传入），运行时报错，可被 `try/except` 捕获 |

数字之间按“是否丢失信息”判定：**左侧声明的元素类型决定元素的转换目标**。

| 左侧 | 元素 | 结果 |
|---|---|---|
| `double list` / `float list` | `[1, 2.5]` | 允许，整数自动提升为小数 |
| `int list` | `[1, 2.5]` | **报错**：`list 的元素类型是 int，装不下小数（2.5）` |
| `float list` | `[3.14159265358979323846]` | 允许，但按 float（32 位）截断——`f[0] - pi` 为 `8.74228e-08` 而非 0 |
| `double list` | `[3.14159265358979323846]` | 原样保留，`d[0] - pi` 为 0 |

同一规则适用于下标赋值：`int list a = [1]; a[0] = 2.5;` 报错，`float list f = [1.0]; f[0] = pi;` 截断。

`float list` 与 `double list` 之间不能整体赋值（运行时的 list 不执行逐元素转换，否则会静默损失精度），
如需搬运须逐元素循环。**`NULL` 可赋给任何 list**（表示“空”，不是类型）。

```p
sl.append(a, 10, 3);              # 在索引 3 处插入（省略索引 = 追加）
bool ok = sl.remove(s, "a", 0);   # 从索引 0 开始，删第一个值等于 "a" 的
sl.sort(s, "up");                 # "up" 升序 / "down" 降序（字符串按字典序）
sl.len(a);

a[0] = 42;                        # 下标写；index == len 等于追加
io.print(a[0]);                   # 下标读，类型就是元素类型（这里是 int）
io.print(a);                      # 打印：[1, 2, 3]；字符串元素带引号，类元素印类名

int list c = [1, 2] + [3, 4];     # 拼接：两边元素类型得一样（数字之间自动升 double）
```

`list + list` 会**新建**一个列表，两个操作数均不被修改。`list + 数字` 与 `list + "x"` 直接报错：
列表不是字符串，若需拼接一行文字，应将元素逐个转为字符串后再拼接。

**裸 `list`** 保留原有语义：元素按数字读取（`list` 即 `double list` 的宽松形式）。
`print(list)`、`sl.len`、`sl.sort` 等“接受任意 list”的函数以其作为参数类型。
以裸 `list` 接收 `str list` 是允许的（匹配得分 3 分），但**读取元素时按数字解释**，
如需按真实元素类型读取，应显式声明 `str list`。

嵌套 list 的元素追加使用下标写法（`append` 无法为每种元素类型各提供一份重载）：

```p
g[sl.len(g)] = [4, 5];
```

### 字典（dict）

语法与 Python 基本一致：`{键: 值}`、`d[键]`、`d[键] = 值`。与 Python 有两处差异，均为满足静态类型：

- **值的类型写在前面**（与 list 规则相同）：`int dict` 的值为 int，`str dict` 的值为 str，
  `int dict dict` 即字典中存放字典。
- **键只能是 `str` 或数字**（`bool` 按数字处理）。其他类型（list、类实例）不能作键。

```p
int dict d = {"a": 1, "b": 2};
io.print(d);              # {"a": 1, "b": 2}  —— 保插入顺序，跟 Python 一样
d["c"] = 3;               # 新键
d["a"] = 10;              # 改已有的键
io.print(d["a"] + d["c"]);
io.print(dd.len(d));      # 3（dd = stddict）

str dict m = {"x": "hi"};
m["y"] = "ho";

int dict dict nested = {"one": {"a": 1}};
io.print(nested["one"]["a"]);

int list dict buckets = {"xs": [1, 2, 3]};   # 值可以是 list
int dict list rows = [{"n": 1}, {"n": 2}];   # list 里也能装字典
Point dict pm = {"p": p};                     # 甚至装类实例

dict empty = {};                              # 空字典；空字典在条件里是假
```

**读取不存在的键会抛出异常**（相当于 Python 的 `KeyError`），可被 `try/except` 捕获：

```p
try {
    io.print(d["没有这个键"]);
} except Exception as e {
    io.print("抓到：" + e.message);     # 字典里没有这个键："没有这个键"
}
```

无法确定键是否存在时，先调用 `dd.has(d, k)`，或使用 `dd.get(d, k, 默认值)`。其余操作见 `stdlib/stddict.p`：

| 函数 | 作用 |
|---|---|
| `dd.len(d)` | 有多少对键值 |
| `dd.has(d, k)` / `dd.has_int(d, k)` | 有没有这个键 |
| `dd.get(d, k, 默认)` / `dd.get_int(d, k, 默认)` | 取，没有就给默认值 |
| `dd.remove(d, k)` / `dd.remove_int(d, k)` | 删一个键，本来没有返回 `false` |
| `dd.keys(d)` / `dd.values(d)` | 返回 `list`，**按插入顺序** |
| `dd.clear(d)` | 清空 |

**不提供 `for` / `in`**，遍历须通过 `keys()` 取得 list 后按下标访问：

```p
str list ks = dd.keys(d);
int i = 0;
while(i < sl.len(ks)){
    io.print(ks[i] + " = " + d[ks[i]]);
    i = i + 1;
}
```

**实现**：运行时采用开放寻址哈希表（`PDict`，装载度达 3/4 时容量翻倍），字符串键使用 FNV-1a，
数字键按位混合；另单独记录插入顺序，因此 `keys()`、`values()` 与打印行为均与 Python 一致。
值在运行时为带标签的 `PVal`（数字、字符串、列表、对象、布尔、NULL、字典共七种），
GC 会将字典中的键与值一并作为根扫描。值的类型在编译期检查，运行时不再校验——与裸 `list` 的口径一致。

### 运算符与优先级

| 优先级 | 运算符 | 说明 |
|---|---|---|
| 1（低） | `or` | 短路 |
| 2 | `and` | 短路 |
| 3 | `not`（也可写 `!`） | 一元 |
| 4 | `== != < <= > >=` | **可连写**：`1 < x <= 10` |
| 5 | `+ -` | `+` 兼作字符串拼接与列表拼接 |
| 6 | `* / // %` | |
| 7 | 一元 `+ -` | |
| 8 | `**` | 右结合，优先级高于一元负号：`-2**2 == -4` |
| 9（高） | `f(...)`、`a[i]` | 调用 / 下标 |

- `/` 恒为**真除法**，返回 `double`：`7 / 2 == 3.5`
- `//` 为**向下取整**的整除：`-7 // 3 == -3`
- `%` 取余（整数按操作数宽度，浮点使用 `fmod`）；`**` 使用 `pow`，返回 `double`
- 链式比较的中间操作数仅求值一次（由编译器引入临时变量）
- **求值顺序为从左到右**：`f() + g()` 中 `f()` 一定先执行；`h(f(), g())` 中 `f()` 同样先执行。
  编译器在“单个表达式含多个函数调用”时自动引入临时变量固定顺序——C 本身不作此保证

### 真值规则：空即假

| 值 | 真假 |
|---|---|
| `0`、`0.0`、`false` | 假 |
| `NULL` | 假 |
| `""`（空串） | 假 |
| `[]`（空列表） | 假 |
| 其它（含 `"0"`、`" "`、`[0]`、`-1`） | 真 |

概括而言：**非空为真，空为假**。非空字符串与非空列表均视为有内容，即使其中元素为 0。

该规则适用于全部条件位置：`if`、`elif`、`while`、`not`、`and`、`or`。

### 控制流

```p
if(cond){ } elif(cond){ } else { }
while(cond){ break; continue; }
while(true){ }    # 死循环要显式写 true，while() 空着直接报错
```

### 函数

```p
def int add(int a, int b = 10){    # 默认参数（只能用字面量）
    return a + b;
}

def int add(int a, int b, int c){  # 重载：靠参数类型区分
    return a + b + c;
}

def void log(str msg){
    return NULL;                   # void 函数：return NULL / return; / 不写
}

io.print(add(1));                  # 11
io.print(add(1, 2));               # 3
io.print(add(b=5, a=1));           # 具名实参
```

- 函数可先用后定义，并支持递归
- 重载按参数类型选择：完全一致优先于数字互转；存在歧义时报错并列出全部候选
- 不支持嵌套函数与闭包

#### 参数表的四种身份（对齐 Python 的 `/` 与 `*`）

```p
def int64 f(int64 a, int64 b = 2, /, str c = "C", *, str d = "D"){
    return a + b;
}
```

| 写法 | 名字 | 能否按位置传 | 能否按关键字传 | 默认值 |
|------|------|----------------|------------------|--------------|
| `int64 a` | 普通参数 | 能 | 能 | 可有 |
| `int64 b, /` | 强制位置 | **只能** | 不行 | 可有 |
| `str d`（`*` 之后） | 强制关键字 | 不行 | **只能** | 可有，且不必连续 |
| `*args` | 收多余位置实参 | — | — | 固定为 `list` |

- `/` 仅写一次，标识其**前面**的参数；`*` 仅写一次，标识其**后面**的参数
- 位置参数的默认值仍须自右向左连续给出（`def f(int a, int b = 1, int c)` 报错）；
  如需任意指定，应将其移至 `*` 之后
- `*args` 不写类型，接收后即为 `list`。**P 的 list 只能存放数字**，因此多余实参若为字符串、
  布尔或类实例等非数字值，会报错说明原因
- 当存在更精确的重载时优先选用它（`m(int64, str)` 优先于 `m(int64, *args)`）
- 不提供 `**kwargs`：P 的 `dict` 要求值类型统一、键限于 str 或数字，无法容纳“任意名字 → 任意类型值”的实参表
- 实参不支持 `*` 展开（`f(*lst)` 不可用），亦无 `**` 展开
- 实参与形参不匹配时，报错信息明确指出具体原因：`参数 'a' 只能按位置传`、
  `强制关键字参数 'b' 没给`、`位置实参最多 3 个，给了 4 个`

### 类（class）

```p
class Point {
    int64 x;                 # 字段：C 风格，类型在前
    int64 y;
    str label = "pt";        # 字段可以带初值（只能是字面量）

    def Point(int64 x, int64 y) {   # 构造函数：名字等于类名，不写返回类型
        self.x = x;
        self.y = y;
    }

    def int64 dist2() {             # 方法：def 返回类型 名字(参数)
        return self.x * self.x + self.y * self.y;
    }

    def Point shifted(int64 dx) {   # 返回自己的类，没问题
        return Point(self.x + dx, self.y);
    }

    def str tostr() {               # 想让 print 能打印它，就给它一个返回 str 的方法
        return self.label + "(" + self.x + ", " + self.y + ")";
    }
}

Point p = Point(3, 4);          # 构造：类名直接当函数用
io.print(p.tostr());            # 方法调用：实例.方法(参数)
io.print(p.x);                  # 字段读：实例.字段
p.x = 10;                       # 字段写
Point q = p.shifted(1);
```

固定规则如下，违反时在编译期报错，不做推断：

| 写法 | 结果 |
|---|---|
| `Point p = Point(3, 4);` | 创建实例，返回这个类的指针 |
| `Point p = NULL;` | 允许，p 是"空实例"，当条件用是假 |
| `p.m(a, b)` | 调方法；方法里 `self` 就是 `p` |
| `p.f` / `p.f = v` | 读 / 写字段，字段类型编译期检查 |
| `Point(3,4).x` / `a.b.c` | 链着写都行，接收者只求值一次 |
| `p == q` / `p != NULL` | 比的是"是不是同一个对象"（指针相等） |
| `if (p)` | 非 NULL 为真；`""`、`[]` 那套规则不适用于类 |
| `p.z`（类里没这个字段） | 报错 `类 'Point' 没有字段 'z'` |
| `p.nope()`（类里没这个方法） | 报错 `类 'Point' 没有方法 'nope'` |
| `Point(1)`（构造函数参数不对） | 报错并列出构造函数的签名 |
| `io.print(p)` | 报错（print 没有类的重载），并提示先写 `tostr()` |

**语义**：类采用**引用语义**——执行 `Point q = p;` 后，`q` 与 `p` 指向同一对象，修改 `q.x` 即修改 `p.x`。
实例分配在堆上（`p_mem`，GC 类型记为 OBJ），与 `str`、`list` 一样**由 GC 回收**；
其字段会被继续扫描，因此实例中引用的字符串、列表、其他实例不会被误回收。

**`self` 无需书写**：方法中 `self` 自动存在，类型即当前类；方法的参数表中不得出现 `self`（写入即报错）。

**构造函数**：每个类最多一个，写作 `def 类名(...)` 或 `def void 类名(...)`。
未定义构造函数时，编译器合成一个——参数表复制**最近一个定义过构造函数的祖先**，原样转发；
最顶层的 `object` 提供零参构造函数，因此任何类至少可使用 `Point()`。
一旦定义构造函数，`Point()` 的实参须与之匹配（或依赖默认参数）。

**方法重载**：同一类内同名方法按参数类型区分，规则与普通函数一致。
方法名、字段名、构造函数名之间执行冲突检查：字段重名报错，同名同参数的方法报错。

生成的 C 代码（可通过 `pcc -c` 查看）：

```c
struct P_Point { long long x; long long y; const char * label; };

static struct P_Point * f_main_Point_ctor_dd(long long v_x, long long v_y);
static long long        f_main_Point_dist2_v(struct P_Point * v_self);

static struct P_Point * f_main_Point_ctor_dd(long long v_x, long long v_y) {
  struct P_Point * v_self = (struct P_Point *)p_mem(sizeof(struct P_Point));
  memset(v_self, 0, sizeof *v_self);
  v_self->label = "pt";
  v_self->x = v_x;
  v_self->y = v_y;
  return v_self;
}
```

类的符号命名：结构体为 `struct P_<类名>`，方法为 `f_<模块>_<类名>_<方法名>_<参数后缀>`，
构造函数统一为 `f_<模块>_<类名>_ctor_<参数后缀>`。

**限制**（均为明示的取舍，不是尚未实现）：

- 仅支持单继承（见下一节）；不支持多继承、静态方法、`private`（静态字段与 `define` 见后文）
- 类只能定义在**文件最外层**（不能写在函数内或 `if` 内）
- 类名在**整个程序中唯一**（且不得与函数名重名），因此 `import` 之后直接写 `Point`；
  不支持 `geo.Point` 这类限定写法（会明确报错并提示改用裸名）
- `list` 的元素必须是同一类型：应写 `Point list ps = [p1, p2];`；裸 `list` 的元素按数字读取
- 实例为 NULL 时读取字段属未定义行为，编译器不作检查（需要安全时应先判断 `if (p)`）
- 类的实例不会自动转换为 str 或 int，也不与其他类互相转换

### 继承（单继承）

```p
class Shape {
    str name;
    def Shape(str name) { self.name = name; }
    def double area() { return 0.0; }
}

class Circle(Shape) {        # 括号里写父类，只能写一个
    double r;
    def Circle(double r) {
        self.name = "circle";    # 父类的字段在子类里直接就能用
        self.r = r;
    }
    def double area() { return 3.14159 * self.r * self.r; }
}
```

- **仅支持单继承**：`class C(A, B)` 直接报“P 只支持单继承”
- 父类字段直接可见（`self.name`）；子类重复声明与祖先同名的字段会报错
- 父类构造函数不会被自动调用。子类**未定义**构造函数时，编译器合成一个：
  参数表复制“最近一个定义过构造函数的祖先”，原样转发
- 字段初值按“谁声明谁负责”补齐：链上**未定义构造函数**的祖先，其字段初值由本次合成一并补齐；
  已定义构造函数的祖先则交由其自身构造函数处理，不会被覆盖
- 子类可作为父类使用（传参、赋值、`raise` 均可）；反向不允许，报“只有子类能当父类用”
- 方法按**静态类型**查找：写成 `Shape s = Circle(1.0);` 后，`s.area()` 调用的是 `Shape.area`。
  P 目前不提供虚函数表，不进行多态派发
- 每个类携带一张 RTTI 类型卡（`P_ClassInfo`：类名与父类指针），置于实例的第一个字段，
  异常捕获与向上转型判断均依赖它

### 所有类均继承 `object`

未写父类的类，编译器自动将其父类设为内建的 `object`（与 Python 一致）。`object` 的定义如下：

```p
class object {
    def object() { }
    def str tostr(){ ... }     # 返回真实类名
}
```

```p
class Point { int64 x; }       # 没写 parent，实际是 class Point(object)
Point p = Point();
io.print(p.tostr());           # Point
def void show(object o) { io.print(o.tostr()); }
show(p);                       # Point —— 任何类都能当 object 传
```

- 作用：所有类具有公共祖先，`def void show(object o)` 一个函数即可接收任何实例
- `Exception` 同样是 `object` 的子类；异常只识别 `Exception` 这条链，`object` 不是异常，`except object` 会报错
- `tostr()` 读取 RTTI 中的真实类名，因此 `object o = p; o.tostr()` 仍输出 `Point`
- **方法仍为静态派发**（无虚函数表）：`object o = p; o.tostr()` 调用的是 `object.tostr`，
  仅因其内部读取 RTTI 而表现出类似多态的效果。真正的多态需等待后续的虚函数表
- `f(object)` 与 `f(Point)` 同时存在时，传入 `Point` 会选择**更精确的那个**（`f(Point)` 得分更高），
  不会因两者均可匹配而报歧义

### 异常（try / except / finally / raise）

`Exception` 是编译器**内建**的根类，无需 `import` 或自行定义，其定义如下：

```p
class Exception {
    str message;
    def Exception(str message);
    def str tostr();          # 就是返回 message
}
```

语法含义与 Python 一致，仅块分隔改用 P 的花括号：

```p
try {
    io.print(100 // 0);
} except Exception as e {
    io.print("出错了：" + e.message);
} finally {
    io.print("收尾");
}
```

- `except 类名 as 名字 { }` 按类型捕获，**子类实例同样匹配**（`except Exception` 可捕获全部）
- 裸 `except { }` 捕获其余全部异常，必须写在**最后**
- `finally` 无条件执行；允许仅写 `try ... finally` 而不写 `except`
- `raise 表达式` 抛出异常对象；`raise;`（不带表达式）在 `except` 块中**重抛**当前异常
- 除零、整除零、取模零、列表下标越界，现均改为构造 `Exception` 抛出，不再 `exit`
- 全程未被捕获时：输出 `未捕获的异常：Exception: xxx`，以 **70** 退出

自定义异常通过继承实现：

```p
class DivErr(Exception) {
    int64 a;
    int64 b;
    def DivErr(str message, int64 a, int64 b) {
        self.message = message;
        self.a = a;
        self.b = b;
    }
    def str tostr() { return "DivErr: " + self.message; }
}

try {
    raise DivErr("不能除以零", 1, 0);
} except DivErr as e {
    io.print(e.tostr() + "，a=" + e.a + "，b=" + e.b);
}
```

与 Python 对齐的细节：

- 写在 `try` 内的 `return 表达式` 会**先求出表达式值并保存，再执行 `finally`**，最后返回
  （因此在 `finally` 中修改状态不会影响已求出的返回值）
- `except ... as e` 中的 `e` 仅在该 `except` 块内可见
- 异常对象分配在堆上，与 `str`、`list` 和普通实例一样由 GC 回收

限制：

- 无 `else` 子句，亦无 `except (A, B)` 这类元组写法
- 不自动清理资源：文件与 socket 的 `.close()` 须自行写入 `finally`

### 静态字段（static）

库文件不允许顶层全局变量，因此在 `class` 之前，“库中的常量”只能以函数形式提供——`stdmath.pi()`。
`static` 字段即为该场景提供的机制：**它属于类而非实例，整个程序仅一份**。

```p
class Math {
    static double PI = 3.141592653589793;
    static int64  calls;              # 不写初值就是 0
    static str    NAME = "math";

    def double deg2rad(double d) {
        Math.calls = Math.calls + 1;  # 方法里直接用 类名.字段
        return d * Math.PI / 180.0;
    }
}

io.print(Math.PI);        # 类名直接访问，不需要任何实例
Math.calls = 0;           # 可写
Math m = Math();          # 实例也可以有（两者不冲突）
io.print(m.deg2rad(90.0));
io.print(Math.calls);
```

规则：

| 写法 | 结果 |
|---|---|
| `static 类型 名字 = 字面量;` | 在 class 体内声明一份共享存储 |
| `类名.字段`（读或写） | 读写该份存储；任何函数、任何模块均可访问 |
| `实例.静态字段` | 报错 `是 static 字段，不跟着实例走：写 类名.字段` |
| `类名.不存在` | 报错 `类 'C' 没有 static 字段 'm'` |
| `static list x = [];` | 报错（静态区无法调用运行时的分配函数） |
| 初值非字面量（`= 1 + 2`） | 报错（须满足 C 的静态初始化要求，不能含表达式） |

生成的 C 为文件作用域的全局变量，名称含类名：

```c
static double  v_Math_PI = 3.141592653589793;
static long long v_Math_calls = 0;
static const char * v_Math_NAME = "math";
```

**这是“库中常量”的推荐方案**：`stdmath` 现提供

```p
class Math {
    static double PI = 3.141592653589793;
    static double E = 2.718281828459045;
    static double DEG2RAD = 0.017453292519943295;
    static double RAD2DEG = 57.29577951308232;
}
```

`mt.pi()` 予以保留（兼容旧写法，并可作函数指针使用），但内部已改为 `return Math.PI`；
新代码直接通过 `Math.PI`、`Math.E` 读取常量，不再产生一次函数调用。

### 常量（define，C 风格文本替换）

`define` 是**词法之后、语法之前**的一个步骤：名字被其 token 整段替换，随后照常编译。
因此它可以表示任意类型的内容——数字、字符串、带括号的表达式，甚至半个表达式。

**一条 `define` 只展开一次**：展开发生在该行（将当时已定义的常量就地替换），
之后的使用点只是将结果**原样粘贴**，不再回查符号表。因此为顺序执行、不回看，也无递归，
不存在“展开不终止”的情形。

```p
define PI 3.141592653589793
define TWO (1 + 1)
define GREETING "你好，P"

io.print(PI);            # 换成 io.print(3.141592653589793)
io.print(2 * TWO);       # 换成 io.print(2 * (1 + 1))
double area = PI * 2 * 2;
```

规则：

| 写法 | 结果 |
|---|---|
| `define 名字 值` | 值 = 同一行剩余的全部 token（行尾可多写一个 `;`，会被忽略） |
| 使用一次 | 即将该段 token 复制一遍，**无变量、无存储、无函数调用** |
| `define C 42` + `define B C` + `define A B` | 定义 A 时 B 已有值 → 直接展开为 `42`，链长不限 |
| `define A B` 写在 `define B ...` 之前 | 定义 A 时 B 尚不存在，A 的值即为 `B`；实际使用时报告“define 'A' 用到了 'B'，但 'B' 在 'A' 定义的那一行还没定义” |
| `define A A + 1`（自引用） | 报错 `define 'A' 的值里又出现了 'A' 自己` |
| 同名定义两次 | 报错，并指出上一次定义的文件与行号 |
| 写在函数内或 class 内 | 报错 `define 只能写在文件最外层` |
| `def` 后未写值 | 报错 `define 'EMPTY' 后面要一个值` |
| `.` 之后出现的同名标识符 | **不替换**（属于字段名或方法名，不是常量） |
| 字符串内的名字 | 不替换（其为字符串内容，不是标识符） |

**库文件中同样可以写 `define`**，这是实现“库中常量”最简便的方式：

```p
# stdlib/geo2.p
define SQRT2 1.4142135623730951
define HALF (1 / 2)

def double diag(double a){ return a * SQRT2; }
```

```p
import geo2 as g;
io.print(g.diag(2.0));   # 库里自己用 SQRT2
io.print(SQRT2);         # 主程序也能直接用（define 是全局的）
```

代价（大体与 C 的 `#define` 相同，但更严格——C 允许引用后续才定义的宏，P 不允许）：

- **无命名空间**：`SQRT2` 是全局名字，两个库同时定义即冲突，且不能写作 `g.SQRT2`。
- **无类型**：`define N 5` 就是 `5`，`N + 0.5` 的运算按字面量规则处理，不存在“该常量为 int64”的概念。
- **会误替换同名变量**：

  ```p
  define PI 3.14159
  double PI = 3.0;     # 变成 double 3.14159 = 3.0;  → 报错"字段名这里应该是标识符"
  ```

  报错信息会附带提示“如果本来写的是个名字，看看它是不是被 define 换掉了”。
- **宏展开的固有缺陷**：`define TWO 1 + 1` 之后，`2 * TWO` 即为 `2 * 1 + 1 = 3`。为安全起见应自行加括号：`define TWO (1 + 1)`。
- **只能向后引用**：`define A (B + 1)` 要求 `B` 定义在前。反向（A 在前、B 在后）不可行，
  A 的值在其所在行即已确定。
- 每条只能写一行（不支持 `\` 续行）。

**选用建议**：

| 需求 | 方案 |
|---|---|
| 零开销、可作为表达式片段、库内自用、类型不限 | `define` |
| 需要命名空间（`Math.PI`）、真实类型、可赋值与取地址 | `class` 的 `static` 字段 |

### 库函数速查（全部来自 stdlib/*.p）

| 模块 | 函数 | 说明 | 返回 |
|---|---|---|---|
| `stdio` | `print(v, end="\n", flush=false)` | 按类型重载：str / int64 / uint64 / double / long double / bool / list | `void` |
| `stdio` | `input(prompt="")` | 读一行（去掉换行）；EOF 返回 NULL | `str` |
| `stdlist` | `len(lst)` | 元素个数 | `int` |
| `stdlist` | `append(lst, elem, idx=-1)` | 在 idx 处插入，省略则追加 | `list` |
| `stdlist` | `remove(lst, elem, start=0)` | 删第一个等于 elem 的元素 | `bool` |
| `stdlist` | `sort(lst, order)` | `"up"` / `"down"`，原地排序 | `void` |
| `sys` | `argc()` | 命令行参数个数（含程序名） | `int` |
| `sys` | `argv(i)` | 第 i 个参数，越界返回空串 | `str` |

## 语法严格性

P 倾向于报错而非推断意图，以下三种写法均属**错误**：

| 写法 | 报错 | 原因 |
|---|---|---|
| `a not b` | 两个操作数之间缺少运算符：`not` 前面要写 and 或 or | 无法判定应为 and 还是 or |
| `flush=True` / `None` | 'True' 不是 P 的关键字：布尔字面量全小写写 true / false | 大小写混写会使规则不确定 |
| `while(){ }` | while 的条件不能为空；要写死循环请显式写 while(true) | 空括号是笔误还是死循环，不能由编译器代为决定 |

正确写法为：`a and not b`、`true` / `false` / `NULL`、`while(true)`。

### 修正后的示例

`examples/spec_sample.p` 即原始示例，按上述规则修改三处后可正常编译运行：

```p
io.print("字符串", flush=true);                       # 原来 flush=True
if(var == 10 or var >= 10 and not var>1 and ...)      # 原来 var >= 10 not var>1
while(var < 100){ var = var + 1; }                    # 原来是 while(){ }
```

其余内容（三引号字符串、`elif`、`1 < var <= 10`、`import ... as ...`、`#` 与 `/* */` 注释、
`return NULL` 的 void 函数）均原样保留，可正常编译。

### 单行输出的写法

`+` 已支持拼接，因此 `print` 只有三个参数：**值、end、flush**。多个值同行输出依靠 `+`：

```p
io.print("x = " + x + ", y = " + y);   # 数字/布尔自动转字符串
io.print("loading...", end="");        # 不换行
io.print("done", flush=true);          # 立刻刷新
io.print(1, 2)                         # 报错，并把 7 个候选签名列出来
```

## 目录

```
pcc/
├── pcc.c              词法 / 语法 / 类型与重载 / 模块加载 / 代码生成 / run_c
├── pcc.h              对外两个接口：p_compile、run_c
├── Makefile
├── selfhost/
│   ├── pcc.p          自举版：用 P 写同一套规则（五段齐活，能编出 pccp，输出的 C 与 C 版逐字节一致）
│   ├── lexdiff.sh     词法对拍：pcc 和 pccp 的 token 必须一字不差
│   ├── astdiff.sh     语法对拍：两边的语法树必须一字不差
│   ├── symdiff.sh     符号表对拍：两边的类型/符号表必须一字不差
│   └── cdiff.sh       生成 C 对拍：两边的 -c 输出必须逐字节一致
├── stdlib/
│   ├── sys.p          宿主原语：put / getline / len / cut…（用 RunC）
│   ├── stdio.p        print（7 个重载）/ input
│   ├── stdlist.p      列表：增删排序 + 统计查找切片
│   ├── stddict.p      字典：查 / 取 / 删 / keys / values / 清空
│   ├── stdstr.p       字符串：大小写、修剪、查找、替换、数字解析
│   ├── stdmath.p      数学：整数全 P，三角对数走 libm
│   ├── stdrand.p      随机：纯 P 的 MT19937，时间种子
│   ├── stdtime.p      时间：时间戳、拆分、格式化、耗时
│   ├── stdfile.p      文件：一次性读、写、追加、字节列表、复制
│   ├── stdbit.p       位运算：P 没有 & | ^ << >>，全靠 % 2 和 // 2 逐位算
│   ├── stdhash.p      哈希：FNV-1a / djb2 / CRC32 / mix32
│   ├── stdbase.p      进制转换：2..36 进制，双向
│   ├── stdtest.p      断言与小结
│   ├── mem.p          内存：GC 开关、阈值、手动 free
│   ├── gui.p          图形界面：Win32 / X11 双后端 + 控件树 + 布局 + 主题 + 事件
│   ├── net.p          TCP 套接字：POSIX / WinSock 双后端
│   ├── http.p         HTTP/1.1 服务端：解析、响应、静态文件、MIME
│   ├── tls.p          TLS 客户端 + 服务端：OpenSSL、SNI、证书链 + 主机名校验
│   ├── https.p        HTTPS 服务端：http 的解析 + tls 的加密
│   └── httpc.p        HTTP / HTTPS 客户端：跳转、chunked、URL 处理
├── examples/
│   ├── demo.p         规范里所有特性
│   ├── spec_sample.p  原始示例（按严格语法改了三处）
│   ├── class.p        类的示例：构造函数 / 字段初值 / 嵌套实例 / 链式调用
│   ├── params.p       参数：默认值 / 强制位置 / 强制关键字 / *args
│   ├── exceptions.p   异常：自定义异常 / 按类型接 / finally / 重抛
│   ├── gc.p           内存：GC 演示 + --no-gc 下的手动释放
│   ├── define.p       常量：define 的用法和限制
│   ├── fileio.p       文件：读、写、追加、字节
│   ├── libs.p         标准库接口逐个调用
│   ├── gui_hello.p    最小窗口：开窗、放几个控件、按钮关窗
│   ├── gui_form.p     表单：输入、勾选、提交校验、主题切换、拉伸重排
│   ├── gui_shapes.p   矢量造型：星、心、弧、旋转方块、多边形、渐变胶囊
│   ├── gui_gauge.p    自绘控件：canvas + 仪表盘 + 按钮改读数
│   ├── serve.p        网站后端：首页 / JSON 接口 / 表单 / 静态文件 / 404
│   ├── crawler.p      爬虫：抓页面、抠标题与链接、同站 BFS
│   ├── rawsock.p      裸套接字：WHOIS / 手写 HTTP，只用 net 那一层
│   ├── serve_tls.p    HTTPS 站点：证书 + 路由 + 加密响应
│   ├── serve_async.p  单线程 select 事件循环：并发、延迟响应、连接统计
│   ├── types.p        类型宽度、溢出、unsigned 修饰
│   ├── hello.p  fib.p  prime.p  sort_in_p.p
└── tests/
    ├── run.sh
    ├── cases/         *.p + *.expected   正例
    ├── gui/           layout.p 布局/命中/事件回归；vector.p 路径与变换回归
    ├── net/           parse.p + expected  HTTP 解析回归（不建连接）
    ├── httpc/         url.p URL 处理回归；live.p P 客户端打 P 服务端
    └── errors/        *.p + *.err         反例（必须编译失败）
```

## 编译器内部（各代码段的职责）

| 段落 | 位置 | 职责 |
|---|---|---|
| 1 词法 | `lex_all` | `#` / `/* */` / 三引号字符串 / 数字 / 关键字 |
| 4 语法 | `parse_*` | 递归下降；`parse_cmp` 处理链式比较；`parse_def` 识别 `/`、`*`、`*args` |
| 5 模块 | `load_module` | 查找 `.p`、解析、注册函数（含重载）、防止循环 |
| 6 运行时 | `RUNTIME` | `PNum`/`PList`、`sys` 原语、字符串与数值运算辅助 |
| 6.5 GC | `p_gc_alloc` / `p_gc_collect` | 标记-清除，块头登记 + 保守扫描栈、寄存器与全局根表 |
| 7 代码生成 | `gen_expr` / `gen_resolved_call` / `emit_runc_code` | 类型推导 + 重载选择（`bind_args` 摊平实参）+ `RunC` 的 `%[名字]` 替换 |
| 7.5 异常 | `S_TRY` / `S_RAISE` 的 codegen + `p_throw` | 每层 try 压入一个 `P_TryFrame`，`raise` 即 `longjmp`；跳出 try 前先补 finally，再恢复 `p_try_top` |
| 8 驱动 | `RunC` 语句解析 + `build_c` | 写临时 `.c`、调用 cc、执行、清理 |
| 9 自举 | `selfhost/pcc.p` | P 写的同一套规则，五段齐活；依靠 `--dump-tokens` / `--dump-ast` / `--dump-syms` / `-c` 四层对拍 |

## 自举：用 P 实现 P 编译器

`selfhost/pcc.p` 是 pcc 的 P 版本：**规则相同，实现语言不同**。它并非另一种语言，
而是同一语言的第二套实现，用于验证语言本身是否足以承载编译器。

后端仍采用“生成 C、再调用 cc”的原因：标准库 `sys`、`stdio`、`stdfile` 均依赖 `RunC`，
而 `RunC` 的正文本身就是 C 代码（并沿用 GCC 的 `%[名字]` 模板与约束语法，等价于内联汇编）。
不生成 C 就无法将 `RunC` 转为机器码，因此自举版与 C 版一样，是 `P -> C` 的翻译器。

四层对拍均以 C 版输出为基准。

```sh
# 第 1 段：逐 token
./pcc  --dump-tokens x.p > a.txt
./pccp --dump-tokens x.p > b.txt
diff a.txt b.txt              # 必须一字不差
sh selfhost/lexdiff.sh        # 一次扫全仓库：108 个文件全绿

# 第 2 段：整棵树
./pcc  --dump-ast x.p > a.txt
./pccp --dump-ast x.p > b.txt
diff a.txt b.txt              # 必须一字不差
sh selfhost/astdiff.sh        # 一次扫全仓库：两边都过得了的 85 个文件全绿
```

`--dump-tokens` 的格式为 `行号<TAB>种类<TAB>文本`：种类名与 C 中的枚举同名，
文本按可见写法转义（`\n`、`\\`、`\xNN`），字符串给出的是**解转义之后**的内容，
因此转义处理是否正确也一并得到检验。

`--dump-ast` 是**语法树的标准表示**（自举对拍依赖它，格式仅在这两处定义，修改须同步）：

```
一行一个节点，缩进 2 个空格一层：  KIND [a] [b] [c] [n]
a / b / c 是附加字符串（空串不打），n 是附加整数（-1 不打），再下面是它的子节点。
```

`KIND` 与 C 中的 `StmtKind` / `ExprKind` 同名（`S_IF`、`E_BIN` 等），运算符直接写 token
种类名（`T_PLUS`、`T_POW`），类型采用 `type_name` 的写法（`long long`、`int32 list`）。例如：

```
S_BLOCK 2
  S_DECL int
    S_NAME x
      E_BIN T_PLUS
        E_INT 1
        E_INT 2
  S_IF 1
    S_COND
      E_BIN T_GT
        E_IDENT x
        E_INT 0
    S_BLOCK 1
      S_RETURN
        E_IDENT x
```

需要注意，`--dump-ast` 仅执行“词法 + 语法”：**不展开 define、不加载 import**。该层要验证的是
“相同的 token 必须产生相同的语法树”，其余环节归后续各段。因此含 `define` 的文件与
故意写错的反例在此层双方均无法通过，`astdiff.sh` 会将其记为“跳过”。

再下一层为 `--dump-syms`：该层**需要展开 define、实际读取 import 的模块**，
随后输出“每个名字的类型”表。格式由 C 版的 `dump_syms_to` 定义，P 版须完全一致：

```
MODULE <名字> path=<路径|-> state=<0 新建 / 1 加载中 / 2 完成>
  IMPORT <别名> -> <模块名>
  GLOBAL <类型> <名字>              ← 只对 __main，按顶层声明的源码顺序
  FUNC <名字> ret=<类型> npar=<个数> vararg=<第几个|-1>
    PARAM <序号> <pos|posonly|kwonly|varargs> <类型> <名字> def=<0|1>
  CLASS <名字> parent=<父类|-> nfield=<普通字段数> nstatic=<static 字段数>
    FIELD <类型> <名字> init=<0|1>
    SFIELD <类型> <名字> init=<0|1>
    CTOR <名字> ret=<类型> npar=<个数> vararg=<第几个|-1> from=<从哪个祖先继承的|->
    METHOD <名字> ...
```

有意**不输出** `cname`（其中含 `l%d/u%d/z%d` 这类全局编号，跨实现不可比），
也**不输出**类型编号（复合类型与类在 C 版中占用运行时递增的槽位）——
类型一律输出规范名（`int`、`long long`、`unsigned int`、`double`、`int list list`、类名），
双方只比较名字，这已足以证明“类型推导的前提一致”。

符号表这一层的顺序是确定的，P 版须严格复制：`new_module` 头插（故 `__main` 在最前、内建模块在最后）、
`m->classes` 尾追、`g_classes` 头插、`add_def` 为方法在最前插入 `self`、构造函数不插入 `self`
且每类仅一个、未写父类的类默认挂到 `object`、构造函数沿父链继承并将 `from=` 记为最近一个
定义过构造函数的祖先。

为支持自举，语言层补充了以下能力：

| 补充项 | 原因 |
|---|---|
| `pcc --dump-tokens` | C 版需提供“仅输出 token”的出口，P 版才有对照基准 |
| `pcc --dump-ast` | 同上，只是该层输出整棵语法树 |
| `sys.argc()` / `sys.argv(i)` | 编译器的第一步是确定编译目标，此前 P 程序无法读取命令行 |
| `pcc --dump-syms` | 类型/符号表层同样需要“仅输出表”的出口，否则只能依据“能否运行”推测 |
| `sys.getenv(name)` | 模块搜索需识别 `P_PATH`，P 程序须能读取环境变量 |
| `stdfile.read_file/exists` | 自举版需自行读取 `.p` 源文件，不能依赖 C 侧提供 |

P 的三项硬约束直接决定了自举版的数据结构（与 C 版写法不同，规则相同）：

| P 的约束 | 自举版的应对 |
|---|---|
| `list` 的元素必须同种类型 | token 以 `class Tok` + `next` 串为链表；语法树采用通用节点 `Nd`（`kind` + 三个字符串 + 一个整数 + 子节点表），不为每种节点单独建类 |
| `str` 不可变、不能下标 | 开头将源码摊成一份 `list` 字节表，此后取字节即下标访问，复杂度 O(1) |
| 无字典 | 关键字表使用 `if/elif` 链；需要“名字 → 对象”的表时采用线性查找的链表 |

此外修复了 C 版的三个既有问题（均由自举对拍发现）：`class` 中写 `Point list ps;`
这类“类名 + list”的字段此前被当作表达式，现已支持；`type_name` 遗漏 `dict`，
导致报错信息输出 `<error>`，现可正常显示 `dict`；`src_slice` 提取浮点字面量原文时
依赖全局变量 `g_src` 指向源码，而扫描 `import` 会临时对其他模块做词法分析并释放该缓冲区，
导致“含 import 且含小数”的文件在 Windows 上偶发 0xC0000005。现源码指针随 `Parser` 传递
（`Parser.src`），原全局变量已删除。

**当前进度：**

| 段 | 内容 | 状态 |
|---|---|---|
| 1 | 词法 | 完成，`lexdiff.sh` 108 个文件逐 token 一致 |
| 2 | 语法 | 完成，`astdiff.sh` 85 个文件语法树一致、0 差异、23 个跳过 |
| 3 | 类型与重载 | 完成，`symdiff.sh` 85 个文件符号表一致、0 差异、23 个跳过（**含 `selfhost/pcc.p` 自身**，584 行） |
| 4 | 生成 C | 完成，`cdiff.sh` 49 个文件（examples + tests/cases + `selfhost/pcc.p` 自身）的 `-c` 输出逐字节一致、0 差异 |
| 5 | 驱动 | 完成：`-c` / `-o` / `--no-gc` / `--dump-tokens` / `--dump-ast` / `--dump-syms` / `-h` / `-v`；不带选项时执行“生成 C → 调用 cc → 运行一次”，退出码沿用程序自身的退出码 |

第 4 段（生成 C）的对拍方式与前几层不同：不比较中间产物，而直接比较**最终产物**。

```sh
./pcc  -c x.p > a.c
./pccp -c x.p > b.c
cmp a.c b.c                   # 必须逐字节一样
sh selfhost/cdiff.sh          # 一次扫 examples + tests/cases + selfhost/pcc.p：49 个全绿
```

该层最关键的一项是 `selfhost/pcc.p` 自身也在对拍名单中：`pcc` 与 `pccp` 编译这份约 6700 行的
源码，产出的 C 完全一致。既然生成的 C 一致，“用这份 C 编出的 pccp”自然也一致，
自举即形成闭环：

```sh
./pcc  -o pccp  selfhost/pcc.p     # 第 0 代（C 版编出来）
./pccp -c selfhost/pcc.p > x.c     # 第 1 代自己吐自己的 C
cc -O2 -o pccp2 x.c -lm            #   编出来就是第 2 代
./pccp2 -c examples/demo.p | cmp - <(./pcc -c examples/demo.p)   # 三代同源
```

第 4 段遇到的问题均源于 P 与 C 的语义差异（语言规则未作改动）：

| 问题 | 现象 | 处理 |
|---|---|---|
| `Tok` 是 class（引用类型） | 宏体中保存原文 token，修改 `line` 会破坏词法流，使 `define` 所在行的收尾判断错位，多输出一条 `42;` | 增加 `tok_copy`：复制一份 token，等价于 C 中的结构体赋值 |
| 数字字面量按源码偏移截取 | 从库中替换进来的 token，其偏移属于该库文件，按主文件截取得不到正确文本（`SQRT2` 被输出为 `0.0`） | 直接使用 token 自带的原文 `t.text` |
| `stdlist.slice` 仅有数字 list 版本 | 对 `Fin list` / `str list` 切片会退化为数字 list，再写入对象即报“装的是数字，现在要塞进去一个对象” | 自行实现 `fin_keep` / `str_keep` 复制前缀 |
| 无 `&`、无函数原型、`RunC` 的第一个参数必须是单个字符串字面量 | 照搬 C 的写法无法编译 | 类实例本身即指针，去掉 `&`；P 先建立全表，无需原型；多行模板写成单条含 `\n` 的字面量 |
| 类型名编码计算过早 | 前向引用的类在 `add_def` 时尚未绑定 `Class`，函数名后缀被写成 `zunknown` | `type_code` 在槽未绑定时回退到槽中的名字（类名先登记、后绑定） |

第 3 段除“建立符号表”外，同时将 **define 展开**迁移至 P 版——否则 `pcc.p` 自身无法通过，
因为其开头一百余行 `define T_EOF 0` 均为宏（规则未变：一条 `define` 只在定义所在行展开一次，
被引用者必须写在前面，前向引用、自引用、互相引用均按错误报告）。

“重载决议”部分在第 4 段自然得到验证：C 版的类型推导与代码生成**合并于 `gen_expr` 之中**
（推导表达式类型的同时将其翻译为 C），因此调用点选中哪个重载，只需观察最终输出的 C 即可——
若选中其他重载，函数名后缀（`f_add_d_d` / `f_add_s`）随之不同，`-c` 输出一比较即会暴露。
打分规则（`conv_score`：精确匹配优先于单步放宽，单步放宽优先于变参兜底，同分视为歧义并报错）照录 C 版的规则表。

## 已知限制

- 无 `for` 循环，无闭包
- 变参仅支持 `*args`（接收后为裸 `list`，元素按数字读取）；不支持 `**kwargs`，不支持 `f(*lst)` 展开
- 类仅支持单继承，无访问控制；方法按静态类型派发，**无虚函数表**
- 裸 `list` 的元素按数字读取；如需按真实类型读取，应声明元素类型（`str list` / `int list list`）
- `dict` 的键只能是 `str` 或数字；无 `for` / `in`，遍历须通过 `dd.keys()` 取得 list 后按下标访问
- `dict` 的值类型仅在编译期检查，经裸 `dict` 形参传入错误类型时运行时不予拦截
- GC 为保守式标记-清除，可能在栈上误判而多保留少量对象（不会误释放）
- 网络只有 TCP 与 HTTP/1.1 的最小实现：服务端无 TLS、无 Keep-Alive 复用、单线程顺序处理连接；
  客户端有 TLS（OpenSSL）、能解 chunked，但无 HTTP/2、无 Cookie 罐、无压缩解码、不读代理环境变量
- 不做优化，优化交由后端 C 编译器完成
- 下标越界与除零不再 `exit(70)`，改为抛出 `Exception`；仅在全程未被捕获时输出一行日志并退出
