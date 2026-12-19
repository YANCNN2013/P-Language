import stdio as io;
class Point {
    int64 x;
    def Point(int64 x) { self.x = x; }
}
try {
    io.print("a");
} except Point as e {
    io.print("b");
}
