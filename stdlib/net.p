# stdlib/net.p —— TCP 套接字（POSIX / WinSock 双后端）
#
# 这一层只做"字节搬运"：监听、接受、连接、收、发、关。每个动作一条 RunC，
# 里面是几行 C。HTTP 那套（解析请求、拼响应、路由）在 stdlib/http.p 里，
# 全是 P 代码。
#
# 句柄是 int64：POSIX 下是 fd，Windows 下是 SOCKET。返回 0 表示失败。
#
#   import net as n;
#   int64 srv = n.listen(8080);
#   int64 c = n.accept(srv, 500);
#   if (c != 0) { n.send(c, "hi\n"); n.close(c); }

import stdio as io;
import stdstr as ss;

# 进程级初始化（Windows 要 WSAStartup）。重复调用无害。
def int64 net_start(){
    RunC("""
#ifdef _WIN32
  WSADATA w;
  if (WSAStartup(MAKEWORD(2, 2), &w) != 0) return 0;
#endif
  return 1;
""", : : );
    return 1;
}

# 最近一次错误的文字（调试用）
def str net_error(){
    RunC("""
  char *buf = (char *)p_mem(256);
  buf[0] = 0;
#ifdef _WIN32
  {
    int e = WSAGetLastError();
    snprintf(buf, 255, "winsock %d", e);
  }
#else
  snprintf(buf, 255, "%s", strerror(errno));
#endif
  return buf;
""", : : );
    return "";
}

# 监听端口，返回句柄（0 = 失败）
def int64 listen(int64 port){
    RunC("""
  p_sock s;
  int on = 1;
  struct sockaddr_in a;
  if (%[port] <= 0 || %[port] > 65535) return 0;
  s = socket(AF_INET, SOCK_STREAM, 0);
  if (s == P_INV_SOCK) return 0;
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, (const char *)&on, sizeof(on));
  memset(&a, 0, sizeof(a));
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_ANY);
  a.sin_port = htons((unsigned short)%[port]);
  if (bind(s, (struct sockaddr *)&a, sizeof(a)) != 0) {
#ifdef _WIN32
    closesocket(s);
#else
    close(s);
#endif
    return 0;
  }
  if (listen(s, 64) != 0) {
#ifdef _WIN32
    closesocket(s);
#else
    close(s);
#endif
    return 0;
  }
  return (long long)s;
""", : : [port] "r" (port));
    return 0;
}

# 等待并接受一个连接，最多等 wait_ms 毫秒；超时返回 0
def int64 accept(int64 srv, int64 wait_ms){
    RunC("""
  p_sock s = (p_sock)%[srv];
  p_sock c;
  int r;
  fd_set rs;
  struct timeval tv;
  if (s == P_INV_SOCK || s == 0) return 0;
  FD_ZERO(&rs);
  FD_SET(s, &rs);
  tv.tv_sec = (long)(%[wait_ms] / 1000);
  tv.tv_usec = (long)((%[wait_ms] % 1000) * 1000);
  r = select((int)(s + 1), &rs, NULL, NULL, &tv);
  if (r <= 0) return 0;
  c = accept(s, NULL, NULL);
  if (c == P_INV_SOCK) return 0;
  return (long long)c;
""", : : [srv] "r" (srv), [wait_ms] "r" (wait_ms));
    return 0;
}

# 连接到 host:port（host 可以是域名或点分 IP），失败返回 0
def int64 connect(str host, int64 port){
    RunC("""
  struct addrinfo hints;
  struct addrinfo *res = NULL;
  struct addrinfo *it;
  p_sock s = P_INV_SOCK;
  char portbuf[16];
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  snprintf(portbuf, sizeof(portbuf), "%lld", (long long)%[port]);
  if (getaddrinfo(%[host], portbuf, &hints, &res) != 0) return 0;
  for (it = res; it; it = it->ai_next) {
    s = socket(it->ai_family, it->ai_socktype, it->ai_protocol);
    if (s == P_INV_SOCK) continue;
    if (connect(s, it->ai_addr, (p_socklen)it->ai_addrlen) == 0) break;
#ifdef _WIN32
    closesocket(s);
#else
    close(s);
#endif
    s = P_INV_SOCK;
  }
  freeaddrinfo(res);
  if (s == P_INV_SOCK) return 0;
  return (long long)s;
""", : : [host] "r" (host), [port] "r" (port));
    return 0;
}

# 收一次，最多 maxn 字节；返回空串表示对端关闭或出错
def str recv(int64 fd, int64 maxn){
    RunC("""
  char *buf = (char *)p_mem((size_t)%[maxn] + 1);
  long long n;
  buf[0] = 0;
  if (%[maxn] <= 0) return buf;
  n = (long long)recv((p_sock)%[fd], buf, (int)%[maxn], 0);
  if (n <= 0) { buf[0] = 0; return buf; }
  buf[n] = 0;
  return buf;
""", : : [fd] "r" (fd), [maxn] "r" (maxn));
    return "";
}

# 把 data 全部发出去，返回发出的字节数（-1 = 出错）
def int64 send(int64 fd, str data){
    RunC("""
  const char *p = %[data] ? %[data] : "";
  size_t total = strlen(p);
  size_t sent = 0;
  if (%[fd] == 0) return -1;
  while (sent < total) {
    long long n = (long long)send((p_sock)%[fd], p + sent, (int)(total - sent), 0);
    if (n <= 0) return (sent > 0) ? (long long)sent : -1;
    sent += (size_t)n;
  }
  return (long long)sent;
""", : : [fd] "r" (fd), [data] "r" (data));
    return -1;
}

# 收发超时（毫秒）；0 表示不设超时
#
# 必须分平台：POSIX 的 SO_RCVTIMEO 吃 struct timeval，而 Windows（Winsock）
# 吃的是 DWORD 毫秒数。传错的话 Windows 会把 tv_sec 那 4 个字节当毫秒读，
# 15000ms 变成 15ms —— 表现是连接刚建好就"超时"，TLS 握手最明显。
def void set_timeout(int64 fd, int64 ms){
    RunC("""
  p_sock s = (p_sock)%[fd];
  if (s == 0 || s == P_INV_SOCK) return;
#ifdef _WIN32
  {
    DWORD msd = (DWORD)%[ms];
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&msd, sizeof(msd));
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *)&msd, sizeof(msd));
  }
#else
  {
    struct timeval tv;
    tv.tv_sec = (long)(%[ms] / 1000);
    tv.tv_usec = (long)((%[ms] % 1000) * 1000);
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, sizeof(tv));
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *)&tv, sizeof(tv));
  }
#endif
""", : : [fd] "r" (fd), [ms] "r" (ms));
    return NULL;
}

# 关掉连接（幂等）
def void close(int64 fd){
    RunC("""
  p_sock s = (p_sock)%[fd];
  if (s == 0 || s == P_INV_SOCK) return;
#ifdef _WIN32
  closesocket(s);
#else
  close(s);
#endif
""", : : [fd] "r" (fd));
    return NULL;
}

# 一次问一批句柄谁可读（select）。这是事件循环的地基，纯 P 的并发服务器全靠它。
# 先 poll 拿到个数，再 poll_at(i) 取第 i 个可读的句柄：
#
#   int64 list fds = [srvfd, c1, c2];
#   int64 k = n.poll(fds, 100);
#   int64 i = 0;
#   while (i < k) { int64 fd = n.poll_at(i); ...; i = i + 1; }
#
# 嫌麻烦就用 poll_ready：直接给一个 int64 list。
# 一次最多看 FD_SETSIZE（通常 1024）个句柄，多出来的这一轮不管。
def int64 poll(int64 list fds, int64 wait_ms){
    RunC("""
  fd_set rs;
  p_sock mx = 0;
  struct timeval tv;
  long long i, cnt;
  int r;
  cnt = p_sys_len(%[fds]);
  if (cnt > FD_SETSIZE) cnt = FD_SETSIZE;
  FD_ZERO(&rs);
  for (i = 0; i < cnt; i++) {
    p_sock s = (p_sock)(long long)p_lgetf(%[fds], i);
    if (s == P_INV_SOCK || s <= 0) continue;
    FD_SET(s, &rs);
    if (s > mx) mx = s;
  }
  p_sel_n = 0;
  if (mx == 0) return 0;
  tv.tv_sec = (long)(%[wait_ms] / 1000);
  tv.tv_usec = (long)((%[wait_ms] % 1000) * 1000);
  r = select((int)(mx + 1), &rs, NULL, NULL, &tv);
  if (r <= 0) return 0;
  for (i = 0; i < cnt; i++) {
    p_sock s = (p_sock)(long long)p_lgetf(%[fds], i);
    if (s == P_INV_SOCK || s <= 0) continue;
    if (FD_ISSET(s, &rs)) {
      p_sel_fd[p_sel_n] = (long long)s;
      p_sel_n++;
      if (p_sel_n >= FD_SETSIZE) break;
    }
  }
  return p_sel_n;
""", : : [fds] "r" (fds), [wait_ms] "r" (wait_ms));
    return 0;
}

# 上一次 poll 里第 i 个可读句柄
def int64 poll_at(int64 i){
    RunC("""
  if (%[i] < 0 || %[i] >= p_sel_n) return -1;
  return p_sel_fd[%[i]];
""", : : [i] "r" (i));
    return -1;
}

# 睡一会儿（毫秒）。底层用 select 等 0 个句柄，两端通用，CPU 不空转
def void sleep(int64 ms){
    RunC("""
  struct timeval tv;
  if (%[ms] <= 0) return;
  tv.tv_sec = (long)(%[ms] / 1000);
  tv.tv_usec = (long)((%[ms] % 1000) * 1000);
  select(0, NULL, NULL, NULL, &tv);
""", : : [ms] "r" (ms));
    return NULL;
}

# poll 的顺手版：直接给可读句柄的列表
def int64 list poll_ready(int64 list fds, int64 wait_ms){
    int64 k = poll(fds, wait_ms);
    int64 list out = [];
    int64 i = 0;
    while (i < k) {
        out[i] = poll_at(i);
        i = i + 1;
    }
    return out;
}

# 对端地址，形如 "127.0.0.1:53211"（日志用）
def str peer(int64 fd){
    RunC("""
  char *buf = (char *)p_mem(96);
  struct sockaddr_in a;
  p_socklen n = sizeof(a);
  buf[0] = 0;
  if (getpeername((p_sock)%[fd], (struct sockaddr *)&a, &n) != 0) return buf;
  snprintf(buf, 95, "%s:%d", inet_ntoa(a.sin_addr), (int)ntohs(a.sin_port));
  return buf;
""", : : [fd] "r" (fd));
    return "";
}
