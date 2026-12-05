const std = @import("std");
const math = @import("standard").math;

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
