const std = @import("std");
const view = @import("facade_view.zig");
pub const DerefOne = view.DerefOne;
pub const DerefOptional = view.DerefOptional;
pub const DerefField = view.DerefField;
pub const DerefOptionalField = view.DerefOptionalField;
pub const ref = view.ref;
pub const val = view.val;
pub const Options = struct { wrap_in: bool = false, wrap_out: bool = false, value_out: bool = false };

pub fn Operation(comptime Generated: type, comptime op_tag: []const u8, comptime field: []const u8) type {
    return OperationWith(Generated, op_tag, field, .{});
}

fn findUnionGroup(comptime U: type, comptime field: []const u8) []const u8 {
    const info = @typeInfo(U).@"union";
    var found: ?[]const u8 = null;

    inline for (info.field_names) |name| {
        const FieldT = @FieldType(U, name);

        if (@typeInfo(FieldT) == .@"struct" and @hasField(FieldT, field)) {
            if (found != null) @compileError("ambiguous grouped union field '" ++ field ++ "' in " ++ @typeName(U));

            found = name;
        }
    }

    return found orelse @compileError("grouped union field '" ++ field ++ "' not found in " ++ @typeName(U));
}

fn Envelope(comptime T: type, comptime op_tag: []const u8, comptime field: []const u8) type {
    if (T == void) return struct {
        pub const Payload = void;
    };

    const is_union = @typeInfo(T) == .@"union";

    const is_direct = comptime blk: {
        if (!is_union or !@hasField(T, op_tag)) break :blk false;

        const PayloadT = @FieldType(T, op_tag);

        if (@typeInfo(PayloadT) != .@"struct" or !@hasField(PayloadT, field)) break :blk true;

        break :blk @typeInfo(@FieldType(PayloadT, field)) != .optional;
    };

    const group_name: []const u8 = if (is_union and !is_direct) findUnionGroup(T, field) else "";
    const Group = if (is_union and !is_direct) @FieldType(T, group_name) else T;
    const Slot = if (is_direct) @FieldType(T, op_tag) else @FieldType(Group, field);
    const slot_is_opt = !is_direct and @typeInfo(Slot) == .optional;

    return struct {
        pub const Payload = if (slot_is_opt) @typeInfo(Slot).optional.child else Slot;

        fn initStruct(comptime S: type, target: *S, payload: Payload) void {
            const info = @typeInfo(S).@"struct";

            inline for (info.field_names, info.field_types) |name, FT| {
                if (comptime std.mem.eql(u8, name, field)) {
                    @field(target.*, name) = payload;
                } else if (comptime std.mem.eql(u8, name, "op")) {
                    @field(target.*, name) = @field(FT, op_tag);
                } else if (comptime @typeInfo(FT) == .optional) {
                    @field(target.*, name) = null;
                } else {
                    @field(target.*, name) = std.mem.zeroes(FT);
                }
            }
        }

        pub inline fn init(dst: *T, payload: Payload) void {
            if (comptime is_direct) {
                dst.* = @unionInit(T, op_tag, payload);

                return;
            }

            if (comptime is_union) {
                dst.* = @unionInit(T, group_name, undefined);

                initStruct(Group, &@field(dst.*, group_name), payload);

                return;
            }

            initStruct(T, dst, payload);
        }

        pub inline fn extract(value: T) Payload {
            if (comptime is_direct) return @field(value, op_tag);

            const container = if (comptime is_union) @field(value, group_name) else value;
            const slot = @field(container, field);

            return if (comptime slot_is_opt) slot.? else slot;
        }
    };
}

pub fn OperationWith(comptime Generated: type, comptime op_tag: []const u8, comptime field: []const u8, comptime options: Options) type {
    const Request = view.DerefOne(Generated.Input);
    const Response = Generated.Output;
    const ReqParam = @typeInfo(@TypeOf(Generated.executeIn)).@"fn".param_types[1].?;
    const req_by_ptr = @typeInfo(ReqParam) == .pointer and @typeInfo(ReqParam).pointer.size == .one;
    const ReqEnv = Envelope(Request, op_tag, field);
    const ResEnv = Envelope(Response, op_tag, field);
    const RawIn = ReqEnv.Payload;
    const RawOut = ResEnv.Payload;
    const has_value_api = @hasDecl(Generated, "executeValue");
    const VReqParam = if (has_value_api) @typeInfo(@TypeOf(Generated.executeValue)).@"fn".param_types[1].? else void;
    const vreq_by_ptr = has_value_api and @typeInfo(VReqParam) == .pointer and @typeInfo(VReqParam).pointer.size == .one;
    const VReq = if (vreq_by_ptr) std.meta.Child(VReqParam) else VReqParam;
    const VRes = if (has_value_api) @typeInfo(@typeInfo(@TypeOf(Generated.executeValue)).@"fn".return_type.?).error_union.payload else void;
    const VReqEnv = Envelope(VReq, op_tag, field);
    const VResEnv = Envelope(VRes, op_tag, field);
    const VIn = VReqEnv.Payload;
    const VOut = VResEnv.Payload;
    const can_value_in = has_value_api and view.canView(VIn, RawIn);
    const use_value_out = options.value_out and !options.wrap_out and can_value_in;

    if (options.value_out and !use_value_out) @compileError("facade value_out requires executeValue with compatible view input");

    return struct {
        pub const Input = if (options.wrap_in) @FieldType(RawIn, "value") else RawIn;
        pub const ValueInput = Input;
        pub const Output = if (options.wrap_out) @FieldType(RawOut, "value") else if (use_value_out) VOut else RawOut;
        pub const ValueOutput = Output;
        pub const DirectInput = VIn;
        pub const DirectOutput = VOut;
        pub const toView = view.toView;

        const can_value_out = if (!has_value_api)
            false

        else if (options.wrap_out)
            @typeInfo(VOut) == .@"struct" and @hasField(VOut, "value") and view.canView(Output, @FieldType(VOut, "value"))
        else
            view.canView(RawOut, VOut);

        inline fn callExecuteValue(allocator: std.mem.Allocator, vreq: *const VReq) !VRes {
            return Generated.executeValue(allocator, if (comptime vreq_by_ptr) vreq else vreq.*);
        }

        inline fn callExecuteIn(allocator: std.mem.Allocator, req: *const Request) !Response {
            return Generated.executeIn(allocator, if (comptime req_by_ptr) req else req.*);
        }
        pub fn executeDirect(allocator: std.mem.Allocator, in: DirectInput) !DirectOutput {
            if (comptime !has_value_api) @compileError("facade executeDirect requires executeValue");

            var vreq: VReq = undefined;

            VReqEnv.init(&vreq, in);

            return VResEnv.extract(try callExecuteValue(allocator, &vreq));
        }
        pub fn executeIn(allocator: std.mem.Allocator, in: Input) !Output {
            const wrapped = if (options.wrap_in) @as(RawIn, .{ .value = in }) else {};

            if (comptime use_value_out) {
                var vreq: VReq = undefined;

                VReqEnv.init(&vreq, view.toView(VIn, if (options.wrap_in) wrapped else in));

                return VResEnv.extract(try callExecuteValue(allocator, &vreq));
            }

            var req: Request = undefined;

            ReqEnv.init(&req, if (options.wrap_in) wrapped else in);

            const value = ResEnv.extract(try callExecuteIn(allocator, &req));

            return if (options.wrap_out) value.value else value;
        }

        pub const executeValue = executeIn;
        pub const executeCanonical = executeIn;

        pub fn execute(arena: *std.heap.ArenaAllocator, in: Input) !Output {
            return executeIn(arena.allocator(), in);
        }
    };
}
