# stdlib/https.p —— HTTPS 服务端（http.p 的解析 + tls.p 的 OpenSSL）
#
# 一个 HTTPS 站点 = 监听句柄 + 可复用的 TLS 上下文（证书 + 私钥各一个 PEM 文件）。
# 请求的解析照旧用 http.p 的那套（parse_buf），响应照旧用 http.respond 系列，
# 只是要把它给的 ssl 句柄当作最后一个参数传回去，字节才会走加密通道。
#
#   import net as n;
#   import http as h;
#   import https as hs;
#
#   Site site = hs.open(8443, "cert.pem", "key.pem");
#   if (site.fd == 0) { io.print(hs.error(), "\n"); }
#   while (true) {
#       Req r = hs.wait(site, 500);
#       if (r.ok == false) { continue; }
#       if (r.path == "/") { h.send_html(r.fd, "<h1>你好，HTTPS</h1>", r.ssl); }
#       else { h.not_found(r.fd, r.ssl); }
#       hs.finish(r);
#   }
#
# 站点是「一个连接一个请求」，响应后关闭（Connection: close），跟 http.p 一致。
# 想并发就配合 net.poll 自己写事件循环；一次握手一个连接，阻塞式更省心。

import stdio as io;
import stdstr as ss;
import net as n;
import http as h;
import tls;

# 一个 HTTPS 站点
class Site {
    int64 fd;       # 监听句柄，0 = 没起来
    int64 ctx;      # SSL_CTX*，一个站点一个，长期复用
    str cert;       # 证书路径（留个记录，排错用）
    def Site(){
        self.fd = 0;
        self.ctx = 0;
        self.cert = "";
    }
}

# 起一个 HTTPS 站点；失败时 fd = 0，原因用 https.error() 取
def Site open(int64 port, str cert, str key){
    Site s = Site();
    n.net_start();
    int64 ctx = tls.ctx_new(cert, key);
    if (ctx == 0){
        # 让 tls.error() 也能看到同一条原因，两个接口口径一致
        RunC("""
  snprintf(p_tls_err, sizeof(p_tls_err), "%s", p_tls_srv_err);
""", : : );
        return s;
    }
    int64 fd = n.listen(port);
    if (fd == 0){
        tls.ctx_free(ctx);
        return s;
    }
    s.fd = fd;
    s.ctx = ctx;
    s.cert = cert;
    return s;
}

# 最近一次失败的原因（证书读不进来、握手失败……）
def str error(){
    return tls.server_error();
}

# 关掉站点（监听句柄 + 上下文）
def void close(Site s){
    if (s.fd != 0){
        n.close(s.fd);
        s.fd = 0;
    }
    if (s.ctx != 0){
        tls.ctx_free(s.ctx);
        s.ctx = 0;
    }
    return NULL;
}

# 等一个完整请求：明文 accept → TLS 握手 → 按 Content-Length 收完正文。
# wait_ms 内没有连接、或者握手失败，都返回 ok = 0。
def Req wait(Site s, int64 wait_ms){
    Req bad = h.request();
    if (s.fd == 0){ return bad; }
    int64 fd = n.accept(s.fd, wait_ms);
    if (fd == 0){ return bad; }
    n.set_timeout(fd, 10000);
    int64 sess = tls.accept(s.ctx, fd);
    if (sess == 0){
        # 握手失败：明文 socket 是我们自己开的，得自己关
        n.close(fd);
        return bad;
    }
    str buf = "";
    int64 round = 0;
    while (true) {
        if (ss.find(buf, "\r\n\r\n") >= 0) {
            Req t = h.parse_buf(buf);
            if (t.ok == false){ break; }
            int64 cl = ss.to_int(h.header(t, "content-length"));
            if (ss.len(t.body) >= cl) {
                t.fd = fd;
                t.ssl = sess;
                if (cl > 0 and ss.len(t.body) > cl){ t.body = ss.sub(t.body, 0, cl); }
                return t;
            }
        }
        if (ss.len(buf) > 1048576){ break; }
        str chunk = h.q_recv(fd, sess, 4096);
        if (chunk == ""){ break; }
        buf = buf + chunk;
        round = round + 1;
        if (round > 4096){ break; }
    }
    tls.close(sess);
    return bad;
}

# 收尾：把这条加密连接关掉（响应发完之后必须调）
def void finish(Req r){
    if (r.ssl != 0){ tls.close(r.ssl); r.ssl = 0; }
    return NULL;
}

# 这条连接协商出来的协议版本，形如 "TLSv1.3"（日志用）
def str version(Req r){
    if (r.ssl == 0){ return "none"; }
    return tls.version(r.ssl);
}
