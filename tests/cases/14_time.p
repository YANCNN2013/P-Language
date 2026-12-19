# stdtime：只断言"合理"，不打印具体时间
import stdio as io;
import stdtime as tm;
import stdstr as st;

int t = tm.now();
io.print("plausible timestamp: " + (t > 1700000000));
io.print("year: " + (tm.year(t) >= 2024));
io.print("month ok: " + (tm.month(t) >= 1 and tm.month(t) <= 12));
io.print("day ok: " + (tm.day(t) >= 1 and tm.day(t) <= 31));
io.print("hour ok: " + (tm.hour(t) >= 0 and tm.hour(t) <= 23));
io.print("minute ok: " + (tm.minute(t) >= 0 and tm.minute(t) <= 59));
io.print("second ok: " + (tm.second(t) >= 0 and tm.second(t) <= 60));
io.print("weekday ok: " + (tm.weekday(t) >= 0 and tm.weekday(t) <= 6));
io.print("date len: " + st.len(tm.date(t)));
io.print("clock len: " + st.len(tm.clock_str(t)));
io.print("datetime len: " + st.len(tm.datetime(t)));
io.print("datetime = date + clock: " + (tm.datetime(t) == tm.date(t) + " " + tm.clock_str(t)));
io.print("weekday name len >= 2: " + (st.len(tm.weekday_name(t)) >= 2));

int t0 = tm.ticks();
int i = 0;
int s = 0;
while(i < 100000){
    s = s + i % 7;
    i = i + 1;
}
io.print("since >= 0: " + (tm.since(t0) >= 0));
io.print("ticks_per_sec > 0: " + (tm.ticks_per_sec() > 0));
