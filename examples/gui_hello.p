# 最小的窗口：开窗 → 放几个控件 → 循环收事件 + 画
#
#   ./pcc -o gui_hello examples/gui_hello.p && ./gui_hello
#
# Windows 链接 gdi32/user32，Linux 链接 X11/Xft，pcc 会自动补上，不用管。

import stdio as io;
import gui as g;

G ui = g.open(420, 220, "P GUI 你好");

int64 root = g.root(ui);
g.title(ui, root, "你好，P");
g.label(ui, root, "这是用 P 语言写的窗口，不是 C：");
g.label(ui, root, "控件树、布局、主题、事件分发都在 stdlib/gui.p 里。");

int64 close_btn = g.button(ui, root, "close", "关闭");

while (g.alive(ui) == true) {
    g.tick(ui);
    if (g.clicked(ui, "close") == true) { g.close(ui); }
    if (g.alive(ui) == true) {
        g.begin(ui);
        g.render(ui);
        g.end(ui);
    }
    g.sleep(12);
}
io.print("窗口已关闭");
