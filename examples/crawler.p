# examples/crawler.p —— 用 P 写的爬虫
#
#   ./pcc -o crawler examples/crawler.p
#   ./crawler http://127.0.0.1:8099/ 5        # 起点 + 最多几页
#   ./crawler https://example.com/ 3
#
# 干的事：抓首页 → 抠标题 → 抠 href → 同站链接入队 → 一页一页继续。
# 全程只用 httpc.p（纯 P）与 net.p/tls.p 里那几条 RunC，没有外部依赖。

import stdio as io;
import stdstr as ss;
import stdlist as sl;
import sys as sy;
import httpc as hc;

# 抠 <title>…</title>
def str title_of(str body){
    str b = ss.lower(body);
    int64 a = ss.find(b, "<title>");
    if (a < 0){ return ""; }
    int64 z = ss.find(b, "</title>", a);
    if (z < 0){ return ""; }
    return ss.trim(ss.sub(body, a + 7, z));
}

# 抠所有 href="…"，返回 str list
def str list links_of(str body){
    str b = ss.lower(body);
    str list out = [];
    int64 i = 0;
    while (true) {
        int64 a = ss.find(b, "href=\"", i);
        int64 a2 = ss.find(b, "href='", i);
        if (a < 0){ a = a2; }
        elif (a2 >= 0 and a2 < a){ a = a2; }
        if (a < 0){ break; }
        str q = ss.sub(b, a + 5, a + 6);
        int64 z = ss.find(b, q, a + 6);
        if (z < 0){ break; }
        str u = ss.sub(body, a + 6, z);
        if (u != ""){ out = sl.append(out, u); }
        i = z + 1;
    }
    return out;
}

# 这个地址要不要跟：跳过锚点、脚本、邮件、外站
def bool worth(str base, str u){
    if (u == ""){ return false; }
    if (ss.starts_with(u, "#") == true){ return false; }
    if (ss.starts_with(u, "mailto:") == true){ return false; }
    if (ss.starts_with(u, "javascript:") == true){ return false; }
    if (ss.starts_with(u, "data:") == true){ return false; }
    str full = hc.resolve(base, u);
    Url a = hc.parse_url(full);
    Url b = hc.parse_url(base);
    if (a.ok == 0 or b.ok == 0){ return false; }
    if (a.host != b.host){ return false; }
    return true;
}

def bool in_list(str list xs, str v){
    int64 i = 0;
    while (i < sl.len(xs)) {
        if (xs[i] == v){ return true; }
        i = i + 1;
    }
    return false;
}

# ---- 起点与上限

str start = "http://127.0.0.1:8099/";
if (sy.argc() > 1){ start = sy.argv(1); }
int64 limit = 5;
if (sy.argc() > 2){ limit = ss.to_int(sy.argv(2)); }
if (limit <= 0){ limit = 1; }

io.print("起点：" + start + "，最多 " + ss.from_int(limit) + " 页\n\n", "", false);

str list queue = [start];
str list seen = [];
int64 done = 0;

while (done < limit and sl.len(queue) > 0) {
    str u = queue[0];
    str list rest = [];
    int64 k = 1;
    while (k < sl.len(queue)) { rest = sl.append(rest, queue[k]); k = k + 1; }
    queue = rest;

    if (in_list(seen, u) == true){ continue; }
    seen = sl.append(seen, u);

    Resp r = hc.get(u);
    done = done + 1;
    if (r.ok == 0){
        io.print("[" + ss.from_int(done) + "] " + u + "  抓取失败：" + r.error + "\n", "", false);
        continue;
    }
    str title = title_of(r.body);
    if (title == ""){ title = "(没有标题)"; }
    io.print("[" + ss.from_int(done) + "] " + ss.from_int(r.status) + " " + u + "\n", "", false);
    io.print("     标题：" + title + "\n", "", false);
    io.print("     体积：" + ss.from_int(ss.len(r.body)) + " 字节，类型 " + hc.header(r, "content-type") + "\n", "", false);

    str list ls = links_of(r.body);
    int64 added = 0;
    int64 j = 0;
    while (j < sl.len(ls)) {
        str raw = ls[j];
        j = j + 1;
        if (worth(u, raw) == false){ continue; }
        str full = hc.resolve(u, raw);
        if (in_list(seen, full) == true){ continue; }
        if (in_list(queue, full) == true){ continue; }
        queue = sl.append(queue, full);
        added = added + 1;
    }
    io.print("     新链接：" + ss.from_int(added) + " 条，队列里还有 " + ss.from_int(sl.len(queue)) + " 条\n\n", "", false);
}

io.print("完事：抓了 " + ss.from_int(done) + " 页，去重表 " + ss.from_int(sl.len(seen)) + " 条\n", "", false);
