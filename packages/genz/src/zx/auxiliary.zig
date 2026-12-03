const std = @import("std");
const zx = @import("zx");
const stored = @import("../node/stored.zig");
const facade = @import("generated_auxiliary_facade");
const Request = @typeInfo(@TypeOf(facade.executeState)).@"fn".param_types[1].?;
const Response = Payload(facade.executeState);
const State = @FieldType(Request, "state");
const Self = @This();

state: State,
pub fn init() Self {
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    const result = facade.executeState(fixed.allocator(), std.mem.zeroInit(Request, .{
        .op = .AuxiliaryCreate,
    })) catch unreachable;

    return .{ .state = result.state };
}

pub fn count(self: *const Self) usize {
    return self.state.tags.items.len;
}

pub fn appendConstants(self: *Self, allocator: std.mem.Allocator, source: anytype, comptime borrow_text: bool) std.mem.Allocator.Error![]const []const u8 {
    const first = self.state.constant_name.items.len;

    if (source.offsets.len == 0) return self.state.constant_name.items[first..];

    _ = try self.apply(allocator, "AuxiliaryConstant", "auxiliary_constant", .{ .source = source.*, .borrow_text = borrow_text });

    return self.state.constant_name.items[first..];
}

pub fn replaceConstant(self: *Self, allocator: std.mem.Allocator, index: usize, source: anytype) std.mem.Allocator.Error![]const u8 {
    const result = try self.apply(allocator, "AuxiliaryReplace", "auxiliary_replace", .{ .source = source.*, .index = index });

    return zx.columns.view([]const u8, result.name);
}

pub fn appendFunction(self: *Self, allocator: std.mem.Allocator, source: anytype, parameter_base: u32) std.mem.Allocator.Error!void {
    _ = try self.apply(allocator, "AuxiliaryFunction", "auxiliary_function", .{ .value = source.*, .parameter_base = parameter_base });
}

pub fn functionNames(self: *const Self) []const []const u8 {
    return self.state.function_name.items;
}

pub fn store(self: *const Self, allocator: std.mem.Allocator, nodes: *@import("../node/storage.zig")) std.mem.Allocator.Error!stored.Declarations {
    const View = Child(@FieldType(Child(facade.Output), "state"));
    var columns: View = undefined;

    inline for (@typeInfo(View).@"struct".field_names) |name| @field(columns, name) = @field(self.state, name).items;

    const start: u32 = @intCast(nodes.declaration_rows.tags.items.len);

    @import("../node/import_payloads.zig").Dense.appendBorrowingText(allocator, &nodes.declaration_rows, &columns) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidAst => @panic("invalid auxiliary declaration columns"),
    };

    return .{ .start = start, .len = @intCast(self.count()) };
}

fn apply(self: *Self, allocator: std.mem.Allocator, comptime tag: []const u8, comptime field: []const u8, factors: anytype) std.mem.Allocator.Error!@typeInfo(@FieldType(Response, field)).optional.child {
    const Argument = Child(@typeInfo(@FieldType(Request, field)).optional.child);
    const column = if (@hasField(Argument, "source")) "source" else "value";
    const Field = @FieldType(Argument, column);
    const descriptor = borrow(Child(Field), @field(factors, column));
    var argument: Argument = undefined;

    @field(argument, column) = if (@typeInfo(Field) == .pointer) &descriptor else descriptor;

    inline for (@typeInfo(@TypeOf(factors)).@"struct".field_names) |name| {
        if (comptime !std.mem.eql(u8, name, column)) @field(argument, name) = @field(factors, name);
    }

    var request = std.mem.zeroInit(Request, .{
        .op = @field(@FieldType(Request, "op"), tag),
        .state = self.state,
    });

    @field(request, field) = &argument;

    const result = facade.executeState(allocator, request) catch |err| return failure(err);
    const output = @field(result, field).?;

    if (!output.valid) return error.OutOfMemory;

    self.state = result.state;

    return output;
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
