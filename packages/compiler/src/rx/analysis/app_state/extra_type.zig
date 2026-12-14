const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");

pub const Result = union(enum) { ok: zx.ir.Program, fail: struct { code: []const u8, message: []const u8, offset: u64 = 0 } };
const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxBuildAdapterIr", "rx_build_adapter_ir");
const In = rule.ValueInput;
pub const Adapter = @FieldType(In, "adapter");

fn internType(alloc: std.mem.Allocator, temp: std.mem.Allocator, types: *zx.ir.TypeStorage, names: ?[][]const u8, tids: []const u32) rx.HostError!zx.ir.TypeId {
    var rep: zx.Reporter = .{};
    var th: frontend.types = .{ .allocator = alloc, .scratch = temp, .reporter = &rep, .declarations = &.{}, .items = types.* };

    const id = (if (names) |nm| th.object(.{ .names = nm, .types = @constCast(tids) }) else th.tuple(@ptrCast(tids))) catch |err| {
        types.* = th.items;

        return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
    };

    types.* = th.items;

    return id;
}

pub fn buildInitial(alloc: std.mem.Allocator, temp: std.mem.Allocator, backing: std.mem.Allocator, p: anytype) rx.HostError!Result {
    var final_tid: ?zx.ir.TypeId = p.state_type;
    var extra_arg: @FieldType(In, "extra") = null;

    if (p.raw) |raw| {
        var exp_extra: ?zx.ir.TypeId = null;

        if (final_tid) |st| {
            const o = p.types.view().get(st).object;
            const en, const et = .{ try temp.alloc([]const u8, o.len), try temp.alloc(u32, o.len) };
            var n: usize = 0;

            for (o.names[0..o.len], o.types[0..o.len]) |nm, tp| if (!std.mem.eql(u8, nm, "ids") and !std.mem.eql(u8, nm, "entities")) {
                en[n], et[n], n = .{ nm, tp, n + 1 };
            };

            exp_extra = try internType(alloc, temp, p.types, en[0..n], et[0..n]);
        }

        var parsed = try frontend.parseExpression(backing, raw, p.path);

        defer parsed.deinit();

        if (parsed.value == .diagnostic) return .{ .fail = .{ .code = @tagName(parsed.value.diagnostic.code), .message = try temp.dupe(u8, parsed.value.diagnostic.message), .offset = parsed.value.diagnostic.span.start } };

        const comp = try frontend.expressions.compile(alloc, parsed.value.parsed, .{ .types = p.types.view(), .borrow_types = true, .type_storage = p.types, .type_allocator = alloc, .native_modules = p.natives, .aliases = p.aliases, .constants = p.constants, .expected = exp_extra, .scratch_backing = backing });

        if (comp.value == .diagnostic) return .{ .fail = .{ .code = @tagName(comp.value.diagnostic.code), .message = try temp.dupe(u8, comp.value.diagnostic.message), .offset = comp.value.diagnostic.span.start } };

        const ex_prog = comp.value.ir;
        const got = p.types.view().get(ex_prog.output_type);

        if (got != .object) return .{ .fail = .{ .code = "contract", .message = "getInitialState argument must be an object literal" } };

        const flds = got.object;

        if (final_tid == null) {
            const names, const tids = .{ try temp.alloc([]const u8, flds.len + 2), try temp.alloc(u32, flds.len + 2) };

            names[0], tids[0], names[1], tids[1] = .{ "entities", p.ent_tid, "ids", p.ids_tid };

            for (0..flds.len) |i| {
                if (std.mem.eql(u8, flds.names[i], "ids") or std.mem.eql(u8, flds.names[i], "entities")) return .{ .fail = .{ .code = "contract", .message = "getInitialState extra fields cannot redefine ids or entities" } };

                names[2 + i], tids[2 + i] = .{ flds.names[i], flds.types[i] };
            }

            final_tid = try internType(alloc, temp, p.types, names, tids);
        }

        const Ex = zx.facade.DerefOptional(@FieldType(In, "extra"));

        extra_arg = .{ .field_names = flds.names[0..flds.len], .symbols = zx.columns.view(@FieldType(Ex, "symbols"), ex_prog.symbols), .expressions = zx.columns.view(@FieldType(Ex, "expressions"), ex_prog.expressions), .control = zx.columns.pointer(@FieldType(Ex, "control"), ex_prog.body.control), .root = @backingInt(ex_prog.body.root.?) };
    } else if (p.types.view().get(final_tid.?).object.len != 2) return .{ .fail = .{ .code = "contract", .message = "getInitialState missing extra fields for custom state type" } };

    return runIr(alloc, temp, p.path, final_tid.?, frontend.types.scalarId(.void), std.mem.zeroInit(Adapter, .{ .ids_type = p.ids_tid, .entities_map_type = p.ent_tid }), null, null, extra_arg, p.types, p.natives);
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

fn runIr(alloc: std.mem.Allocator, temp: std.mem.Allocator, path: []const u8, state_type: zx.ir.TypeId, in_tid: zx.ir.TypeId, adp: Adapter, red_op: @FieldType(In, "reducer_op"), sel_op: @FieldType(In, "selector_op"), extra_arg: @FieldType(In, "extra"), types: *zx.ir.TypeStorage, natives: zx.ir.NativeModuleTable) rx.HostError!Result {
    const o = types.view().get(state_type).object;
    const res = rule.executeCanonical(alloc, .{ .state_type = @backingInt(state_type), .state_field_names = o.names[0..o.len], .state_field_types = o.types[0..o.len], .input_type = @backingInt(in_tid), .adapter = adp, .reducer_op = red_op, .selector_op = sel_op, .extra = extra_arg }) catch |err| return if (@as(anyerror, err) == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
    const ctrl_ptr = try alloc.create(zx.ir.ControlTable);
    ctrl_ptr.* = zx.columns.view(zx.ir.ControlTable, res.control);

    var prog: zx.ir.Program = .{ .file_name = path, .types = types.view(), .native_modules = natives, .input_type = in_tid, .output_type = @fromBackingInt(res.output_type), .symbols = zx.columns.view(zx.ir.SymbolTable, res.symbols), .expressions = zx.columns.view(zx.ir.ExpressionTable, res.expressions), .body = .{ .control = ctrl_ptr, .root = @fromBackingInt(res.root) } };
    var rep: zx.Reporter = .{};

    prog.output_ownership = frontend.analyzeOwnership(temp, prog, &rep) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .{ .fail = .{ .code = "ownership", .message = try temp.dupe(u8, rep.diagnostic.?.message) } };

    if (try frontend.validateIr(alloc, prog)) |issue| return .{ .fail = .{ .code = @tagName(issue.code), .message = try temp.dupe(u8, issue.message), .offset = issue.span.start } };

    return .{ .ok = prog };
}
