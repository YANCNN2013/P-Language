# 内存管理：examples/gc.p
#   pcc examples/gc.p            → 带 GC（默认）
#   pcc --no-gc examples/gc.p    → 不带 GC，内存要自己 free
import stdio as io;
import mem as m;

io.print("=== 1. 现在是什么模式 ===");
io.print("is_gc_enabled() = " + m.is_gc_enabled());

io.print("");
io.print("=== 2. 造一堆垃圾，看堆涨不涨 ===");
m.gc_set_threshold(65536);        # 攒 64 KiB 就回收一次（默认 32 MiB）

int64 i = 0;
while (i < 20000) {
    str s = "临时字符串 " + i;     # 每轮都是新的堆字符串，用完就没人要了
    i = i + 1;
}
io.print("造完 2 万个，现在堆上活着 " + m.gc_live_bytes() + " 字节");
io.print("峰值 " + m.gc_peak_bytes() + " 字节，一共回收 " + m.gc_runs() + " 次");

io.print("");
io.print("=== 3. 活着的对象不会被收走 ===");

class Node {
    str name;
    Node next;
    def Node(str name) {
        self.name = name;
    }
}

def Node build(int64 n) {
    Node head = Node("头");
    Node cur = head;
    int64 k = 1;
    while (k < n) {
        Node t = Node("第" + k + "个");
        cur.next = t;
        cur = t;
        k = k + 1;
    }
    return head;
}

Node h = build(1000);
m.gc_collect();                   # 手动来一次，链表必须原封不动
int64 c = 0;
Node p = h;
while (p != NULL) {
    c = c + 1;
    p = p.next;
}
io.print("强制回收一次之后，链表还有 " + c + " 个节点");

io.print("");
io.print("=== 4. GC 模式下不许手动 free ===");
try {
    str s = "a" + "b";
    m.free_str(s);
} except Exception as e {
    io.print("抛了个异常：" + e.message);
}

io.print("");
io.print("=== 5. 手动模式该怎么写 ===");
if (m.is_gc_enabled()) {
    io.print("（这段只有 --no-gc 才有意义，现在跳过）");
} else {
    str a = "abc" + "def";
    str b = "静态字面量" + "也不归 GC 管";
    m.free_str(a);
    io.print("free 之后堆上只剩 " + m.gc_live_bytes() + " 字节");
    m.free_str(b);
}
