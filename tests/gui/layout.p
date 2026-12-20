# GUI 回归：布局算术 + 命中测试 + 事件分发。需要 X11（用 xvfb-run 跑）。
# 结果都是确定性的：所有控件都给了固定尺寸，不依赖字体度量。

import stdio as io;
import gui as g;

G ui = g.open(600, 400, "gui-layout-test");
int64 root = g.root(ui);
g.set_pad(ui, root, 0);
g.set_gap(ui, root, 0);

# --- 1. 一行两个按钮，grow 1:3，剩余空间按比例分 ---
int64 row = g.row(ui, root);
g.set_align(ui, row, 0);
g.set_gap(ui, row, 0);
g.set_size(ui, row, 600, 50);
int64 a = g.button(ui, row, "a", "A");
int64 b = g.button(ui, row, "b", "B");
g.set_size(ui, a, 100, 50);
g.set_size(ui, b, 100, 50);
g.set_grow(ui, a, 1);
g.set_grow(ui, b, 3);

# --- 2. 一个输入框（固定 120x30）+ 一个 40 高的占位 ---
int64 col2 = g.col(ui, root);
g.set_align(ui, col2, 0);
g.set_size(ui, col2, 600, 90);
int64 e = g.entry(ui, col2, "txt", "");
g.set_size(ui, e, 120, 30);
int64 sp = g.spacer(ui, col2, 40);

g.layout(ui);

io.print("row  = " + ui.nodes[row].w + "x" + ui.nodes[row].h + " @" + ui.nodes[row].x + "," + ui.nodes[row].y);
io.print("a    = " + ui.nodes[a].w + "x" + ui.nodes[a].h + " @" + ui.nodes[a].x);
io.print("b    = " + ui.nodes[b].w + "x" + ui.nodes[b].h + " @" + ui.nodes[b].x);
io.print("col2 = " + ui.nodes[col2].w + "x" + ui.nodes[col2].h + " @" + ui.nodes[col2].x + "," + ui.nodes[col2].y);
io.print("entry= " + ui.nodes[e].w + "x" + ui.nodes[e].h + " @" + ui.nodes[e].x + "," + ui.nodes[e].y);
io.print("space= " + ui.nodes[sp].h);

# --- 3. 命中测试：按钮中心归按钮，空白处归容器 ---
io.print("hit a   = " + g.hit_name(ui, 50, 25));
io.print("hit b   = " + g.hit_name(ui, 250, 25));
io.print("hit col = " + g.hit_name(ui, 590, 380));

# --- 4. 事件分发：按下再抬起才算点击 ---
Ev d = Ev("down");
d.x = 50; d.y = 25;
g.dispatch(ui, d);
Ev u = Ev("up");
u.x = 50; u.y = 25;
g.dispatch(ui, u);
io.print("clicked a = " + g.clicked(ui, "a"));
io.print("clicked b = " + g.clicked(ui, "b"));

# 拖出去再抬起：不算点击
Ev d2 = Ev("down");
d2.x = 50; d2.y = 25;
g.dispatch(ui, d2);
ui.click_id = -1;
Ev u2 = Ev("up");
u2.x = 590; u2.y = 25;
g.dispatch(ui, u2);
io.print("drag away = " + g.clicked(ui, "a"));

# --- 5. 输入框：点进去、打字、退格 ---
Ev d3 = Ev("down");
d3.x = 20; d3.y = 65;
g.dispatch(ui, d3);
Ev u3 = Ev("up");
u3.x = 20; u3.y = 65;
g.dispatch(ui, u3);
io.print("focus is entry = " + (ui.focus == e));

Ev c1 = Ev("char");
c1.ch = 65;
g.dispatch(ui, c1);
Ev c2 = Ev("char");
c2.ch = 66;
g.dispatch(ui, c2);
Ev c3 = Ev("char");
c3.ch = 67;
g.dispatch(ui, c3);
io.print("typed = " + g.value_of(ui, "txt"));

Ev bs = Ev("key");
bs.key = 8;
g.dispatch(ui, bs);
io.print("after backspace = " + g.value_of(ui, "txt"));
io.print("changed 触发 = " + g.changed(ui, "txt"));

# --- 6. 换主题不炸、画一帧不出错 ---
g.theme_light(ui);
g.begin(ui);
g.render(ui);
g.end(ui);
io.print("theme bg = " + g.red_of(ui.c_bg));

g.close(ui);
io.print("done");
