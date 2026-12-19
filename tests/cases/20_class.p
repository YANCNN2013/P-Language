import stdio as io;

class Point {
    int64 x;
    int64 y;
    str label = "pt";

    def Point(int64 x, int64 y) {
        self.x = x;
        self.y = y;
    }

    def int64 dist2() {
        return self.x * self.x + self.y * self.y;
    }

    def void show() {
        io.print(self.label + "(" + self.x + ", " + self.y + ")");
    }

    def Point shifted(int64 dx) {
        return Point(self.x + dx, self.y);
    }
}

class Empty {
    def int64 seven() {
        return 7;
    }
}

Point p = Point(3, 4);
io.print("dist2 = " + p.dist2());
p.show();
Point q = p.shifted(1);
q.show();
io.print("同一个吗: " + (p == q));
io.print("距离平方一样吗: " + (p.dist2() == q.dist2()));

Point n = NULL;
if (n) {
    io.print("NULL 也是真");
} else {
    io.print("NULL 是假");
}

Empty e = Empty();
io.print("空类的方法: " + e.seven());
