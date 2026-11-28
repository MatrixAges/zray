const std = @import("std");
const zx = @import("zx");
const parser = @import("parse_expression.zig");
const program = @import("module_result.zig").IndexedSyntax;
pub const indexed_enabled = @import("parser_options").generated_parser;
pub const View = if (indexed_enabled) program.View(@import("generated_expression").Output) else void;

pub const Indexed = if (indexed_enabled) struct {
    arena: std.heap.ArenaAllocator,
    syntax_arena: zx.Arena,
    source: []const u8,
    file_name: []const u8,
    output: @import("generated_expression").Output,
    order_words: ?[]const u64 = null,
    pub fn prepareOrder(self: *@This()) std.mem.Allocator.Error!void {
        if (self.order_words != null) return;

        self.order_words = try program.retainOrder(self.arena.allocator(), self.output);
    }

    pub fn view(self: @This(), allocator: std.mem.Allocator) std.mem.Allocator.Error!View {
        if (self.order_words) |words| return View.fromOrder(self.source, self.output, words);

        return View.init(allocator, self.source, self.output);
    }
} else void;

pub const Result = union(enum) {
    native: parser.Result,
    indexed: Indexed,
    pub fn deinit(self: *@This()) void {
        switch (self.*) {
            .native => |*result| result.deinit(),
            .indexed => |*result| if (indexed_enabled) {
                result.syntax_arena.deinit();
                result.arena.deinit();
            } else unreachable,
        }

        self.* = undefined;
    }

    pub fn diagnostic(self: *const @This()) ?zx.Diagnostic {
        return switch (self.*) {
            .native => |result| if (result.value == .diagnostic) result.value.diagnostic else null,
            .indexed => null,
        };
    }
};
