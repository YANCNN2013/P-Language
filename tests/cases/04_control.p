# 分支与循环
import stdio as io;

int i = 0;
while(i < 3){
    io.print("i=" + i, end=";");
    i = i + 1;
}
io.print("");

int x = 5;
if(x < 0){
    io.print("neg");
}
elif(x == 0){
    io.print("zero");
}
elif(x < 10){
    io.print("small");
}
else {
    io.print("big");
}

if(1 < x <= 10){
    io.print("chained ok");
}
if(not (x > 10)){
    io.print("not ok");
}
if(x > 1 and x < 10){
    io.print("and ok");
}
