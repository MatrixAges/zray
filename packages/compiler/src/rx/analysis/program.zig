const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const frontend = @import("frontend");
const Module = @import("module.zig");
pub const scratch_backing = std.heap.page_allocator;
pub const Error = std.mem.Allocator.Error || error{ InvalidModule, UnreachableFlow, IncompleteFlow, InternalOverflow };
pub const CaptureParameters = struct { names: []const []const u8, positions: []const u32, types: []const ir.TypeId };

pub const Options = struct {
    owner: []const u8,
    types: ir.TypeTable,
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    captures: ?CaptureParameters = null,
    calls: []const Module.Call,
    native_modules: ir.NativeModuleTable,
    shared_functions: ir.FunctionTable,
    store_initializers: []const frontend.project.compiled.StoreInitializer = &.{},
    flow: *const Flow,
    retain_metadata: bool = false,
    split_functions: bool = false,
};

pub const Result = struct { program: ir.Program, function_suffix: ir.FunctionTable, store_initializers: []const frontend.project.compiled.StoreInitializer };

pub const Flow = struct {
    const FlowRows = @This();
    pub const Kind = enum { Call, Parallel, Return, Task, Selection };
    pub const Publish = enum { None, Evaluate, Constant };
    pub const Step = struct { kind: Kind, output: Publish = .None, first: u32 = 0, count: u32 = 0, exhaustive: bool = false, skipped: bool = false, is_provider_exit: bool = false, value: ?*const ir.Program = null, name: ?[]const u8 = null };
    pub const Case = struct { body: u32, value: ?*const ir.Program };
    pub const Call = struct { getters: u32, publishes: bool };
    const Unit = struct { first: u32, count: u32, block: bool };

    steps: std.MultiArrayList(Step) = .{},
    units: std.MultiArrayList(Unit) = .{},
    unit_terminates: std.ArrayList(bool) = .empty,
    cases: std.MultiArrayList(Case) = .{},
    calls: std.MultiArrayList(Call) = .{},
    pub fn reserveSteps(self: *FlowRows, allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!u32 {
        const first = try index(self.steps.len);

        try self.steps.resize(allocator, std.math.add(u32, first, count) catch return error.OutOfMemory);

        @memset(self.steps.items(.kind)[first..], .Call);
        @memset(self.steps.items(.output)[first..], .None);
        @memset(self.steps.items(.first)[first..], 0);
        @memset(self.steps.items(.count)[first..], 0);
        @memset(self.steps.items(.exhaustive)[first..], false);
        @memset(self.steps.items(.skipped)[first..], true);
        @memset(self.steps.items(.is_provider_exit)[first..], false);
        @memset(self.steps.items(.value)[first..], null);
        @memset(self.steps.items(.name)[first..], null);

        return first;
    }
    pub fn reserveCases(self: *FlowRows, allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!u32 {
        const first = try index(self.cases.len);

        try self.cases.resize(allocator, std.math.add(u32, first, count) catch return error.OutOfMemory);

        return first;
    }
    /// Child units are published before their enclosing unit so layout can read their summaries in one pass.
    pub fn unit(self: *FlowRows, allocator: std.mem.Allocator, first: u32, count: u32, block: bool) std.mem.Allocator.Error!u32 {
        var write_idx: u32 = first;
        var terminated = false;
        const skipped = self.steps.items(.skipped);
        const end = first + count;

        for (first..end) |read_idx| {
            if (!skipped[read_idx]) {
                const s = self.steps.get(read_idx);

                if (s.is_provider_exit and terminated) continue;

                if (write_idx != read_idx) {
                    self.steps.set(write_idx, s);
                }

                write_idx += 1;

                if (s.kind == .Return) {
                    terminated = true;
                } else if (s.kind == .Selection and s.exhaustive and s.count > 0) {
                    const case_slice = self.cases.items(.body)[s.first .. s.first + s.count];

                    const all_term = for (case_slice) |body_id| {
                        if (body_id >= self.unit_terminates.items.len or !self.unit_terminates.items[body_id]) break false;
                    } else true;

                    if (all_term) terminated = true;
                }
            }
        }

        const final_count = write_idx - first;
        const id = try index(self.units.len);

        if (id == std.math.maxInt(u32)) return error.OutOfMemory;
        try self.units.append(allocator, .{ .first = first, .count = final_count, .block = block });
        try self.unit_terminates.append(allocator, terminated);

        return id;
    }
    pub fn index(value: usize) std.mem.Allocator.Error!u32 {
        return std.math.cast(u32, value) orelse error.OutOfMemory;
    }
};

pub fn lower(allocator: std.mem.Allocator, contract: Options) Error!Result {
    const Registry = frontend.project.compiled.InitializerRegistry;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxLowerProgram", "rx_lower_program");
    const Input = rule.ValueInput;
    const FlowVal = zx.facade.DerefOne(@FieldType(Input, "flow"));
    const ShapeVal = zx.facade.DerefOne(@FieldType(FlowVal, "shape"));
    const StepsVal = zx.facade.DerefOne(@FieldType(ShapeVal, "steps"));
    const StepElem, const CaseElem = .{ std.meta.Elem(@FieldType(FlowVal, "step_values")), std.meta.Elem(@FieldType(FlowVal, "case_values")) };
    const LowerCall = std.meta.Elem(@FieldType(Input, "calls"));
    const SharedSpec = @typeInfo(@FieldType(LowerCall, "shared")).optional.child;
    const InlineProgram, const GettersVal = .{ @FieldType(LowerCall, "argument"), @FieldType(LowerCall, "getters") };
    const CaptureVal = @typeInfo(@FieldType(Input, "capture")).optional.child;
    const BaseFns = zx.facade.DerefOne(@FieldType(Input, "base_functions"));
    const Binding = @import("store.zig").Binding;
    const TextCol = @TypeOf(zx.memory.borrowTextColumn("path", @as([]const Binding, &.{})));
    const ReadCol = @TypeOf(zx.memory.borrowReadColumn(ir.TypeId, "type_id", @as([]const Binding, &.{})));
    const GetterColumns = struct { paths: TextCol, names: TextCol, types: ReadCol };
    var local_functions: ir.FunctionStorage = .{};

    errdefer local_functions.deinit(allocator);

    var store_initializers: Registry = .{};

    defer store_initializers.deinit();
    store_initializers.merge(allocator, contract.store_initializers, .{ .count = contract.shared_functions.count() }, &.{ .prefix = &contract.shared_functions, .local = &local_functions }, false) catch |err| return linkFailure(err);

    var buffer: [std.heap.page_size_min]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(scratch_backing);
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const temp = scratch.allocator();
    const packed_calls = try temp.alloc(LowerCall, contract.calls.len);
    const getter_cols = try temp.alloc(GetterColumns, contract.calls.len);

    for (contract.calls, 0..) |*call, i| {
        const fn_id: ir.FunctionId = if (call.function_id) |id| id else blk: {
            const ft = frontend.project.artifact.function_table;
            const ext = try ft.extend(temp, call.callee.functions, contract.shared_functions, call.callee_suffix, null);
            const first = std.math.add(usize, contract.shared_functions.count(), local_functions.count()) catch return error.OutOfMemory;
            const r = try ft.range(first, std.math.cast(usize, ext.total) orelse return error.OutOfMemory, contract.shared_functions.count(), contract.types.count(), contract.native_modules.count());
            var nodes: frontend.ArtifactNodes = .{ .allocator = allocator, .types = .{ .identity = r.types }, .functions = .{ .range = .{ .first = r.first, .count = r.count, .prefix = r.prefix } }, .native_modules = .{ .range = .{ .first = 0, .count = r.native_modules } } };

            nodes.appendFunctions(&local_functions, ext.tail, temp) catch |err| return linkFailure(err);
            nodes.appendProgram(&local_functions, &call.callee, temp) catch |err| return linkFailure(err);

            break :blk @fromBackingInt(r.root);
        };

        const exp = &call.callee;

        const shared_val: SharedSpec = if (call.function_id) |id| blk: {
            const idx: usize = @intCast(@backingInt(id));
            var shared_in: u32 = @backingInt(exp.input_type);
            var shared_out: u32 = @backingInt(exp.output_type);

            if (idx < contract.shared_functions.count()) {
                const raw_in = contract.shared_functions.input_types[idx];
                const raw_out = contract.shared_functions.output_types[idx];

                if (try typeHasTypeParam(temp, contract.types, raw_in) or try typeHasTypeParam(temp, contract.types, raw_out)) {
                    shared_in = raw_in;
                    shared_out = raw_out;
                }
            }

            break :blk .{
                .file_name = exp.file_name, .input_type = shared_in, .output_type = shared_out,
                .ownership = @backingInt(exp.output_ownership), .store_mode = @backingInt(exp.store_mode),
                .stores = zx.columns.pointer(@FieldType(SharedSpec, "stores"), &exp.stores), .index = @backingInt(id),
                .has_suffix = call.callee_suffix != null, .init_count = call.store_initializers.len,
                .init_verified = contract.store_initializers.len, .init_same_storage = call.store_initializers.ptr == contract.store_initializers.ptr,
            };
        } else undefined;

        const arg_span: zx.Span = if (call.input_omitted) call.argument.symbols.at(0).span else .{ .start = 0, .end = 0 };
        const getter_span: zx.Span = if (call.getters.len != 0) call.argument.symbols.at(0).span else .{ .start = 0, .end = 0 };
        getter_cols[i] = .{ .paths = zx.memory.borrowTextColumn("path", call.getters), .names = zx.memory.borrowTextColumn("name", call.getters), .types = zx.memory.borrowReadColumn(ir.TypeId, "type_id", call.getters) };

        packed_calls[i] = .{
            .function_id = @backingInt(fn_id), .is_shared = call.function_id != null, .shared = if (call.function_id != null) shared_val else null,
            .explicit_input = !call.input_omitted, .argument_start = arg_span.start, .argument_end = arg_span.end,
            .argument = packInlineProgram(InlineProgram, &call.argument),
            .callee_stores = zx.columns.view(@FieldType(LowerCall, "callee_stores"), call.callee.stores), .callee_output_type = @backingInt(exp.output_type),
            .getters = .{ .paths = zx.columns.pointer(@FieldType(GettersVal, "paths"), &getter_cols[i].paths), .names = zx.columns.pointer(@FieldType(GettersVal, "names"), &getter_cols[i].names), .types = zx.columns.pointer(@FieldType(GettersVal, "types"), &getter_cols[i].types), .count = call.getters.len },
            .getter_span = .{ .start = getter_span.start, .end = getter_span.end }, .out_name = call.out,
            .loop_field = if (call.loop) |l| switch (l) { .field => |f| f, .predicate => null } else null,
            .loop_predicate = if (call.loop) |l| switch (l) { .predicate => |p| packInlineProgram(InlineProgram, p), .field => null } else null,
        };
    }

    const steps, const cases, const units, const shape_calls = .{ contract.flow.steps.slice(), contract.flow.cases.slice(), contract.flow.units.slice(), contract.flow.calls.slice() };
    const step_values = try temp.alloc(StepElem, steps.len);

    for (steps.items(.value), step_values) |p, *slot| slot.* = try packOptInline(StepElem, InlineProgram, temp, p);

    const case_values = try temp.alloc(CaseElem, cases.len);

    for (cases.items(.value), case_values) |p, *slot| slot.* = try packOptInline(CaseElem, InlineProgram, temp, p);

    const shape_val: ShapeVal = .{
        .steps = .{ .kinds = zx.columns.slice(@FieldType(StepsVal, "kinds"), @as([]const Flow.Kind, steps.items(.kind))), .outputs = zx.columns.slice(@FieldType(StepsVal, "outputs"), @as([]const Flow.Publish, steps.items(.output))), .firsts = steps.items(.first), .counts = steps.items(.count), .exhaustive = steps.items(.exhaustive) },
        .units = .{ .firsts = units.items(.first), .counts = units.items(.count), .blocks = units.items(.block) },
        .cases = cases.items(.body),
        .calls = .{ .getters = shape_calls.items(.getters), .publishes = shape_calls.items(.publishes) },
    };

    const capture_val: zx.facade.DerefOne(CaptureVal) = if (contract.captures) |captures| .{ .types = zx.columns.storage.view([]const u32, captures.types), .source = captures.names, .positions = captures.positions, .input_type = @backingInt(contract.input_type) } else undefined;
    const base_fns: BaseFns = .{ .files = contract.shared_functions.files, .input_types = contract.shared_functions.input_types, .output_types = contract.shared_functions.output_types, .ownership = std.mem.sliceAsBytes(contract.shared_functions.ownership), .store_modes = std.mem.sliceAsBytes(contract.shared_functions.store_modes), .stores = zx.columns.slice(@FieldType(BaseFns, "stores"), contract.shared_functions.stores) };

    const out = rule.executeCanonical(temp, .{
        .flow = .{ .shape = shape_val, .step_values = step_values, .step_names = steps.items(.name), .case_values = case_values, .root = @intCast(contract.flow.units.len - 1) },
        .capture = if (contract.captures != null) capture_val else null, .calls = packed_calls, .base_functions = base_fns,
        .input_type = @backingInt(contract.input_type), .output_type = @backingInt(contract.output_type), .void_type = @backingInt(ir.Scalar.void),
        .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy), .borrowed_tag = @backingInt(ir.SymbolTable.Ownership.Borrowed), .retain_metadata = contract.retain_metadata,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        error.UnreachableFlow => return error.UnreachableFlow,
        error.IncompleteFlow => return error.IncompleteFlow,
        else => return error.InvalidModule,
    };

    switch (out.status) { .Ready => {}, .Unreachable => return error.UnreachableFlow, .Incomplete => return error.IncompleteFlow, .Overflow => return error.OutOfMemory }
    if (out.reject) return error.InvalidModule;
    for (out.check_initializers) |call_idx| store_initializers.merge(allocator, contract.calls[call_idx].store_initializers, .{ .count = contract.shared_functions.count() + local_functions.count() }, &.{ .prefix = &contract.shared_functions, .local = &local_functions }, false) catch |err| return linkFailure(err);

    const out_builder, const table = .{ out.builder.?, out.table.? };
    var symbols: ir.SymbolStorage, var expressions: ir.ExpressionStorage, var stores: ir.StoreStorage = .{ .{}, .{}, .{} };

    errdefer { zx.columns.storage.deinit(&symbols, allocator); expressions.deinit(allocator); zx.columns.storage.deinit(&stores, allocator); }

    try materializeSymbols(allocator, out_builder.sym_text, out_builder.sym_loc, &symbols);
    try materializeExpressions(allocator, out_builder.exprs, out_builder.tail, &expressions);
    try materializeStores(allocator, out_builder.stores, &stores);

    var cols: ir.ControlStorage = .{};

    errdefer cols.deinit(allocator);

    inline for (@typeInfo(zx.facade.DerefOne(@TypeOf(table))).@"struct".field_names) |name| {
        const col = &@field(cols, name);

        try col.appendSlice(allocator, zx.columns.slice([]const std.meta.Elem(@TypeOf(col.items)), @field(table, name)));
    }

    try cols.block_first.appendSlice(allocator, out.block_firsts);
    try cols.block_count.appendSlice(allocator, out.block_counts);

    const suffix = local_functions.view();
    const functions = if (contract.split_functions) contract.shared_functions else try frontend.project.artifact.function_table.join(allocator, contract.shared_functions, suffix);

    return .{
        .store_initializers = store_initializers.rows.items, .function_suffix = if (contract.split_functions) suffix else .{},
        .program = .{
            .file_name = try allocator.dupe(u8, contract.owner), .types = contract.types,
            .symbols = zx.columns.storage.items(ir.SymbolTable, &symbols), .expressions = expressions.view(),
            .input_type = contract.input_type, .output_type = contract.output_type, .body = try cols.finish(allocator, @fromBackingInt(out.block)),
            .functions = functions, .stores = zx.columns.storage.items(ir.StoreTable, &stores), .store_mode = .orchestration, .native_modules = contract.native_modules,
        },
    };
}

pub fn packInlineProgram(comptime Target: type, source: *const ir.Program) Target {
    return .{
        .function_count = source.functions.count(), .store_count = source.stores.count(),
        .control = .{ .root = if (source.body.root) |root| @backingInt(root) else null, .control = zx.columns.pointer(@FieldType(@FieldType(Target, "control"), "control"), source.body.control) },
        .source = .{ .names = source.symbols.names, .types = source.symbols.types, .span_start = source.symbols.span_start, .span_end = source.symbols.span_end },
        .expressions = zx.columns.view(@FieldType(Target, "expressions"), source.expressions),
    };
}

fn dupeText(allocator: std.mem.Allocator, dst: [][]const u8, src: []const []const u8, borrowed: ?[]const bool) std.mem.Allocator.Error!void {
    var initialized: usize = 0;

    errdefer for (dst[0..initialized], 0..) |value, i| if (borrowed == null or !borrowed.?[i]) allocator.free(value);

    for (dst, src, 0..) |*slot, value, i| {
        slot.* = if (borrowed != null and borrowed.?[i]) value else try allocator.dupe(u8, value);
        initialized += 1;
    }
}

pub fn materializeSymbols(allocator: std.mem.Allocator, sym_text: anytype, sym_loc: anytype, out: *ir.SymbolStorage) std.mem.Allocator.Error!void {
    const count = sym_text.names.len;

    if (count == 0) return;
    try zx.columns.storage.reserve(out, allocator, count);
    try dupeText(allocator, out.names.unusedCapacitySlice()[0..count], sym_text.names, sym_text.borrowed);

    out.names.items.len += count;

    out.types.appendSliceAssumeCapacity(sym_loc.types);
    out.span_start.appendSliceAssumeCapacity(sym_loc.span_start);
    out.span_end.appendSliceAssumeCapacity(sym_loc.span_end);

    for (sym_text.ownership) |tag| out.ownership.appendAssumeCapacity(@fromBackingInt(@as(u2, @intCast(tag))));
}

pub fn materializeExpressions(allocator: std.mem.Allocator, exprs: anytype, tail: anytype, out: *ir.ExpressionStorage) std.mem.Allocator.Error!void {
    const count = exprs.kinds.len;

    if (count != 0) {
        try out.reserveHeaders(allocator, count);

        out.kinds.appendSliceAssumeCapacity(zx.columns.slice([]const std.meta.Elem(@TypeOf(out.kinds.items)), exprs.kinds));
        out.types.appendSliceAssumeCapacity(zx.columns.slice([]const std.meta.Elem(@TypeOf(out.types.items)), exprs.types));
        out.lhs.appendSliceAssumeCapacity(exprs.lhs);
        out.rhs.appendSliceAssumeCapacity(exprs.rhs);
        out.spans.appendSliceAssumeCapacity(exprs.spans);
    }

    if (tail.extra.len != 0) try out.extra.appendSlice(allocator, tail.extra);

    if (tail.strings.len != 0) {
        try out.strings.ensureUnusedCapacity(allocator, tail.strings.len);
        try dupeText(allocator, out.strings.unusedCapacitySlice()[0..tail.strings.len], tail.strings, tail.string_borrowed);

        out.strings.items.len += tail.strings.len;
    }
}

fn materializeStores(allocator: std.mem.Allocator, stores: anytype, out: *ir.StoreStorage) std.mem.Allocator.Error!void {
    const count = stores.paths.len;

    if (count == 0) return;
    try zx.columns.storage.reserve(out, allocator, count);
    try dupeText(allocator, out.paths.unusedCapacitySlice()[0..count], stores.paths, null);

    out.paths.items.len += count;

    out.types.appendSliceAssumeCapacity(stores.types);
    out.handles.appendNTimesAssumeCapacity("", count);
    out.readable.appendSliceAssumeCapacity(stores.readable);
    out.writable.appendSliceAssumeCapacity(stores.writable);
}

fn packOptInline(comptime Elem: type, comptime InlineProgram: type, allocator: std.mem.Allocator, maybe_prog: ?*const ir.Program) std.mem.Allocator.Error!Elem {
    const Child = @typeInfo(Elem).optional.child;

    if (maybe_prog) |prog| {
        if (comptime @typeInfo(Child) == .pointer) {
            const ptr = try allocator.create(InlineProgram);
            ptr.* = packInlineProgram(InlineProgram, prog);

            return ptr;
        }

        return packInlineProgram(InlineProgram, prog);
    }

    return null;
}

fn linkFailure(err: anyerror) Error {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidModule;
}

fn typeHasTypeParam(temp: std.mem.Allocator, types: ir.TypeTable, root_id: u32) std.mem.Allocator.Error!bool {
    if (std.mem.indexOfScalar(u8, types.kinds, @intFromEnum(ir.TypeTable.Rows.Kind.type_param)) == null) return false;

    var stack: std.ArrayList(u32) = .empty;
    var seen: std.ArrayList(u32) = .empty;

    defer stack.deinit(temp);
    defer seen.deinit(temp);

    try stack.append(temp, root_id);

    while (stack.pop()) |cur| {
        if (cur >= types.kinds.len) continue;
        if (std.mem.indexOfScalar(u32, seen.items, cur) != null) continue;
        try seen.append(temp, cur);

        const kind: ir.TypeTable.Rows.Kind = @fromBackingInt(types.kinds[cur]);
        const first = types.first[cur];
        const second = types.second[cur];

        switch (kind) {
            .type_param => return true,
            .optional, .list, .set, .vector, .atomic, .aligned_slice, .fixed_array => try stack.append(temp, first),
            .map, .task => try stack.appendSlice(temp, &.{ first, second }),
            .tuple => for (0..second) |k| {
                if (first + k < types.children.len) try stack.append(temp, types.children[first + k]);
            },
            .object, .tagged_union => for (0..second) |k| {
                if (first + k < types.field_types.len) {
                    const cid = types.field_types[first + k];

                    if (kind != .tagged_union or cid != 0) try stack.append(temp, cid);
                }
            },
            else => {},
        }
    }

    return false;
}
