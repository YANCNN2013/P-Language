# 自绘控件示例：控件树负责"摆在哪"，自绘函数负责"长什么样"
#
#   ./pcc -o gui_gauge examples/gui_gauge.p && ./gui_gauge
#
# canvas() 只占位、不绘制；它给的矩形由 node_* 取出来，用户在自己的帧循环里
# 用矢量层任意画。这就是 P 版的 "paintEvent"——没有继承，只有"占位 + 绘制"。

import stdio as io;
import gui as g;

G ui = g.open(600, 430, "P GUI 自绘控件");
g.theme_dark(ui);

int64 value = 68;         # 仪表盘读数（0..100）
int64 rounded = 1;        # 是否圆头

int64 root = g.root(ui);
g.set_gap(ui, root, 12);

g.title(ui, root, "自绘控件");
g.label(ui, root, "灰色方块是 canvas，里面的东西由 P 代码逐笔画出来。");

int64 body = g.row(ui, root);
g.set_grow(ui, body, 1);
g.set_gap(ui, body, 16);

int64 dial = g.canvas(ui, body, "dial");
g.set_size(ui, dial, 260, 260);

int64 side = g.col(ui, body);
g.set_grow(ui, side, 1);
g.set_gap(ui, side, 10);
g.named_label(ui, side, "read", "读数：68");
g.button(ui, side, "less", "- 5");
g.button(ui, side, "more", "+ 5");
g.button(ui, side, "cap", "圆头 / 平头");

int64 foot = g.row(ui, root);
g.set_gap(ui, foot, 10);
g.button(ui, foot, "dark", "深色主题");
g.button(ui, foot, "light", "浅色主题");

while (g.alive(ui) == true) {
    g.tick(ui);

    if (g.clicked(ui, "less") == true){
        value = value - 5;
        if (value < 0){ value = 0; }
        g.set_text(ui, "read", "读数：" + value);
    }
    if (g.clicked(ui, "more") == true){
        value = value + 5;
        if (value > 100){ value = 100; }
        g.set_text(ui, "read", "读数：" + value);
    }
    if (g.clicked(ui, "cap") == true){ rounded = 1 - rounded; }
    if (g.clicked(ui, "dark") == true){ g.theme_dark(ui); }
    if (g.clicked(ui, "light") == true){ g.theme_light(ui); }

    g.begin(ui);
    g.render(ui);

    # ---- 自绘：仪表盘 ----
    int64 cx = g.x_of(ui, "dial") + g.w_of(ui, "dial") // 2;
    int64 cy = g.y_of(ui, "dial") + g.h_of(ui, "dial") // 2;
    int64 r = 90;

    g.stroke_path(ui, g.pth_circle(cx, cy, r), 16, g.shade(ui.c_surface2, 8));
    double a1 = -220.0 + 260.0 * value / 100.0;
    g.stroke_path(ui, g.pth_arc_open(cx, cy, r, -220, a1), 16, ui.c_accent);

    if (rounded == 1){
        double rad = a1 * 3.14159265 / 180.0;
        double px = cx + r * g.cosd(a1);
        double py = cy + r * g.sind(a1);
        g.fill_path(ui, g.pth_circle(px, py, 8), ui.c_accent);
    }

    Pth tick = g.path();
    int64 i = 0;
    while (i <= 10){
        double a = -220.0 + 260.0 * i / 10.0;
        double c = g.cosd(a);
        double s = g.sind(a);
        g.move_to(tick, cx + (r - 26) * c, cy + (r - 26) * s);
        g.line_to(tick, cx + (r - 18) * c, cy + (r - 18) * s);
        i = i + 1;
    }
    g.stroke_path(ui, tick, 2.0, ui.c_dim);

    str txt = "" + value;
    int64 tw = g.text_w(ui, txt, 30);
    g.text(ui, cx - tw // 2, cy - 22, txt, 30, ui.c_text);

    g.end(ui);
    g.pump(ui);
}
