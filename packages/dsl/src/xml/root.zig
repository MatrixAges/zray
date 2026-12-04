const std = @import("std");
const ast = @import("../ast.zig");
const diagnostics = @import("../diagnostic.zig");

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    source: []const u8 = "",
    value: union(enum) { node: ast.Node, diagnostic: diagnostics.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};
