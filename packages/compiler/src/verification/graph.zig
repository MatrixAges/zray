const std = @import("std");
const zx = @import("zx");
const terms = @import("execution/expression.zig");
const failure = @import("execution/context.zig").failure;
const registration = @import("generated_bind_symbolic_definition");
const selection = @import("generated_select_symbolic_value");
const Self = @This();
const limits = @import("generated_verification_graph_constants").@"zx.constants";
pub const Origin = struct { file_name: []const u8, span: zx.Span };
pub const Definition = struct { name: []const u8, expression: []const u8, width: u16, origin: Origin };
pub const Definitions = std.MultiArrayList(Definition);

allocator: std.mem.Allocator,
reporter: *zx.Reporter,
definitions: Definitions = .empty,
index: []u64 = &.{},
calls: CallCache = .{},
steps: usize = 0,
pub fn step(self: *Self, span: zx.Span) zx.Error!void {
    if (self.steps >= limits.max_steps) return self.reporter.fail(.unsupported, span, limits.step_limit_message);

    self.steps += 1;
}

pub fn bind(self: *Self, expression: []const u8, width: u16, origin: Origin) zx.Error![]const u8 {
    const rows = self.definitions.slice();

    const input: std.meta.Child(registration.Input) = .{
        .expression = expression,
        .lookup = &.{
            .keys = rows.items(.expression),
            .key = expression,
            .widths = rows.items(.width),
            .width = width,
            .buckets = @ptrCast(&self.index),
            .capacity = self.index.len,
        },
        .origin = &.{
            .count = rows.len,
            .file = origin.file_name,
            .previous = if (rows.len == 0) null else rows.items(.origin)[rows.len - 1].file_name,
        },
        .names = rows.items(.name),
    };

    const plan = registration.executeIn(self.allocator, &input) catch |err| return failure(err);

    if (plan.failure) |rejected| {
        if (rejected.message) |message| return self.reporter.fail(.unsupported, origin.span, message);

        return error.InvalidSource;
    }

    if (plan.definition) |definition| {
        try self.definitions.ensureUnusedCapacity(self.allocator, 1);

        const owned_buckets = if (definition.resized) try self.allocator.dupe(u64, definition.buckets) else null;

        self.definitions.appendAssumeCapacity(.{
            .name = definition.name,
            .expression = expression,
            .width = width,
            .origin = .{ .file_name = definition.file, .span = origin.span },
        });

        if (owned_buckets) |next| {
            self.allocator.free(self.index);

            self.index = next;
        } else {
            self.index[@intCast(definition.slot)] = definition.value;
        }
    }

    return plan.name.?;
}

/// Every composite is assembled from evaluations whose scalar leaves are already bound.
pub fn retain(self: *Self, program: zx.ir.Program, type_id: zx.ir.TypeId, input: terms.Value, span: zx.Span) zx.Error!terms.Value {
    const text = input.scalar orelse return input;
    const width = terms.symbolicWidth(program.typeOf(type_id)) orelse return self.reporter.fail(.unsupported, span, "symbolic graph requires boolean, enum or fixed-width integer values");

    return .{ .scalar = try self.bind(text, width, .{ .file_name = program.file_name, .span = span }) };
}

pub fn select(self: *Self, program: zx.ir.Program, type_id: zx.ir.TypeId, condition: []const u8, yes: terms.Value, no: terms.Value, span: zx.Span) zx.Error!terms.Value {
    const Request = std.meta.Child(selection.Input);
    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Request, "types")), program.types);
    const layout = terms.Value.layout(std.meta.Child(@FieldType(Request, "layout")));
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const allocator = scratch.allocator();

    const input: Request = .{
        .types = &types,
        .type_id = @backingInt(type_id),
        .condition = condition,
        .yes = std.mem.asBytes(&yes),
        .no = std.mem.asBytes(&no),
        .layout = &layout,
        .destination = null,
        .steps = null,
    };

    const plan = zx.columns.invoke(selection.executeIn, allocator, &input) catch |err| return failure(err);
    const targets = try allocator.alloc([]terms.Value, plan.steps.len);
    var result: terms.Value = undefined;

    for (plan.steps, targets) |operation, *destination| {
        const place = operation.destination;
        const target = if (place.parent) |parent| &targets[@intCast(parent)][@intCast(place.member)] else &result;

        destination.* = &.{};

        target.* = switch (operation.action) {
            .Text => text: {
                const term = if (operation.transient.?) try self.allocator.dupe(u8, operation.text.?) else operation.text.?;

                break :text try self.retain(program, @fromBackingInt(operation.type_id), .{ .scalar = term }, span);
            },
            .Reuse => @as(*const terms.Value, @ptrCast(@alignCast(operation.source.?.ptr))).*,
            .Allocate => fields: {
                const items = try self.allocator.alloc(terms.Value, @intCast(operation.count));

                destination.* = items;

                break :fields .{ .fields = items };
            },
        };
    }

    if (!plan.valid) return error.InvalidSource;

    return result;
}

fn Lookup(comptime Key: type) type {
    return union(enum) { hit: terms.Evaluation, miss: Key };
}

fn equalTerms(left_target: u32, left_terms: []const []const u8, right_target: u32, right_terms: []const []const u8) bool {
    const rule = @import("generated_verification_call_equal");

    const input: std.meta.Child(rule.Input) = .{
        .left = &.{ .target = left_target, .terms = left_terms },
        .right = &.{ .target = right_target, .terms = right_terms },
    };

    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;
}

const CallCache = struct {
    const Source = @This();
    const Allocator = std.mem.Allocator;
    pub const Key = struct { target: u32, start: usize, length: usize, digest: u64 };

    const Context = struct {
        leaves: []const []const u8,
        pub fn hash(_: Context, key: Key) u64 {
            return key.digest;
        }
        pub fn eql(self: Context, left: Key, right: Key) bool {
            return equalTerms(left.target, self.leaves[left.start..][0..left.length], right.target, self.leaves[right.start..][0..right.length]);
        }
    };
    const ProbeKey = struct { target: u32, terms: []const []const u8, digest: u64 };

    const ProbeContext = struct {
        leaves: []const []const u8,
        pub fn hash(_: ProbeContext, key: ProbeKey) u64 {
            return key.digest;
        }
        pub fn eql(self: ProbeContext, probe: ProbeKey, stored: Key) bool {
            return equalTerms(probe.target, probe.terms, stored.target, self.leaves[stored.start..][0..stored.length]);
        }
    };
    rows: std.HashMapUnmanaged(Key, terms.Evaluation, Context, std.hash_map.default_max_load_percentage) = .empty,
    leaves: std.ArrayList([]const u8) = .empty,
    pub fn lookup(self: *Source, allocator: Allocator, target: u32, argument: terms.Value) Allocator.Error!Lookup(Key) {
        const entry = @import("generated_lookup_symbolic_call");
        const Input = std.meta.Child(entry.Input);
        const layout = terms.Value.layout(std.meta.Child(@FieldType(Input, "layout")));

        const input: Input = .{
            .argument = std.mem.asBytes(&argument),
            .layout = &layout,
            .target = target,
        };

        var scratch = std.heap.ArenaAllocator.init(allocator);
        var buffer: [4096]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const key = entry.executeIn(memory.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (self.rows.getAdapted(
            Source.ProbeKey{ .target = key.target, .terms = key.terms, .digest = key.digest },
            Source.ProbeContext{ .leaves = self.leaves.items },
        )) |value| {
            return .{ .hit = value };
        }

        // Offsets survive pool growth while a nested call evaluates this miss.
        const start = self.leaves.items.len;

        try self.leaves.appendSlice(allocator, key.terms);

        return .{ .miss = .{ .target = key.target, .start = start, .length = key.terms.len, .digest = key.digest } };
    }
    pub fn publish(self: *Source, allocator: Allocator, key: Key, result: terms.Evaluation) Allocator.Error!void {
        try self.rows.putContext(allocator, key, result, .{ .leaves = self.leaves.items });
    }
};
