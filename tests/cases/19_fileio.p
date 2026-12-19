# stdfile：一次性读写，出错直接终止
import stdio as io;
import stdlist as sl;
import stdfile as fs;

str txt = "pcc_io_test.txt";
str bin = "pcc_io_test.bin";

# 文本：写、读、追加、看大小
fs.write_file(txt, "第一行\n第二行\n");
io.print(fs.read_file(txt));
io.print(fs.size(txt));
fs.append_file(txt, "尾巴");
io.print(fs.read_file(txt));
io.print("---");

# 存在性：有 -> true，删掉 -> false
io.print(fs.exists(txt));
io.print(fs.remove(txt));
io.print(fs.exists(txt));

# 二进制：list 里每个数当字节
list bs = [0, 1, 65, 255];
fs.write_bytes(bin, bs);
list back = fs.read_bytes(bin);
io.print(sl.len(back));
int64 i = 0;
while (i < sl.len(back)) {
    io.print(back[i]);
    i = i + 1;
}

# 纯 P 合成：复制 = 读字节 + 写字节
fs.copy_file(bin, "pcc_io_copy.bin");
io.print(fs.size("pcc_io_copy.bin"));
io.print(fs.remove(bin));
io.print(fs.remove("pcc_io_copy.bin"));

# 空文件：读出来是空串，按 P 的真值规则直接算假
fs.write_file(txt, "");
io.print(fs.size(txt));
if (fs.read_file(txt)) { io.print("有内容"); } else { io.print("空文件算假"); }
io.print(fs.remove(txt));
