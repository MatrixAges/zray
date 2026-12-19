const std = @import("std");
const math = @import("math_zx");

test "math pure f64 operations match IEEE 754 semantics" {
    try std.testing.expectEqual(@as(f64, 3.0), math.sqrt(9.0));
    try std.testing.expectEqual(@as(f64, 0.0), math.sqrt(0.0));
    try std.testing.expectEqual(@as(f64, 4.5), math.abs(-4.5));
    try std.testing.expectEqual(@as(f64, 0.0), math.abs(-0.0));
    try std.testing.expectEqual(@as(f64, -2.0), math.floor(-1.2));
    try std.testing.expectEqual(@as(f64, 1.0), math.floor(1.9));
    try std.testing.expectEqual(@as(f64, -1.0), math.ceil(-1.2));
    try std.testing.expectEqual(@as(f64, 2.0), math.ceil(1.1));
    try std.testing.expectEqual(@as(f64, 3.0), math.round(2.5));
    try std.testing.expectEqual(@as(f64, -3.0), math.round(-2.5));
    try std.testing.expectEqual(@as(f64, -5.0), math.min(-5.0, 2.0));
    try std.testing.expectEqual(@as(f64, 2.0), math.max(-5.0, 2.0));
    try std.testing.expectEqual(@as(f64, 1024.0), math.pow(2.0, 10.0));
    try std.testing.expectEqual(@as(f64, 1.0), math.exp(0.0));
    try std.testing.expectEqual(@as(f64, 0.0), math.ln(1.0));
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), math.ln(math.exp(2.0)), 1e-12);
    try std.testing.expectEqual(@as(f64, 0.0), math.sin(0.0));
    try std.testing.expectEqual(@as(f64, 1.0), math.cos(0.0));
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), math.sin(std.math.pi / 2.0), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, -1.0), math.cos(std.math.pi), 1e-12);
}

test "math edge cases match IEEE 754 and FDLIBM semantics" {
    const inf = std.math.inf(f64);
    const nan = std.math.nan(f64);
    const neg_zero: f64 = -0.0;
    const sub_min: f64 = @bitCast(@as(u64, 1));

    try std.testing.expectEqual(@as(u64, @bitCast(neg_zero)), @as(u64, @bitCast(math.sqrt(neg_zero))));
    try std.testing.expectEqual(inf, math.sqrt(inf));
    try std.testing.expect(std.math.isNan(math.sqrt(-1.0)));
    try std.testing.expect(std.math.isNan(math.sqrt(nan)));
    try std.testing.expectEqual(@sqrt(sub_min), math.sqrt(sub_min));
    try std.testing.expectEqual(@as(u64, @bitCast(@as(f64, 0.0))), @as(u64, @bitCast(math.abs(neg_zero))));
    try std.testing.expectEqual(@as(f64, 1.0), math.round(0.5));
    try std.testing.expectEqual(@as(f64, -1.0), math.round(-0.5));
    try std.testing.expectEqual(@as(u64, @bitCast(neg_zero)), @as(u64, @bitCast(math.round(neg_zero))));
    try std.testing.expectEqual(@as(f64, 2.0), math.min(nan, 2.0));
    try std.testing.expectEqual(@as(f64, 2.0), math.max(nan, 2.0));
    try std.testing.expectEqual(@as(u64, @bitCast(neg_zero)), @as(u64, @bitCast(math.min(neg_zero, 0.0))));
    try std.testing.expectEqual(@as(u64, @bitCast(@as(f64, 0.0))), @as(u64, @bitCast(math.max(neg_zero, 0.0))));
    try std.testing.expectEqual(@as(f64, 1.0), math.pow(nan, 0.0));
    try std.testing.expectEqual(@as(f64, 1.0), math.pow(1.0, nan));
    try std.testing.expectEqual(@as(f64, 1.0), math.pow(-1.0, inf));
    try std.testing.expectEqual(@as(f64, -8.0), math.pow(-2.0, 3.0));
    try std.testing.expectEqual(@as(f64, 16.0), math.pow(-2.0, 4.0));
    try std.testing.expect(std.math.isNan(math.pow(-2.0, 2.5)));
    try std.testing.expectEqual(inf, math.pow(0.0, -1.0));
    try std.testing.expectEqual(sub_min, math.pow(2.0, -1074.0));
    try std.testing.expectEqual(inf, math.exp(800.0));
    try std.testing.expectEqual(@as(f64, 0.0), math.exp(-800.0));
    try std.testing.expectEqual(@as(f64, 0.0), math.exp(-inf));
    try std.testing.expectEqual(-inf, math.ln(0.0));
    try std.testing.expectEqual(inf, math.ln(inf));
    try std.testing.expect(std.math.isNan(math.ln(-1.0)));
    try std.testing.expectApproxEqRel(@exp(12.345), math.exp(12.345), 1e-13);
    try std.testing.expectApproxEqRel(@log(12.345), math.ln(12.345), 1e-13);
    try std.testing.expect(std.math.isNan(math.sin(inf)));
    try std.testing.expect(std.math.isNan(math.cos(inf)));
    try std.testing.expectApproxEqAbs(@sin(1e20), math.sin(1e20), 1e-13);
    try std.testing.expectApproxEqAbs(@cos(1e20), math.cos(1e20), 1e-13);
}
