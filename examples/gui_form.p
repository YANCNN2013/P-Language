# 表单示例：面板 + 输入框 + 复选框 + 按钮 + 主题切换 + 拉伸重排
#
#   ./pcc -o gui_form examples/gui_form.p && ./gui_form
#
# 这里没有一行 Win32/X11 的代码：窗口、控件、布局、事件全在 stdlib/gui.p。

import stdio as io;
import gui as g;

G ui = g.open(520, 430, "P GUI 表单");

int64 root = g.root(ui);
g.set_gap(ui, root, 12);

g.title(ui, root, "注册");
g.label(ui, root, "输入框可打字，回车提交；窗口可拉伸。");

# ---- 表单面板：grow=1，把剩下的高度都吃掉 ----
int64 form = g.panel(ui, root);
g.set_grow(ui, form, 1);

int64 r1 = g.row(ui, form);
g.set_size(ui, r1, 0, 32);
g.label(ui, r1, "用户名");
g.entry(ui, r1, "user", "");
g.set_grow(ui, g.find(ui, "user"), 1);

int64 r2 = g.row(ui, form);
g.set_size(ui, r2, 0, 32);
g.label(ui, r2, "密码");
g.entry(ui, r2, "pass", "");
g.set_grow(ui, g.find(ui, "pass"), 1);

g.check(ui, form, "agree", "我已阅读并同意条款");
g.check(ui, form, "news", "订阅更新（可选）");

int64 bar = g.row(ui, form);
g.set_gap(ui, bar, 10);
g.button(ui, bar, "ok", "提交");
g.button(ui, bar, "clear", "清空");

g.named_label(ui, form, "status", "状态：等待输入");

# ---- 页脚：主题切换 ----
int64 foot = g.row(ui, root);
g.set_gap(ui, foot, 10);
g.button(ui, foot, "dark", "深色主题");
g.button(ui, foot, "light", "浅色主题");

while (g.alive(ui) == true) {
    g.tick(ui);

    if (g.clicked(ui, "ok") == true) {
        str u = g.value_of(ui, "user");
        if (u == "") {
            g.set_text(ui, "status", "状态：用户名不能为空");
        }
        elif (g.checked_of(ui, "agree") == false) {
            g.set_text(ui, "status", "状态：请先勾选条款");
        }
        else {
            g.set_text(ui, "status", "状态：欢迎，" + u + "！");
        }
    }

    if (g.clicked(ui, "clear") == true) {
        g.set_value(ui, "user", "");
        g.set_value(ui, "pass", "");
        g.set_checked(ui, "agree", false);
        g.set_text(ui, "status", "状态：已清空");
    }

    if (g.clicked(ui, "dark") == true) { g.theme_dark(ui); }
    if (g.clicked(ui, "light") == true) { g.theme_light(ui); }

    if (g.submitted(ui, "user") == true or g.submitted(ui, "pass") == true) {
        g.set_text(ui, "status", "状态：回车提交了");
    }

    g.begin(ui);
    g.render(ui);
    g.end(ui);
    g.sleep(12);
}
io.print("窗口已关闭");
