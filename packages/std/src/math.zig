const std = @import("std");

pub inline fn sqrt(x: f64) f64 {
    return @sqrt(x);
}

pub inline fn abs(x: f64) f64 {
    return @abs(x);
}

pub inline fn floor(x: f64) f64 {
    return @floor(x);
}

pub inline fn ceil(x: f64) f64 {
    return @ceil(x);
}

pub inline fn round(x: f64) f64 {
    return @round(x);
}

pub inline fn min(a: f64, b: f64) f64 {
    return @min(a, b);
}

pub inline fn max(a: f64, b: f64) f64 {
    return @max(a, b);
}

pub inline fn ln(x: f64) f64 {
    return @log(x);
}

pub inline fn exp(x: f64) f64 {
    return @exp(x);
}

pub inline fn pow(base: f64, exponent: f64) f64 {
    return std.math.pow(f64, base, exponent);
}

pub inline fn sin(x: f64) f64 {
    return @sin(x);
}

pub inline fn cos(x: f64) f64 {
    return @cos(x);
}
