# stdlib/httpc.p —— HTTP / HTTPS 客户端（纯 P，跑在 net.p 与 tls.p 上）
#
# 能发 GET / POST / 任意方法，自动跟随跳转，认 Content-Length 与 chunked，
# 也可以只要一跳（request）。给爬虫、调接口、下载文件用。
#
#   import httpc as hc;
#
#   Resp r = hc.get("https://example.com/");
#   if (r.ok == 1) {
#       io.print(r.status + " " + r.reason + "\n");   # 不能这么拼，见下面的例子
#       io.print(r.body);
#   }
#
# 状态码是 int64，打日志时这样拼：
#
#   io.print("status=" + hc.status_text(r.status) + "\n");
#
# 边界：只做客户端；不做 cookie 罐、不做压缩解码（请求里带 Accept-Encoding:
# identity，服务器不会压）、不做 multipart 上传、不做 HTTP/2。

import stdio as io;
import stdstr as ss;
import net as n;
import tls;
import stdfile as fs;
import stdlist as sl;

# ---------------------------------------------------------------- URL

class Url {
    int64 ok;
    str scheme;
    int64 secure;
    str host;
    int64 port;
    str path;
    str error;
    def Url(){
        self.ok = 0;
        self.scheme = "http";
        self.secure = 0;
        self.host = "";
        self.port = 80;
        self.path = "/";
        self.error = "";
    }
}

def Url url(){ return Url(); }

# 把 "https://host:port/path?q" 拆开；不写 scheme 当 http
def Url parse_url(str u){
    Url r = Url();
    str s = ss.trim(u);
    if (s == ""){ r.error = "空地址"; return r; }
    int64 sp = ss.find(s, "://");
    str rest = "";
    if (sp >= 0) {
        r.scheme = ss.lower(ss.sub(s, 0, sp));
        rest = ss.sub(s, sp + 3);
    } else {
        r.scheme = "http";
        rest = s;
    }
    if (r.scheme == "https"){ r.secure = 1; r.port = 443; }
    elif (r.scheme == "http"){ r.secure = 0; r.port = 80; }
    else { r.error = "不认识的协议：" + r.scheme; return r; }

    # 路径从第一个 / 开始
    str auth = rest;
    int64 sl = ss.find(rest, "/");
    if (sl >= 0) {
        auth = ss.sub(rest, 0, sl);
        r.path = ss.sub(rest, sl);
    } else {
        r.path = "/";
    }

    # 去掉 user:pass@
    int64 at = ss.find(auth, "@");
    if (at >= 0){ auth = ss.sub(auth, at + 1); }
    if (auth == ""){ r.error = "没写主机名"; return r; }

    int64 co = ss.find(auth, ":");
    if (co >= 0) {
        r.host = ss.sub(auth, 0, co);
        str ps = ss.sub(auth, co + 1);
        if (ps != ""){ r.port = ss.to_int(ps); }
    } else {
        r.host = auth;
    }
    if (r.host == ""){ r.error = "没写主机名"; return r; }
    if (r.path == ""){ r.path = "/"; }
    r.ok = 1;
    return r;
}

# 相对跳转转绝对（Location 可能是 "/a"、"a"、"//host/a"、完整地址）
def str resolve(str base, str loc){
    str l = ss.trim(loc);
    if (ss.starts_with(l, "http://") == true or ss.starts_with(l, "https://") == true){
        return l;
    }
    Url b = parse_url(base);
    if (b.ok == 0){ return l; }
    if (ss.starts_with(l, "//") == true){ return b.scheme + ":" + l; }
    if (ss.starts_with(l, "/") == true){ return origin(b) + l; }
    # 相对当前目录
    int64 sl = ss.find(b.path, "/");
    str dir = "/";
    int64 last = 0;
    int64 i = 0;
    while (i < ss.len(b.path)) {
        if (ss.sub(b.path, i, i + 1) == "/"){ last = i; }
        i = i + 1;
    }
    dir = ss.sub(b.path, 0, last + 1);
    if (dir == ""){ dir = "/"; }
    return origin(b) + dir + l;
}

# "https://host:port"（默认端口不写）
def str origin(Url u){
    str s = u.scheme + "://" + u.host;
    if (u.secure == 1 and u.port != 443){ s = s + ":" + ss.from_int(u.port); }
    if (u.secure == 0 and u.port != 80){ s = s + ":" + ss.from_int(u.port); }
    return s;
}

# ---------------------------------------------------------------- 响应

class Resp {
    int64 ok;
    int64 status;
    str reason;
    str head;
    str body;
    str url;
    str error;
    def Resp(){
        self.ok = 0;
        self.status = 0;
        self.reason = "";
        self.head = "";
        self.body = "";
        self.url = "";
        self.error = "";
    }
}

def Resp resp(){ return Resp(); }

def str status_text(int64 code){ return ss.from_int(code); }

# ---------------------------------------------------------------- 底层收发

def str rd(int64 fd, int64 ssl, int64 maxn){
    if (ssl != 0){ return tls.read(ssl, maxn); }
    return n.recv(fd, maxn);
}

def int64 wr(int64 fd, int64 ssl, str data){
    if (ssl != 0){ return tls.write(ssl, data); }
    return n.send(fd, data);
}

def void cl(int64 fd, int64 ssl){
    if (ssl != 0){ tls.close(ssl); return NULL; }
    n.close(fd);
    return NULL;
}

# 从一段头部原文里取字段（名字大小写不敏感）
def str header_text(str head, str name){
    str want = ss.lower(name) + ":";
    int64 i = 0;
    int64 ln = ss.len(head);
    while (i < ln) {
        int64 e = ss.find(head, "\r\n", i);
        if (e < 0){ e = ln; }
        str row = ss.sub(head, i, e);
        if (ss.starts_with(ss.lower(row), want) == true){
            return ss.trim(ss.sub(row, ss.len(want)));
        }
        i = e + 2;
    }
    return "";
}

def int64 hex_val(str s){
    int64 v = 0;
    int64 i = 0;
    while (i < ss.len(s)) {
        str c = ss.sub(s, i, i + 1);
        int64 o = ss.ord(c, 0);
        int64 d = -1;
        if (o >= 48 and o <= 57){ d = o - 48; }
        elif (o >= 97 and o <= 102){ d = o - 87; }
        elif (o >= 65 and o <= 70){ d = o - 55; }
        if (d < 0){ return v; }
        v = v * 16 + d;
        i = i + 1;
    }
    return v;
}

# 解 chunked：一块一块拼起来，遇到 0 就收工（拖尾头部丢掉）
def str dechunk(int64 fd, int64 ssl, str buf){
    str b = buf;
    str out = "";
    while (true) {
        while (ss.find(b, "\r\n") < 0) {
            str c = rd(fd, ssl, 4096);
            if (c == ""){ return out; }
            b = b + c;
        }
        int64 e = ss.find(b, "\r\n");
        str line = ss.sub(b, 0, e);
        int64 semi = ss.find(line, ";");
        if (semi >= 0){ line = ss.sub(line, 0, semi); }
        int64 sz = hex_val(ss.trim(line));
        b = ss.sub(b, e + 2);
        if (sz <= 0){ return out; }
        while (ss.len(b) < sz + 2) {
            str c2 = rd(fd, ssl, 4096);
            if (c2 == ""){ break; }
            b = b + c2;
        }
        if (ss.len(b) < sz){ out = out + b; return out; }
        out = out + ss.sub(b, 0, sz);
        b = ss.sub(b, sz + 2);
    }
    return out;
}

# 按头部的说法把体读全：chunked / Content-Length / 读到断开
def str read_body(int64 fd, int64 ssl, str head, str rest){
    str te = ss.lower(header_text(head, "transfer-encoding"));
    if (ss.contains(te, "chunked") == true){ return dechunk(fd, ssl, rest); }
    str cls = header_text(head, "content-length");
    if (cls != "") {
        int64 cl = ss.to_int(cls);
        if (cl <= 0){ return ""; }
        str b = rest;
        while (ss.len(b) < cl) {
            str c = rd(fd, ssl, 4096);
            if (c == ""){ break; }
            b = b + c;
        }
        if (ss.len(b) > cl){ b = ss.sub(b, 0, cl); }
        return b;
    }
    str b2 = rest;
    while (true) {
        str c2 = rd(fd, ssl, 4096);
        if (c2 == ""){ break; }
        b2 = b2 + c2;
    }
    return b2;
}

# ---------------------------------------------------------------- 发请求

# 一跳，不跟跳转；body 为空就是无体请求
# extra 是原样的头部文本，一行一个，行间用 \r\n（结尾的 \r\n 可省），例如：
#   "Cookie: sid=abc\r\nAuthorization: Bearer xyz\r\n"
# 用 hdr("名字", "值") 拼最省事，重复的名字也会原样发出去（Cookie 分多条就是靠这个）。
def Resp request(str method, str urlstr, str body, str ctype, str extra = ""){
    Resp r = Resp();
    r.url = urlstr;
    Url u = parse_url(urlstr);
    if (u.ok == 0){ r.error = u.error; return r; }

    int64 ssl = 0;
    int64 fd = 0;
    if (u.secure == 1){
        ssl = tls.open(u.host, u.port);
        if (ssl == 0){ r.error = "TLS：" + tls.error(); return r; }
    } else {
        n.net_start();
        fd = n.connect(u.host, u.port);
        if (fd == 0){ r.error = "连不上 " + u.host + ":" + ss.from_int(u.port); return r; }
        n.set_timeout(fd, 15000);
    }

    str q = method + " " + u.path + " HTTP/1.1\r\n";
    q = q + "Host: " + u.host;
    if (u.secure == 1 and u.port != 443){ q = q + ":" + ss.from_int(u.port); }
    if (u.secure == 0 and u.port != 80){ q = q + ":" + ss.from_int(u.port); }
    q = q + "\r\n";
    q = q + "User-Agent: P-httpc/1.0\r\n";
    q = q + "Accept: */*\r\n";
    q = q + "Accept-Encoding: identity\r\n";
    if (extra != "") {
        str more = extra;
        if (ss.ends_with(more, "\r\n") == false){ more = more + "\r\n"; }
        q = q + more;
    }
    q = q + "Connection: close\r\n";
    if (body != "") {
        if (ctype != ""){ q = q + "Content-Type: " + ctype + "\r\n"; }
        q = q + "Content-Length: " + ss.from_int(ss.len(body)) + "\r\n";
    }
    q = q + "\r\n" + body;

    if (wr(fd, ssl, q) < 0){ r.error = "发不出去"; cl(fd, ssl); return r; }

    # 先读到头部结束
    str buf = "";
    while (true) {
        if (ss.find(buf, "\r\n\r\n") >= 0){ break; }
        if (ss.len(buf) > 65536){ r.error = "响应头太长"; cl(fd, ssl); return r; }
        str c = rd(fd, ssl, 4096);
        if (c == ""){ break; }
        buf = buf + c;
    }
    int64 sep = ss.find(buf, "\r\n\r\n");
    if (sep < 0){ r.error = "没读到完整的响应头"; cl(fd, ssl); return r; }
    str head = ss.sub(buf, 0, sep);
    str rest = ss.sub(buf, sep + 4);

    # 状态行：HTTP/1.1 200 OK
    int64 le = ss.find(head, "\r\n");
    if (le < 0){ le = ss.len(head); }
    str line = ss.sub(head, 0, le);
    int64 sp1 = ss.find(line, " ");
    if (sp1 < 0){ r.error = "状态行不认识：" + line; cl(fd, ssl); return r; }
    str after = ss.sub(line, sp1 + 1);
    int64 sp2 = ss.find(after, " ");
    if (sp2 >= 0) {
        r.status = ss.to_int(ss.sub(after, 0, sp2));
        r.reason = ss.sub(after, sp2 + 1);
    } else {
        r.status = ss.to_int(after);
    }
    r.head = head;

    # 1xx 中间响应跳过（100 Continue 之类）
    int64 guard = 0;
    while (r.status >= 100 and r.status < 200 and guard < 4) {
        str b2 = ss.sub(buf, sep + 4);
        int64 s2 = ss.find(b2, "\r\n\r\n");
        if (s2 < 0){ break; }
        str h2 = ss.sub(b2, 0, s2);
        rest = ss.sub(b2, s2 + 4);
        head = h2;
        r.head = h2;
        line = ss.sub(h2, 0, ss.find(h2, "\r\n"));
        after = ss.sub(line, ss.find(line, " ") + 1);
        sp2 = ss.find(after, " ");
        r.status = ss.to_int(ss.sub(after, 0, sp2));
        r.reason = ss.sub(after, sp2 + 1);
        guard = guard + 1;
    }

    # HEAD / 204 / 304 没有体
    if (method == "HEAD" or r.status == 204 or r.status == 304){
        r.body = "";
    } else {
        r.body = read_body(fd, ssl, head, rest);
    }
    cl(fd, ssl);
    r.ok = 1;
    r.url = urlstr;
    return r;
}

# 取响应头（大小写不敏感）
def str header(Resp r, str name){ return header_text(r.head, name); }

# 跟随跳转的一跳一跳爬：301/302/303/307/308，最多 hop 次
def Resp follow(str method, str urlstr, str body, str ctype, int64 hop, str extra = ""){
    Resp r = request(method, urlstr, body, ctype, extra);
    int64 left = hop;
    str m = method;
    str b = body;
    str extra2 = extra;
    while (left > 0 and r.ok == 1) {
        if (r.status != 301 and r.status != 302 and r.status != 303
            and r.status != 307 and r.status != 308){ break; }
        str loc = header(r, "location");
        if (loc == ""){ break; }
        str next = resolve(r.url, loc);
        if (r.status == 303 or ((r.status == 301 or r.status == 302) and m == "POST")){
            m = "GET";
            b = "";
        }
        # 换了主机（或换了协议）就别把凭据带过去：Cookie / Authorization 只在原站有效
        Url oldu = parse_url(r.url);
        Url newu = parse_url(next);
        if (newu.host != oldu.host or newu.secure != oldu.secure){ extra2 = strip_credentials(extra2); }
        r = request(m, next, b, ctype, extra2);
        left = left - 1;
    }
    if (r.ok == 1 and left == 0 and (r.status == 301 or r.status == 302 or r.status == 307 or r.status == 308)){
        r.error = "跳转太多次，放弃";
    }
    return r;
}

# ---------------------------------------------------------------- 常用封装

def Resp get(str urlstr, str extra = ""){ return follow("GET", urlstr, "", "", 5, extra); }

def Resp post(str urlstr, str body, str ctype, str extra = ""){
    return follow("POST", urlstr, body, ctype, 5, extra);
}

def Resp head(str urlstr, str extra = ""){ return follow("HEAD", urlstr, "", "", 5, extra); }

def Resp get_json(str urlstr, str extra = ""){ return follow("GET", urlstr, "", "", 5, extra); }

# ---------------------------------------------------------------- 自定义头

# 拼一行请求头：hdr("Cookie", "sid=abc") 得到 "Cookie: sid=abc\r\n"，几个相加即可
def str hdr(str name, str value){
    return name + ": " + value + "\r\n";
}

# 把凭据类的头摘掉（跨主机跳转时用，也给人手动调）
def str strip_credentials(str extra){
    str out = "";
    int64 i = 0;
    int64 ln = ss.len(extra);
    while (i < ln) {
        int64 e = ss.find(extra, "\r\n", i);
        if (e < 0){ e = ln; }
        str row = ss.trim(ss.sub(extra, i, e));
        str low = ss.lower(row);
        if (ss.len(row) > 0
            and ss.starts_with(low, "authorization:") == false
            and ss.starts_with(low, "cookie:") == false
            and ss.starts_with(low, "proxy-authorization:") == false){
            out = out + row + "\r\n";
        }
        i = e + 2;
    }
    return out;
}

# 把响应体写进文件，返回字节数（-1 = 写失败）
def int64 save(Resp r, str path){
    if (r.ok == 0){ return -1; }
    fs.write_file(path, r.body);
    return ss.len(r.body);
}

# ---------------------------------------------------------------- 浏览器同款转义

def str url_encode(str s){
    str out = "";
    str hex = "0123456789ABCDEF";
    int64 i = 0;
    while (i < ss.len(s)) {
        str c = ss.sub(s, i, i + 1);
        int64 o = ss.ord(c, 0);
        if ((o >= 48 and o <= 57) or (o >= 65 and o <= 90) or (o >= 97 and o <= 122)
            or c == "-" or c == "_" or c == "." or c == "~"){
            out = out + c;
        } else {
            out = out + "%" + ss.sub(hex, o // 16, o // 16 + 1) + ss.sub(hex, o % 16, o % 16 + 1);
        }
        i = i + 1;
    }
    return out;
}

def str url_decode(str s){
    str out = "";
    int64 i = 0;
    while (i < ss.len(s)) {
        str c = ss.sub(s, i, i + 1);
        if (c == "%" and i + 2 < ss.len(s)){
            str h = ss.sub(s, i + 1, i + 3);
            int64 v = hex_val(h);
            if (ss.len(h) == 2 and v > 0){
                out = out + ss.chr(v);
                i = i + 3;
                continue;
            }
        }
        if (c == "+"){ out = out + " "; }
        else { out = out + c; }
        i = i + 1;
    }
    return out;
}

# 给查询串拼参数：join({"a", "1"}) 这种两两成对
def str query(str list kv){
    str out = "";
    int64 i = 0;
    while (i + 1 < sl.len(kv)) {
        if (out != ""){ out = out + "&"; }
        out = out + url_encode(kv[i]) + "=" + url_encode(kv[i + 1]);
        i = i + 2;
    }
    return out;
}
