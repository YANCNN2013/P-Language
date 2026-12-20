# stdlib/http.p —— 极简 HTTP/1.1 服务端（纯 P，跑在 stdlib/net.p 上）
#
# 一个连接一个请求，响应后关闭（Connection: close）。单线程顺序处理：
# accept 带超时，超时就返回 ok=0，主循环可以顺便干别的事。
#
#   import net as n;
#   import http as h;
#
#   int64 srv = h.listen(8080);
#   while (true) {
#       Req r = h.accept(srv, 500);
#       if (r.ok == false) { continue; }
#       if (r.path == "/") { h.send_html(r.fd, "<h1>你好</h1>"); }
#       else { h.not_found(r.fd); }
#       n.close(r.fd);
#   }
#
# 已知边界写在 README「stdlib/http.p」一节：没有分块传输、没有 HTTPS、
# 请求体按 UTF-8 文本处理（内嵌 0 字节会被截断）。

import stdio as io;
import stdstr as ss;
import net as n;
import stdfile as fs;

# ---------------------------------------------------------------- 请求

class Req {
    int64 fd;
    int64 ssl;      # 非 0 表示这条连接走 TLS（SSL* 句柄），收要经过它
    int64 ok;
    str method;     # GET / POST / ...
    str target;     # 原始请求目标，含查询串
    str path;       # 去掉查询串的路径
    str query;      # 查询串，不含 ?
    str version;    # HTTP/1.1
    str head;       # 头部原文，行间是 \r\n
    str body;
    def Req(){
        self.fd = 0;
        self.ssl = 0;
        self.ok = 0;
        self.method = "";
        self.target = "";
        self.path = "";
        self.query = "";
        self.version = "";
        self.head = "";
        self.body = "";
    }
}

# 造一个空请求对象（跨模块构造用工厂函数，和 gui.p 的 path() 一个路子）
def Req request(){ return Req(); }

# ---------------------------------------------------------------- 收发口
# 明文和 TLS 走同一套代码：ssl == 0 就是普通 socket，否则当作 OpenSSL 会话。
# 转到 TLS 的那两个宏在 net 运行时里，没 import tls 时是永远返回 -1 的桩，
# 所以纯明文服务器不会因为这里被迫链接 OpenSSL。

def str q_recv(int64 fd, int64 ssl, int64 maxn){
    RunC("""
  char *buf;
  long long n;
  if (%[maxn] <= 0) { buf = (char *)p_mem(1); buf[0] = 0; return buf; }
  buf = (char *)p_mem((size_t)%[maxn] + 1);
  buf[0] = 0;
  if (%[ssl] != 0) {
    n = P_TLS_RECV(%[ssl], buf, %[maxn]);
  } else {
    n = (long long)recv((p_sock)%[fd], buf, (int)%[maxn], 0);
  }
  if (n <= 0) { buf[0] = 0; return buf; }
  buf[n] = 0;
  return buf;
""", : : [fd] "r" (fd), [ssl] "r" (ssl), [maxn] "r" (maxn));
    return "";
}

def int64 q_send(int64 fd, int64 ssl, str data){
    RunC("""
  const char *p = %[data] ? %[data] : "";
  size_t total = strlen(p);
  size_t sent = 0;
  if (%[ssl] != 0) return P_TLS_SEND(%[ssl], p, (long long)total);
  while (sent < total) {
    long long k = (long long)send((p_sock)%[fd], p + sent, (int)(total - sent), 0);
    if (k <= 0) return (sent > 0) ? (long long)sent : -1;
    sent += (size_t)k;
  }
  return (long long)sent;
""", : : [fd] "r" (fd), [ssl] "r" (ssl), [data] "r" (data));
    return -1;
}

# 关掉一个请求对应的连接（TLS 的要走 tls.close，见 stdlib/https.p）
def void close_req(Req r){
    if (r.ssl != 0){ return NULL; }
    if (r.fd != 0){ n.close(r.fd); }
    return NULL;
}

# 监听端口，返回服务句柄（0 = 失败）
def int64 listen(int64 port){
    n.net_start();
    return n.listen(port);
}

# 等一个完整请求；wait_ms 内没连接就返回 ok=0
def Req accept(int64 srv, int64 wait_ms){
    Req none = Req();
    int64 fd = n.accept(srv, wait_ms);
    if (fd == 0){ return none; }
    n.set_timeout(fd, 5000);
    str buf = "";
    int64 round = 0;
    while (true) {
        if (ss.find(buf, "\r\n\r\n") >= 0) {
            Req t = parse_buf(buf);
            if (t.ok == false){ break; }
            int64 cl = ss.to_int(header(t, "content-length"));
            if (ss.len(t.body) >= cl) {
                t.fd = fd;
                if (cl > 0 and ss.len(t.body) > cl){ t.body = ss.sub(t.body, 0, cl); }
                return t;
            }
        }
        if (ss.len(buf) > 1048576){ break; }
        str chunk = q_recv(fd, 0, 4096);
        if (chunk == ""){ break; }
        buf = buf + chunk;
        round = round + 1;
        if (round > 4096){ break; }
    }
    n.close(fd);
    return none;
}

# 从一段缓冲区里解析请求（不再碰 socket）：没有头部结束标记就返回 ok=0。
# 事件循环那种「先收字节、攒够了再解析」的写法用它，https.p 也用它。
def Req parse_buf(str buf){
    Req r = Req();
    int64 sep = ss.find(buf, "\r\n\r\n");
    if (sep < 0){ return r; }
    r.head = ss.sub(buf, 0, sep);
    r.body = ss.sub(buf, sep + 4);

    # 请求行：METHOD 目标 版本
    int64 e1 = ss.find(r.head, "\r\n");
    str line = r.head;
    if (e1 >= 0){ line = ss.sub(r.head, 0, e1); }
    int64 s1 = ss.find(line, " ");
    if (s1 < 0){ return r; }
    r.method = ss.sub(line, 0, s1);
    int64 s2 = ss.find(line, " ", s1 + 1);
    if (s2 < 0){ return r; }
    r.target = ss.sub(line, s1 + 1, s2);
    r.version = ss.sub(line, s2 + 1);

    # 目标拆成路径 + 查询串
    int64 q = ss.find(r.target, "?");
    if (q >= 0) {
        r.path = ss.sub(r.target, 0, q);
        r.query = ss.sub(r.target, q + 1);
    } else {
        r.path = r.target;
    }
    r.path = url_decode(r.path);
    r.ok = 1;
    return r;
}

# 这段缓冲区里的请求收全了没有（头到了、Content-Length 的正文也到了）
def bool complete(str buf){
    if (ss.find(buf, "\r\n\r\n") < 0){ return false; }
    Req r = parse_buf(buf);
    if (r.ok == false){ return true; }
    int64 cl = ss.to_int(header(r, "content-length"));
    return ss.len(r.body) >= cl;
}

# 取一个头部，名字大小写不敏感
def str header(Req r, str name){
    str want = ss.lower(name) + ":";
    int64 i = 0;
    int64 ln = ss.len(r.head);
    while (i < ln) {
        int64 e = ss.find(r.head, "\r\n", i);
        if (e < 0){ e = ln; }
        str row = ss.sub(r.head, i, e);
        if (ss.starts_with(ss.lower(row), want) == true){
            return ss.trim(ss.sub(row, ss.len(want)));
        }
        i = e + 2;
    }
    return "";
}

# 查询串参数（?a=1&b=2）
def str param(Req r, str name){
    return query_get(r.query, name);
}

# 表单参数（application/x-www-form-urlencoded）
def str form(Req r, str name){
    return query_get(r.body, name);
}

def bool is_get(Req r){ return r.method == "GET"; }
def bool is_post(Req r){ return r.method == "POST"; }

# ---------------------------------------------------------------- 响应

def str status_text(int64 code){
    if (code == 200){ return "OK"; }
    if (code == 201){ return "Created"; }
    if (code == 204){ return "No Content"; }
    if (code == 301){ return "Moved Permanently"; }
    if (code == 302){ return "Found"; }
    if (code == 304){ return "Not Modified"; }
    if (code == 400){ return "Bad Request"; }
    if (code == 401){ return "Unauthorized"; }
    if (code == 403){ return "Forbidden"; }
    if (code == 404){ return "Not Found"; }
    if (code == 405){ return "Method Not Allowed"; }
    if (code == 413){ return "Payload Too Large"; }
    if (code == 422){ return "Unprocessable Entity"; }
    if (code == 500){ return "Internal Server Error"; }
    if (code == 503){ return "Service Unavailable"; }
    return "OK";
}

# 一个响应的头部（https.p 复用这段，保证两边逐字节一致）
def str response_head(int64 code, str ctype, int64 blen){
    str h = "HTTP/1.1 " + ss.from_int(code) + " " + status_text(code) + "\r\n";
    h = h + "Server: P-http\r\n";
    h = h + "Date: " + http_date() + "\r\n";
    h = h + "Content-Type: " + ctype + "\r\n";
    h = h + "Content-Length: " + ss.from_int(blen) + "\r\n";
    h = h + "Connection: close\r\n\r\n";
    return h;
}

# 发一个完整响应。ssl 是 TLS 会话句柄，明文就留默认值 0
def void respond(int64 fd, int64 code, str ctype, str body, int64 ssl = 0){
    q_send(fd, ssl, response_head(code, ctype, ss.len(body)) + body);
    return NULL;
}

def void send_html(int64 fd, str body, int64 ssl = 0){ respond(fd, 200, "text/html; charset=utf-8", body, ssl); return NULL; }
def void send_text(int64 fd, str body, int64 ssl = 0){ respond(fd, 200, "text/plain; charset=utf-8", body, ssl); return NULL; }
def void send_json(int64 fd, str body, int64 ssl = 0){ respond(fd, 200, "application/json; charset=utf-8", body, ssl); return NULL; }

def void redirect(int64 fd, str loc, int64 ssl = 0){
    str h = "HTTP/1.1 302 Found\r\n";
    h = h + "Server: P-http\r\n";
    h = h + "Date: " + http_date() + "\r\n";
    h = h + "Location: " + loc + "\r\n";
    h = h + "Content-Length: 0\r\n";
    h = h + "Connection: close\r\n\r\n";
    q_send(fd, ssl, h);
    return NULL;
}

def void not_found(int64 fd, int64 ssl = 0){ respond(fd, 404, "text/plain; charset=utf-8", "404 找不到这个地址\n", ssl); return NULL; }
def void bad_request(int64 fd, int64 ssl = 0){ respond(fd, 400, "text/plain; charset=utf-8", "400 请求格式不对\n", ssl); return NULL; }
def void server_error(int64 fd, str why, int64 ssl = 0){ respond(fd, 500, "text/plain; charset=utf-8", "500 " + why + "\n", ssl); return NULL; }

# 发一个文件（按扩展名给 Content-Type），不存在就 404
def void serve_file(int64 fd, str path, int64 ssl = 0){
    if (file_exists(path) == false){ not_found(fd, ssl); return NULL; }
    str body = fs.read_file(path);
    respond(fd, 200, mime_of(path), body, ssl);
    return NULL;
}

def bool file_exists(str path){
    RunC("""
  FILE *f = fopen(%[path] ? %[path] : "", "rb");
  if (!f) return 0;
  fclose(f);
  return 1;
""", : : [path] "r" (path));
    return false;
}

def str mime_of(str path){
    str p = ss.lower(path);
    if (ss.ends_with(p, ".html") or ss.ends_with(p, ".htm")){ return "text/html; charset=utf-8"; }
    if (ss.ends_with(p, ".css")){ return "text/css; charset=utf-8"; }
    if (ss.ends_with(p, ".js")){ return "application/javascript; charset=utf-8"; }
    if (ss.ends_with(p, ".json")){ return "application/json; charset=utf-8"; }
    if (ss.ends_with(p, ".txt")){ return "text/plain; charset=utf-8"; }
    if (ss.ends_with(p, ".svg")){ return "image/svg+xml"; }
    if (ss.ends_with(p, ".png")){ return "image/png"; }
    if (ss.ends_with(p, ".jpg") or ss.ends_with(p, ".jpeg")){ return "image/jpeg"; }
    if (ss.ends_with(p, ".gif")){ return "image/gif"; }
    if (ss.ends_with(p, ".ico")){ return "image/x-icon"; }
    if (ss.ends_with(p, ".wasm")){ return "application/wasm"; }
    if (ss.ends_with(p, ".pdf")){ return "application/pdf"; }
    return "application/octet-stream";
}

# ---------------------------------------------------------------- 小工具

# %XX 与 + 的解码
def str url_decode(str s){
    str out = "";
    int64 i = 0;
    while (i < ss.len(s)) {
        str c = ss.sub(s, i, i + 1);
        if (c == "%" and i + 2 < ss.len(s)) {
            int64 v = hex_val(ss.sub(s, i + 1, i + 3));
            if (v >= 0) { out = out + ss.chr(v); i = i + 3; continue; }
        }
        if (c == "+") { out = out + " "; i = i + 1; continue; }
        out = out + c;
        i = i + 1;
    }
    return out;
}

def int64 hex_one(int64 c){
    if (c >= 48 and c <= 57){ return c - 48; }
    if (c >= 65 and c <= 70){ return c - 55; }
    if (c >= 97 and c <= 102){ return c - 87; }
    return -1;
}

def int64 hex_val(str s){
    if (ss.len(s) < 2){ return -1; }
    int64 hi = hex_one(ss.ord(s, 0));
    int64 lo = hex_one(ss.ord(s, 1));
    if (hi < 0 or lo < 0){ return -1; }
    return hi * 16 + lo;
}

# 从 a=1&b=2 里取 b
def str query_get(str q, str name){
    int64 i = 0;
    while (i < ss.len(q)) {
        int64 e = ss.find(q, "&", i);
        if (e < 0){ e = ss.len(q); }
        str pair = ss.sub(q, i, e);
        int64 eq = ss.find(pair, "=");
        if (eq >= 0) {
            if (url_decode(ss.sub(pair, 0, eq)) == name){ return url_decode(ss.sub(pair, eq + 1)); }
        } else {
            if (url_decode(pair) == name){ return ""; }
        }
        i = e + 1;
    }
    return "";
}

# HTML 转义（拼页面时用）
def str html_escape(str s){
    str out = "";
    int64 i = 0;
    while (i < ss.len(s)) {
        str c = ss.sub(s, i, i + 1);
        if (c == "&"){ out = out + "&amp;"; }
        elif (c == "<"){ out = out + "&lt;"; }
        elif (c == ">"){ out = out + "&gt;"; }
        elif (c == "\""){ out = out + "&quot;"; }
        else { out = out + c; }
        i = i + 1;
    }
    return out;
}

# JSON 字符串转义（不含两侧引号）
def str json_escape(str s){
    str out = "";
    int64 i = 0;
    while (i < ss.len(s)) {
        str c = ss.sub(s, i, i + 1);
        if (c == "\""){ out = out + "\\\""; }
        elif (c == "\\"){ out = out + "\\\\"; }
        elif (c == "\n"){ out = out + "\\n"; }
        elif (c == "\r"){ out = out + "\\r"; }
        elif (c == "\t"){ out = out + "\\t"; }
        else { out = out + c; }
        i = i + 1;
    }
    return out;
}

# RFC 7231 的 Date 头
def str http_date(){
    RunC("""
  char *buf = (char *)p_mem(64);
  time_t t = time(NULL);
  struct tm g;
  buf[0] = 0;
#ifdef _WIN32
  gmtime_s(&g, &t);
#else
  gmtime_r(&t, &g);
#endif
  strftime(buf, 63, "%a, %d %b %Y %H:%M:%S GMT", &g);
  return buf;
""", : : );
    return "";
}

# UTC 时间戳（秒），做日志和简单缓存用
def int64 now(){
    RunC("""
  return (long long)time(NULL);
""", : : );
    return 0;
}
