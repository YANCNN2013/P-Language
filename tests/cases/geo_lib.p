import stdmath as m;

# 这个文件是个库：里面除了 def，还可以写 class。
# 主程序 import geo_lib 之后，"Vec" 这个类型就能直接用了（类名整个程序唯一）。

class Vec {
    double x;
    double y;

    def Vec(double x, double y) {
        self.x = x;
        self.y = y;
    }

    def double len() {
        return m.sqrt(self.x * self.x + self.y * self.y);
    }

    def Vec add(Vec o) {
        return Vec(self.x + o.x, self.y + o.y);
    }

    def str tostr() {
        return "Vec(" + self.x + ", " + self.y + ")";
    }
}
