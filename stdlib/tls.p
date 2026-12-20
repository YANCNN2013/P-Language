# stdlib/tls.p —— TLS 客户端（OpenSSL 后端）
#
# 客户端：连上去、握手、收发字节、关掉。证书默认校验证书链与主机名，
# 自签证书的调试场景可以 set_verify(0) 关掉（生产别关）。
#
# 服务端：ctx_new(证书, 私钥) 造一个可复用的上下文，明文 accept 出来之后再
# accept(ctx, fd) 握手，拿到的句柄和客户端那边一样，read / write / close 通用。
#
#   import tls;
#   int64 s = tls.open("example.com", 443);
#   if (s != 0) {
#       tls.write(s, "GET / HTTP/1.0\r\nHost: example.com\r\n\r\n");
#       io.print(tls.read(s, 4096), "\n");
#       tls.close(s);
#   }
#
# 句柄是 int64（SSL* 的地址），0 表示失败，失败原因用 tls.error() 取。
# 底层 socket 由本模块自己关，调用方不需要再 n.close。

import stdio as io;
import stdstr as ss;
import net as n;

# 最近一次失败的原因（握手失败、证书不匹配、CA 文件读不进来……）
def str error(){
    RunC("""
  char *buf = (char *)p_mem(512);
  snprintf(buf, 511, "%s", p_tls_err);
  return buf;
""", : : );
    return "";
}

# 连上 host:port 并完成 TLS 握手，返回会话句柄（0 = 失败）
def int64 open(str host, int64 port){
    n.net_start();
    int64 fd = n.connect(host, port);
    if (fd == 0){
        RunC("snprintf(p_tls_err, sizeof(p_tls_err), \"连不上 %s:%lld\", %[host], (long long)%[port]); return 0;",
             : : [host] "r" (host), [port] "r" (port));
        return 0;
    }
    n.set_timeout(fd, 15000);
    RunC("""
  SSL_CTX *ctx;
  SSL *ssl;
  unsigned long e;
  long vr;
  if (%[fd] == 0) return 0;
  ctx = p_tls_ctx_get();
  if (!ctx) {
#ifdef _WIN32
    closesocket((p_sock)%[fd]);
#else
    close((int)%[fd]);
#endif
    return 0;
  }
  ssl = SSL_new(ctx);
  if (!ssl) {
    snprintf(p_tls_err, sizeof(p_tls_err), "SSL_new 失败");
#ifdef _WIN32
    closesocket((p_sock)%[fd]);
#else
    close((int)%[fd]);
#endif
    return 0;
  }
  SSL_set_fd(ssl, (int)%[fd]);
  /* SNI：一台机器挂多个站点时，服务器靠这个选证书 */
  SSL_set_tlsext_host_name(ssl, %[host]);
  /* 主机名校验：OpenSSL 只验链，不验名字，这一步必须自己加 */
  SSL_set1_host(ssl, %[host]);
  if (SSL_connect(ssl) != 1) {
    e = ERR_get_error();
    vr = (long)SSL_get_verify_result(ssl);
    if (e) {
      ERR_error_string_n(e, p_tls_err, sizeof(p_tls_err));
    } else if (vr != X509_V_OK) {
      snprintf(p_tls_err, sizeof(p_tls_err), "证书校验失败：%s",
               X509_verify_cert_error_string(vr));
    } else {
      snprintf(p_tls_err, sizeof(p_tls_err), "TLS 握手失败");
    }
    SSL_free(ssl);
#ifdef _WIN32
    closesocket((p_sock)%[fd]);
#else
    close((int)%[fd]);
#endif
    return 0;
  }
  ERR_clear_error();
  return (long long)(size_t)ssl;
""", : : [fd] "r" (fd), [host] "r" (host));
    return 0;
}

# 收一次，最多 maxn 字节；空串表示对端关闭或出错
def str read(int64 ssl, int64 maxn){
    RunC("""
  SSL *s = (SSL *)(size_t)%[ssl];
  char *buf;
  int n;
  if (!s || %[maxn] <= 0) {
    buf = (char *)p_mem(1);
    buf[0] = 0;
    return buf;
  }
  buf = (char *)p_mem((size_t)%[maxn] + 1);
  buf[0] = 0;
  n = SSL_read(s, buf, (int)%[maxn]);
  if (n <= 0) { buf[0] = 0; return buf; }
  buf[n] = 0;
  return buf;
""", : : [ssl] "r" (ssl), [maxn] "r" (maxn));
    return "";
}

# 把 data 全部写出去，返回字节数（-1 = 出错）
def int64 write(int64 ssl, str data){
    RunC("""
  SSL *s = (SSL *)(size_t)%[ssl];
  const char *p = %[data] ? %[data] : "";
  size_t total = strlen(p);
  size_t sent = 0;
  if (!s) return -1;
  while (sent < total) {
    int n = SSL_write(s, p + sent, (int)(total - sent));
    if (n <= 0) return (sent > 0) ? (long long)sent : -1;
    sent += (size_t)n;
  }
  return (long long)sent;
""", : : [ssl] "r" (ssl), [data] "r" (data));
    return -1;
}

# 关会话（幂等）：先 SSL_shutdown，再关底层 socket
def void close(int64 ssl){
    RunC("""
  SSL *s = (SSL *)(size_t)%[ssl];
  int fd;
  if (!s) return;
  fd = SSL_get_fd(s);
  SSL_shutdown(s);
  SSL_free(s);
  if (fd >= 0) {
#ifdef _WIN32
    closesocket((p_sock)fd);
#else
    close(fd);
#endif
  }
""", : : [ssl] "r" (ssl));
    return NULL;
}

# 协商出来的协议版本，形如 "TLSv1.3"（失败给空串）
def str version(int64 ssl){
    RunC("""
  SSL *s = (SSL *)(size_t)%[ssl];
  char *buf = (char *)p_mem(64);
  buf[0] = 0;
  if (!s) return buf;
  snprintf(buf, 63, "%s", SSL_get_version(s));
  return buf;
""", : : [ssl] "r" (ssl));
    return "";
}

# 对端证书的主体，形如 "/CN=example.com"（失败给空串）
def str peer_subject(int64 ssl){
    RunC("""
  SSL *s = (SSL *)(size_t)%[ssl];
  X509 *cert;
  char *buf = (char *)p_mem(512);
  buf[0] = 0;
  if (!s) return buf;
  cert = SSL_get1_peer_certificate(s);
  if (!cert) return buf;
  X509_NAME_oneline(X509_get_subject_name(cert), buf, 511);
  X509_free(cert);
  return buf;
""", : : [ssl] "r" (ssl));
    return "";
}

# 证书校验开关（1 = 校验证书链与主机名，0 = 全放过）。默认开。
# 关掉之后已经建好的 SSL_CTX 也一并生效，但只影响之后的握手。
def void set_verify(int64 on){
    RunC("""
  p_tls_verify = %[on] ? 1 : 0;
  if (p_tls_ctx) {
    SSL_CTX_set_verify(p_tls_ctx, p_tls_verify ? SSL_VERIFY_PEER : SSL_VERIFY_NONE, NULL);
  }
""", : : [on] "r" (on));
    return NULL;
}

# 手动指定 CA 包（不指定就按 SSL_CERT_FILE / CURL_CA_BUNDLE / 常见路径找）
def void ca_file(str path){
    RunC("""
  const char *p = %[path] ? %[path] : "";
  snprintf(p_tls_ca, sizeof(p_tls_ca), "%s", p);
  if (p_tls_ctx && p_tls_ca[0]) {
    p_tls_loaded_ca = p_tls_try_ca(p_tls_ctx, p_tls_ca);
  }
""", : : [path] "r" (path));
    return NULL;
}

# 本进程里有没有成功装上 CA（1 = 装上了）。装不上时握手会报
# "unable to get local issuer certificate"，这个函数用来快速判断
def int64 ca_loaded(){
    RunC("""
  if (!p_tls_ctx) { SSL_CTX *c = (SSL_CTX *)p_tls_ctx_get(); (void)c; }
  return p_tls_loaded_ca ? 1 : 0;
""", : : );
    return 0;
}

# ---------------------------------------------------------------- 服务端

# 造服务端上下文（证书 + 私钥都是 PEM 文件路径）。0 = 失败，原因看 server_error()
def int64 ctx_new(str cert, str key){
    RunC("""
  SSL_CTX *c = p_tls_srv_new(%[cert] ? %[cert] : "", %[key] ? %[key] : "");
  return (long long)(size_t)c;
""", : : [cert] "r" (cert), [key] "r" (key));
    return 0;
}

# 释放服务端上下文（先关掉所有会话再放）
def void ctx_free(int64 ctx){
    RunC("""
  p_tls_srv_free((SSL_CTX *)(size_t)%[ctx]);
""", : : [ctx] "r" (ctx));
    return NULL;
}

# 服务端最近一次失败的原因（证书读不进来、握手失败……）
def str server_error(){
    RunC("""
  char *buf = (char *)p_mem(512);
  snprintf(buf, 511, "%s", p_tls_srv_err);
  return buf;
""", : : );
    return "";
}

# 在一个已经 accept 出来的明文 socket 上做服务端握手，返回会话句柄（0 = 失败）
# 注意：握手会阻塞，超时沿用 socket 自己的收超时
def int64 accept(int64 ctx, int64 fd){
    RunC("""
  SSL *s = p_tls_srv_accept((SSL_CTX *)(size_t)%[ctx], (long long)%[fd]);
  return (long long)(size_t)s;
""", : : [ctx] "r" (ctx), [fd] "r" (fd));
    return 0;
}
