# stdbase：进制转换
import stdio as io;
import stdbase as nb;

io.print(nb.to_bin(0) + " " + nb.to_bin(5) + " " + nb.to_bin(255));
io.print(nb.to_oct(8) + " " + nb.to_oct(64) + " " + nb.to_oct(1023));
io.print(nb.to_hex(255) + " " + nb.to_hex(4095) + " " + nb.to_hex(3735928559));
io.print(nb.to_hex_u(255) + " " + nb.to_hex_u(48879));
io.print(nb.to_base(255, 36) + " " + nb.to_base(35, 36) + " " + nb.to_base(0, 2));
io.print(nb.to_base(-255, 16) + " " + nb.to_base(-8, 2));
io.print(nb.to_base(10, 1) + "|" + nb.to_base(10, 37) + "|");

io.print(nb.from_base("101", 2) + " " + nb.from_base("777", 8) + " " + nb.from_base("ff", 16));
io.print(nb.from_hex("0xFF") + " " + nb.from_hex("FF") + " " + nb.from_bin("1010"));
io.print(nb.from_base("-101", 2) + " " + nb.from_dec("12345"));
io.print(nb.from_base("zz", 36) + " " + nb.from_base("2", 2) + " " + nb.from_base("", 10));

# 往返
int v = 123456789;
io.print("roundtrip hex: " + (nb.from_hex(nb.to_hex(v)) == v));
io.print("roundtrip bin: " + (nb.from_bin(nb.to_bin(v)) == v));
io.print("roundtrip base36: " + (nb.from_base(nb.to_base(v, 36), 36) == v));
