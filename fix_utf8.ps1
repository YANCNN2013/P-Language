$p = "E:\Projects\pcc\stdlib\gui.p"
$s = [IO.File]::ReadAllText($p)

# --- 1. 窗口类与建窗改用宽字符 API ---
$old1 = @'
    WNDCLASSEXA wc;
    memset(&wc, 0, sizeof wc);
    wc.cbSize = sizeof wc;
    wc.style = CS_HREDRAW | CS_VREDRAW | CS_OWNDC;
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = hi;
    wc.hCursor = LoadCursor(0, IDC_ARROW);
    wc.hbrBackground = 0;
    wc.lpszClassName = "P_GuiWindow";
    RegisterClassExA(&wc);
'@
$new1 = @'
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
'@
if (-not $s.Contains($old1)) { "MISS 1" } else { $s = $s.Replace($old1, $new1) }

$old2 = @'
  HWND hwnd = CreateWindowExA(0, "P_GuiWindow", p_rc_title,
                              WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
                              rc.right - rc.left, rc.bottom - rc.top,
                              0, 0, hi, 0);
'@
$new2 = @'
  /* 标题是 UTF-8，先转成 UTF-16 再交给宽字符 API，否则中文会变乱码 */
  int tn = MultiByteToWideChar(CP_UTF8, 0, p_rc_title, -1, 0, 0);
  wchar_t *wt = (wchar_t *)malloc(sizeof(wchar_t) * (tn > 0 ? tn : 1));
  if (tn > 0) { MultiByteToWideChar(CP_UTF8, 0, p_rc_title, -1, wt, tn); } else { wt[0] = 0; }
  HWND hwnd = CreateWindowExW(0, L"P_GuiWindow", wt,
                              WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
                              rc.right - rc.left, rc.bottom - rc.top,
                              0, 0, hi, 0);
  free(wt);
'@
if (-not $s.Contains($old2)) { "MISS 2" } else { $s = $s.Replace($old2, $new2) }

# --- 2. set_title 用 SetWindowTextW ---
$old3 = @'
  SetWindowTextA((HWND)(size_t)%[win], %[s]);
'@
$new3 = @'
  int wn = MultiByteToWideChar(CP_UTF8, 0, %[s], -1, 0, 0);
  wchar_t *ws = (wchar_t *)malloc(sizeof(wchar_t) * (wn > 0 ? wn : 1));
  if (wn > 0) { MultiByteToWideChar(CP_UTF8, 0, %[s], -1, ws, wn); } else { ws[0] = 0; }
  SetWindowTextW((HWND)(size_t)%[win], ws);
  free(ws);
'@
if (-not $s.Contains($old3)) { "MISS 3" } else { $s = $s.Replace($old3, $new3) }

# --- 3. 字体用 CreateFontW ---
$old4 = @'
  p_rc_h = (long long)(size_t)CreateFontA(-(int)%[size], 0, 0, 0, FW_NORMAL, 0, 0, 0,
                                         DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                                         CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
                                         "Microsoft YaHei UI");
'@
$new4 = @'
  p_rc_h = (long long)(size_t)CreateFontW(-(int)%[size], 0, 0, 0, FW_NORMAL, 0, 0, 0,
                                         DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS,
                                         CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
                                         L"Microsoft YaHei UI");
'@
if (-not $s.Contains($old4)) { "MISS 4" } else { $s = $s.Replace($old4, $new4) }

# --- 4. 量宽用 GetTextExtentPoint32W ---
$old5 = @'
  SIZE sz;
  sz.cx = 0; sz.cy = 0;
  GetTextExtentPoint32A(mdc, %[s], (int)strlen(%[s]), &sz);
  SelectObject(mdc, old);
  p_rc_w = sz.cx;
'@
$new5 = @'
  SIZE sz;
  sz.cx = 0; sz.cy = 0;
  int wn = MultiByteToWideChar(CP_UTF8, 0, %[s], -1, 0, 0);
  wchar_t *ws = (wchar_t *)malloc(sizeof(wchar_t) * (wn > 0 ? wn : 1));
  if (wn > 0) { MultiByteToWideChar(CP_UTF8, 0, %[s], -1, ws, wn); }
  if (wn > 1) { GetTextExtentPoint32W(mdc, ws, wn - 1, &sz); }
  p_rc_w = sz.cx;
  free(ws);
  SelectObject(mdc, old);
'@
if (-not $s.Contains($old5)) { "MISS 5" } else { $s = $s.Replace($old5, $new5) }

# --- 5. 画字用 TextOutW ---
$old6 = @'
  TextOutA(mdc, (int)%[x], (int)%[y], %[s], (int)strlen(%[s]));
  SelectObject(mdc, old);
'@
$new6 = @'
  int wn = MultiByteToWideChar(CP_UTF8, 0, %[s], -1, 0, 0);
  wchar_t *ws = (wchar_t *)malloc(sizeof(wchar_t) * (wn > 0 ? wn : 1));
  if (wn > 0) { MultiByteToWideChar(CP_UTF8, 0, %[s], -1, ws, wn); }
  TextOutW(mdc, (int)%[x], (int)%[y], ws, wn > 1 ? wn - 1 : 0);
  free(ws);
  SelectObject(mdc, old);
'@
if (-not $s.Contains($old6)) { "MISS 6" } else { $s = $s.Replace($old6, $new6) }

[IO.File]::WriteAllText($p, $s, (New-Object Text.UTF8Encoding($false)))
"DONE"
