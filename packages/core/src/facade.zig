const std = @import("std");
const view = @import("facade_view.zig");

pub const Options = struct { wrap_in: bool = false, wrap_out: bool = false, value_out: bool = false };

pub fn Operation(comptime Generated: type, comptime op_tag: []const u8, comptime field: []const u8) type {
    return OperationWith(Generated, op_tag, field, .{});
}

pub fn OperationWith(comptime Generated: type, comptime op_tag: []const u8, comptime field: []const u8, comptime options: Options) type {
    const Request = std.meta.Child(Generated.Input);
    const Response = std.meta.Child(Generated.Output);
    const RawIn = @typeInfo(@FieldType(Request, field)).optional.child;
    const RawOut = @typeInfo(@FieldType(Response, field)).optional.child;
    const borrow = !options.wrap_in and @typeInfo(RawIn) == .pointer and @typeInfo(RawIn).pointer.size == .one;
    const InSrc = if (options.wrap_in) std.meta.Child(RawIn) else RawIn;
    const has_value_api = @hasDecl(Generated, "executeValue");
    const VReqRaw = if (has_value_api) @typeInfo(@TypeOf(Generated.executeValue)).@"fn".param_types[1].? else void;
    const VResRaw = if (has_value_api) @typeInfo(@typeInfo(@TypeOf(Generated.executeValue)).@"fn".return_type.?).error_union.payload else void;
    const VIn = if (has_value_api) @typeInfo(@FieldType(view.Deref(VReqRaw), field)).optional.child else void;
    const VOut = if (has_value_api) @typeInfo(@FieldType(view.Deref(VResRaw), field)).optional.child else void;
    const can_value_in = has_value_api and (@typeInfo(VReqRaw) != .pointer) and (@typeInfo(VResRaw) != .pointer) and view.canView(VIn, InSrc);
    const use_value_out = options.value_out and !options.wrap_out and can_value_in;

    if (options.value_out and !use_value_out) @compileError("facade value_out requires executeValue with compatible view input");

    return struct {
        pub const Input = if (options.wrap_in) @FieldType(std.meta.Child(RawIn), "value") else RawIn;
        pub const ValueInput = if (borrow) std.meta.Child(RawIn) else Input;
        pub const Output = if (options.wrap_out) @FieldType(std.meta.Child(RawOut), "value") else if (use_value_out) VOut else RawOut;
        pub const DirectInput = VIn;
        pub const DirectOutput = VOut;
        pub const toView = view.toView;

        pub fn executeDirect(allocator: std.mem.Allocator, in: DirectInput) !DirectOutput {
            if (comptime !(has_value_api and (@typeInfo(VReqRaw) != .pointer) and (@typeInfo(VResRaw) != .pointer))) {
                @compileError("facade executeDirect requires value-based executeValue");
            }

            var vreq = std.mem.zeroInit(view.Deref(VReqRaw), .{ .op = @field(@FieldType(view.Deref(VReqRaw), "op"), op_tag) });

            @field(vreq, field) = in;

            return @field(try Generated.executeValue(allocator, vreq), field).?;
        }
        pub fn executeIn(allocator: std.mem.Allocator, in: Input) !Output {
            const wrapped = if (options.wrap_in) @as(std.meta.Child(RawIn), .{ .value = in }) else {};

            if (comptime use_value_out) {
                var vreq = std.mem.zeroInit(view.Deref(VReqRaw), .{ .op = @field(@FieldType(view.Deref(VReqRaw), "op"), op_tag) });

                @field(vreq, field) = view.toView(VIn, if (options.wrap_in) wrapped else in);

                return @field(try Generated.executeValue(allocator, vreq), field).?;
            } else {
                if (comptime can_value_in) {
                    const direct = if (options.wrap_out) @typeInfo(VOut) == .@"struct" and @hasField(VOut, "value") and @FieldType(VOut, "value") == Output else VOut == RawOut;
                    const boxed = !options.wrap_out and @typeInfo(RawOut) == .pointer and @typeInfo(RawOut).pointer.size == .one and VOut == std.meta.Child(RawOut);

                    if (comptime direct or boxed) {
                        var vreq = std.mem.zeroInit(view.Deref(VReqRaw), .{ .op = @field(@FieldType(view.Deref(VReqRaw), "op"), op_tag) });

                        @field(vreq, field) = view.toView(VIn, if (options.wrap_in) wrapped else in);

                        const val = @field(try Generated.executeValue(allocator, vreq), field).?;

                        if (comptime direct) return if (options.wrap_out) val.value else val;

                        const ptr = try allocator.create(VOut);
                        ptr.* = val;

                        return ptr;
                    }
                }

                var req = std.mem.zeroInit(Request, .{ .op = @field(@FieldType(Request, "op"), op_tag) });

                @field(req, field) = if (options.wrap_in) &wrapped else in;

                const value = @field(try Generated.executeIn(allocator, &req), field).?;

                return if (options.wrap_out) value.value else value;
            }
        }
        pub fn executeValue(allocator: std.mem.Allocator, in: ValueInput) !Output {
            return executeIn(allocator, if (borrow) &in else in);
        }

        pub fn execute(arena: *std.heap.ArenaAllocator, in: Input) !Output {
            return executeIn(arena.allocator(), in);
        }
    };
}
