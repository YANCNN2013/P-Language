import exceptions;

class ParseError(exceptions.Exception){
    int offset;
}

def void do_work() {
    raise exceptions.IoError("无法打开配置文件", __LINE__, __FILE__);
}

def void main() {
    try {
        do_work();
    } catch (exceptions.IoError) {
        io.print("IO异常：");
        io.print(e.msg);
    } catch ParseError _ {
        io.print("解析错误，不读取异常对象");
    } catch exceptions.Exception e {
        str tb = get_traceback(e);
        io.print(tb);
    } finally {
        io.print("finally 执行，做资源清理");
    }
}
