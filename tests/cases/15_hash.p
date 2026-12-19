# stdhash：三个经典哈希的已知答案
import stdio as io;
import stdhash as hs;

io.print("fnv1a: " + hs.fnv1a("") + " " + hs.fnv1a("a") + " " + hs.fnv1a("hello"));
io.print("djb2: " + hs.djb2("") + " " + hs.djb2("a") + " " + hs.djb2("hello"));
io.print("crc32: " + hs.crc32("") + " " + hs.crc32("a") + " " + hs.crc32("hello"));
io.print("crc32 123456789: " + hs.crc32("123456789"));

# 混合器：相同输入相同输出，不同输入不同输出，结果都在 32 位内
io.print("mix32: " + (hs.mix32(1) == hs.mix32(1)) + " " + (hs.mix32(1) != hs.mix32(2)));
io.print("mix32 bound: " + (hs.mix32(12345) >= 0 and hs.mix32(12345) < 4294967296));

# combine / hash / bucket
io.print("combine: " + hs.combine(0, 1) + " " + hs.combine(hs.combine(0, 1), 2));
io.print("bucket: " + (hs.bucket("key", 8) >= 0 and hs.bucket("key", 8) < 8));
io.print("stable: " + (hs.hash("abc") == hs.hash("abc")) + " " + (hs.hash("abc") != hs.hash("abd")));
