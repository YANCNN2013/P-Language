# httpc 的 URL 处理回归：纯函数，不建连接。
import stdio as io;
import stdstr as ss;
import httpc as hc;

def void dump(str tag, Url u){
    str s = tag + " ok=" + ss.from_int(u.ok);
    if (u.ok == 1){
        s = s + " scheme=" + u.scheme + " secure=" + ss.from_int(u.secure)
              + " host=" + u.host + " port=" + ss.from_int(u.port) + " path=" + u.path
              + " origin=" + hc.origin(u);
    } else {
        s = s + " err=" + u.error;
    }
    io.print(s);
    return NULL;
}

dump("full", hc.parse_url("https://example.com/a/b?x=1"));
dump("noport", hc.parse_url("http://example.com"));
dump("custom", hc.parse_url("http://example.com:8080/x"));
dump("bare", hc.parse_url("example.com/p"));
dump("userinfo", hc.parse_url("https://u:p@example.com:8443/z"));
dump("ftp", hc.parse_url("ftp://example.com/"));
dump("empty", hc.parse_url(""));

io.print("resolve1=" + hc.resolve("https://a.com/d/e", "f"));
io.print("resolve2=" + hc.resolve("https://a.com/d/e", "/x/y"));
io.print("resolve3=" + hc.resolve("https://a.com/d/e", "//cdn.x/z"));
io.print("resolve4=" + hc.resolve("https://a.com/d/e", "http://b.com/q"));
io.print("encode=" + hc.url_encode("a b&c=d/你"));
io.print("decode=" + hc.url_decode("a+b%2Fc%E4%BD%A0"));
io.print("decode_bad=" + hc.url_decode("%zz%4"));
io.print("query=" + hc.query(["a", "1 2", "b", "你"]));
