const std = @import("std");
const zx = @import("zx");
const ExpressionRule = zx.facade.Operation(@import("generated_parser"), "Expression", "expression");
const diagnostic = @import("parse.zig").Diagnostics;
const retention = @import("parse.zig").Retention;

pub const Parsed = struct {
    source: []const u8,
    file_name: []const u8,
    lexed: zx.syntax.Lexed,
    expression: *const zx.ast.Expression,
    analysis: union(enum) {
        indexed: ExpressionRule.Output,
        literal: []const u8,
    },
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { parsed: Parsed, diagnostic: zx.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn string(allocator: std.mem.Allocator, value: []const u8, file_name: []const u8) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const temporary = arena.allocator();
    const node = try temporary.create(zx.ast.Expression);

    const quoted = zx.facade.Operation(@import("generated_parser"), "ExpressionQuote", "expression_quote").executeIn(temporary, value) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    node.* = .{ .span = .{ .start = 0, .end = value.len }, .depth = 1, .value = .{ .string = quoted } };

    const owned_source = try temporary.dupe(u8, value);
    const owned_name = try temporary.dupe(u8, file_name);

    return .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = .{ .tokens = &.{}, .comments = &.{} },
        .expression = node,
        .analysis = .{ .literal = node.value.string },
    } } };
}

const NativeResult = Result;

pub const ExpressionInput = struct {
    const program = @import("module_result.zig").IndexedSyntax;
    pub const View = program.View(ExpressionRule.Output);

    pub const Indexed = struct {
        arena: std.heap.ArenaAllocator,
        syntax_arena: zx.Arena,
        source: []const u8,
        file_name: []const u8,
        output: ExpressionRule.Output,
        order_words: ?program.Order = null,
        pub fn prepareOrder(self: *@This()) std.mem.Allocator.Error!void {
            if (self.order_words != null) return;

            self.order_words = try program.retainOrder(self.arena.allocator(), self.output);
        }
        pub fn view(self: @This(), allocator: std.mem.Allocator) std.mem.Allocator.Error!View {
            if (self.order_words) |words| return View.fromOrder(self.source, self.output, words);

            return View.init(allocator, self.source, self.output);
        }
    };

    pub const Result = union(enum) {
        native: NativeResult,
        indexed: Indexed,
        pub fn deinit(self: *@This()) void {
            switch (self.*) {
                .native => |*result| result.deinit(),
                .indexed => |*result| {
                    result.syntax_arena.deinit();
                    result.arena.deinit();
                },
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
};

pub const InputResult = ExpressionInput.Result;

pub fn parse(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!Result {
    const result = try parseWithMode(false, true, allocator, source, file_name);

    return result.native;
}

pub fn parseInput(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!InputResult {
    return parseWithMode(true, true, allocator, source, file_name);
}

/// The caller keeps the source and filename alive until it releases the parse result.
pub fn parseBorrowedInput(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!InputResult {
    return parseWithMode(true, false, allocator, source, file_name);
}

fn parseWithMode(comptime indexed: bool, copy_input: bool, allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!InputResult {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const temporary = arena.allocator();
    const owned_source = if (copy_input) try temporary.dupe(u8, source) else source;
    const owned_name = if (copy_input) try temporary.dupe(u8, file_name) else file_name;
    const generated = ExpressionRule;
    const adapter = @import("parse.zig").NativeTree;
    var scratch = zx.Arena.init(retention.scratch_backing);

    defer scratch.deinit();

    const output = generated.executeIn(scratch.allocator(), &.{
        .source = owned_source,
        .indexed = indexed,
    }) catch |err| return failed(arena, try diagnostic.generatedFailure(temporary, "expression parser", err));

    if (output.diagnostic) |issue| return failed(arena, try diagnostic.publish(temporary, issue));

    if (indexed) {
        const retained = try retention.retain(zx.facade.Operation(@import("generated_parser"), "ExpressionRetention", "expression_retention"), allocator, output);

        return .{ .indexed = .{
            .arena = arena,
            .syntax_arena = retained.arena,
            .source = owned_source,
            .file_name = owned_name,
            .output = retained.output,
        } };
    }

    const expression = try adapter.expression(temporary, scratch.allocator(), owned_source, output);
    const tokens = try adapter.materialize(.{ .allocator = temporary }, zx.syntax.Lexed, output);
    const retained = try retention.copyInto(zx.facade.Operation(@import("generated_parser"), "ExpressionRetention", "expression_retention"), temporary, output, false);

    return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = tokens,
        .expression = expression,
        .analysis = .{ .indexed = retained },
    } } } };
}

fn failed(arena: std.heap.ArenaAllocator, issue: zx.Diagnostic) InputResult {
    return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = issue } } };
}

pub fn parseInteger(_: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!?u64 {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "Integer", "integer", .{ .wrap_out = true });
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return rule.executeIn(scratch.allocator(), source) catch unreachable;
}
