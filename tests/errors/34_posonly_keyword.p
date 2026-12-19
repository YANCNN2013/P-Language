def int64 f(int64 a, int64 b = 2, /) { return a + b; }
int64 x = f(1, b=3);
