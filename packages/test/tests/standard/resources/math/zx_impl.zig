const std = @import("std");
const program = @import("program");
var static_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

fn call1(op: u8, a: f64) f64 {
    return program.execute(&static_arena, .{ .op = op, .a = a, .b = 0.0 }) catch @panic("math bridge failed");
}

fn call2(op: u8, a: f64, b: f64) f64 {
    return program.execute(&static_arena, .{ .op = op, .a = a, .b = b }) catch @panic("math bridge failed");
}

pub fn sqrt(x: f64) f64 {
    return call1(0, x);
}

pub fn abs(x: f64) f64 {
    return call1(1, x);
}

pub fn floor(x: f64) f64 {
    return call1(2, x);
}

pub fn ceil(x: f64) f64 {
    return call1(3, x);
}

pub fn round(x: f64) f64 {
    return call1(4, x);
}

pub fn min(a: f64, b: f64) f64 {
    return call2(5, a, b);
}

pub fn max(a: f64, b: f64) f64 {
    return call2(6, a, b);
}

pub fn ln(x: f64) f64 {
    return call1(7, x);
}

pub fn exp(x: f64) f64 {
    return call1(8, x);
}

pub fn pow(base: f64, exponent: f64) f64 {
    return call2(9, base, exponent);
}

pub fn sin(x: f64) f64 {
    return call1(10, x);
}

pub fn cos(x: f64) f64 {
    return call1(11, x);
}
