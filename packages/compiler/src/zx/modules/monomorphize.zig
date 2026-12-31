const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const compiled = @import("compiled.zig");
const Rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectMonomorphize", "project_monomorphize");
const Input = Rule.ValueInput;

pub const CallSigResult = union(enum) {
    concrete: struct { input_type: u32, output_type: u32 },
    diagnostic: zx.Diagnostic,
};

pub const PureResult = struct {
    diagnostic: ?zx.Diagnostic = null,
    changed: bool = false,
    unchanged_prefix: usize = 0,
};

pub fn runPureZx(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    program: *ir.Program,
    entry_function: *?ir.FunctionId,
    store_initializers: []compiled.StoreInitializer,
) zx.HostError!PureResult {
    if (std.mem.indexOfScalar(u8, program.types.kinds, @backingInt(std.meta.Tag(ir.Type).type_param)) == null) return .{};

    var arena = std.heap.ArenaAllocator.init(scratch);

    defer arena.deinit();

    const temp = arena.allocator();
    const extra_roots = try temp.alloc(u32, store_initializers.len);

    for (store_initializers, extra_roots) |init, *slot| slot.* = @backingInt(init.function);

    const outcome = try executeMono(
        temp,
        program.types,
        &program.functions,
        &program.expressions,
        entry_function.*,
        extra_roots,
        &.{},
        &.{},
        &.{},
    );

    if (outcome.diagnostic.message.len != 0) return .{ .diagnostic = try diagnosticFromFacade(allocator, outcome.diagnostic) };
    if (!outcome.changed) return .{};

    if (outcome.types_delta.kinds.len != 0) {
        var storage: ir.TypeStorage = .{};

        try seedTypeStorage(allocator, &storage, program.types);
        try appendCopiedTypeDelta(allocator, &storage, outcome.types_delta);

        program.types = storage.view();
    }

    var unchanged_prefix: usize = 0;
    const copied_fns = try adoptCompleteFunctions(allocator, program.functions, outcome.functions, outcome.order, &unchanged_prefix);

    program.functions = copied_fns.view();

    if (outcome.root_expressions) |root_exprs| {
        program.expressions = try adoptExistingExpressions(allocator, program.expressions, root_exprs);
    }

    entry_function.* = if (outcome.entry_fn) |id| @fromBackingInt(id) else null;

    for (store_initializers, outcome.extra_roots) |*init, id| {
        init.function = @fromBackingInt(id);
    }

    return .{ .changed = true, .unchanged_prefix = unchanged_prefix };
}

pub fn runMixed(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    types: *ir.TypeStorage,
    functions: *ir.FunctionStorage,
    root_program: ?*ir.Program,
    entry_function: *?ir.FunctionId,
    extra_roots: []u32,
    rx_call_fns: []u32,
    rx_call_inputs: []const u32,
    rx_call_outputs: []const u32,
) zx.HostError!?zx.Diagnostic {
    if (std.mem.indexOfScalar(u8, types.kinds.items, @backingInt(std.meta.Tag(ir.Type).type_param)) == null) return null;

    var arena = std.heap.ArenaAllocator.init(scratch);

    defer arena.deinit();

    const temp = arena.allocator();
    const fn_view = functions.view();
    const root_exprs: ?*const ir.ExpressionTable = if (root_program) |p| &p.expressions else null;

    const outcome = try executeMono(
        temp,
        types.view(),
        &fn_view,
        root_exprs,
        entry_function.*,
        extra_roots,
        rx_call_fns,
        rx_call_inputs,
        rx_call_outputs,
    );

    if (outcome.diagnostic.message.len != 0) return try diagnosticFromFacade(allocator, outcome.diagnostic);
    if (!outcome.changed) return null;

    if (outcome.types_delta.kinds.len != 0) {
        try appendCopiedTypeDelta(allocator, types, outcome.types_delta);
    }

    var ignored_prefix: usize = 0;

    functions.* = try adoptCompleteFunctions(allocator, fn_view, outcome.functions, outcome.order, &ignored_prefix);

    if (root_program) |prog| {
        if (outcome.root_expressions) |exprs| {
            prog.expressions = try adoptExistingExpressions(allocator, prog.expressions, exprs);
        }
    }

    entry_function.* = if (outcome.entry_fn) |id| @fromBackingInt(id) else null;

    for (extra_roots, outcome.extra_roots) |*slot, id| slot.* = id;
    for (rx_call_fns, outcome.rx_call_fns) |*slot, id| slot.* = id;

    return null;
}

pub fn resolveCallSignature(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    types: *ir.TypeStorage,
    template_input: u32,
    template_output: u32,
    arg_type: ?u32,
    expected_output: ?u32,
) zx.HostError!CallSigResult {
    if (std.mem.indexOfScalar(u8, types.kinds.items, @backingInt(std.meta.Tag(ir.Type).type_param)) == null) {
        return .{ .concrete = .{ .input_type = template_input, .output_type = template_output } };
    }

    var arena = std.heap.ArenaAllocator.init(scratch);

    defer arena.deinit();

    const CallSig = @typeInfo(@FieldType(Input, "call_sig")).optional.child;
    const type_view = ir.TypeTable.borrow(@FieldType(CallSig, "types"), types.view());

    const response = Rule.executeCanonical(arena.allocator(), .{
        .mono = null,
        .call_sig = .{
            .types = type_view,
            .template_input = template_input,
            .template_output = template_output,
            .arg_type = arg_type,
            .expected_output = expected_output,
        },
    }) catch |err| return mapFacadeError(err);

    const outcome = response.call_sig.?;

    if (outcome.diagnostic.message.len != 0) {
        return .{ .diagnostic = try diagnosticFromFacade(allocator, outcome.diagnostic) };
    }

    if (outcome.types_delta.kinds.len != 0) {
        try appendCopiedTypeDelta(allocator, types, outcome.types_delta);
    }

    return .{ .concrete = .{ .input_type = outcome.input_type, .output_type = outcome.output_type } };
}

fn executeMono(
    scratch: std.mem.Allocator,
    types: ir.TypeTable,
    functions: *const ir.FunctionTable,
    root_expressions: ?*const ir.ExpressionTable,
    entry_fn: ?ir.FunctionId,
    extra_roots: []const u32,
    rx_call_fns: []const u32,
    rx_call_inputs: []const u32,
    rx_call_outputs: []const u32,
) zx.HostError!@typeInfo(@FieldType(Rule.ValueOutput, "mono")).optional.child {
    const Mono = @typeInfo(@FieldType(Input, "mono")).optional.child;
    const Functions = @FieldType(Mono, "functions");
    const External = @FieldType(Functions, "external");
    const RootExprs = @typeInfo(@FieldType(Mono, "root_expressions")).optional.child;
    var bound_fns: Functions = undefined;
    var bound_ext: External = undefined;

    ir.FunctionTable.bind(Functions, &bound_fns, &bound_ext, functions);

    const borrowed_root: ?RootExprs = if (root_expressions) |exprs| zx.columns.pointer(RootExprs, exprs) else null;

    const response = Rule.executeCanonical(scratch, .{
        .mono = .{
            .types = ir.TypeTable.borrow(@FieldType(Mono, "types"), types),
            .functions = bound_fns,
            .root_expressions = borrowed_root,
            .entry_fn = if (entry_fn) |id| @backingInt(id) else null,
            .extra_roots = extra_roots,
            .rx_call_fns = rx_call_fns,
            .rx_call_inputs = rx_call_inputs,
            .rx_call_outputs = rx_call_outputs,
        },
        .call_sig = null,
    }) catch |err| return mapFacadeError(err);

    return response.mono.?;
}

fn mapFacadeError(err: anyerror) zx.HostError {
    return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}

fn diagnosticFromFacade(allocator: std.mem.Allocator, diag: anytype) std.mem.Allocator.Error!zx.Diagnostic {
    const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), diag.code) orelse .contract;

    return .{
        .code = code,
        .span = .{ .start = @intCast(diag.start), .end = @intCast(diag.end) },
        .message = try allocator.dupe(u8, diag.message),
        .message_allocator = null,
    };
}

fn seedTypeStorage(allocator: std.mem.Allocator, storage: *ir.TypeStorage, table: ir.TypeTable) std.mem.Allocator.Error!void {
    try storage.kinds.appendSlice(allocator, table.kinds);
    try storage.first.appendSlice(allocator, table.first);
    try storage.second.appendSlice(allocator, table.second);
    try storage.labels.appendSlice(allocator, table.labels);
    try storage.children.appendSlice(allocator, table.children);
    try storage.field_types.appendSlice(allocator, table.field_types);
    try storage.field_names.appendSlice(allocator, table.field_names);
    try storage.names.appendSlice(allocator, table.names);
}

fn appendCopiedTypeDelta(allocator: std.mem.Allocator, storage: *ir.TypeStorage, delta: anytype) std.mem.Allocator.Error!void {
    const owned: ir.TypeTable = .{
        .kinds = delta.kinds,
        .first = delta.first,
        .second = delta.second,
        .labels = try ir.FunctionStorage.copyStrings(allocator, delta.labels),
        .children = delta.children,
        .field_types = delta.field_types,
        .field_names = try ir.FunctionStorage.copyStrings(allocator, delta.field_names),
        .names = try ir.FunctionStorage.copyStrings(allocator, delta.names),
    };

    try storage.appendDelta(allocator, owned);
}

fn adoptCompleteFunctions(allocator: std.mem.Allocator, orig: ir.FunctionTable, src: anytype, order: []const u32, unchanged_prefix: *usize) std.mem.Allocator.Error!ir.FunctionStorage {
    var storage: ir.FunctionStorage = .{};

    errdefer storage.deinit(allocator);

    const orig_count = orig.count();
    const n = src.files.len;
    var prefix_open = true;
    var prefix_len: usize = 0;

    try storage.reserve(allocator, n);
    if (src.external.modules.len != 0) try storage.external.reserve(allocator, src.external.modules.len);

    for (0..n) |i| {
        const old_id: usize = order[i];

        storage.input_types.appendAssumeCapacity(src.input_types[i]);
        storage.output_types.appendAssumeCapacity(src.output_types[i]);
        storage.ownership.appendAssumeCapacity(@fromBackingInt(@intCast(@backingInt(src.ownership[i]))));
        storage.mut_masks.appendAssumeCapacity(src.mut_masks[i]);
        storage.store_modes.appendAssumeCapacity(@fromBackingInt(@intCast(@backingInt(src.store_modes[i]))));
        storage.roots.appendAssumeCapacity(src.roots[i]);

        if (old_id < orig_count) {
            const exprs = try adoptExistingExpressions(allocator, orig.expressions[old_id], src.expressions[i]);
            const contracts = try adoptExistingContracts(allocator, orig.contracts[old_id], src.contracts[i]);

            storage.files.appendAssumeCapacity(orig.files[old_id]);
            storage.symbols.appendAssumeCapacity(orig.symbols[old_id]);
            storage.expressions.appendAssumeCapacity(exprs);
            storage.control.appendAssumeCapacity(orig.control[old_id]);
            storage.contracts.appendAssumeCapacity(contracts);
            storage.stores.appendAssumeCapacity(orig.stores[old_id]);

            var ext_same = true;

            if (orig.externals[old_id]) |orig_ei| {
                const new_ei: u32 = @intCast(storage.external.modules.items.len);
                ext_same = new_ei == orig_ei;

                inline for (@typeInfo(ir.ExternalTable).@"struct".field_names) |name| {
                    @field(storage.external, name).appendAssumeCapacity(@field(orig.external, name)[orig_ei]);
                }

                storage.externals.appendAssumeCapacity(new_ei);
            } else {
                storage.externals.appendAssumeCapacity(null);
            }

            if (prefix_open and old_id == i and exprs.extra.ptr == orig.expressions[old_id].extra.ptr and contracts.expressions.ptr == orig.contracts[old_id].expressions.ptr and ext_same) {
                prefix_len = i + 1;
            } else {
                prefix_open = false;
            }
        } else {
            prefix_open = false;

            storage.files.appendAssumeCapacity(try ir.FunctionStorage.copyString(allocator, src.files[i]));
            storage.symbols.appendAssumeCapacity(try ir.FunctionStorage.copySymbols(allocator, zx.columns.view(ir.SymbolTable, src.symbols[i])));
            storage.expressions.appendAssumeCapacity(try ir.FunctionStorage.copyExpressions(allocator, zx.columns.view(ir.ExpressionTable, src.expressions[i])));
            storage.control.appendAssumeCapacity(try ir.FunctionStorage.copyControl(allocator, zx.columns.view(ir.ControlTable, src.control[i])));
            storage.contracts.appendAssumeCapacity(try ir.FunctionStorage.copyContracts(allocator, zx.columns.view(ir.ContractTable, src.contracts[i])));
            storage.stores.appendAssumeCapacity(try ir.FunctionStorage.copyStores(allocator, zx.columns.view(ir.StoreTable, src.stores[i])));
            storage.externals.appendAssumeCapacity(null);
        }
    }

    unchanged_prefix.* = prefix_len;

    return storage;
}

fn adoptExistingExprView(allocator: std.mem.Allocator, orig: ir.ExpressionTable, view: ir.ExpressionTable) std.mem.Allocator.Error!ir.ExpressionTable {
    if (view.extra.ptr == orig.extra.ptr) return orig;

    var updated = orig;

    updated.extra = try ir.FunctionStorage.copySlice(u32, allocator, view.extra);

    return updated;
}

fn adoptExistingExpressions(allocator: std.mem.Allocator, orig: ir.ExpressionTable, src: anytype) std.mem.Allocator.Error!ir.ExpressionTable {
    return adoptExistingExprView(allocator, orig, zx.columns.view(ir.ExpressionTable, src));
}

fn adoptExistingContracts(allocator: std.mem.Allocator, orig: ir.ContractTable, src: anytype) std.mem.Allocator.Error!ir.ContractTable {
    if (orig.count() == 0) return .{};

    const view = zx.columns.view(ir.ContractTable, src);
    var any_changed = false;

    for (orig.expressions, view.expressions) |orig_e, view_e| {
        if (view_e.extra.ptr != orig_e.extra.ptr) {
            any_changed = true;

            break;
        }
    }

    if (!any_changed) return orig;

    const exprs = try allocator.alloc(ir.ExpressionTable, orig.expressions.len);

    for (orig.expressions, view.expressions, exprs) |orig_e, view_e, *slot| {
        slot.* = try adoptExistingExprView(allocator, orig_e, view_e);
    }

    var updated = orig;

    updated.expressions = exprs;

    return updated;
}
