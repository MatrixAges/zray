const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const stored = @import("../node/stored.zig");
const generated = @import("genz_options").generated_analysis;
const creating = @import("generated_auxiliary_create");
const State = if (generated) Payload(creating.executeState) else std.ArrayList(node.Declaration);
const Self = @This();

state: State,
pub fn init() Self {
    if (!generated) return .{ .state = .empty };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return .{ .state = zx.columns.invoke(creating.executeState, fixed.allocator(), &.{}) catch unreachable };
}

pub fn count(self: *const Self) usize {
    return if (generated) self.state.tags.items.len else self.state.items.len;
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: node.Declaration) std.mem.Allocator.Error!void {
    return self.state.append(allocator, value);
}

pub fn replace(self: *Self, index: usize, value: node.Declaration) void {
    self.state.items[index] = value;
}

pub fn appendConstants(self: *Self, allocator: std.mem.Allocator, source: anytype, comptime borrow_text: bool) std.mem.Allocator.Error![]const []const u8 {
    const first = self.state.constant_name.items.len;

    if (source.offsets.len == 0) return self.state.constant_name.items[first..];

    const entry = @import("generated_auxiliary_constant");
    _ = try self.apply(allocator, entry, .{ .source = source.*, .borrow_text = borrow_text });

    return self.state.constant_name.items[first..];
}

pub fn replaceConstant(self: *Self, allocator: std.mem.Allocator, index: usize, source: anytype) std.mem.Allocator.Error![]const u8 {
    const entry = @import("generated_auxiliary_replace");
    const result = try self.apply(allocator, entry, .{ .source = source.*, .index = index });

    return zx.columns.view([]const u8, result.name);
}

pub fn appendFunction(self: *Self, allocator: std.mem.Allocator, source: anytype, parameter_base: u32) std.mem.Allocator.Error!void {
    _ = try self.apply(allocator, @import("generated_auxiliary_function"), .{ .value = source.*, .parameter_base = parameter_base });
}

pub fn containsSeedFunction(self: *const Self, name: []const u8) bool {
    for (self.state.items) |value| {
        if (value == .function and std.mem.eql(u8, value.function.name, name)) return true;
    }

    return false;
}

pub fn functionNames(self: *const Self) []const []const u8 {
    return self.state.function_name.items;
}

pub fn store(self: *const Self, allocator: std.mem.Allocator, nodes: *@import("../node/storage.zig")) std.mem.Allocator.Error!stored.Declarations {
    if (!generated) return nodes.declarations(allocator, self.state.items);

    const View = Child(creating.Output);
    var columns: View = undefined;

    inline for (@typeInfo(View).@"struct".field_names) |name| @field(columns, name) = @field(self.state, name).items;

    const start: u32 = @intCast(nodes.declaration_rows.tags.items.len);

    @import("../node/import_payloads.zig").Dense.appendBorrowingText(allocator, &nodes.declaration_rows, &columns) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidAst => @panic("invalid auxiliary declaration columns"),
    };

    return .{ .start = start, .len = @intCast(self.count()) };
}

pub fn assembleSeed(self: *const Self, allocator: std.mem.Allocator, nodes: *@import("../node/storage.zig"), prefix: *@import("../node/blocks.zig").DeclarationSequence.Output, suffix: *@import("../node/blocks.zig").DeclarationSequence.Output) std.mem.Allocator.Error!stored.Declarations {
    const first = try nodes.declarations(allocator, prefix.items);
    const middle = try self.store(allocator, nodes);
    const last = try nodes.declarations(allocator, suffix.items);

    std.debug.assert(first.start + first.len == middle.start);
    std.debug.assert(middle.start + middle.len == last.start);

    return .{ .start = first.start, .len = first.len + middle.len + last.len };
}

fn apply(self: *Self, allocator: std.mem.Allocator, comptime entry: type, factors: anytype) std.mem.Allocator.Error!Payload(entry.executeState) {
    const Parameter = @typeInfo(@TypeOf(entry.executeState)).@"fn".param_types[1].?;
    const Request = Child(Parameter);
    var input: Request = undefined;
    const column = if (@hasField(Request, "source")) "source" else "value";
    const Field = @FieldType(Request, column);
    const descriptor = borrow(Child(Field), @field(factors, column));

    input.state = zx.columns.view(@FieldType(Request, "state"), self.state);

    @field(input, column) = if (@typeInfo(Field) == .pointer) &descriptor else descriptor;

    inline for (@typeInfo(@TypeOf(factors)).@"struct".field_names) |name| {
        if (comptime !std.mem.eql(u8, name, column)) @field(input, name) = @field(factors, name);
    }

    const result = entry.executeState(allocator, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| return failure(err);

    if (!result.valid) return error.OutOfMemory;

    self.state = zx.columns.view(State, result.state);

    return result;
}

fn Payload(comptime function: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(function)).@"fn".return_type.?).error_union.payload;
}

fn Child(comptime Value: type) type {
    return if (@typeInfo(Value) == .pointer) std.meta.Child(Value) else Value;
}

fn borrow(comptime Target: type, source: anytype) Target {
    if (Target == @TypeOf(source)) return source;

    if (@typeInfo(Target) == .@"struct") {
        if (@hasField(Target, "items") and @hasField(Target, "storage")) return .{
            .items = @import("../node/view.zig").slice(@FieldType(Target, "items"), source),
            .storage = .plain,
        };

        var result: Target = undefined;

        inline for (@typeInfo(Target).@"struct".field_names) |name| {
            @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin")) null else borrow(@FieldType(Target, name), @field(source, name));
        }

        return result;
    }

    const info = @typeInfo(Target);

    if (info == .pointer and info.pointer.size == .slice and @typeInfo(info.pointer.child) == .@"enum") {
        return zx.columns.slice(Target, source);
    }

    return zx.columns.storage.view(Target, source);
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid auxiliary declaration operation"),
    };
}
