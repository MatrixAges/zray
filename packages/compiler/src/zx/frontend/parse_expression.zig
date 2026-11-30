const std = @import("std");
const zx = @import("zx");
const Parser = @import("parser.zig");
const lex = @import("lexer").lex;
const diagnostic = @import("parse.zig").Diagnostics;
const retention = @import("parse.zig").Retention;
const generated_parser = @import("parser_options").generated_parser;

pub const Parsed = struct {
    source: []const u8,
    file_name: []const u8,
    lexed: zx.syntax.Lexed,
    expression: *const zx.ast.Expression,
    analysis: if (generated_parser) union(enum) {
        indexed: @import("generated_expression").Output,
        literal: []const u8,
    } else void,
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
    node.* = .{ .span = .{ .start = 0, .end = value.len }, .depth = 1, .value = .{ .string = try std.json.Stringify.valueAlloc(temporary, value, .{}) } };

    const owned_source = try temporary.dupe(u8, value);
    const owned_name = try temporary.dupe(u8, file_name);

    return .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = .{ .tokens = &.{}, .comments = &.{} },
        .expression = node,
        .analysis = if (generated_parser) .{ .literal = node.value.string } else {},
    } } };
}

const NativeResult = Result;

pub const ExpressionInput = struct {
    const program = @import("module_result.zig").IndexedSyntax;
    pub const indexed_enabled = generated_parser;
    pub const View = if (indexed_enabled) program.View(@import("generated_expression").Output) else void;

    pub const Indexed = if (indexed_enabled) struct {
        arena: std.heap.ArenaAllocator,
        syntax_arena: zx.Arena,
        source: []const u8,
        file_name: []const u8,
        output: @import("generated_expression").Output,
        order_words: ?program.Order = null,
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
        native: NativeResult,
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

    var reporter: zx.Reporter = .{};
    const temporary = arena.allocator();
    const owned_source = if (copy_input) try temporary.dupe(u8, source) else source;
    const owned_name = if (copy_input) try temporary.dupe(u8, file_name) else file_name;

    if (generated_parser) {
        const generated = @import("generated_expression");
        const adapter = @import("parse.zig").NativeTree;
        var scratch = zx.Arena.init(retention.scratch_backing);

        defer scratch.deinit();

        const output = generated.executeIn(scratch.allocator(), &.{
            .source = owned_source,
            .omit_tokens = indexed,
            .omit_comments = indexed,
        }) catch |err| {
            const issue = try diagnostic.generatedFailure(temporary, "expression parser", err);

            return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = issue } } };
        };

        if (output.diagnostic) |issue| {
            const published = try diagnostic.publish(temporary, issue);

            return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = published } } };
        }

        if (indexed) {
            const retained = try retention.retain(@import("generated_expression_retention"), allocator, output);

            return .{ .indexed = .{
                .arena = arena,
                .syntax_arena = retained.arena,
                .source = owned_source,
                .file_name = owned_name,
                .output = retained.output,
            } };
        }

        const expression = try adapter.expression(temporary, scratch.allocator(), owned_source, output);
        const tokens = try adapter.lexed(temporary, output);
        const retained = try retention.copyInto(@import("generated_expression_retention"), temporary, output, false);

        return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{
            .source = owned_source,
            .file_name = owned_name,
            .lexed = tokens,
            .expression = expression,
            .analysis = .{ .indexed = retained },
        } } } };
    }

    const lexed = lex(temporary, owned_source, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } } };
    };

    var parser = Parser{ .allocator = temporary, .source = owned_source, .tokens = lexed.tokens, .reporter = &reporter };

    const expression = parser.expression(0) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } } };
    };

    if (parser.current().kind != .eof) return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = .{
        .code = .syntax,
        .span = parser.current().span,
        .message = "expected the end of the expression",
    } } } };

    return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = lexed,
        .expression = expression,
        .analysis = {},
    } } } };
}

pub fn parseInteger(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!?u64 {
    if (@import("parser_options").generated_parser) {
        var storage: [0]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&storage);
        var arena = std.heap.ArenaAllocator.init(fixed.allocator());

        defer arena.deinit();

        return @import("generated_integer").execute(&arena, source) catch unreachable;
    }

    if (std.mem.indexOfScalar(u8, source, '_') == null) return std.fmt.parseInt(u64, source, 10) catch null;

    var clean: std.ArrayList(u8) = .empty;

    defer clean.deinit(allocator);

    for (source) |byte| if (byte != '_') try clean.append(allocator, byte);

    return std.fmt.parseInt(u64, clean.items, 10) catch null;
}
