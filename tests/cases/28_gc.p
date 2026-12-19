import stdio as io;
import mem as m;

class Node {
    str name;
    Node next;
    def Node(str name) {
        self.name = name;
    }
}

def Node build(int64 n) {
    Node head = Node("0号");
    Node cur = head;
    int64 i = 1;
    while (i < n) {
        Node t = Node("节点" + i);
        cur.next = t;
        cur = t;
        i = i + 1;
    }
    return head;
}

io.print("这个程序带 GC 吗：" + m.is_gc_enabled());

# GC 模式下调 free_str 会被拦住（抛异常，不是 exit）
try {
    str s = "a" + "b";
    m.free_str(s);
    io.print("不该走到这");
} except Exception as e {
    io.print("拦住了：" + e.message);
}

# 阈值调小，逼着它在链表还在建的时候反复回收
m.gc_set_threshold(2048);

Node h = build(5000);
m.gc_collect();

int64 c = 0;
Node p = h;
while (p != NULL) {
    c = c + 1;
    p = p.next;
}
io.print("回收之后还活着 " + c + " 个节点");

Node q = h;
int64 k = 0;
while (k < 4999) {
    q = q.next;
    k = k + 1;
}
io.print("最后一个节点：" + q.name);
