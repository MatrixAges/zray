const std = @import("std");
const generated = @import("lint_layout");
const core = @import("zx");
const syntax = core.syntax.borrow;
pub const use_default_width = 0;

pub fn format(allocator: std.mem.Allocator, source: []const u8, projection: *const Projection, width: usize, level: usize) std.mem.Allocator.Error![]u8 {
    return apply(allocator, source, projection, .{ .width = width, .level = level }, null);
}

pub fn formatWithLineEnding(allocator: std.mem.Allocator, source: []const u8, projection: *const Projection, width: usize, level: usize, newline: []const u8) std.mem.Allocator.Error![]u8 {
    return apply(allocator, source, projection, .{ .width = width, .level = level }, newline);
}

pub fn indent(allocator: std.mem.Allocator, source: []const u8, projection: *const Projection, level: usize) std.mem.Allocator.Error![]u8 {
    return apply(allocator, source, projection, .{ .level = level, .indent_only = true }, null);
}

pub fn formatAttribute(allocator: std.mem.Allocator, source: []const u8, projection: *const Projection, level: usize, prefix: usize, newline: []const u8) std.mem.Allocator.Error![]u8 {
    return apply(allocator, source, projection, .{ .level = level, .prefix = prefix, .suffix = 1 }, newline);
}

fn apply(allocator: std.mem.Allocator, source: []const u8, projection: *const Projection, options: Options, newline: ?[]const u8) std.mem.Allocator.Error![]u8 {
    if (projection.failed) return error.OutOfMemory;

    return formatProjected(allocator, source, projection, options, newline);
}

pub const Projection = struct {
    allocator: std.mem.Allocator,
    raw_tokens: []const RawSpan,
    raw_comments: []const RawSpan,
    ops: std.ArrayList(Op) = .empty,
    failed: bool = false,
    pub fn init(allocator: std.mem.Allocator, _: []const u8, tokens: anytype, comments: anytype) std.mem.Allocator.Error!Projection {
        const raw_tokens = try allocator.alloc(RawSpan, tokens.len);

        errdefer allocator.free(raw_tokens);

        const raw_comments = try allocator.alloc(RawSpan, comments.len);

        for (0..tokens.len, raw_tokens) |index, *target| {
            const span = core.syntax.header.span(syntax.item(tokens, index).span);

            target.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };
        }

        for (0..comments.len, raw_comments) |index, *target| {
            const span = core.syntax.header.span(syntax.item(comments, index));

            target.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };
        }

        return .{ .allocator = allocator, .raw_tokens = raw_tokens, .raw_comments = raw_comments };
    }

    pub fn excludeStart(self: *Projection, offset: usize, block: bool) void {
        self.record(.ExcludeStart, offset, 0, 0, block);
    }

    pub fn excludeEnding(self: *Projection, end: usize, block: bool) void {
        self.record(.ExcludeEnding, 0, end, 0, block);
    }

    pub fn multilineEnding(self: *Projection, end: usize) void {
        self.record(.MultilineEnding, 0, end, 0, false);
    }

    pub fn boundary(self: *Projection, offset: usize) void {
        self.record(.Boundary, offset, 0, 0, false);
    }

    pub fn list(self: *Projection, start: usize, count: usize) void {
        if (count >= 2) self.record(.List, start, 0, count, false);
    }

    pub fn condition(self: *Projection, span: core.Span) void {
        self.record(.Condition, span.start, span.end, 0, false);
    }

    pub fn excludeRange(self: *Projection, span: core.Span) void {
        self.record(.ExcludeRange, span.start, span.end, 0, false);
    }

    fn record(self: *Projection, kind: @FieldType(Op, "kind"), start: usize, end: usize, count: usize, flag: bool) void {
        if (self.failed) return;

        self.ops.append(self.allocator, .{ .kind = kind, .start = start, .end = end, .count = count, .flag = flag }) catch {
            self.failed = true;
        };
    }
};

pub const indentation = struct {
    pub const width = 4;

    pub const zx = struct {
        pub fn format(allocator: std.mem.Allocator, source: []const u8, tokens: anytype, comments: anytype) std.mem.Allocator.Error![]u8 {
            return formatAt(allocator, source, tokens, comments, 0);
        }
        pub fn formatAt(allocator: std.mem.Allocator, source: []const u8, tokens: anytype, comments: anytype, base_level: usize) std.mem.Allocator.Error![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const projection = try Projection.init(arena.allocator(), source, tokens, comments);

            return indent(allocator, source, &projection, base_level);
        }
    };
};

const Input = std.meta.Child(generated.Input);
const ProjectionInput = std.meta.Child(@FieldType(Input, "projection"));
const RawSpan = std.meta.Child(std.meta.Child(@FieldType(ProjectionInput, "raw_tokens")));
const Op = std.meta.Child(std.meta.Child(@FieldType(ProjectionInput, "ops")));

const Options = struct {
    width: usize = 0,
    level: usize = 0,
    indent_only: bool = false,
    prefix: usize = 0,
    suffix: usize = 0,
};

pub fn attributeRequired(source: []const u8, level: usize, prefix: usize) bool {
    var storage: [256]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);

    const output = generated.executeValue(fixed.allocator(), .{
        .source = source,
        .newline = "\n",
        .layout = .{ .tokens = &.{}, .width = 0, .level = level, .indent_only = false, .prefix = prefix, .suffix = 0 },
        .check_attribute = true,
        .projection = .{ .source_text = "", .raw_tokens = &.{}, .raw_comments = &.{}, .ops = &.{} },
    }) catch unreachable;

    return output.required;
}

fn formatProjected(allocator: std.mem.Allocator, source: []const u8, projection: *const Projection, options: Options, newline: ?[]const u8) std.mem.Allocator.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();

    const output = generated.executeValue(temporary, .{
        .projection = .{
            .source_text = source,
            .raw_tokens = try borrowRows(RawSpan, temporary, projection.raw_tokens),
            .raw_comments = try borrowRows(RawSpan, temporary, projection.raw_comments),
            .ops = projection.ops.items,
        },
        .source = source,
        .newline = newline,
        .layout = .{ .tokens = &.{}, .width = options.width, .level = options.level, .indent_only = options.indent_only, .prefix = options.prefix, .suffix = options.suffix },
        .check_attribute = false,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return allocator.dupe(u8, output.formatted);
}

fn borrowRows(comptime Row: type, allocator: std.mem.Allocator, items: []const Row) std.mem.Allocator.Error![]const *const Row {
    const pointers = try allocator.alloc(*const Row, items.len);

    for (items, pointers) |*item, *slot| slot.* = item;

    return pointers;
}
