# libs.p —— 标准库巡礼
# 全部是 stdlib/ 下的 P 文件，没有一行写进编译器
import stdio as io;
import stdstr as st;
import stdmath as mt;
import stdlist as sl;
import stdrand as rd;
import stdtime as tm;
import stdbit as bt;
import stdhash as hh;
import stdbase as nb;

io.print("=== 字符串（stdstr.p）===");
str raw = "  Hello, P Lang  ";
io.print("原文：[" + raw + "]");
io.print("trim：[" + st.trim(raw) + "]");
io.print("upper：" + st.upper(st.trim(raw)));
io.print("首字母大写化：" + st.upper(st.sub(st.trim(raw), 0, 1)) + st.lower(st.sub(st.trim(raw), 1)));
io.print("长度 " + st.len(raw) + "，去掉空白后 " + st.len(st.trim(raw)));
io.print("找 \"P\" 在 " + st.find(raw, "P") + "，有 LANG 吗：" + st.contains(st.upper(raw), "LANG"));
io.print("替换：" + st.replace(st.trim(raw), " ", "_"));
io.print("反转：" + st.reverse("abcdef"));
io.print("补齐：[|" + st.pad_left("42", 6) + "|]");
io.print("解析：\"123\" + \"456\" = " + (st.to_int("123") + st.to_int("456")));
io.print("小数：" + st.to_float("3.14") * 2.0);

io.print("=== 列表（stdlist.p）===");
list nums = [5, 3, 9, 1, 7, 2];
sl.sort(nums, "up");
io.print("排序：");
io.print(nums);
io.print("sum=" + sl.sum(nums) + " avg=" + sl.avg(nums) + " max=" + sl.max(nums) + " min=" + sl.min(nums));
io.print("7 的下标：" + sl.index_of(nums, 7) + "，有 8 吗：" + sl.contains(nums, 8));
io.print("切片 [1,4)：");
io.print(sl.slice(nums, 1, 4));
sl.reverse(nums);
io.print("反转后：");
io.print(nums);
sl.append(nums, 11, 0);
sl.remove(nums, 9, 0);
io.print("头插 11、删掉 9：");
io.print(nums);

io.print("=== 数学（stdmath.p）===");
io.print("gcd(12,18)=" + mt.gcd(12, 18) + " lcm(4,6)=" + mt.lcm(4, 6) + " fact(6)=" + mt.fact(6));
io.print("2^16=" + mt.pow_int(2, 16) + " isqrt(1e6)=" + mt.isqrt(1000000));
io.print("is_prime(97)=" + mt.is_prime(97) + " is_prime(100)=" + mt.is_prime(100));
io.print("fib(30)=" + mt.fib(30) + "（迭代写法，瞬间出结果）");
io.print("sqrt(2)=" + mt.sqrt(2.0) + " pi=" + mt.pi());
io.print("sin(pi/6)=" + mt.sin(mt.pi() / 6.0) + " cos(pi/3)=" + mt.cos(mt.pi() / 3.0));
io.print("log(e^3)=" + mt.log(mt.exp(3.0)));
io.print("floor(-2.5)=" + mt.floor(-2.5) + " ceil(-2.5)=" + mt.ceil(-2.5) + " round(2.5)=" + mt.round(2.5));

io.print("=== 时间（stdtime.p）===");
int t = tm.now();
io.print("现在：" + tm.datetime(t) + " " + tm.weekday_name(t));
io.print("时间戳 " + t);
int t0 = tm.ticks();
int spin = 0;
int k = 0;
while(k < 2000000){
    spin = spin + k % 13;
    k = k + 1;
}
io.print("2M 次循环用了 " + tm.since(t0) + " ms");

io.print("=== 随机（stdrand.p，纯 P 的 MT19937）===");
list rng = rd.new();          # 不传种子：用时间的后几位做种子
int i = 0;
str line = "";
while(i < 10){
    line = line + rd.range(rng, 1, 100) + " ";
    i = i + 1;
}
io.print("10 个 1..100：" + line);
list deck = [1, 2, 3, 4, 5, 6, 7, 8];
rd.shuffle(rd.new(7), deck);
io.print("洗牌：");
io.print(deck);
io.print("同种子必然重现：" + (rd.next(rd.new(99)) == rd.next(rd.new(99))));
io.print("时间种子每次不同：" + (rd.next(rd.new()) != rd.next(rd.new())));

io.print("=== 位运算（stdbit.p）===");
io.print("12 & 10 = " + bt.band(12, 10) + "，12 | 10 = " + bt.bor(12, 10) + "，12 ^ 10 = " + bt.bxor(12, 10));
io.print("1 << 20 = " + bt.shl(1, 20) + "，255 里有 " + bt.popcount(255) + " 个 1");

io.print("=== 哈希（stdhash.p）===");
io.print("fnv1a(hello)=" + hh.fnv1a("hello") + " djb2=" + hh.djb2("hello") + " crc32=" + hh.crc32("hello"));
io.print("\"key\" 落在 8 个桶的第 " + hh.bucket("key", 8) + " 个");

io.print("=== 进制（stdbase.p）===");
io.print("255 = " + nb.to_bin(255) + " = " + nb.to_oct(255) + " = " + nb.to_hex(255) + " = 0x" + nb.to_hex_u(255));
io.print("36 进制的 255 是 \"" + nb.to_base(255, 36) + "\"，转回来 " + nb.from_base(nb.to_base(255, 36), 36));

io.print("=== 自测（stdtest.p）===");
int p = 0;
p = p + t_check("gcd(12,18) == 6", mt.gcd(12, 18) == 6);
p = p + t_check("upper 生效", st.upper("ab") == "AB");
p = p + t_check("isqrt 精确", mt.isqrt(144 * 144) == 144);
io.print("通过 " + p + " / 3");

# 自己的断言函数，不依赖 stdtest 也行
def int t_check(str name, bool cond){
    if(cond){
        io.print("  ok   " + name);
        return 1;
    }
    io.print("  FAIL " + name);
    return 0;
}
