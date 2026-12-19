# fileio.p —— stdfile：一次性读写
import stdio as io;
import stdlist as sl;
import stdfile as fs;

str path = "demo_fileio.txt";

io.print("=== 写 ===");
fs.write_file(path, "第一行\n第二行\n");
io.print(fs.read_file(path));
io.print("字节数: ");
io.print(fs.size(path));

io.print("=== 追加 ===");
fs.append_file(path, "第三行（追加）\n");
io.print(fs.read_file(path));

io.print("=== 二进制 ===");
fs.write_bytes("demo_fileio.bin", [80, 75, 255]);
list bytes = fs.read_bytes("demo_fileio.bin");
int64 i = 0;
while (i < sl.len(bytes)) {
    io.print(bytes[i]);
    i = i + 1;
}

io.print("=== 收尾 ===");
io.print(fs.remove(path));
io.print(fs.remove("demo_fileio.bin"));
io.print(fs.exists(path));
