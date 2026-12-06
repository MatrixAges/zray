const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const program = @import("../program.zig");
const Builder = program.Builder;
const Flow = program.Flow;
const Module = @import("../module.zig");
const Self = @This();
pub const Error = Builder.Error;

builder: *Builder,
flow: *const Flow,
calls: []const Module.Call,
retain_metadata: bool,
const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteStatements", "rx_execute_statements");
const Input = rule.ValueInput;
const Reply = OptChild(Input, "reply");
const CallPrepared = OptChild(Reply, "call_prepared");

fn OptChild(comptime T: type, comptime field: []const u8) type {
    return zx.facade.DerefOne(@typeInfo(@FieldType(T, field)).optional.child);
}

pub fn lower(self: *const Self, allocator: std.mem.Allocator, layout: anytype, root: u32) Error!ir.ControlBody {
    const ShapeField = @FieldType(Input, "shape");
    const Shape = zx.facade.DerefOne(ShapeField);
    const StepsField = @FieldType(Shape, "steps");
    const Steps = zx.facade.DerefOne(StepsField);
    const UnitsField = @FieldType(Shape, "units");
    const CaptureOptChild = @typeInfo(@FieldType(Input, "capture")).optional.child;
    const CaptureCols = OptChild(Input, "capture");
    const BaseFnsField = @FieldType(Input, "base_functions");
    const BaseFns = zx.facade.DerefOne(BaseFnsField);
    const steps, const cases, const units, const actual = .{ self.flow.steps.slice(), self.flow.cases.slice(), self.flow.units.slice(), &self.builder.base_functions };

    const base_fns: BaseFns = .{
        .files = actual.files,
        .input_types = actual.input_types,
        .output_types = actual.output_types,
        .ownership = std.mem.sliceAsBytes(actual.ownership),
        .store_modes = std.mem.sliceAsBytes(actual.store_modes),
        .stores = if (comptime @typeInfo(std.meta.Elem(@FieldType(BaseFns, "stores"))) == .pointer) zx.columns.slice(@FieldType(BaseFns, "stores"), actual.stores) else try zx.columns.pointers(@FieldType(BaseFns, "stores"), allocator, actual.stores),
    };

    const capture_cols: ?CaptureCols = if (layout.capture) |cap| .{
        .statement_kinds = zx.columns.slice(@FieldType(CaptureCols, "statement_kinds"), cap.control.statement_kinds),
        .statement_payloads = cap.control.statement_payloads,
        .constant_symbols = cap.control.constant_symbols,
        .constant_values = cap.control.constant_values,
    } else null;

    const saved = self.builder.bindings.items.len;

    errdefer self.builder.bindings.shrinkRetainingCapacity(saved);

    var active_call: *const Module.Call = undefined;
    var scan: @FieldType(Input, "scan") = null;
    var reply_ptr: @FieldType(Input, "reply") = null;

    var bufs: struct {
        reply: Reply = undefined,
        value: OptChild(Reply, "value") = undefined,
        label: OptChild(Reply, "label") = undefined,
        prepared: CallPrepared = undefined,
        shared_call: OptChild(CallPrepared, "shared") = undefined,
        call_request: OptChild(Reply, "call_request") = undefined,
        getter_constants: OptChild(Reply, "getter_constants") = undefined,
    } = .{};

    while (true) {
        const steps_val: Steps = .{
            .kinds = zx.columns.slice(@FieldType(Steps, "kinds"), @as([]const Flow.Kind, steps.items(.kind))),
            .outputs = zx.columns.slice(@FieldType(Steps, "outputs"), @as([]const Flow.Publish, steps.items(.output))),
            .firsts = steps.items(.first),
            .counts = steps.items(.count),
            .exhaustive = steps.items(.exhaustive),
        };

        const units_val: zx.facade.DerefOne(UnitsField) = .{ .firsts = units.items(.first), .counts = units.items(.count), .blocks = units.items(.block) };

        const shape_val: Shape = .{
            .steps = rx.ptrOrVal(StepsField, &steps_val),
            .units = rx.ptrOrVal(UnitsField, &units_val),
            .cases = cases.items(.body),
        };

        const input: Input = .{
            .capacity = zx.columns.pointer(@FieldType(Input, "capacity"), layout.capacity),
            .block_firsts = layout.block_firsts,
            .block_counts = layout.block_counts,
            .capture = if (capture_cols) |*cols| rx.ptrOrVal(CaptureOptChild, cols) else null,
            .capture_statement = if (layout.capture) |cap| cap.statement else 0,
            .capture_constant = if (layout.capture) |cap| cap.constant else 0,
            .active = self.builder.bindings.items.len,
            .root = root,
            .expected = layout.expected,
            .implicit_return = layout.implicit_return,
            .base_functions = rx.ptrOrVal(BaseFnsField, &base_fns),
            .layout = layout.layout,
            .borrow_root = self.retain_metadata,
            .scan = scan,
            .reply = reply_ptr,
            .shape = rx.ptrOrVal(ShapeField, &shape_val),
        };

        const out = rule.executeCanonical(allocator, input) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            error.UnreachableFlow => error.UnreachableFlow,
            error.IncompleteFlow => error.IncompleteFlow,
            else => error.InvalidModule,
        };

        if (out.write) |eff| try applyWrite(self.builder, eff);
        if (out.reject) return error.InvalidModule;
        if (out.done) return finishTable(self.builder.allocator, out.table.?, layout.block_firsts, layout.block_counts, @fromBackingInt(out.block));

        reply_ptr = try fulfill(self, allocator, &active_call, out, &bufs);
        scan = out.scan;
    }
}

fn applyWrite(b: *Builder, eff: anytype) Error!void {
    if (eff.emit_call) |emit| {
        const ex = &b.expressions;

        ex.extra.appendAssumeCapacity(emit.operands.function_id);
        ex.extra.appendAssumeCapacity(emit.operands.argument);

        ex.extra.items.len += emit.store_count;

        try ex.reserveHeaders(b.allocator, emit.rows.len);
        if (emit.tail_extra.len != 0) try ex.extra.appendSlice(b.allocator, emit.tail_extra);
        for (emit.rows) |r| _ = ex.appendHeader(@fromBackingInt(@backingInt(r.kind)), r.lhs, r.rhs, @fromBackingInt(r.type_id), .{ .start = @intCast(r.start), .end = @intCast(r.end) });

        for (emit.symbols) |s| {
            const sym = try b.symbol(s.name, @fromBackingInt(s.type_id), .{ .start = @intCast(s.start), .end = @intCast(s.end) });

            if (s.borrowed) b.symbols.ownership.items[@backingInt(sym)] = .Borrowed;
        }
    }

    if (eff.bindings) |bs| {
        try b.bindings.ensureUnusedCapacity(b.allocator, bs.len);
        for (bs) |sym| b.bindings.appendAssumeCapacity(@fromBackingInt(sym));
    }

    if (eff.restore) |n| b.bindings.shrinkRetainingCapacity(@intCast(n));
    if (eff.binding) |sym| try b.bindings.append(b.allocator, @fromBackingInt(sym));
}

fn finishTable(allocator: std.mem.Allocator, table: anytype, block_firsts: []const u32, block_counts: []const u32, root: ir.BlockId) Error!ir.ControlBody {
    var cols: ir.ControlStorage = .{};

    errdefer cols.deinit(allocator);

    inline for (@typeInfo(zx.facade.DerefOne(@TypeOf(table))).@"struct".field_names) |name| {
        const col = &@field(cols, name);

        try col.appendSlice(allocator, zx.columns.slice([]const std.meta.Elem(@TypeOf(col.items)), @field(table, name)));
    }

    try cols.block_first.appendSlice(allocator, block_firsts);
    try cols.block_count.appendSlice(allocator, block_counts);

    return cols.finish(allocator, root);
}

fn fulfill(self: *const Self, allocator: std.mem.Allocator, active_call: **const Module.Call, out: rule.ValueOutput, bufs: anytype) Error!@FieldType(Input, "reply") {
    inline for (@typeInfo(Reply).@"struct".field_names) |name| @field(bufs.reply, name) = null;

    const b = self.builder;

    if (out.evaluate_value) |ev| {
        const val = try program.inlineValue(b, self.flow.steps.items(.value)[ev.row].?.*, ev.borrowed);

        bufs.value = .{ .id = @backingInt(val), .symbol = if (ev.define_task) @backingInt(try b.symbol(self.flow.steps.items(.name)[ev.row].?, b.expressionType(val), b.expressionSpan(val))) else null };
        bufs.reply.value = rx.ptrOrVal(@typeInfo(@FieldType(Reply, "value")).optional.child, &bufs.value);
    } else if (out.open_case) |row| {
        bufs.label = .{ .id = if (self.flow.cases.items(.value)[row]) |p| @backingInt(try program.inlineValue(b, p.*, false)) else null };
        bufs.reply.label = rx.ptrOrVal(@typeInfo(@FieldType(Reply, "label")).optional.child, &bufs.label);
    } else if (out.prepare_call) |item| {
        const call = &self.calls[item];

        active_call.* = call;

        const span: zx.Span = if (call.input_omitted) call.argument.symbols.at(0).span else .{ .start = 0, .end = 0 };

        if (call.function_id) |id| {
            const exp, const inits, const ver = .{ &call.callee, call.store_initializers, b.checked_initializers };

            bufs.shared_call = .{
                .file_name = exp.file_name,
                .input_type = @backingInt(exp.input_type),
                .output_type = @backingInt(exp.output_type),
                .ownership = @backingInt(exp.output_ownership),
                .store_mode = @backingInt(exp.store_mode),
                .stores = zx.columns.pointer(@FieldType(@TypeOf(bufs.shared_call), "stores"), &exp.stores),
                .index = @backingInt(id),
                .has_suffix = call.callee_suffix != null,
                .init_count = inits.len,
                .init_verified = ver.len,
                .init_same_storage = inits.ptr == ver.ptr,
            };
        }

        bufs.prepared = .{ .explicit_input = !call.input_omitted, .loop_call = call.loop != null, .argument_start = span.start, .argument_end = span.end, .shared = if (call.function_id != null) rx.ptrOrVal(@typeInfo(@FieldType(CallPrepared, "shared")).optional.child, &bufs.shared_call) else null };
        bufs.reply.call_prepared = rx.ptrOrVal(@typeInfo(@FieldType(Reply, "call_prepared")).optional.child, &bufs.prepared);
    } else if (out.link_call) |link| {
        try linkCall(self, allocator, active_call.*, link, out.constant_count.?, bufs);
    } else return null;

    return rx.ptrOrVal(@typeInfo(@FieldType(Input, "reply")).optional.child, &bufs.reply);
}

fn linkCall(self: *const Self, allocator: std.mem.Allocator, call: *const Module.Call, link: anytype, constant_count: u32, bufs: anytype) Error!void {
    const b, const saved = .{ self.builder, self.builder.bindings.items.len };

    defer b.bindings.shrinkRetainingCapacity(saved);

    if (call.getters.len != 0) {
        const c = try program.StoreBindings.publishGetters(b, allocator, constant_count, call.getters, call.argument.symbols.at(0).span);
        bufs.getter_constants = .{ .statement_kinds = zx.columns.slice(@FieldType(@TypeOf(bufs.getter_constants), "statement_kinds"), c.statement_kinds), .statement_payloads = c.statement_payloads, .constant_symbols = c.constant_symbols, .constant_values = c.constant_values };
        bufs.reply.getter_constants = rx.ptrOrVal(@typeInfo(@FieldType(Reply, "getter_constants")).optional.child, &bufs.getter_constants);
    }

    const arg: ir.ExprId = if (link.unit) |u| blk: {
        try b.expressions.reserveHeaders(b.allocator, 1);

        break :blk @fromBackingInt(b.expressions.appendHeader(@fromBackingInt(@backingInt(u.kind)), 0, 0, @fromBackingInt(u.type_id), .{ .start = @intCast(u.start), .end = @intCast(u.end) }));
    } else try program.inlineValue(b, call.argument, self.retain_metadata);

    const fn_id: ir.FunctionId = if (call.function_id) |id| blk: {
        if (link.check_initializers) try b.mergeInitializers(call.store_initializers, .{ .count = b.base_functions.count() + b.functions.count() });

        break :blk id;
    } else blk: {
        const ft = frontend.project.artifact.function_table;
        const ext = try ft.extend(b.linking_scratch.child_allocator, call.callee.functions, b.base_functions, call.callee_suffix, null);
        const first = std.math.add(usize, b.base_functions.count(), b.functions.count()) catch return error.OutOfMemory;
        const r = try ft.range(first, std.math.cast(usize, ext.total) orelse return error.OutOfMemory, b.base_functions.count(), b.types.count(), b.native_modules.count());
        var nodes: frontend.ArtifactNodes = .{ .allocator = b.allocator, .types = .{ .identity = r.types }, .functions = .{ .range = .{ .first = r.first, .count = r.count, .prefix = r.prefix } }, .native_modules = .{ .range = .{ .first = 0, .count = r.native_modules } } };

        nodes.appendFunctions(&b.functions, ext.tail, b.linking_scratch.allocator()) catch |err| return Builder.linkFailure(err);

        if (call.store_initializers.len != 0) try b.mergeInitializers(call.store_initializers, .{ .first = r.first, .count = r.count, .prefix = r.prefix });

        nodes.appendProgram(&b.functions, &call.callee, b.linking_scratch.allocator()) catch |err| return Builder.linkFailure(err);

        break :blk @fromBackingInt(r.root);
    };

    const sp, const st = .{ b.expressionSpan(arg), b.expressionType(arg) };
    var loop_field: ?u32, var loop_cp: ?u32, var loop_cond: ?u32 = .{ null, null, null };

    if (call.loop) |loop| switch (loop) {
        .field => |f| loop_field = f,
        .predicate => |p| {
            const cp = try b.symbol("$in", st, sp);

            b.symbols.ownership.items[@backingInt(cp)] = .Borrowed;

            const prev = b.bindings;
            var active = [_]ir.SymbolId{cp};

            b.bindings = @TypeOf(b.bindings).initBuffer(&active);
            b.bindings.items.len = 1;
            defer b.bindings = prev;
            loop_cp, loop_cond = .{ @backingInt(cp), @backingInt(try program.inlineValue(b, p.*, false)) };
        },
    };

    const sc = call.callee.stores.count();

    try b.expressions.reserveHeaders(b.allocator, 1);
    try b.expressions.reserveColumns(b.allocator, &.{"extra"}, sc + 2);
    try program.StoreBindings.write(b, call.callee.stores, b.expressions.extra.unusedCapacitySlice()[2..][0..sc]);

    bufs.call_request = .{
        .start = sp.start,
        .end = sp.end,
        .expression = b.expressions.count(),
        .extra = b.expressions.extra.items.len,
        .symbol_count = b.symbols.count(),
        .type_id = @backingInt(if (link.looped) st else call.callee.output_type),
        .output_type = @backingInt(call.callee.output_type),
        .function_id = @backingInt(fn_id),
        .argument = @backingInt(arg),
        .store_count = sc,
        .looped = link.looped,
        .out_name = call.out,
        .loop_field = loop_field,
        .loop_cond_param = loop_cp,
        .loop_condition = loop_cond,
    };

    bufs.reply.call_request = rx.ptrOrVal(@typeInfo(@FieldType(Reply, "call_request")).optional.child, &bufs.call_request);
}
