# 矢量造型示例：路径 + 变换 + 填充 + 渐变 + 描边
#
#   ./pcc -o gui_shapes examples/gui_shapes.p && ./gui_shapes
#
# 这里的每个形状都是 stdlib/gui.p 里的 P 代码算出来的，没有任何像素级的 C 代码。

import stdio as io;
import gui as g;

G ui = g.open(640, 470, "P GUI 矢量造型");
g.theme_dark(ui);

int64 c_bg = g.rgb(22, 26, 34);
int64 c_bg2 = g.rgb(38, 46, 62);
int64 c_card = g.rgb(44, 54, 74);
int64 c_card2 = g.rgb(30, 38, 54);
int64 c_text = g.rgb(236, 240, 248);
int64 c_dim = g.rgb(150, 162, 184);
int64 c_gold = g.rgb(250, 190, 60);
int64 c_red = g.rgb(232, 78, 96);
int64 c_blue = g.rgb(78, 148, 240);
int64 c_green = g.rgb(64, 200, 150);

while (g.alive(ui) == true) {
    g.begin(ui);

    # 背景：整窗竖直渐变
    Pth bg = g.pth_rect(0, 0, g.width(ui), g.height(ui));
    g.fill_path_grad(ui, bg, 0, 0, 0, g.height(ui), c_bg, c_bg2);

    # 卡片：圆角 + 渐变
    Pth card = g.pth_rrect(24, 24, 592, 330, 18);
    g.fill_path_grad(ui, card, 24, 24, 24, 354, c_card, c_card2);
    g.stroke_path(ui, card, 1.5, g.rgba(120, 150, 200, 90));

    # 标题
    g.text(ui, 48, 44, "P 语言 · 矢量造型", 24, c_text);
    g.text(ui, 48, 78, "路径 / 变换 / 渐变 / 描边，全在 stdlib/gui.p 里", 14, c_dim);

    # 金色五角星
    Pth star = g.pth_star(92, 168, 34, 14, 5);
    g.fill_path(ui, star, c_gold);

    # 爱心：两段三次贝塞尔
    Pth heart = g.path();
    g.move_to(heart, 190, 200);
    g.cubic_to(heart, 190, 186, 172, 176, 160, 186);
    g.cubic_to(heart, 148, 196, 152, 216, 190, 232);
    g.cubic_to(heart, 228, 216, 232, 196, 220, 186);
    g.cubic_to(heart, 208, 176, 190, 186, 190, 200);
    g.close_path(heart);
    g.fill_path(ui, heart, c_red);

    # 仪表盘：底环 + 进度弧 + 中心文字
    g.stroke_path(ui, g.pth_circle(320, 175, 56), 12, g.rgba(255, 255, 255, 40));
    Pth arc = g.pth_arc_open(320, 175, 56, 140, 34);
    g.stroke_path(ui, arc, 12, c_green);
    g.text(ui, 296, 160, "68%", 22, c_text);

    # 旋转 45 度的方块
    Pth dia = g.pth_rect(400, 140, 56, 56);
    g.pth_rotate(dia, 45, 428, 168);
    g.fill_path(ui, dia, c_blue);

    # 三角（多边形）
    int64 list xs = [500, 540, 460];
    int64 list ys = [140, 196, 196];
    g.fill_path(ui, g.pth_poly(xs, ys), g.rgb(180, 120, 240));

    # 胶囊按钮：渐变 + 描边 + 文字
    Pth pill = g.pth_rrect(48, 268, 200, 48, 24);
    g.fill_path_grad(ui, pill, 48, 268, 248, 268, g.rgb(84, 156, 250), g.rgb(56, 108, 210));
    g.stroke_path(ui, pill, 1.0, g.rgba(255, 255, 255, 60));
    g.text(ui, 96, 280, "任意造型", 16, c_text);

    # 同一条路径：先按 1 倍画，再缩放 1.5 倍画
    Pth s2 = g.pth_star(430, 292, 26, 11, 6);
    g.fill_path(ui, s2, g.rgba(255, 255, 255, 70));
    g.pth_scale(s2, 1.6, 1.6, 430, 292);
    g.stroke_path(ui, s2, 2.0, c_gold);

    g.text(ui, 48, 382, "形状：pth_rect / pth_rrect / pth_circle / pth_arc / pth_star / pth_poly", 14, c_dim);
    g.text(ui, 48, 406, "填充：fill_path / fill_path_grad / stroke_path", 14, c_dim);
    g.text(ui, 48, 430, "变换：pth_shift / pth_scale / pth_rotate", 14, c_dim);

    g.end(ui);
    g.pump(ui);
}
