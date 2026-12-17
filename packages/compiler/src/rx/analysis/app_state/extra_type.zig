const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");

pub const Result = union(enum) { ok: zx.ir.Program, fail: struct { code: []const u8, message: []const u8, offset: u64 = 0 } };
const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxBuildAdapterIr", "rx_build_adapter_ir");
const In = rule.ValueInput;
pub const Adapter = @FieldType(In, "adapter");

fn internType(alloc: std.mem.Allocator, temp: std.mem.Allocator, types: *zx.ir.TypeStorage, names: ?[]const []const u8, tids: []const u32) rx.HostError!zx.ir.TypeId {
    var rep: zx.Reporter = .{};
    var th: frontend.types = .{ .allocator = alloc, .scratch = temp, .reporter = &rep, .declarations = &.{}, .items = types.* };

    const id = (if (names) |nm| th.object(.{ .names = @constCast(nm), .types = @constCast(tids) }) else th.tuple(@ptrCast(tids))) catch |err| {
        types.* = th.items;

        return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
    };

    types.* = th.items;

    return id;
}

pub fn buildInitial(alloc: std.mem.Allocator, temp: std.mem.Allocator, backing: std.mem.Allocator, p: anytype) rx.HostError!Result {
    const adapter = std.mem.zeroInit(Adapter, .{ .ids_type = p.ids_tid, .entities_map_type = p.ent_tid });
    var final_tid: ?zx.ir.TypeId = p.state_type;
    var extra_arg: @FieldType(In, "extra") = null;

    if (p.raw) |raw| {
        var exp_extra: ?zx.ir.TypeId = null;

        if (final_tid) |st| {
            const expected = try execute(temp, p.types, st, .Expected, adapter, null);
            const fields = expected.fields.?;

            exp_extra = try internType(alloc, temp, p.types, fields.names, fields.types);
        }

        var parsed = try frontend.parseExpression(backing, raw, p.path);

        defer parsed.deinit();

        if (parsed.value == .diagnostic) return .{ .fail = .{ .code = @tagName(parsed.value.diagnostic.code), .message = try temp.dupe(u8, parsed.value.diagnostic.message), .offset = parsed.value.diagnostic.span.start } };

        const comp = try frontend.expressions.compile(alloc, parsed.value.parsed, .{ .types = p.types.view(), .borrow_types = true, .type_storage = p.types, .type_allocator = alloc, .native_modules = p.natives, .aliases = p.aliases, .constants = p.constants, .expected = exp_extra, .scratch_backing = backing });

        if (comp.value == .diagnostic) return .{ .fail = .{ .code = @tagName(comp.value.diagnostic.code), .message = try temp.dupe(u8, comp.value.diagnostic.message), .offset = comp.value.diagnostic.span.start } };

        const ex_prog = comp.value.ir;

        if (p.types.view().get(ex_prog.output_type) != .object) return .{ .fail = .{ .code = "contract", .message = "getInitialState argument must be an object literal" } };

        if (final_tid == null) {
            const inferred = try execute(temp, p.types, ex_prog.output_type, .Inferred, adapter, null);

            if (inferred.message) |message| return .{ .fail = .{ .code = "contract", .message = message } };

            const fields = inferred.fields.?;

            final_tid = try internType(alloc, temp, p.types, fields.names, fields.types);
        }

        const flds = p.types.view().get(ex_prog.output_type).object;
        const Ex = zx.facade.DerefOptional(@FieldType(In, "extra"));

        extra_arg = .{ .field_names = flds.names[0..flds.len], .symbols = zx.columns.view(@FieldType(Ex, "symbols"), ex_prog.symbols), .expressions = zx.columns.view(@FieldType(Ex, "expressions"), ex_prog.expressions), .control = zx.columns.pointer(@FieldType(Ex, "control"), ex_prog.body.control), .root = @backingInt(ex_prog.body.root.?) };
    }

    return runIr(alloc, temp, p.path, final_tid.?, frontend.types.scalarId(.void), adapter, null, null, extra_arg, p.types, p.natives);
}

pub fn buildOp(alloc: std.mem.Allocator, temp: std.mem.Allocator, path: []const u8, state_type: zx.ir.TypeId, arg_type: ?zx.ir.TypeId, src_adp: anytype, red_op: anytype, sel_op: anytype, types: *zx.ir.TypeStorage, natives: zx.ir.NativeModuleTable) rx.HostError!Result {
    const elems: []const u32 = if (arg_type) |at| &.{ @backingInt(state_type), @backingInt(at) } else &.{@backingInt(state_type)};
    const in_tid = try internType(alloc, temp, types, null, elems);
    var adp: Adapter = undefined;

    inline for (@typeInfo(Adapter).@"struct".field_names) |name| @field(adp, name) = @field(src_adp, name);

    const ro: @FieldType(In, "reducer_op") = if (@TypeOf(red_op) == @TypeOf(null)) null else @fromBackingInt(@backingInt(red_op));
    const so: @FieldType(In, "selector_op") = if (@TypeOf(sel_op) == @TypeOf(null)) null else @fromBackingInt(@backingInt(sel_op));

    return runIr(alloc, temp, path, state_type, in_tid, adp, ro, so, null, types, natives);
}

const ProgramInput = struct {
    input_type: zx.ir.TypeId,
    reducer_op: @FieldType(In, "reducer_op"),
    selector_op: @FieldType(In, "selector_op"),
    extra: @FieldType(In, "extra"),
};

fn execute(allocator: std.mem.Allocator, types: *zx.ir.TypeStorage, state_type: zx.ir.TypeId, plan: @FieldType(In, "field_plan"), adapter: Adapter, program: ?ProgramInput) rx.HostError!rule.ValueOutput {
    const o = types.view().get(state_type).object;

    return rule.executeCanonical(allocator, .{
        .field_plan = plan,
        .state_type = @backingInt(state_type),
        .state_field_names = o.names[0..o.len],
        .state_field_types = o.types[0..o.len],
        .input_type = @backingInt(if (program) |p| p.input_type else frontend.types.scalarId(.void)),
        .adapter = adapter,
        .reducer_op = if (program) |p| p.reducer_op else null,
        .selector_op = if (program) |p| p.selector_op else null,
        .extra = if (program) |p| p.extra else null,
    }) catch |err| return if (@as(anyerror, err) == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
}

fn runIr(alloc: std.mem.Allocator, temp: std.mem.Allocator, path: []const u8, state_type: zx.ir.TypeId, in_tid: zx.ir.TypeId, adp: Adapter, red_op: @FieldType(In, "reducer_op"), sel_op: @FieldType(In, "selector_op"), extra_arg: @FieldType(In, "extra"), types: *zx.ir.TypeStorage, natives: zx.ir.NativeModuleTable) rx.HostError!Result {
    const result = try execute(alloc, types, state_type, null, adp, .{
        .input_type = in_tid,
        .reducer_op = red_op,
        .selector_op = sel_op,
        .extra = extra_arg,
    });

    if (result.message) |message| return .{ .fail = .{ .code = "contract", .message = message } };

    const res = result.program.?;
    const ctrl_ptr = try alloc.create(zx.ir.ControlTable);
    ctrl_ptr.* = zx.columns.view(zx.ir.ControlTable, res.control);

    var prog: zx.ir.Program = .{ .file_name = path, .types = types.view(), .native_modules = natives, .input_type = in_tid, .output_type = @fromBackingInt(res.output_type), .symbols = zx.columns.view(zx.ir.SymbolTable, res.symbols), .expressions = zx.columns.view(zx.ir.ExpressionTable, res.expressions), .body = .{ .control = ctrl_ptr, .root = @fromBackingInt(res.root) } };
    var rep: zx.Reporter = .{};

    prog.output_ownership = frontend.analyzeOwnership(temp, prog, &rep) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .{ .fail = .{ .code = "ownership", .message = try temp.dupe(u8, rep.diagnostic.?.message) } };

    if (try frontend.validateIr(alloc, prog)) |issue| return .{ .fail = .{ .code = @tagName(issue.code), .message = try temp.dupe(u8, issue.message), .offset = issue.span.start } };

    return .{ .ok = prog };
}
