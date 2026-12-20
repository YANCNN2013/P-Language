# stdlib/gui.p —— 图形界面（Win32 / X11 双后端）
#
# 这一层是"系统胶水"：建窗、换帧、收消息、逐像素填充、贴字。每件都只有一个
# RunC，里面是几行 C。窗口里的一切（控件树、布局、主题、事件分发、状态机）
# 都在下面的 P 代码里。
#
# 像素格式：0xAARRGGBB 的 32 位整数，内存里按 B,G,R,A 排。Win32 的 32bpp DIB
# 与 X11 的 ZPixmap(LSBFirst, 0xff0000/0xff00/0xff) 都是这个排法，所以一份
# 画布两边通用。
#
# 用法：
#   import gui as g;
#   G ui = g.open(760, 520, "标题");
#   while (g.alive(ui)) {
#       g.begin(ui);
#       g.rect(ui, 20, 20, 120, 40, g.rgb(60, 120, 220));
#       g.text(ui, 30, 30, "你好", 16, g.rgb(255, 255, 255));
#       g.end(ui);
#       g.pump(ui);
#   }
#   g.close(ui);

import stdio as io;
import stdlist as sl;
import stdstr as ss;
import stdmath as sm;
import sys as sy;

# ---------------------------------------------------------------- 颜色

def int64 rgb(int64 r, int64 g_, int64 b){
    return 4278190080 + r * 65536 + g_ * 256 + b;
}

def int64 rgba(int64 r, int64 g_, int64 b, int64 a){
    return a * 16777216 + r * 65536 + g_ * 256 + b;
}

def int64 alpha_of(int64 c){ return c // 16777216; }
def int64 red_of(int64 c){ return (c // 65536) % 256; }
def int64 green_of(int64 c){ return (c // 256) % 256; }
def int64 blue_of(int64 c){ return c % 256; }

# 把一个颜色按比例调亮（p > 0）或调暗（p < 0），p 取 -100..100
def int64 shade(int64 c, int64 p){
    int64 r = red_of(c);
    int64 g_ = green_of(c);
    int64 b = blue_of(c);
    if(p > 0){
        r = r + (255 - r) * p // 100;
        g_ = g_ + (255 - g_) * p // 100;
        b = b + (255 - b) * p // 100;
    } else {
        r = r + r * p // 100;
        g_ = g_ + g_ * p // 100;
        b = b + b * p // 100;
    }
    return rgb(r, g_, b);
}

# ---------------------------------------------------------------- 事件

class Ev {
    str kind;      # move / down / up / wheel / key / char / resize / close
    int64 x;
    int64 y;
    int64 key;     # 键码：方向键是 37..40，退格 8，回车 13，删除 46
    int64 ch;      # 字符事件里的码点
    int64 wheel;   # 滚轮：上正下负
    def Ev(str k){ self.kind = k; self.x = 0; self.y = 0; self.key = 0; self.ch = 0; self.wheel = 0; }
}

# 一帧里登记下来、换帧时统一贴上去的文字
class Txt {
    int64 x;
    int64 y;
    int64 size;
    int64 color;
    str s;
    def Txt(int64 x, int64 y, int64 size, int64 color, str s){
        self.x = x; self.y = y; self.size = size; self.color = color; self.s = s;
    }
}

# ---------------------------------------------------------------- 控件

# 一个通用节点。P 没有虚函数、list 也要求元素同型，所以控件不做继承树，
# 统一用 kind 字符串分派（跟自举版语法树的 Nd 一个路子）。
class W {
    int64 idx;        # 自己在 ui.nodes 里的下标
    str name;         # 用户给的名字（按钮/输入框靠它找）
    str kind;         # row / col / label / button / entry / check / panel / spacer / scroll
    int64 parent;     # 父节点下标，-1 为根
    int64 list kids;

    str text;
    str value;
    int64 checked;

    int64 x;
    int64 y;
    int64 w;
    int64 h;

    int64 fw;        # 固定宽（0 = 由内容决定）
    int64 fh;
    int64 grow;      # 弹性系数（0 = 不参与分配剩余空间）
    int64 align;     # 0 靠前 1 居中 2 靠后 3 拉伸
    int64 pad;       # 容器内边距
    int64 gap;       # 子控件间距
    int64 scroll;    # 滚动偏移（scroll 容器用）

    int64 visible;
    int64 enabled;
    int64 hover;
    int64 press;

    def W(str k){
        self.kind = k; self.name = ""; self.parent = -1; self.kids = [];
        self.text = ""; self.value = ""; self.checked = 0;
        self.x = 0; self.y = 0; self.w = 0; self.h = 0;
        self.fw = 0; self.fh = 0; self.grow = 0; self.align = 3;
        self.pad = 0; self.gap = 0; self.scroll = 0;
        self.visible = 1; self.enabled = 1; self.hover = 0; self.press = 0;
    }
}

# ---------------------------------------------------------------- 界面

class G {
    static G cur;

    int64 w;
    int64 h;
    str title;

    int64 win;     # HWND / Window
    int64 dpy;     # Display*
    int64 buf;     # 画布：Win32 是 DIB 的 bits，X11 是 XImage 的数据区
    int64 ximg;    # XImage*（Windows 上没用）
    int64 pix;     # Pixmap（X11 后台缓冲）
    int64 xdraw;   # XftDraw*
    int64 hdc;     # 窗口 DC
    int64 mdc;     # 内存 DC
    int64 hbmp;
    int64 gctx;    # GC
    int64 alive;
    int64 scale;   # 界面缩放（1 = 100%）

    Ev list q;         # 待处理事件
    Txt list texts;    # 本帧文字
    int64 list fonts;  # 字号缓存
    int64 list fhand;  # 对应的字体句柄

    W list nodes;      # 控件池，下标即 id
    int64 root;        # 根容器下标
    int64 focus;       # 键盘焦点（下标，-1 为无）
    int64 hover_id;
    int64 press_id;
    int64 click_id;    # 这一帧被点到的控件（下标，-1 为无）
    int64 change_id;   # 这一帧值发生变化的控件
    int64 key_id;      # 这一帧收到回车的控件
    int64 clip_x;      # 当前裁剪矩形
    int64 clip_y;
    int64 clip_w;
    int64 clip_h;
    int64 mx;
    int64 my;

    # 主题
    int64 c_bg;
    int64 c_surface;
    int64 c_surface2;
    int64 c_border;
    int64 c_text;
    int64 c_dim;
    int64 c_accent;
    int64 c_on_accent;
    int64 c_sel;
    int64 fs;
    int64 fs_title;
    int64 radius;

    def G(){ self.q = []; self.texts = []; self.fonts = []; self.fhand = []; self.nodes = []; }
}

# ---------------------------------------------------------------- 主题

def void theme_dark(G ui){
    ui.c_bg       = rgb(22, 24, 29);
    ui.c_surface  = rgb(38, 41, 48);
    ui.c_surface2 = rgb(48, 52, 61);
    ui.c_border   = rgb(66, 70, 80);
    ui.c_text     = rgb(230, 232, 236);
    ui.c_dim      = rgb(150, 155, 165);
    ui.c_accent   = rgb(74, 144, 226);
    ui.c_on_accent= rgb(255, 255, 255);
    ui.c_sel      = rgb(40, 70, 110);
    ui.fs         = 15;
    ui.fs_title   = 20;
    ui.radius     = 6;
}

def void theme_light(G ui){
    ui.c_bg       = rgb(247, 248, 250);
    ui.c_surface  = rgb(255, 255, 255);
    ui.c_surface2 = rgb(238, 240, 244);
    ui.c_border   = rgb(208, 212, 220);
    ui.c_text     = rgb(28, 30, 34);
    ui.c_dim      = rgb(110, 116, 126);
    ui.c_accent   = rgb(46, 116, 210);
    ui.c_on_accent= rgb(255, 255, 255);
    ui.c_sel      = rgb(214, 230, 250);
    ui.fs         = 15;
    ui.fs_title   = 20;
    ui.radius     = 6;
}

# ---------------------------------------------------------------- 建窗 / 关窗

def G open(int64 w, int64 h, str title){
    G ui = G();
    ui.w = w;
    ui.h = h;
    ui.title = title;
    ui.alive = 1;
    ui.root = -1;
    ui.focus = -1;
    ui.hover_id = -1;
    ui.press_id = -1;
    ui.click_id = -1;
    ui.change_id = -1;
    ui.key_id = -1;
    ui.clip_x = 0;
    ui.clip_y = 0;
    ui.clip_w = 0;
    ui.clip_h = 0;
    ui.mx = -1;
    ui.my = -1;
    ui.scale = 1;
    theme_dark(ui);

    int64 win = 0;
    int64 buf = 0;
    int64 dpy = 0;
    int64 hdc = 0;
    int64 mdc = 0;
    int64 hbmp = 0;
    int64 ximg = 0;
    int64 pix = 0;
    int64 gctx = 0;
    int64 xdraw = 0;
    RunC("""
#ifdef _WIN32
  HINSTANCE hi = GetModuleHandleA(0);
  static int reg = 0;
  if (!reg) {
    WNDCLASSEXW wc;
    memset(&wc, 0, sizeof wc);
    wc.cbSize = sizeof wc;
    wc.style = CS_HREDRAW | CS_VREDRAW | CS_OWNDC;
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = hi;
    wc.hCursor = LoadCursor(0, IDC_ARROW);
    wc.hbrBackground = 0;
    wc.lpszClassName = L"P_GuiWindow";
    RegisterClassExW(&wc);
    reg = 1;
  }
  RECT rc;
  rc.left = 0; rc.top = 0; rc.right = (LONG)p_rc_w; rc.bottom = (LONG)p_rc_h;
  AdjustWindowRect(&rc, WS_OVERLAPPEDWINDOW, 0);
  /* 鏍囬鏄?UTF-8锛屽厛杞垚 UTF-16 鍐嶄氦缁欏瀛楃 API锛屽惁鍒欎腑鏂囦細鍙樹贡鐮?*/
  int tn = MultiByteToWideChar(CP_UTF8, 0, p_rc_title, -1, 0, 0);
  wchar_t *wt = (wchar_t *)malloc(sizeof(wchar_t) * (tn > 0 ? tn : 1));
  if (tn > 0) { MultiByteToWideChar(CP_UTF8, 0, p_rc_title, -1, wt, tn); } else { wt[0] = 0; }
  HWND hwnd = CreateWindowExW(0, L"P_GuiWindow", wt,
                              WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
                              rc.right - rc.left, rc.bottom - rc.top,
                              0, 0, hi, 0);
  free(wt);
  if (!hwnd) { p_rc_win = 0; p_rc_buf = 0; goto p_gui_open_end; }
  ShowWindow(hwnd, SW_SHOW);
  UpdateWindow(hwnd);
  HDC wdc = GetDC(hwnd);
  HDC mdc = CreateCompatibleDC(wdc);
  BITMAPINFO bi;
  memset(&bi, 0, sizeof bi);
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = (LONG)p_rc_w;
  bi.bmiHeader.biHeight = -(LONG)p_rc_h;
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  void *bits = 0;
  HBITMAP bmp = CreateDIBSection(wdc, &bi, DIB_RGB_COLORS, &bits, 0, 0);
  SelectObject(mdc, bmp);
  SetBkMode(mdc, TRANSPARENT);
  SetGraphicsMode(mdc, GM_ADVANCED);
  p_rc_win = (long long)(size_t)hwnd;
  p_rc_hdc = (long long)(size_t)wdc;
  p_rc_mdc = (long long)(size_t)mdc;
  p_rc_hbmp = (long long)(size_t)bmp;
  p_rc_buf = (long long)(size_t)bits;
#else
  Display *d = XOpenDisplay(0);
  if (!d) { p_rc_win = 0; p_rc_buf = 0; goto p_gui_open_end; }
  int scr = DefaultScreen(d);
  Window root = RootWindow(d, scr);
  Window win = XCreateSimpleWindow(d, root, 0, 0, (unsigned)p_rc_w, (unsigned)p_rc_h,
                                   0, 0, 0);
  XSelectInput(d, win, ExposureMask | KeyPressMask | KeyReleaseMask |
                       ButtonPressMask | ButtonReleaseMask | PointerMotionMask |
                       StructureNotifyMask | FocusChangeMask);
  XStoreName(d, win, p_rc_title);
  Atom del = XInternAtom(d, "WM_DELETE_WINDOW", False);
  XSetWMProtocols(d, win, &del, 1);
  XMapWindow(d, win);
  XFlush(d);
  void *mem = malloc((size_t)p_rc_w * (size_t)p_rc_h * 4);
  memset(mem, 0, (size_t)p_rc_w * (size_t)p_rc_h * 4);
  XImage *im = XCreateImage(d, DefaultVisual(d, scr), 24, ZPixmap, 0, (char *)mem,
                            (unsigned)p_rc_w, (unsigned)p_rc_h, 32, 0);
  Pixmap px = XCreatePixmap(d, win, (unsigned)p_rc_w, (unsigned)p_rc_h, 24);
  GC gc = XCreateGC(d, px, 0, 0);
  XftDraw *xd = XftDrawCreate(d, px, DefaultVisual(d, scr), DefaultColormap(d, scr));
  p_rc_dpy = (long long)(size_t)d;
  p_rc_win = (long long)(size_t)win;
  p_rc_ximg = (long long)(size_t)im;
  p_rc_buf = (long long)(size_t)mem;
  p_rc_pix = (long long)(size_t)px;
  p_rc_gctx = (long long)(size_t)gc;
  p_rc_xdraw = (long long)(size_t)xd;
#endif
  p_gui_open_end: ;
""", : "=r" win, "=r" buf, "=r" dpy, "=r" hdc, "=r" mdc, "=r" hbmp, "=r" ximg, "=r" pix, "=r" gctx, "=r" xdraw : "r" w, "r" h, "r" title);
    ui.win = win; ui.buf = buf; ui.dpy = dpy; ui.hdc = hdc; ui.mdc = mdc;
    ui.hbmp = hbmp; ui.ximg = ximg; ui.pix = pix; ui.gctx = gctx; ui.xdraw = xdraw;

    if(ui.win == 0){
        ui.alive = 0;
        return ui;
    }
    G.cur = ui;
    return ui;
}

def void close(G ui){
    if(ui.win != 0){
        RunC("""
#ifdef _WIN32
  HWND hwnd = (HWND)(size_t)%[win];
  if (%[mdc]) { DeleteDC((HDC)(size_t)%[mdc]); }
  if (%[hbmp]) { DeleteObject((HGDIOBJ)(size_t)%[hbmp]); }
  if (hwnd) { ReleaseDC(hwnd, (HDC)(size_t)%[hdc]); DestroyWindow(hwnd); }
#else
  Display *d = (Display *)(size_t)%[dpy];
  if (d) {
    if (%[xdraw]) { XftDrawDestroy((XftDraw *)(size_t)%[xdraw]); }
    if (%[ximg]) { XDestroyImage((XImage *)(size_t)%[ximg]); }
    if (%[pix]) { XFreePixmap(d, (Pixmap)(size_t)%[pix]); }
    if (%[win]) { XDestroyWindow(d, (Window)(size_t)%[win]); }
    XFlush(d);
    XCloseDisplay(d);
  }
#endif
""", : : [win] "r" (ui.win), [dpy] "r" (ui.dpy), [mdc] "r" (ui.mdc), [hbmp] "r" (ui.hbmp), [hdc] "r" (ui.hdc), [ximg] "r" (ui.ximg), [pix] "r" (ui.pix), [xdraw] "r" (ui.xdraw));
        ui.win = 0;
    }
    ui.alive = 0;
}

def bool alive(G ui){
    if(ui.alive != 0){ return true; }
    return false;
}

def void set_title(G ui, str s){
    RunC("""
#ifdef _WIN32
  int wn = MultiByteToWideChar(CP_UTF8, 0, %[s], -1, 0, 0);
  wchar_t *ws = (wchar_t *)malloc(sizeof(wchar_t) * (wn > 0 ? wn : 1));
  if (wn > 0) { MultiByteToWideChar(CP_UTF8, 0, %[s], -1, ws, wn); } else { ws[0] = 0; }
  SetWindowTextW((HWND)(size_t)%[win], ws);
  free(ws);
#else
  Display *d = (Display *)(size_t)%[dpy];
  if (d) { XStoreName(d, (Window)(size_t)%[win], %[s]); XFlush(d); }
#endif
""", : : [win] "r" (ui.win), [dpy] "r" (ui.dpy), "r" s);
    ui.title = s;
    return NULL;
}

# 睡一会儿，别把 CPU 跑满
def void sleep(int64 ms){
    RunC("""
#ifdef _WIN32
  Sleep((DWORD)%[ms]);
#else
  struct timespec ts;
  ts.tv_sec = (time_t)(%[ms] / 1000);
  ts.tv_nsec = (long)((%[ms] % 1000) * 1000000);
  nanosleep(&ts, 0);
#endif
""", : : "r" ms);
    return NULL;
}

# ---------------------------------------------------------------- 一帧的起止

def void begin(G ui){
    ui.texts = [];
    clear(ui, ui.c_bg);
    return NULL;
}

def void clear(G ui, int64 color){
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long n = %[sw] * %[sh];
  unsigned int *p = (unsigned int *)b;
  unsigned int c = (unsigned int)%[color];
  long long i = 0;
  for (i = 0; i < n; i++) { p[i] = c; }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" color);
    return NULL;
}

def void end(G ui){
    # 1) 把形状刷进后台缓冲
    RunC("""
#ifdef _WIN32
  /* 形状直接画在 DIB 上，这里不用做事 */
#else
  Display *d = (Display *)(size_t)%[dpy];
  if (d && %[ximg] && %[pix]) {
    XPutImage(d, (Pixmap)(size_t)%[pix], (GC)(size_t)%[gctx],
              (XImage *)(size_t)%[ximg], 0, 0, 0, 0, (unsigned)%[sw], (unsigned)%[sh]);
  }
#endif
""", : : [dpy] "r" (ui.dpy), [ximg] "r" (ui.ximg), [pix] "r" (ui.pix), [gctx] "r" (ui.gctx), [sw] "r" (ui.w), [sh] "r" (ui.h));

    # 2) 贴文字（X11 要画在 pixmap 上，Win32 画在 DIB 上）
    int64 i = 0;
    while(i < sl.len(ui.texts)){
        Txt t = ui.texts[i];
        int64 fh = font_for(ui, t.size);
        text_at(ui, t.x, t.y, t.s, t.size, t.color, fh);
        i = i + 1;
    }
    ui.texts = [];

    # 3) 一次性送屏
    RunC("""
#ifdef _WIN32
  HWND hwnd = (HWND)(size_t)%[win];
  if (hwnd) {
    HDC wdc = (HDC)(size_t)%[hdc];
    HDC mdc = (HDC)(size_t)%[mdc];
    if (wdc && mdc) { BitBlt(wdc, 0, 0, (int)%[sw], (int)%[sh], mdc, 0, 0, SRCCOPY); }
  }
#else
  Display *d = (Display *)(size_t)%[dpy];
  if (d) {
    XCopyArea(d, (Pixmap)(size_t)%[pix], (Window)(size_t)%[win], (GC)(size_t)%[gctx],
              0, 0, (unsigned)%[sw], (unsigned)%[sh], 0, 0);
    XFlush(d);
  }
#endif
""", : : [win] "r" (ui.win), [hdc] "r" (ui.hdc), [mdc] "r" (ui.mdc), [sw] "r" (ui.w), [sh] "r" (ui.h), [dpy] "r" (ui.dpy), [pix] "r" (ui.pix), [gctx] "r" (ui.gctx));
    return NULL;
}

# ---------------------------------------------------------------- 画形状

def void rect(G ui, int64 x, int64 y, int64 w, int64 h, int64 color){
    if(w <= 0 or h <= 0){ return NULL; }
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  long long x0 = %[x], y0 = %[y], x1 = %[x] + %[w], y1 = %[y] + %[h];
  if (x0 < 0) { x0 = 0; }
  if (y0 < 0) { y0 = 0; }
  if (x1 > sw) { x1 = sw; }
  if (y1 > sh) { y1 = sh; }
  if (x0 >= x1 || y0 >= y1) { return; }
  unsigned int c = (unsigned int)%[color];
  long long yy = y0;
  for (yy = y0; yy < y1; yy++) {
    unsigned int *p = (unsigned int *)(b + (yy * sw + x0) * 4);
    long long xx = x0;
    for (xx = x0; xx < x1; xx++) { *p++ = c; }
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" x, "r" y, "r" w, "r" h, "r" color);
    return NULL;
}

# 圆角矩形：四个角各画一段圆弧，中间两块补齐
def void rrect(G ui, int64 x, int64 y, int64 w, int64 h, int64 r, int64 color){
    if(w <= 0 or h <= 0){ return NULL; }
    if(r <= 0){ rect(ui, x, y, w, h, color); return NULL; }
    if(r * 2 > w){ r = w // 2; }
    if(r * 2 > h){ r = h // 2; }
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  unsigned int c = (unsigned int)%[color];
  long long X = %[x], Y = %[y], W = %[w], H = %[h], R = %[r];
  long long yy = 0, xx = 0;
  long long dx = 0, dy = 0;
  /* 中间两条矩形 */
  long long cx0 = X + R, cx1 = X + W - R;
  long long cy0 = Y + R, cy1 = Y + H - R;
  if (cx1 > cx0) {
    for (yy = Y; yy < cy0; yy++) {
      if (yy < 0 || yy >= sh) { continue; }
      long long a = cx0 < 0 ? 0 : cx0, z = cx1 > sw ? sw : cx1;
      if (a < z) { unsigned int *p = (unsigned int *)(b + (yy * sw + a) * 4); for (xx = a; xx < z; xx++) { *p++ = c; } }
    }
    for (yy = cy1; yy < Y + H; yy++) {
      if (yy < 0 || yy >= sh) { continue; }
      long long a = cx0 < 0 ? 0 : cx0, z = cx1 > sw ? sw : cx1;
      if (a < z) { unsigned int *p = (unsigned int *)(b + (yy * sw + a) * 4); for (xx = a; xx < z; xx++) { *p++ = c; } }
    }
    for (yy = cy0; yy < cy1; yy++) {
      if (yy < 0 || yy >= sh) { continue; }
      long long a = X < 0 ? 0 : X, z = X + W > sw ? sw : X + W;
      if (a < z) { unsigned int *p = (unsigned int *)(b + (yy * sw + a) * 4); for (xx = a; xx < z; xx++) { *p++ = c; } }
    }
  } else {
    for (yy = Y; yy < Y + H; yy++) {
      if (yy < 0 || yy >= sh) { continue; }
      long long a = X < 0 ? 0 : X, z = X + W > sw ? sw : X + W;
      if (a < z) { unsigned int *p = (unsigned int *)(b + (yy * sw + a) * 4); for (xx = a; xx < z; xx++) { *p++ = c; } }
    }
  }
  /* 四个角：圆心在内侧，半径 R */
  long long ccx[4];
  long long ccy[4];
  ccx[0] = X + R;     ccy[0] = Y + R;
  ccx[1] = X + W - R - 1; ccy[1] = Y + R;
  ccx[2] = X + R;     ccy[2] = Y + H - R - 1;
  ccx[3] = X + W - R - 1; ccy[3] = Y + H - R - 1;
  int k = 0;
  for (k = 0; k < 4; k++) {
    long long y0 = (k < 2) ? Y : (Y + H - R);
    long long y1 = y0 + R;
    if (k == 2 || k == 3) { y0 = Y + H - R; y1 = Y + H; }
    for (yy = y0; yy < y1; yy++) {
      if (yy < 0 || yy >= sh) { continue; }
      dy = yy - ccy[k];
      long long span = 0;
      for (xx = 0; xx <= R; xx++) {
        dx = R - xx - 1;
        if (dx * dx + dy * dy <= R * R) { span = xx; }
      }
      long long a = (k == 0 || k == 2) ? (X + R - span) : (ccx[k] + 1);
      long long z = (k == 0 || k == 2) ? (X + R + 1) : (X + W - R + span + 1);
      if (a < 0) { a = 0; }
      if (z > sw) { z = sw; }
      if (a < z) { unsigned int *p = (unsigned int *)(b + (yy * sw + a) * 4); for (xx = a; xx < z; xx++) { *p++ = c; } }
    }
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" x, "r" y, "r" w, "r" h, "r" r, "r" color);
    return NULL;
}

# 空心圆角矩形：先填底色再掏空？不，这里直接画四条边
def void frame(G ui, int64 x, int64 y, int64 w, int64 h, int64 t, int64 color){
    rect(ui, x, y, w, t, color);
    rect(ui, x, y + h - t, w, t, color);
    rect(ui, x, y + t, t, h - t * 2, color);
    rect(ui, x + w - t, y + t, t, h - t * 2, color);
    return NULL;
}

def void line(G ui, int64 x0, int64 y0, int64 x1, int64 y1, int64 t, int64 color){
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  long long ax = %[x0], ay = %[y0], bx = %[x1], by = %[y1];
  long long th = %[t]; if (th < 1) { th = 1; }
  unsigned int c = (unsigned int)%[color];
  long long dx = bx - ax, dy = by - ay;
  long long steps = (dx < 0 ? -dx : dx);
  if ((dy < 0 ? -dy : dy) > steps) { steps = (dy < 0 ? -dy : dy); }
  if (steps == 0) { steps = 1; }
  long long i = 0;
  for (i = 0; i <= steps; i++) {
    long long px = ax + dx * i / steps;
    long long py = ay + dy * i / steps;
    long long oy = 0, ox = 0;
    for (oy = 0; oy < th; oy++) {
      for (ox = 0; ox < th; ox++) {
        long long X = px + ox - th / 2, Y = py + oy - th / 2;
        if (X < 0 || Y < 0 || X >= sw || Y >= sh) { continue; }
        *(unsigned int *)(b + (Y * sw + X) * 4) = c;
      }
    }
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" x0, "r" y0, "r" x1, "r" y1, "r" t, "r" color);
    return NULL;
}

def void circle(G ui, int64 cx, int64 cy, int64 r, int64 color){
    if(r <= 0){ return NULL; }
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  long long CX = %[cx], CY = %[cy], R = %[r];
  unsigned int c = (unsigned int)%[color];
  long long y = 0, x = 0;
  for (y = -R; y <= R; y++) {
    long long Y = CY + y;
    if (Y < 0 || Y >= sh) { continue; }
    long long span = 0;
    for (x = 0; x <= R; x++) {
      if (x * x + y * y <= R * R) { span = x; }
    }
    long long a = CX - span, z = CX + span + 1;
    if (a < 0) { a = 0; }
    if (z > sw) { z = sw; }
    if (a < z) {
      unsigned int *p = (unsigned int *)(b + (Y * sw + a) * 4);
      for (x = a; x < z; x++) { *p++ = c; }
    }
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" cx, "r" cy, "r" r, "r" color);
    return NULL;
}

# ---------------------------------------------------------------- 文字

# 取（或新建）一个字号对应的字体句柄
def int64 font_for(G ui, int64 size){
    int64 i = 0;
    while(i < sl.len(ui.fonts)){
        if(ui.fonts[i] == size){ return ui.fhand[i]; }
        i = i + 1;
    }
    int64 h = 0;
    RunC("""
#ifdef _WIN32
  HDC mdc = (HDC)(size_t)%[mdc];
  p_rc_h = (long long)(size_t)CreateFontW(-(int)%[size], 0, 0, 0, FW_NORMAL, 0, 0, 0,
                                         DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                                         CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
                                         L"Microsoft YaHei UI");
#else
  Display *d = (Display *)(size_t)%[dpy];
  int scr = DefaultScreen(d);
  char name[64];
  snprintf(name, sizeof name, "Sans-%d", (int)%[size]);
  XftFont *f = XftFontOpenName(d, scr, name);
  if (!f) { f = XftFontOpenName(d, scr, "Sans-12"); }
  p_rc_h = (long long)(size_t)f;
#endif
""", : "=r" h : [mdc] "r" (ui.mdc), [dpy] "r" (ui.dpy), "r" size);
    ui.fonts[sl.len(ui.fonts)] = size;
    ui.fhand[sl.len(ui.fhand)] = h;
    return h;
}

# 一行文字的像素宽
def int64 text_w(G ui, str s, int64 size){
    int64 w = 0;
    int64 fh = font_for(ui, size);
    RunC("""
  if (!%[s]) { return 0; }
#ifdef _WIN32
  HDC mdc = (HDC)(size_t)%[mdc];
  HFONT old = (HFONT)SelectObject(mdc, (HFONT)(size_t)%[fh]);
  SIZE sz;
  sz.cx = 0; sz.cy = 0;
  int wn = MultiByteToWideChar(CP_UTF8, 0, %[s], -1, 0, 0);
  wchar_t *ws = (wchar_t *)malloc(sizeof(wchar_t) * (wn > 0 ? wn : 1));
  if (wn > 0) { MultiByteToWideChar(CP_UTF8, 0, %[s], -1, ws, wn); }
  if (wn > 1) { GetTextExtentPoint32W(mdc, ws, wn - 1, &sz); }
  p_rc_w = sz.cx;
  free(ws);
  SelectObject(mdc, old);
#else
  XftFont *f = (XftFont *)(size_t)%[fh];
  if (f) {
    XGlyphInfo gi;
    memset(&gi, 0, sizeof gi);
    XftTextExtentsUtf8((Display *)(size_t)%[dpy], f, (const FcChar8 *)%[s],
                       (int)strlen(%[s]), &gi);
    p_rc_w = gi.xOff;
  }
#endif
""", : "=r" w : "r" s, "r" fh, [mdc] "r" (ui.mdc), [dpy] "r" (ui.dpy));
    return w;
}

# 登记一行文字，换帧时统一贴上去（这样文字总在形状上面，X11 下也不会被回写覆盖）
def void text(G ui, int64 x, int64 y, str s, int64 size, int64 color){
    ui.texts[sl.len(ui.texts)] = Txt(x, y, size, color, s);
    return NULL;
}

# 真正往画布上写一行字。y 是文字顶边，基线在 y + size
def void text_at(G ui, int64 x, int64 y, str s, int64 size, int64 color, int64 fh){
    if(s == ""){ return NULL; }
    RunC("""
  if (!%[s]) { return; }
#ifdef _WIN32
  HDC mdc = (HDC)(size_t)%[mdc];
  HFONT old = (HFONT)SelectObject(mdc, (HFONT)(size_t)%[fh]);
  SetTextColor(mdc, RGB((int)((%[color] >> 16) & 255), (int)((%[color] >> 8) & 255), (int)(%[color] & 255)));
  int wn = MultiByteToWideChar(CP_UTF8, 0, %[s], -1, 0, 0);
  wchar_t *ws = (wchar_t *)malloc(sizeof(wchar_t) * (wn > 0 ? wn : 1));
  if (wn > 0) { MultiByteToWideChar(CP_UTF8, 0, %[s], -1, ws, wn); }
  TextOutW(mdc, (int)%[x], (int)%[y], ws, wn > 1 ? wn - 1 : 0);
  free(ws);
  SelectObject(mdc, old);
#else
  Display *d = (Display *)(size_t)%[dpy];
  XftDraw *xd = (XftDraw *)(size_t)%[xdraw];
  XftFont *f = (XftFont *)(size_t)%[fh];
  if (!d || !xd || !f) { return; }
  XftColor col;
  XRenderColor rc;
  rc.red = (unsigned short)(((%[color] >> 16) & 255) * 257);
  rc.green = (unsigned short)(((%[color] >> 8) & 255) * 257);
  rc.blue = (unsigned short)((%[color] & 255) * 257);
  rc.alpha = 65535;
  if (!XftColorAllocValue(d, DefaultVisual(d, DefaultScreen(d)),
                          DefaultColormap(d, DefaultScreen(d)), &rc, &col)) { return; }
  XftDrawStringUtf8(xd, &col, f, (int)%[x], (int)(%[y] + %[size]), (const FcChar8 *)%[s], (int)strlen(%[s]));
  XftColorFree(d, DefaultVisual(d, DefaultScreen(d)), DefaultColormap(d, DefaultScreen(d)), &col);
#endif
""", : : [mdc] "r" (ui.mdc), [dpy] "r" (ui.dpy), [xdraw] "r" (ui.xdraw), "r" x, "r" y, "r" s, "r" size, "r" color, "r" fh);
    return NULL;
}

# ---------------------------------------------------------------- 收消息

# 从系统取一条消息写进 ui.q；返回这一轮取到几条
def int64 pump(G ui){
    int64 n = 0;
    int64 again = 1;
    while(again == 1){
        int64 kind = 0;
        int64 x = 0;
        int64 y = 0;
        int64 key = 0;
        int64 ch = 0;
        int64 wheel = 0;
        RunC("""
#ifdef _WIN32
  HWND hwnd = (HWND)(size_t)%[win];
  MSG m;
  int guard = 0;
  while (guard++ < 64 && PeekMessageA(&m, 0, 0, 0, PM_REMOVE)) {
    if (m.message == WM_PAINT) { ValidateRect(m.hwnd, 0); continue; }
    if (m.message == WM_MOUSEMOVE) {
      %[kind] = 1; %[x] = (long long)(short)LOWORD(m.lParam);
      %[y] = (long long)(short)HIWORD(m.lParam); break;
    }
    if (m.message == WM_LBUTTONDOWN) {
      SetCapture(hwnd);
      %[kind] = 2; %[x] = (long long)(short)LOWORD(m.lParam);
      %[y] = (long long)(short)HIWORD(m.lParam); break;
    }
    if (m.message == WM_LBUTTONUP) {
      ReleaseCapture();
      %[kind] = 3; %[x] = (long long)(short)LOWORD(m.lParam);
      %[y] = (long long)(short)HIWORD(m.lParam); break;
    }
    if (m.message == WM_MOUSEWHEEL) {
      %[kind] = 4; %[wheel] = (long long)((short)HIWORD(m.wParam)) / 120;
      %[x] = (long long)(short)LOWORD(m.lParam); %[y] = (long long)(short)HIWORD(m.lParam); break;
    }
    if (m.message == WM_CHAR) {
      %[kind] = 6; %[ch] = (long long)m.wParam; break;
    }
    if (m.message == WM_KEYDOWN) {
      %[kind] = 5; %[key] = (long long)m.wParam; break;
    }
    if (m.message == WM_SIZE) {
      %[kind] = 7; %[x] = (long long)LOWORD(m.lParam); %[y] = (long long)HIWORD(m.lParam); break;
    }
    if (m.message == WM_CLOSE) { %[kind] = 8; break; }
  }
  if (%[kind] == 0) { %[again] = 0; }
#else
  Display *d = (Display *)(size_t)%[dpy];
  if (!d) { %[again] = 0; }
  int guard = 0;
  while (guard++ < 64 && XPending(d)) {
    XEvent e;
    XNextEvent(d, &e);
    if (e.type == MotionNotify) {
      %[kind] = 1; %[x] = e.xmotion.x; %[y] = e.xmotion.y; break;
    }
    if (e.type == ButtonPress) {
      if (e.xbutton.button == 4) { %[kind] = 4; %[wheel] = 1; %[x] = e.xbutton.x; %[y] = e.xbutton.y; break; }
      if (e.xbutton.button == 5) { %[kind] = 4; %[wheel] = -1; %[x] = e.xbutton.x; %[y] = e.xbutton.y; break; }
      %[kind] = 2; %[x] = e.xbutton.x; %[y] = e.xbutton.y; break;
    }
    if (e.type == ButtonRelease) {
      %[kind] = 3; %[x] = e.xbutton.x; %[y] = e.xbutton.y; break;
    }
    if (e.type == KeyPress) {
      char kb[32];
      KeySym ks = 0;
      memset(kb, 0, sizeof kb);
      int len = XLookupString(&e.xkey, kb, sizeof kb - 1, &ks, 0);
      if (len > 0) {
        %[kind] = 6; %[ch] = (unsigned char)kb[0]; break;
      }
      %[kind] = 5;
      if (ks == XK_BackSpace) { %[key] = 8; }
      else if (ks == XK_Return) { %[key] = 13; }
      else if (ks == XK_Delete) { %[key] = 46; }
      else if (ks == XK_Left) { %[key] = 37; }
      else if (ks == XK_Up) { %[key] = 38; }
      else if (ks == XK_Right) { %[key] = 39; }
      else if (ks == XK_Down) { %[key] = 40; }
      else if (ks == XK_Escape) { %[key] = 27; }
      else { %[key] = (long long)ks; }
      break;
    }
    if (e.type == ConfigureNotify) {
      %[kind] = 7; %[x] = e.xconfigure.width; %[y] = e.xconfigure.height; break;
    }
    if (e.type == ClientMessage) {
      %[kind] = 8; break;
    }
  }
  if (%[kind] == 0) { %[again] = 0; }
#endif
""", : "=r" kind, "=r" x, "=r" y, "=r" key, "=r" ch, "=r" wheel, "=r" again : [win] "r" (ui.win), [dpy] "r" (ui.dpy));

        if(kind == 0){ again = 0; }
        else {
            if(kind == 7){
                resize(ui, x, y);
            }
            if(kind == 8){ ui.alive = 0; }
            if(kind == 4){
                Ev e = Ev("wheel");
                e.x = x; e.y = y; e.wheel = wheel;
                ui.q[sl.len(ui.q)] = e;
                n = n + 1;
            } else {
                if(kind == 1){ Ev e1 = Ev("move"); e1.x = x; e1.y = y; ui.mx = x; ui.my = y; ui.q[sl.len(ui.q)] = e1; n = n + 1; }
                if(kind == 2){ Ev e2 = Ev("down"); e2.x = x; e2.y = y; ui.mx = x; ui.my = y; ui.q[sl.len(ui.q)] = e2; n = n + 1; }
                if(kind == 3){ Ev e3 = Ev("up"); e3.x = x; e3.y = y; ui.mx = x; ui.my = y; ui.q[sl.len(ui.q)] = e3; n = n + 1; }
                if(kind == 5){ Ev e5 = Ev("key"); e5.key = key; ui.q[sl.len(ui.q)] = e5; n = n + 1; }
                if(kind == 6){ Ev e6 = Ev("char"); e6.ch = ch; ui.q[sl.len(ui.q)] = e6; n = n + 1; }
            }
        }
    }
    return n;
}

def Ev next(G ui){
    int64 n = sl.len(ui.q);
    if(n == 0){ return NULL; }
    Ev e = ui.q[0];
    int64 i = 0;
    while(i < n - 1){
        ui.q[i] = ui.q[i + 1];
        i = i + 1;
    }
    sy.cut(ui.q, n - 1);
    return e;
}

# 窗口尺寸变了：把画布按新尺寸重做一份
def void resize(G ui, int64 w, int64 h){
    if(w <= 0 or h <= 0){ return NULL; }
    if(w == ui.w and h == ui.h){ return NULL; }
    int64 nbuf = 0;
    int64 nbmp = 0;
    int64 nimg = 0;
    int64 npix = 0;
    int64 ndraw = 0;
    RunC("""
#ifdef _WIN32
  HWND hwnd = (HWND)(size_t)%[win];
  HDC wdc = (HDC)(size_t)%[hdc];
  HDC mdc = (HDC)(size_t)%[mdc];
  if (!hwnd || !wdc || !mdc) { return; }
  if (%[oldbmp]) { DeleteObject((HGDIOBJ)(size_t)%[oldbmp]); }
  BITMAPINFO bi;
  memset(&bi, 0, sizeof bi);
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = (LONG)%[w];
  bi.bmiHeader.biHeight = -(LONG)%[h];
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  void *bits = 0;
  HBITMAP bmp = CreateDIBSection(wdc, &bi, DIB_RGB_COLORS, &bits, 0, 0);
  SelectObject(mdc, bmp);
  SetBkMode(mdc, TRANSPARENT);
  p_rc_nbuf = (long long)(size_t)bits;
  p_rc_nbmp = (long long)(size_t)bmp;
#else
  Display *d = (Display *)(size_t)%[dpy];
  if (!d) { return; }
  if (%[oldimg]) { XDestroyImage((XImage *)(size_t)%[oldimg]); }
  if (%[oldpix]) { XFreePixmap(d, (Pixmap)(size_t)%[oldpix]); }
  if (%[olddraw]) { XftDrawDestroy((XftDraw *)(size_t)%[olddraw]); }
  void *mem = malloc((size_t)%[w] * (size_t)%[h] * 4);
  memset(mem, 0, (size_t)%[w] * (size_t)%[h] * 4);
  XImage *im = XCreateImage(d, DefaultVisual(d, DefaultScreen(d)), 24, ZPixmap, 0,
                            (char *)mem, (unsigned)%[w], (unsigned)%[h], 32, 0);
  Pixmap px = XCreatePixmap(d, (Window)(size_t)%[win], (unsigned)%[w], (unsigned)%[h], 24);
  XftDraw *xd = XftDrawCreate(d, px, DefaultVisual(d, DefaultScreen(d)),
                              DefaultColormap(d, DefaultScreen(d)));
  p_rc_nbuf = (long long)(size_t)mem;
  p_rc_nimg = (long long)(size_t)im;
  p_rc_npix = (long long)(size_t)px;
  p_rc_ndraw = (long long)(size_t)xd;
#endif
""", : "=r" nbuf, "=r" nbmp, "=r" nimg, "=r" npix, "=r" ndraw : [win] "r" (ui.win), [dpy] "r" (ui.dpy), [hdc] "r" (ui.hdc), [mdc] "r" (ui.mdc), [oldbmp] "r" (ui.hbmp), [oldimg] "r" (ui.ximg), [oldpix] "r" (ui.pix), [olddraw] "r" (ui.xdraw), [w] "r" (w), [h] "r" (h));
    ui.buf = nbuf; ui.hbmp = nbmp; ui.ximg = nimg; ui.pix = npix; ui.xdraw = ndraw;
    ui.w = w;
    ui.h = h;
    ui.fonts = [];
    ui.fhand = [];
    return NULL;
}

def int64 width(G ui){ return ui.w; }
def int64 height(G ui){ return ui.h; }

# ---------------------------------------------------------------- 控件树

# 控件在屏幕上的位置（画布自绘、命中判断都要用）
def int64 node_x(G ui, int64 idx){ if(idx < 0){ return 0; } return ui.nodes[idx].x; }
def int64 node_y(G ui, int64 idx){ if(idx < 0){ return 0; } return ui.nodes[idx].y; }
def int64 node_w(G ui, int64 idx){ if(idx < 0){ return 0; } return ui.nodes[idx].w; }
def int64 node_h(G ui, int64 idx){ if(idx < 0){ return 0; } return ui.nodes[idx].h; }

def int64 x_of(G ui, str name){ return node_x(ui, find(ui, name)); }
def int64 y_of(G ui, str name){ return node_y(ui, find(ui, name)); }
def int64 w_of(G ui, str name){ return node_w(ui, find(ui, name)); }
def int64 h_of(G ui, str name){ return node_h(ui, find(ui, name)); }

# 判断改名控件里是否点中（自绘区域内的命中测试）
def bool hit_rect(G ui, str name, int64 px, int64 py){
    int64 i = find(ui, name);
    if(i < 0){ return false; }
    W n = ui.nodes[i];
    if(px < n.x or py < n.y){ return false; }
    if(px >= n.x + n.w or py >= n.y + n.h){ return false; }
    return true;
}

def int64 maxi(int64 a, int64 b){ if(a > b){ return a; } return b; }
def int64 mini(int64 a, int64 b){ if(a < b){ return a; } return b; }
def int64 line_h(G ui, int64 size){ return size + size // 3; }

def int64 new_node(G ui, str kind, int64 parent, str name){
    W n = W(kind);
    n.idx = sl.len(ui.nodes);
    n.name = name;
    n.parent = parent;
    n.gap = 8;
    ui.nodes[sl.len(ui.nodes)] = n;
    if(parent >= 0){
        W p = ui.nodes[parent];
        p.kids[sl.len(p.kids)] = n.idx;
    }
    return n.idx;
}

# 根容器：铺满窗口，带一点边距
def int64 root(G ui){
    if(ui.root >= 0){ return ui.root; }
    int64 i = new_node(ui, "col", -1, "");
    W n = ui.nodes[i];
    n.pad = 18;
    n.gap = 10;
    n.align = 3;
    ui.root = i;
    return i;
}

def int64 col(G ui, int64 parent){ return new_node(ui, "col", parent, ""); }
def int64 row(G ui, int64 parent){ return new_node(ui, "row", parent, ""); }

def int64 panel(G ui, int64 parent){
    int64 i = new_node(ui, "panel", parent, "");
    W n = ui.nodes[i];
    n.pad = 14;
    n.gap = 10;
    n.align = 3;
    return i;
}

# 会滚动的一块：内容超出高度时可以滚
def int64 scroll(G ui, int64 parent){
    int64 i = new_node(ui, "scroll", parent, "");
    W n = ui.nodes[i];
    n.pad = 0;
    n.gap = 8;
    n.align = 3;
    return i;
}

def int64 label(G ui, int64 parent, str text){
    int64 i = new_node(ui, "label", parent, "");
    ui.nodes[i].text = text;
    return i;
}

# 带名字的标签：以后改文字用 set_text(ui, 名字, 新文字)
def int64 named_label(G ui, int64 parent, str name, str text){
    int64 i = new_node(ui, "label", parent, name);
    ui.nodes[i].text = text;
    return i;
}

def int64 title(G ui, int64 parent, str text){
    int64 i = new_node(ui, "title", parent, "");
    ui.nodes[i].text = text;
    return i;
}

def int64 button(G ui, int64 parent, str name, str text){
    int64 i = new_node(ui, "button", parent, name);
    ui.nodes[i].text = text;
    return i;
}

def int64 entry(G ui, int64 parent, str name, str value){
    int64 i = new_node(ui, "entry", parent, name);
    ui.nodes[i].value = value;
    return i;
}

def int64 check(G ui, int64 parent, str name, str text){
    int64 i = new_node(ui, "check", parent, name);
    ui.nodes[i].text = text;
    return i;
}

# 画布：只占位不绘制，交给用户自己在帧循环里画（自绘控件的落点）
def int64 canvas(G ui, int64 parent, str name){
    return new_node(ui, "canvas", parent, name);
}

def int64 spacer(G ui, int64 parent, int64 h){
    int64 i = new_node(ui, "spacer", parent, "");
    ui.nodes[i].fh = h;
    return i;
}

# 固定尺寸 / 弹性 / 对齐
def void set_size(G ui, int64 idx, int64 w, int64 h){
    ui.nodes[idx].fw = w;
    ui.nodes[idx].fh = h;
    return NULL;
}

def void set_grow(G ui, int64 idx, int64 k){
    ui.nodes[idx].grow = k;
    return NULL;
}

def void set_align(G ui, int64 idx, int64 a){
    ui.nodes[idx].align = a;
    return NULL;
}

def void set_pad(G ui, int64 idx, int64 p){
    ui.nodes[idx].pad = p;
    return NULL;
}

def void set_gap(G ui, int64 idx, int64 g_){
    ui.nodes[idx].gap = g_;
    return NULL;
}

def void hide(G ui, int64 idx){ ui.nodes[idx].visible = 0; return NULL; }
def void show(G ui, int64 idx){ ui.nodes[idx].visible = 1; return NULL; }
def void enable(G ui, int64 idx){ ui.nodes[idx].enabled = 1; return NULL; }
def void disable(G ui, int64 idx){ ui.nodes[idx].enabled = 0; return NULL; }

def int64 find(G ui, str name){
    int64 i = 0;
    while(i < sl.len(ui.nodes)){
        if(ui.nodes[i].name == name){ return i; }
        i = i + 1;
    }
    return -1;
}

# ---------------------------------------------------------------- 布局

# 量一遍：算出每个节点的自然尺寸（固定尺寸优先）
def void measure(G ui, int64 idx){
    W n = ui.nodes[idx];
    if(n.visible == 0){ n.w = 0; n.h = 0; return NULL; }
    str k = n.kind;
    if(k == "label"){
        n.w = text_w(ui, n.text, ui.fs) + 4;
        n.h = line_h(ui, ui.fs) + 4;
    } else if(k == "title"){
        n.w = text_w(ui, n.text, ui.fs_title) + 4;
        n.h = line_h(ui, ui.fs_title) + 6;
    } else if(k == "button"){
        n.w = text_w(ui, n.text, ui.fs) + 34;
        n.h = line_h(ui, ui.fs) + 16;
    } else if(k == "entry"){
        n.w = text_w(ui, n.value, ui.fs) + 30;
        if(n.w < 180){ n.w = 180; }
        n.h = line_h(ui, ui.fs) + 14;
    } else if(k == "check"){
        n.w = 22 + 8 + text_w(ui, n.text, ui.fs) + 4;
        n.h = line_h(ui, ui.fs) + 8;
        if(n.h < 24){ n.h = 24; }
    } else if(k == "spacer"){
        n.w = 0;
        n.h = n.fh;
    } else {
        int64 tw = 0;
        int64 th = 0;
        int64 seen = 0;
        int64 i = 0;
        while(i < sl.len(n.kids)){
            int64 c = n.kids[i];
            if(ui.nodes[c].visible != 0){
                measure(ui, c);
                if(n.kind == "row"){
                    tw = tw + ui.nodes[c].w;
                    th = maxi(th, ui.nodes[c].h);
                } else {
                    tw = maxi(tw, ui.nodes[c].w);
                    th = th + ui.nodes[c].h;
                }
                if(seen > 0){
                    if(n.kind == "row"){ tw = tw + n.gap; } else { th = th + n.gap; }
                }
                seen = seen + 1;
            }
            i = i + 1;
        }
        n.w = tw + n.pad * 2;
        n.h = th + n.pad * 2;
    }
    if(n.fw > 0){ n.w = n.fw; }
    if(n.fh > 0){ n.h = n.fh; }
    return NULL;
}

def bool is_box(str k){
    if(k == "row" or k == "col" or k == "panel" or k == "scroll"){ return true; }
    return false;
}

# 摆一遍：父容器给多大地方就摆多大，剩余空间按 grow 分
def void arrange(G ui, int64 idx, int64 x, int64 y, int64 w, int64 h){
    W n = ui.nodes[idx];
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    if(is_box(n.kind) == false){ return NULL; }

    int64 inner_x = x + n.pad;
    int64 inner_y = y + n.pad;
    int64 inner_w = w - n.pad * 2;
    int64 inner_h = h - n.pad * 2;

    int64 used = 0;
    int64 growsum = 0;
    int64 cnt = 0;
    int64 i = 0;
    while(i < sl.len(n.kids)){
        int64 c = n.kids[i];
        W k = ui.nodes[c];
        if(k.visible != 0){
            if(n.kind == "row"){ used = used + k.w; } else { used = used + k.h; }
            if(k.grow > 0){ growsum = growsum + k.grow; }
            cnt = cnt + 1;
        }
        i = i + 1;
    }
    int64 gaps = 0;
    if(cnt > 1){ gaps = n.gap * (cnt - 1); }
    int64 extra = 0;
    if(n.kind == "row"){ extra = inner_w - used - gaps; } else { extra = inner_h - used - gaps; }
    if(extra < 0){ extra = 0; }

    int64 cur = inner_y;
    if(n.kind == "row"){ cur = inner_x; }

    i = 0;
    while(i < sl.len(n.kids)){
        int64 c = n.kids[i];
        W k = ui.nodes[c];
        if(k.visible != 0){
            int64 mw = k.w;
            int64 mh = k.h;
            if(k.grow > 0 and growsum > 0){
                if(n.kind == "row"){ mw = k.w + extra * k.grow // growsum; }
                else { mh = k.h + extra * k.grow // growsum; }
            }
            if(n.kind == "row"){
                int64 cy = inner_y;
                int64 chh = mh;
                if(k.align == 1){ cy = inner_y + (inner_h - mh) // 2; }
                if(k.align == 2){ cy = inner_y + inner_h - mh; }
                if(k.align == 3 and k.fh == 0){ chh = inner_h; }
                arrange(ui, c, cur, cy, mw, chh);
                cur = cur + mw + n.gap;
            } else {
                int64 cx = inner_x;
                int64 cww = mw;
                if(k.align == 1){ cx = inner_x + (inner_w - mw) // 2; }
                if(k.align == 2){ cx = inner_x + inner_w - mw; }
                if(k.align == 3 and k.fw == 0){ cww = inner_w; }
                arrange(ui, c, cx, cur, cww, mh);
                cur = cur + mh + n.gap;
            }
        }
        i = i + 1;
    }
    return NULL;
}

def void layout(G ui){
    if(ui.root < 0){ root(ui); }
    measure(ui, ui.root);
    arrange(ui, ui.root, 0, 0, ui.w, ui.h);
    return NULL;
}

# ---------------------------------------------------------------- 画

def void clip(G ui, int64 x, int64 y, int64 w, int64 h){
    ui.clip_x = x; ui.clip_y = y; ui.clip_w = w; ui.clip_h = h;
    return NULL;
}

def void clip_off(G ui){
    ui.clip_x = 0; ui.clip_y = 0; ui.clip_w = ui.w; ui.clip_h = ui.h;
    return NULL;
}

def void render(G ui){
    layout(ui);
    clip_off(ui);
    draw_node(ui, ui.root, 0);
    return NULL;
}

def void draw_node(G ui, int64 idx, int64 oy){
    W n = ui.nodes[idx];
    if(n.visible == 0){ return NULL; }
    int64 y = n.y + oy;
    str k = n.kind;

    if(k == "panel"){
        rrect(ui, n.x, y, n.w, n.h, ui.radius, ui.c_surface);
        frame(ui, n.x, y, n.w, n.h, 1, ui.c_border);
        draw_kids(ui, n, oy);
    } else if(k == "row" or k == "col"){
        draw_kids(ui, n, oy);
    } else if(k == "scroll"){
        int64 cx = ui.clip_x; int64 cy = ui.clip_y; int64 cw = ui.clip_w; int64 ch = ui.clip_h;
        int64 nx = maxi(ui.clip_x, n.x);
        int64 ny = maxi(ui.clip_y, y);
        int64 nx2 = mini(ui.clip_x + ui.clip_w, n.x + n.w);
        int64 ny2 = mini(ui.clip_y + ui.clip_h, y + n.h);
        if(nx2 > nx and ny2 > ny){ clip(ui, nx, ny, nx2 - nx, ny2 - ny); }
        draw_kids(ui, n, oy - n.scroll);
        clip(ui, cx, cy, cw, ch);
    } else if(k == "canvas"){
        draw_kids(ui, n, oy);
    } else if(k == "label"){
        text(ui, n.x + 2, y + 2, n.text, ui.fs, ui.c_text);
    } else if(k == "title"){
        text(ui, n.x + 2, y + 5, n.text, ui.fs_title, ui.c_text);
    } else if(k == "button"){
        int64 bg = ui.c_accent;
        int64 fg = ui.c_on_accent;
        if(n.enabled == 0){ bg = ui.c_surface2; fg = ui.c_dim; }
        else if(n.press != 0){ bg = shade(ui.c_accent, -22); }
        else if(n.hover != 0){ bg = shade(ui.c_accent, 12); }
        rrect(ui, n.x, y, n.w, n.h, ui.radius, bg);
        int64 tw = text_w(ui, n.text, ui.fs);
        int64 tx = n.x + (n.w - tw) // 2;
        int64 ty = y + (n.h - line_h(ui, ui.fs)) // 2;
        text(ui, tx, ty, n.text, ui.fs, fg);
    } else if(k == "entry"){
        int64 bg = ui.c_surface2;
        int64 bd = ui.c_border;
        if(ui.nodes[idx].idx == ui.focus){ bd = ui.c_accent; }
        rrect(ui, n.x, y, n.w, n.h, ui.radius, bg);
        frame(ui, n.x, y, n.w, n.h, 1, bd);
        int64 ty = y + (n.h - line_h(ui, ui.fs)) // 2;
        text(ui, n.x + 10, ty, n.value, ui.fs, ui.c_text);
        if(ui.focus == idx){
            int64 tw = text_w(ui, n.value, ui.fs);
            rect(ui, n.x + 11 + tw, ty + 2, 1, line_h(ui, ui.fs) - 2, ui.c_text);
        }
    } else if(k == "check"){
        int64 bx = n.x;
        int64 by = y + (n.h - 18) // 2;
        int64 bd = ui.c_border;
        if(n.hover != 0){ bd = ui.c_accent; }
        rrect(ui, bx, by, 18, 18, 4, ui.c_surface2);
        frame(ui, bx, by, 18, 18, 1, bd);
        if(n.checked != 0){
            int64 ac = ui.c_accent;
            line(ui, bx + 4, by + 9, bx + 8, by + 13, 2, ac);
            line(ui, bx + 8, by + 13, bx + 14, by + 5, 2, ac);
        }
        int64 ty = y + (n.h - line_h(ui, ui.fs)) // 2;
        text(ui, bx + 26, ty, n.text, ui.fs, ui.c_text);
    }
    return NULL;
}

def void draw_kids(G ui, W n, int64 oy){
    int64 i = 0;
    while(i < sl.len(n.kids)){
        draw_node(ui, n.kids[i], oy);
        i = i + 1;
    }
    return NULL;
}

# ---------------------------------------------------------------- 事件分发

# 命中测试：返回最上层（最深）的那个含点控件
def int64 hit(G ui, int64 px, int64 py){
    return hit_node(ui, ui.root, 0, px, py);
}

def int64 hit_node(G ui, int64 idx, int64 oy, int64 px, int64 py){
    W n = ui.nodes[idx];
    if(n.visible == 0){ return -1; }
    int64 y = n.y + oy;
    if(px < n.x or py < y or px >= n.x + n.w or py >= y + n.h){ return -1; }
    if(is_box(n.kind) == false){
        if(n.kind == "label" or n.kind == "title" or n.kind == "spacer"){ return idx; }
        if(n.enabled == 0){ return -1; }
        return idx;
    }
    int64 i = sl.len(n.kids) - 1;
    int64 sub = 0;
    if(n.kind == "scroll"){ sub = n.scroll; }
    while(i >= 0){
        int64 r = hit_node(ui, n.kids[i], oy - sub, px, py);
        if(r >= 0){ return r; }
        i = i - 1;
    }
    return idx;
}

# 命中结果的可读名字：有名字给名字，没名字给种类，什么都没命中给 "-"
def str hit_name(G ui, int64 px, int64 py){
    int64 i = hit(ui, px, py);
    if(i < 0){ return "-"; }
    W n = ui.nodes[i];
    if(n.name != ""){ return n.name; }
    return n.kind;
}

def void clear_flags(G ui, str which){
    int64 i = 0;
    while(i < sl.len(ui.nodes)){
        if(which == "hover"){ ui.nodes[i].hover = 0; }
        if(which == "press"){ ui.nodes[i].press = 0; }
        i = i + 1;
    }
    return NULL;
}

def void set_hover(G ui, int64 idx){
    clear_flags(ui, "hover");
    if(idx >= 0){ ui.nodes[idx].hover = 1; }
    ui.hover_id = idx;
    return NULL;
}

# 把一条原始事件喂给控件树
def void dispatch(G ui, Ev e){
    if(e.kind == "move"){
        set_hover(ui, hit(ui, e.x, e.y));
        return NULL;
    }
    if(e.kind == "down"){
        int64 h = hit(ui, e.x, e.y);
        ui.press_id = h;
        if(h >= 0){
            W n = ui.nodes[h];
            if(n.kind == "entry"){ ui.focus = h; }
            if(n.kind == "button" or n.kind == "check"){ n.press = 1; }
        }
        return NULL;
    }
    if(e.kind == "up"){
        int64 h = hit(ui, e.x, e.y);
        clear_flags(ui, "press");
        if(h >= 0 and h == ui.press_id){
            W n = ui.nodes[h];
            if(n.kind == "button" and n.enabled != 0){
                ui.click_id = h;
            }
            if(n.kind == "check" and n.enabled != 0){
                if(n.checked == 0){ n.checked = 1; } else { n.checked = 0; }
                ui.click_id = h;
                ui.change_id = h;
            }
        }
        ui.press_id = -1;
        return NULL;
    }
    if(e.kind == "wheel"){
        int64 h = hit(ui, e.x, e.y);
        int64 i = h;
        while(i >= 0){
            if(ui.nodes[i].kind == "scroll"){
                W n = ui.nodes[i];
                n.scroll = n.scroll - e.wheel * 40;
                if(n.scroll < 0){ n.scroll = 0; }
                sample_after_scroll(ui, i);
                return NULL;
            }
            i = ui.nodes[i].parent;
        }
        return NULL;
    }
    if(e.kind == "char"){
        if(ui.focus >= 0 and e.ch >= 32){
            W n = ui.nodes[ui.focus];
            n.value = n.value + ss.chr(e.ch);
            ui.change_id = ui.focus;
        }
        return NULL;
    }
    if(e.kind == "key"){
        if(ui.focus >= 0){
            W n = ui.nodes[ui.focus];
            if(e.key == 8){
                int64 len = ss.len(n.value);
                if(len > 0){ n.value = ss.sub(n.value, 0, len - 1); }
                ui.change_id = ui.focus;
            }
            if(e.key == 13 or e.key == 10){
                ui.key_id = ui.focus;
            }
        }
        return NULL;
    }
    return NULL;
}

# 滚动后把 scroll 夹到合法范围（内容高度 - 可见高度）
def void sample_after_scroll(G ui, int64 idx){
    W n = ui.nodes[idx];
    int64 total = 0;
    int64 i = 0;
    while(i < sl.len(n.kids)){
        W k = ui.nodes[n.kids[i]];
        if(k.visible != 0){
            total = total + k.h;
            if(i > 0){ total = total + n.gap; }
        }
        i = i + 1;
    }
    total = total + n.pad * 2;
    int64 maxs = total - n.h;
    if(maxs < 0){ maxs = 0; }
    if(n.scroll > maxs){ n.scroll = maxs; }
    return NULL;
}

# 收消息 + 分发。返回这一轮取到几条
def int64 tick(G ui){
    ui.click_id = -1;
    ui.change_id = -1;
    ui.key_id = -1;
    int64 n = pump(ui);
    int64 i = 0;
    while(i < n){
        Ev e = next(ui);
        if(e != NULL){ dispatch(ui, e); }
        i = i + 1;
    }
    return n;
}

# ---------------------------------------------------------------- 查询

def bool clicked(G ui, str name){
    if(ui.click_id < 0){ return false; }
    if(ui.nodes[ui.click_id].name == name){ return true; }
    return false;
}

def bool changed(G ui, str name){
    if(ui.change_id < 0){ return false; }
    if(ui.nodes[ui.change_id].name == name){ return true; }
    return false;
}

def bool submitted(G ui, str name){
    if(ui.key_id < 0){ return false; }
    if(ui.nodes[ui.key_id].name == name){ return true; }
    return false;
}

def bool checked_of(G ui, str name){
    int64 i = find(ui, name);
    if(i < 0){ return false; }
    if(ui.nodes[i].checked != 0){ return true; }
    return false;
}

def str value_of(G ui, str name){
    int64 i = find(ui, name);
    if(i < 0){ return ""; }
    return ui.nodes[i].value;
}

def void set_value(G ui, str name, str v){
    int64 i = find(ui, name);
    if(i >= 0){ ui.nodes[i].value = v; }
    return NULL;
}

def void set_text(G ui, str name, str v){
    int64 i = find(ui, name);
    if(i >= 0){ ui.nodes[i].text = v; }
    return NULL;
}

def void set_checked(G ui, str name, bool v){
    int64 i = find(ui, name);
    if(i >= 0){
        if(v == true){ ui.nodes[i].checked = 1; } else { ui.nodes[i].checked = 0; }
    }
    return NULL;
}

# ---------------------------------------------------------------- 矢量路径：任意造型
#
# 控件树解决"摆在哪"，这一层解决"长什么样"：路径、变换、填充、渐变、描边
# 都是 P 代码，光栅化落到底下两个原语（rect / span_grad）。
#
# 路径是一串命令：0 move、1 line、2 quad（2 个点）、3 cubic（3 个点）、4 close。
#
#   Pth p = g.path();
#   g.move_to(p, 20, 20);
#   g.quad_to(p, 60, 0, 100, 20);
#   g.close_path(p);
#   g.fill_path(ui, p, g.rgb(90, 160, 240));

class Pth {
    int64 list op;
    double list x;
    double list y;
    def Pth(){ self.op = []; self.x = []; self.y = []; }
}

def Pth path(){ return Pth(); }

def void pth_op(Pth p, int64 code){ p.op[sl.len(p.op)] = code; return NULL; }
def void pth_pt(Pth p, double x, double y){
    p.x[sl.len(p.x)] = x;
    p.y[sl.len(p.y)] = y;
    return NULL;
}

def void move_to(Pth p, double x, double y){ pth_op(p, 0); pth_pt(p, x, y); return NULL; }
def void line_to(Pth p, double x, double y){ pth_op(p, 1); pth_pt(p, x, y); return NULL; }
def void quad_to(Pth p, double cx, double cy, double x, double y){
    pth_op(p, 2); pth_pt(p, cx, cy); pth_pt(p, x, y);
    return NULL;
}
def void cubic_to(Pth p, double c1x, double c1y, double c2x, double c2y, double x, double y){
    pth_op(p, 3); pth_pt(p, c1x, c1y); pth_pt(p, c2x, c2y); pth_pt(p, x, y);
    return NULL;
}
def void close_path(Pth p){ pth_op(p, 4); return NULL; }

# ---- 常见形状 ----
def Pth pth_rect(double x, double y, double w, double h){
    Pth p = Pth();
    move_to(p, x, y);
    line_to(p, x + w, y);
    line_to(p, x + w, y + h);
    line_to(p, x, y + h);
    close_path(p);
    return p;
}

def Pth pth_rrect(double x, double y, double w, double h, double r){
    double k = r * 0.5523;
    Pth p = Pth();
    move_to(p, x + r, y);
    line_to(p, x + w - r, y);
    cubic_to(p, x + w - r + k, y, x + w, y + r - k, x + w, y + r);
    line_to(p, x + w, y + h - r);
    cubic_to(p, x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h);
    line_to(p, x + r, y + h);
    cubic_to(p, x + r - k, y + h, x, y + h - r + k, x, y + h - r);
    line_to(p, x, y + r);
    cubic_to(p, x, y + r - k, x + r - k, y, x + r, y);
    close_path(p);
    return p;
}

def Pth pth_circle(double cx, double cy, double r){
    double k = r * 0.5523;
    Pth p = Pth();
    move_to(p, cx + r, cy);
    cubic_to(p, cx + r, cy + k, cx + k, cy + r, cx, cy + r);
    cubic_to(p, cx - k, cy + r, cx - r, cy + k, cx - r, cy);
    cubic_to(p, cx - r, cy - k, cx - k, cy - r, cx, cy - r);
    cubic_to(p, cx + k, cy - r, cx + r, cy - k, cx + r, cy);
    close_path(p);
    return p;
}

# 扇形 / 弧段：角度是度，0 度指向右，顺时针为正
def Pth pth_arc(double cx, double cy, double r, double a0, double a1){
    Pth p = Pth();
    double sweep = a1 - a0;
    int64 seg = 24;
    int64 i = 0;
    move_to(p, cx, cy);
    while(i <= seg){
        double t = i;
        double a = a0 + sweep * (t / seg);
        double rad = sm.deg2rad(a);
        line_to(p, cx + r * sm.cos(rad), cy + r * sm.sin(rad));
        i = i + 1;
    }
    close_path(p);
    return p;
}

# 只走弧线本身（不连圆心、不闭合），描边用
def Pth pth_arc_open(double cx, double cy, double r, double a0, double a1){
    Pth p = Pth();
    double sweep = a1 - a0;
    int64 seg = 24;
    int64 i = 0;
    while(i <= seg){
        double t = i;
        double a = a0 + sweep * (t / seg);
        double rad = sm.deg2rad(a);
        double x = cx + r * sm.cos(rad);
        double y = cy + r * sm.sin(rad);
        if(i == 0){ move_to(p, x, y); } else { line_to(p, x, y); }
        i = i + 1;
    }
    return p;
}

def Pth pth_star(double cx, double cy, double r1, double r2, int64 n){
    Pth p = Pth();
    int64 i = 0;
    while(i < n * 2){
        double a = 90.0 + 180.0 * i / n;
        double rad = sm.deg2rad(a);
        double rr = r1;
        if(i % 2 == 1){ rr = r2; }
        double x = cx + rr * sm.cos(rad);
        double y = cy - rr * sm.sin(rad);
        if(i == 0){ move_to(p, x, y); } else { line_to(p, x, y); }
        i = i + 1;
    }
    close_path(p);
    return p;
}

def Pth pth_poly(int64 list xs, int64 list ys){
    Pth p = Pth();
    int64 i = 0;
    while(i < sl.len(xs)){
        if(i == 0){ move_to(p, xs[i], ys[i]); } else { line_to(p, xs[i], ys[i]); }
        i = i + 1;
    }
    close_path(p);
    return p;
}

# ---- 变换（直接改写控制点，省掉矩阵栈）----
def void pth_shift(Pth p, double dx, double dy){
    int64 i = 0;
    while(i < sl.len(p.x)){ p.x[i] = p.x[i] + dx; p.y[i] = p.y[i] + dy; i = i + 1; }
    return NULL;
}

def void pth_scale(Pth p, double sx, double sy, double cx, double cy){
    int64 i = 0;
    while(i < sl.len(p.x)){
        p.x[i] = cx + (p.x[i] - cx) * sx;
        p.y[i] = cy + (p.y[i] - cy) * sy;
        i = i + 1;
    }
    return NULL;
}

def void pth_rotate(Pth p, double deg, double cx, double cy){
    double rad = sm.deg2rad(deg);
    double c = sm.cos(rad);
    double s = sm.sin(rad);
    int64 i = 0;
    while(i < sl.len(p.x)){
        double dx = p.x[i] - cx;
        double dy = p.y[i] - cy;
        p.x[i] = cx + dx * c - dy * s;
        p.y[i] = cy + dx * s + dy * c;
        i = i + 1;
    }
    return NULL;
}

# ---- 扁平化：曲线拆成折线，返回 [x0,y0,x1,y1,...] ----
def double list pth_flat(Pth p){
    double list out = [];
    double cx = 0;
    double cy = 0;
    double sx = 0;
    double sy = 0;
    bool have = false;
    int64 i = 0;
    int64 k = 0;
    while(i < sl.len(p.op)){
        int64 code = p.op[i];
        if(code == 0){
            if(sl.len(out) > 0){
                out[sl.len(out)] = 1000000000.0;
                out[sl.len(out)] = 1000000000.0;
            }
            cx = p.x[k]; cy = p.y[k];
            k = k + 1;
            out[sl.len(out)] = cx;
            out[sl.len(out)] = cy;
            sx = cx; sy = cy;
            have = true;
        }
        elif(code == 1){
            cx = p.x[k]; cy = p.y[k];
            k = k + 1;
            out[sl.len(out)] = cx;
            out[sl.len(out)] = cy;
        }
        elif(code == 2){
            double qx = p.x[k]; double qy = p.y[k]; k = k + 1;
            double ex = p.x[k]; double ey = p.y[k]; k = k + 1;
            int64 s2 = 1;
            while(s2 <= 12){
                double t = s2;
                t = t / 12.0;
                double mt = 1.0 - t;
                double px = mt * mt * cx + 2.0 * mt * t * qx + t * t * ex;
                double py = mt * mt * cy + 2.0 * mt * t * qy + t * t * ey;
                out[sl.len(out)] = px;
                out[sl.len(out)] = py;
                s2 = s2 + 1;
            }
            cx = ex; cy = ey;
        }
        elif(code == 3){
            double c1x = p.x[k]; double c1y = p.y[k]; k = k + 1;
            double c2x = p.x[k]; double c2y = p.y[k]; k = k + 1;
            double ex = p.x[k]; double ey = p.y[k]; k = k + 1;
            int64 s3 = 1;
            while(s3 <= 20){
                double t = s3;
                t = t / 20.0;
                double mt = 1.0 - t;
                double a = mt * mt * mt;
                double bq = 3.0 * mt * mt * t;
                double cq = 3.0 * mt * t * t;
                double dq = t * t * t;
                double px = a * cx + bq * c1x + cq * c2x + dq * ex;
                double py = a * cy + bq * c1y + cq * c2y + dq * ey;
                out[sl.len(out)] = px;
                out[sl.len(out)] = py;
                s3 = s3 + 1;
            }
            cx = ex; cy = ey;
        }
        elif(code == 4){
            if(have == true){
                out[sl.len(out)] = sx;
                out[sl.len(out)] = sy;
                cx = sx;
                cy = sy;
            }
        }
        i = i + 1;
    }
    return out;
}

# 扁平化结果用 1e30 标记子路径断点，下面这些函数按段处理
def bool is_brk(double list f, int64 i){ return f[i * 2] > 900000000.0; }

# ---- 裁剪范围（窗口 ∩ clip）----
def int64 cx0_of(G ui){
    if(ui.clip_w <= 0 or ui.clip_h <= 0){ return 0; }
    if(ui.clip_x < 0){ return 0; }
    return ui.clip_x;
}
def int64 cy0_of(G ui){
    if(ui.clip_w <= 0 or ui.clip_h <= 0){ return 0; }
    if(ui.clip_y < 0){ return 0; }
    return ui.clip_y;
}
def int64 cx1_of(G ui){
    if(ui.clip_w <= 0 or ui.clip_h <= 0){ return ui.w; }
    int64 v = ui.clip_x + ui.clip_w;
    if(v > ui.w){ return ui.w; }
    return v;
}
def int64 cy1_of(G ui){
    if(ui.clip_w <= 0 or ui.clip_h <= 0){ return ui.h; }
    int64 v = ui.clip_y + ui.clip_h;
    if(v > ui.h){ return ui.h; }
    return v;
}

# 插入排序（一条扫描线上交点通常只有两三个）
def void sort_d(double list a){
    int64 m = sl.len(a);
    int64 i = 1;
    while(i < m){
        double key = a[i];
        int64 j = i - 1;
        while(j >= 0 and a[j] > key){
            a[j + 1] = a[j];
            j = j - 1;
        }
        a[j + 1] = key;
        i = i + 1;
    }
    return NULL;
}

# ---- 填充：奇偶规则，逐扫描线求交点，再按水平段刷 ----
def void fill_path(G ui, Pth p, int64 color){
    fill_flat_aa(ui, pth_flat(p), color);
    return NULL;
}

# 角度制三角函数（画图不用自己转弧度）
def double cosd(double deg){ return sm.cos(sm.deg2rad(deg)); }
def double sind(double deg){ return sm.sin(sm.deg2rad(deg)); }

# ---- 渐变填充：沿 (x0,y0) -> (x1,y1) 从 c0 过渡到 c1 ----
def int64 grad_at(int64 c0, int64 c1, double t){
    if(t < 0.0){ t = 0.0; }
    if(t > 1.0){ t = 1.0; }
    int64 a0 = alpha_of(c0); int64 r0 = red_of(c0); int64 g0 = green_of(c0); int64 b0 = blue_of(c0);
    int64 a1 = alpha_of(c1); int64 r1 = red_of(c1); int64 g1 = green_of(c1); int64 b1 = blue_of(c1);
    int64 a = a0 + sm.floor((a1 - a0) * t);
    int64 r = r0 + sm.floor((r1 - r0) * t);
    int64 g = g0 + sm.floor((g1 - g0) * t);
    int64 b = b0 + sm.floor((b1 - b0) * t);
    return a * 16777216 + r * 65536 + g * 256 + b;
}

def double grad_t(double px, double py, double gx0, double gy0, double gx1, double gy1){
    double dx = gx1 - gx0;
    double dy = gy1 - gy0;
    double len2 = dx * dx + dy * dy;
    if(len2 <= 0.0){ return 0.0; }
    double t = ((px - gx0) * dx + (py - gy0) * dy) / len2;
    if(t < 0.0){ return 0.0; }
    if(t > 1.0){ return 1.0; }
    return t;
}

def void fill_path_grad(G ui, Pth p, double gx0, double gy0, double gx1, double gy1, int64 c0, int64 c1){
    fill_flat_grad_aa(ui, pth_flat(p), gx0, gy0, gx1, gy1, c0, c1);
    return NULL;
}

# ---- 描边：每段折线扩成四边形再填，段内不跨越子路径 ----
def void stroke_path(G ui, Pth p, double w, int64 color){
    double list f = pth_flat(p);
    int64 n = sl.len(f) // 2;
    int64 s = 0;
    while(s < n){
        if(is_brk(f, s) == true){ s = s + 1; }
        elif(true){
            int64 e = s;
            while(e < n and is_brk(f, e) == false){ e = e + 1; }
            int64 i = s;
            while(i + 1 < e){
                stroke_seg(ui, f[i * 2], f[i * 2 + 1], f[(i + 1) * 2], f[(i + 1) * 2 + 1], w, color);
                i = i + 1;
            }
            s = e;
        }
    }
    return NULL;
}

def void stroke_seg(G ui, double x0, double y0, double x1, double y1, double w, int64 color){
    double dx = x1 - x0;
    double dy = y1 - y0;
    double len = sm.sqrt(dx * dx + dy * dy);
    if(len <= 0.001){ return NULL; }
    double nx = -dy / len * w * 0.5;
    double ny = dx / len * w * 0.5;
    double list q = [];
    q[0] = x0 + nx; q[1] = y0 + ny;
    q[2] = x1 + nx; q[3] = y1 + ny;
    q[4] = x1 - nx; q[5] = y1 - ny;
    q[6] = x0 - nx; q[7] = y0 - ny;
    fill_range_aa(ui, q, 0, 4, color);
    return NULL;
}

# ---- 水平渐变段：一行之内从 c0 过渡到 c1 ----
def void span_grad(G ui, int64 x0, int64 x1, int64 y, int64 c0, int64 c1){
    if(x1 <= x0){ return NULL; }
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  long long xx0 = %[x0], xx1 = %[x1], yy = %[y];
  if (yy < 0 || yy >= sh) { return; }
  if (xx0 < 0) { xx0 = 0; }
  if (xx1 > sw) { xx1 = sw; }
  if (xx0 >= xx1) { return; }
  unsigned int c0v = (unsigned int)%[c0], c1v = (unsigned int)%[c1];
  long long span = xx1 - xx0;
  unsigned int *p = (unsigned int *)(b + (yy * sw + xx0) * 4);
  long long i;
  int ar = (int)((c0v >> 16) & 255), ag = (int)((c0v >> 8) & 255);
  int ab = (int)(c0v & 255), aa = (int)((c0v >> 24) & 255);
  int br = (int)((c1v >> 16) & 255), bg = (int)((c1v >> 8) & 255);
  int bb = (int)(c1v & 255), ba = (int)((c1v >> 24) & 255);
  for (i = 0; i < span; i++) {
    long long t = (span <= 1) ? 0 : (i * 255 / (span - 1));
    unsigned int r = (unsigned int)(ar + ((long long)br - ar) * t / 255);
    unsigned int g = (unsigned int)(ag + ((long long)bg - ag) * t / 255);
    unsigned int bl = (unsigned int)(ab + ((long long)bb - ab) * t / 255);
    unsigned int al = (unsigned int)(aa + ((long long)ba - aa) * t / 255);
    p[i] = (al << 24) | (r << 16) | (g << 8) | bl;
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" x0, "r" x1, "r" y, "r" c0, "r" c1);
    return NULL;
}

# ---- 覆盖率混合：一行内 [x0,x1) 用颜色 color、覆盖 alpha/255 与底图混合 ----
def void span_solid(G ui, int64 x0, int64 x1, int64 y, int64 color, int64 ca){
    if(x1 <= x0){ return NULL; }
    if(ca <= 0){ return NULL; }
    if(ca >= 255){ rect(ui, x0, y, x1 - x0, 1, color); return NULL; }
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  long long xx0 = %[x0], xx1 = %[x1], yy = %[y];
  if (yy < 0 || yy >= sh) { return; }
  if (xx0 < 0) { xx0 = 0; }
  if (xx1 > sw) { xx1 = sw; }
  if (xx0 >= xx1) { return; }
  unsigned int c = (unsigned int)%[color];
  long long a = %[ca];
  long long sr = (c >> 16) & 255, sg = (c >> 8) & 255, sb = c & 255;
  long long ia = 255 - a;
  unsigned int *p = (unsigned int *)(b + (yy * sw + xx0) * 4);
  long long i;
  for (i = 0; i < xx1 - xx0; i++) {
    unsigned int d = p[i];
    long long dr = (d >> 16) & 255, dg = (d >> 8) & 255, db = d & 255;
    long long r = (sr * a + dr * ia) / 255;
    long long g = (sg * a + dg * ia) / 255;
    long long bl = (sb * a + db * ia) / 255;
    p[i] = 0xff000000u | ((unsigned int)r << 16) | ((unsigned int)g << 8) | (unsigned int)bl;
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" x0, "r" x1, "r" y, "r" color, "r" ca);
    return NULL;
}

# ---- 抗锯齿填充：一行取 4 条子扫描线，按覆盖率逐段混合 ----
# 抗锯齿的事件表：x 是交点，w 是覆盖率增量
class Av {
    double list x;
    double list w;
    def Av(){ self.x = []; self.w = []; }
}

# 一条子扫描线的交点：排序后每两个一对，中间那段覆盖率 +0.25
def void aa_build(double list f, int64 s, int64 e, double yy, Av ev){
    double list t = [];
    int64 a = s;
    while(a < e){
        int64 b = a + 1;
        if(b >= e){ b = s; }
        double ay = f[a * 2 + 1];
        double by = f[b * 2 + 1];
        bool up = false;
        bool dn = false;
        if(ay <= yy and by > yy){ up = true; }
        if(by <= yy and ay > yy){ dn = true; }
        if(up == true or dn == true){
            double axx = f[a * 2];
            double bxx = f[b * 2];
            double tt = (yy - ay) / (by - ay);
            t[sl.len(t)] = axx + (bxx - axx) * tt;
        }
        a = a + 1;
    }
    sort_d(t);
    int64 q = 0;
    while(q + 1 < sl.len(t)){
        ev.x[sl.len(ev.x)] = t[q];
        ev.w[sl.len(ev.w)] = 0.25;
        ev.x[sl.len(ev.x)] = t[q + 1];
        ev.w[sl.len(ev.w)] = -0.25;
        q = q + 2;
    }
    return NULL;
}

# 按 x 排序，w 跟着走
def void aa_sort(Av ev){
    int64 m = sl.len(ev.x);
    int64 i = 1;
    while(i < m){
        double kx = ev.x[i];
        double kw = ev.w[i];
        int64 j = i - 1;
        while(j >= 0 and ev.x[j] > kx){
            ev.x[j + 1] = ev.x[j];
            ev.w[j + 1] = ev.w[j];
            j = j - 1;
        }
        ev.x[j + 1] = kx;
        ev.w[j + 1] = kw;
        i = i + 1;
    }
    return NULL;
}

# 4 条子扫描线合成一行
def Av aa_row(double list f, int64 s, int64 e, int64 y){
    Av ev = Av();
    int64 k = 0;
    while(k < 4){
        double yy = y;
        yy = yy + (k + 0.5) / 4.0;
        aa_build(f, s, e, yy, ev);
        k = k + 1;
    }
    aa_sort(ev);
    return ev;
}

def void fill_range_aa(G ui, double list f, int64 s, int64 e, int64 color){
    int64 n = e - s;
    if(n < 3){ return NULL; }
    double ymin = f[s * 2 + 1];
    double ymax = f[s * 2 + 1];
    int64 i = s;
    while(i < e){
        double yy = f[i * 2 + 1];
        if(yy < ymin){ ymin = yy; }
        if(yy > ymax){ ymax = yy; }
        i = i + 1;
    }
    int64 y0 = sm.floor(ymin);
    int64 y1 = sm.ceil(ymax);
    int64 ry0 = cy0_of(ui);
    int64 ry1 = cy1_of(ui);
    if(y0 < ry0){ y0 = ry0; }
    if(y1 > ry1){ y1 = ry1; }
    int64 rx0 = cx0_of(ui);
    int64 rx1 = cx1_of(ui);
    int64 y = y0;
    while(y <= y1){
        Av ev = aa_row(f, s, e, y);
        double c = 0.0;
        int64 p = 0;
        while(p + 1 < sl.len(ev.x)){
            c = c + ev.w[p];
            if(c < 0.0){ c = 0.0; }
            if(c > 1.0){ c = 1.0; }
            int64 px0 = sm.floor(ev.x[p] + 0.5);
            int64 px1 = sm.floor(ev.x[p + 1] + 0.5);
            if(px0 < rx0){ px0 = rx0; }
            if(px1 > rx1){ px1 = rx1; }
            if(px1 > px0){
                int64 al = sm.floor(c * 255.0 + 0.5);
                if(al > 0){ span_solid(ui, px0, px1, y, color, al); }
            }
            p = p + 1;
        }
        y = y + 1;
    }
    return NULL;
}

def void fill_path_aa(G ui, Pth p, int64 color){
    fill_flat_aa(ui, pth_flat(p), color);
    return NULL;
}

def void fill_flat_aa(G ui, double list f, int64 color){
    int64 n = sl.len(f) // 2;
    int64 s = 0;
    while(s < n){
        if(is_brk(f, s) == true){ s = s + 1; }
        elif(true){
            int64 e = s;
            while(e < n and is_brk(f, e) == false){ e = e + 1; }
            fill_range_aa(ui, f, s, e, color);
            s = e;
        }
    }
    return NULL;
}
# ---- 带覆盖率的渐变段 ----
def void span_grad_a(G ui, int64 x0, int64 x1, int64 y, int64 c0, int64 c1, int64 ca){
    if(x1 <= x0){ return NULL; }
    if(ca <= 0){ return NULL; }
    RunC("""
  unsigned char *b = (unsigned char *)(size_t)%[buf];
  if (!b) { return; }
  long long sw = %[sw], sh = %[sh];
  long long xx0 = %[x0], xx1 = %[x1], yy = %[y];
  if (yy < 0 || yy >= sh) { return; }
  if (xx0 < 0) { xx0 = 0; }
  if (xx1 > sw) { xx1 = sw; }
  if (xx0 >= xx1) { return; }
  unsigned int c0v = (unsigned int)%[c0], c1v = (unsigned int)%[c1];
  long long span = xx1 - xx0;
  unsigned int *p = (unsigned int *)(b + (yy * sw + xx0) * 4);
  long long i;
  int ar = (int)((c0v >> 16) & 255), ag = (int)((c0v >> 8) & 255);
  int ab = (int)(c0v & 255), aa = (int)((c0v >> 24) & 255);
  int br = (int)((c1v >> 16) & 255), bg = (int)((c1v >> 8) & 255);
  int bb = (int)(c1v & 255), ba = (int)((c1v >> 24) & 255);
  long long cov = %[ca];
  for (i = 0; i < span; i++) {
    long long t = (span <= 1) ? 0 : (i * 255 / (span - 1));
    int sr = ar + (br - ar) * t / 255;
    int sg = ag + (bg - ag) * t / 255;
    int sb = ab + (bb - ab) * t / 255;
    int sa = aa + (ba - aa) * t / 255;
    long long a = (long long)sa * cov / 255;
    unsigned int d = p[i];
    long long dr = (d >> 16) & 255, dg = (d >> 8) & 255, db = d & 255;
    long long ia = 255 - a;
    long long r = (sr * a + dr * ia) / 255;
    long long g = (sg * a + dg * ia) / 255;
    long long bl = (sb * a + db * ia) / 255;
    p[i] = 0xff000000u | ((unsigned int)r << 16) | ((unsigned int)g << 8) | (unsigned int)bl;
  }
""", : : [buf] "r" (ui.buf), [sw] "r" (ui.w), [sh] "r" (ui.h), "r" x0, "r" x1, "r" y, "r" c0, "r" c1, "r" ca);
    return NULL;
}

def void fill_range_grad_aa(G ui, double list f, int64 s, int64 e, double gx0, double gy0, double gx1, double gy1, int64 c0, int64 c1){
    int64 n = e - s;
    if(n < 3){ return NULL; }
    double ymin = f[s * 2 + 1];
    double ymax = f[s * 2 + 1];
    int64 i = s;
    while(i < e){
        double yy = f[i * 2 + 1];
        if(yy < ymin){ ymin = yy; }
        if(yy > ymax){ ymax = yy; }
        i = i + 1;
    }
    int64 y0 = sm.floor(ymin);
    int64 y1 = sm.ceil(ymax);
    int64 ry0 = cy0_of(ui);
    int64 ry1 = cy1_of(ui);
    if(y0 < ry0){ y0 = ry0; }
    if(y1 > ry1){ y1 = ry1; }
    int64 rx0 = cx0_of(ui);
    int64 rx1 = cx1_of(ui);
    int64 y = y0;
    while(y <= y1){
        Av ev = aa_row(f, s, e, y);
        double c = 0.0;
        int64 p = 0;
        while(p + 1 < sl.len(ev.x)){
            c = c + ev.w[p];
            if(c < 0.0){ c = 0.0; }
            if(c > 1.0){ c = 1.0; }
            int64 px0 = sm.floor(ev.x[p] + 0.5);
            int64 px1 = sm.floor(ev.x[p + 1] + 0.5);
            if(px0 < rx0){ px0 = rx0; }
            if(px1 > rx1){ px1 = rx1; }
            if(px1 > px0){
                int64 al = sm.floor(c * 255.0 + 0.5);
                if(al > 0){
                    int64 ga = grad_at(c0, c1, grad_t(px0 + 0.5, y + 0.5, gx0, gy0, gx1, gy1));
                    int64 gb = grad_at(c0, c1, grad_t(px1 - 0.5, y + 0.5, gx0, gy0, gx1, gy1));
                    span_grad_a(ui, px0, px1, y, ga, gb, al);
                }
            }
            p = p + 1;
        }
        y = y + 1;
    }
    return NULL;
}

def void fill_flat_grad_aa(G ui, double list f, double gx0, double gy0, double gx1, double gy1, int64 c0, int64 c1){
    int64 n = sl.len(f) // 2;
    int64 s = 0;
    while(s < n){
        if(is_brk(f, s) == true){ s = s + 1; }
        elif(true){
            int64 e = s;
            while(e < n and is_brk(f, e) == false){ e = e + 1; }
            fill_range_grad_aa(ui, f, s, e, gx0, gy0, gx1, gy1, c0, c1);
            s = e;
        }
    }
    return NULL;
}

