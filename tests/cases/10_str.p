# stdstr：字符串库
import stdio as io;
import stdstr as st;

io.print(st.upper("Hello, P 123"));
io.print(st.lower("Hello, P 123"));
io.print(st.trim("   hi  ") + "|");
io.print(st.sub("hello world", 6) + "|" + st.sub("hello", 1, 3) + "|" + st.sub("abc", 2, 1) + "|");
io.print(st.reverse("abcdef") + " " + st.repeat("ab", 3));
io.print(st.find("hello world", "o") + " " + st.find("hello", "x") + " " + st.count("banana", "an"));
io.print(st.starts_with("abcdef", "abc") + " " + st.ends_with("abcdef", "def") + " " + st.contains("abc", "bc"));
io.print(st.replace("a-b-c", "-", "+"));
io.print("[" + st.pad_left("7", 4, "0") + "][" + st.pad_left("toolong", 3) + "]");
io.print(st.to_int("  -123abc") + " " + st.to_int("+42") + " " + st.to_int("abc"));
io.print(st.to_float("3.25") + " " + st.to_float("-0.5") + " " + st.to_float("12"));
io.print(st.ord("hello", 1) + " " + st.ord("hi", 9) + " " + st.chr(80) + st.chr(33));
