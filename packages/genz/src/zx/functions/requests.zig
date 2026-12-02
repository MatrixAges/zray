const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("genz_options").generated_analysis;
const Seed = @import("requests/seed.zig");
const creating = @import("generated_function_requests_create");
const pushing = @import("generated_function_requests_push");
const State = if (generated) @typeInfo(@typeInfo(@TypeOf(creating.executeState)).@"fn".return_type.?).error_union.payload else Seed;
const Self = @This();

pub const Variant = enum {
    regular,
    value,
    thread,
    pub fn member(self: Variant) []const u8 {
        return switch (self) {
            .regular => "call",
            .value => "callValue",
            .thread => "callThread",
        };
    }
    pub fn name(self: Variant, allocator: std.mem.Allocator, id: ir.FunctionId) std.mem.Allocator.Error![]const u8 {
        return if (self == .regular)
            std.fmt.allocPrint(allocator, "function_{d}", .{@backingInt(id)})
        else
            std.fmt.allocPrint(allocator, "function_{d}_{s}", .{ @backingInt(id), @tagName(self) });
    }
};

pub const Item = struct { id: ir.FunctionId, variant: Variant, first: bool };
pub const Form = enum { Done, Native, FirstRegular, Regular, FirstValue, Value, FirstThread, Thread };
pub const Request = struct { id: ir.FunctionId, form: Form };

pub const Publisher = struct {
    pub const Operand = @import("../invocation/execute.zig").BorrowedArgument.Receipt(@import("generated_lower_invocation"));

    lowering: *@import("../lower.zig"),
    allocator: std.mem.Allocator,
    operand: Operand = .{},
    store_0: *Operand.State = undefined,
    store_1: *Operand.State = undefined,
    store_2: *Operand.State = undefined,
    pub fn commit(self: *Publisher, pending: anytype) std.mem.Allocator.Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
            if (@field(pending, slot)) |change| {
                const Record = std.meta.Child(@TypeOf(change));

                if (comptime @hasField(Record, "variant")) {
                    const variant: Variant = @enumFromInt(change.variant);

                    try self.lowering.function_requests.add(self.lowering.allocator, @fromBackingInt(change.id), variant);
                } else if (comptime std.mem.eql(u8, slot, Operand.slot)) {
                    @field(self, slot).* = try self.operand.publish(self.allocator, self.lowering, change);
                } else {
                    self.lowering.recordEffects(change);
                }
            }
        }
    }
};

state: State,
pub fn init(allocator: std.mem.Allocator, size: usize) std.mem.Allocator.Error!Self {
    if (!generated) return .{ .state = try Seed.init(allocator, size) };

    return .{ .state = creating.executeState(allocator, size) catch |err| return failure(err) };
}

pub fn add(self: *Self, allocator: std.mem.Allocator, id: ir.FunctionId, variant: Variant) std.mem.Allocator.Error!void {
    if (!generated) return self.state.add(allocator, id, variant);

    self.state = pushing.executeState(allocator, .{
        .state = self.state,
        .id = @backingInt(id),
        .variant = switch (variant) {
            .regular => .Regular,
            .value => .Value,
            .thread => .Thread,
        },
    }) catch |err| return failure(err);
}

pub fn next(self: *Self, native_modules: []const ?u32) ?Request {
    const cursor = self.state.next;

    if (cursor == self.state.items.items.len) return null;

    const item = self.state.items.items[cursor];

    self.state.next += 1;

    const form: Form = if (native_modules[@backingInt(item.id)] != null) .Native else switch (item.variant) {
        .regular => if (item.first) .FirstRegular else .Regular,
        .value => if (item.first) .FirstValue else .Value,
        .thread => if (item.first) .FirstThread else .Thread,
    };

    return .{ .id = item.id, .form = form };
}

pub fn threadEligible(self: *const @import("../lower.zig"), id: ir.FunctionId) bool {
    const index = @backingInt(id);

    if (index >= self.value_functions.len or !self.value_functions[index]) return false;

    const signature = self.program.functions.at(index);

    return signature.input_type == signature.output_type and self.program.typeOf(signature.output_type) == .object;
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    if (err == error.OutOfMemory) return error.OutOfMemory;

    std.debug.panic("function request state failed: {s}", .{@errorName(err)});
}
