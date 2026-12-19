# stdrand：MT19937，先用官方测例卡住算法，再看行为
import stdio as io;
import stdrand as rd;
import stdlist as sl;

# 种子 5489 的前 5 个输出（MT19937 官方测例）
list m = rd.new(5489);
io.print(rd.next32(m) + " " + rd.next32(m) + " " + rd.next32(m) + " " + rd.next32(m) + " " + rd.next32(m));

# 同种子必须复现
io.print("reproduce: " + (rd.next32(rd.new(42)) == rd.next32(rd.new(42))));

# 掷骰子
list rng = rd.new(2026);
str line = "";
int i = 0;
while(i < 10){
    line = line + rd.range(rng, 1, 6) + " ";
    i = i + 1;
}
io.print("dice: " + line);

io.print("next in range: " + (rd.next(rd.new(1)) >= 0 and rd.next(rd.new(1)) <= 32767));
io.print("range clamps: " + (rd.range(rd.new(1), 5, 3) >= 3 and rd.range(rd.new(1), 5, 3) <= 5));
io.print("float01: " + (rd.float01(rd.new(2)) >= 0.0 and rd.float01(rd.new(2)) < 1.0));

list d = [1, 2, 3, 4, 5];
rd.shuffle(rd.new(7), d);
io.print("sum after shuffle: " + sl.sum(d));
io.print("pick in range: " + (rd.pick(rd.new(9), d) >= 1));

# 时间种子：同一次运行里连着开两条流也必须不一样
list a = rd.new();
list b = rd.new();
io.print("time seed differs: " + (rd.next(a) != rd.next(b)));

# 1000 次的分布检查（0..9 各出现次数应该都在 60..140 之间）
list hits = [0,0,0,0,0,0,0,0,0,0];
list dist = rd.new(7);
i = 0;
while(i < 1000){
    int v = rd.range(dist, 0, 9);
    hits[v] = hits[v] + 1;
    i = i + 1;
}
bool even = true;
i = 0;
while(i < 10){
    if(hits[i] < 60 or hits[i] > 140){
        even = false;
    }
    i = i + 1;
}
io.print("distribution ok: " + even);
