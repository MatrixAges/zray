const std = @import("std");
const rx = @import("rx");
const h = @import("helpers.zig");

test "removed .store.rx files are rejected cleanly" {
    const root = h.node("Store", .{ .name = "scheduler", .version = "1" }, &.{});
    const issue = try h.expectError("scheduler.store.rx", root, .context);

    try std.testing.expect(std.mem.indexOf(u8, issue.message, ".store.rx has been removed") != null);
}

test "removed Store element and Call setter attribute are rejected inside modules" {
    _ = try h.expectError("orders.rx", h.module(&.{h.node("Store", .{ .from = "scheduler" }, &.{})}), .unexpected_element);
    _ = try h.expectError("orders.rx", h.module(&.{h.node("Call", .{ .@"fn" = "advance", .in = "$in", .setter = "[$store.jobs.state]" }, &.{})}), .unknown_attribute);
}

test "module State references validate attributes and duplicate aliases" {
    try h.expectValid("orders.rx", h.module(&.{h.node("State", .{ .from = "./jobs.state", .as = "jobs" }, &.{})}));

    _ = try h.expectError("orders.rx", h.module(&.{h.node("State", .{ .name = "jobs" }, &.{})}), .unknown_attribute);

    _ = try h.expectError("orders.rx", h.module(&.{
        h.node("State", .{ .from = "jobs" }, &.{}),
        h.node("State", .{ .from = "backup", .as = "jobs" }, &.{}),
    }), .context);
}
