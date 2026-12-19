import stdio as io;

def void t(str tag, bool v){
    if(v){ io.print(tag + " = true"); } else { io.print(tag + " = false"); }
}

t("0", 0);
t("1", 1);
t("-1", -1);
t("0.0", 0.0);
t("0.5", 0.5);
t("NULL", NULL);
t("false", false);
t("true", true);

# 字符串 / 列表只能出现在条件位置，这里直接看 if 的结果
if(""){ io.print("\"\" = true"); } else { io.print("\"\" = false"); }
if("0"){ io.print("\"0\" = true"); } else { io.print("\"0\" = false"); }
if(" "){ io.print("\" \" = true"); } else { io.print("\" \" = false"); }
if([]){ io.print("[] = true"); } else { io.print("[] = false"); }
if([0]){ io.print("[0] = true"); } else { io.print("[0] = false"); }

int n = 0;
while(""){ n = n + 1; }
while([]){ n = n + 1; }
io.print("while 遇空值不进门：" + (n == 0));

str empty = "";
list el = [];
if(empty){ io.print("错"); } else { io.print("空串是假 ok"); }
if(el){ io.print("错"); } else { io.print("空列表是假 ok"); }
if(not empty){ io.print("not 空串 = true ok"); }
if(empty or "x"){ io.print("or 走新规则 ok"); }
if(not el and "y"){ io.print("and 也 ok"); }
