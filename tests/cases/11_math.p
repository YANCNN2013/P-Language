# stdmath：数学库
import stdio as io;
import stdmath as mt;

io.print(mt.gcd(12, 18) + " " + mt.gcd(-12, 18) + " " + mt.lcm(4, 6) + " " + mt.lcm(0, 5));
io.print(mt.pow_int(2, 10) + " " + mt.pow_int(3, 0) + " " + mt.pow_int(2, -1) + " " + mt.fact(6));
io.print(mt.is_prime(2) + " " + mt.is_prime(91) + " " + mt.is_prime(97));
io.print(mt.isqrt(0) + " " + mt.isqrt(1) + " " + mt.isqrt(15) + " " + mt.isqrt(16) + " " + mt.isqrt(17));
io.print(mt.fib(10) + " " + mt.fib(0) + " " + mt.fib(1));
io.print(mt.abs(-7) + " " + mt.abs(-2.5) + " " + mt.clamp(150, 0, 100) + " " + mt.clamp(-1, 0, 100));
io.print(mt.max(3, 9) + " " + mt.min(3, 9) + " " + mt.sign(-5) + " " + mt.sign(0));
io.print(mt.floor(-2.5) + " " + mt.ceil(-2.5) + " " + mt.floor(2.5) + " " + mt.ceil(2.5) + " " + mt.round(2.4) + " " + mt.round(2.5));
io.print(mt.sqrt(2.0) + " " + mt.pow(2.0, 10.0) + " " + mt.exp(0.0) + " " + mt.log(mt.exp(2.0)));
io.print(mt.sin(mt.pi() / 2.0) + " " + mt.cos(0.0) + " " + mt.tan(0.0));
io.print(mt.deg2rad(180.0) + " " + mt.rad2deg(mt.pi()));
