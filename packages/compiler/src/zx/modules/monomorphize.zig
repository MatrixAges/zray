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

pub fn runPureZx(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    program: *ir.Program,
    entry_function: *?ir.FunctionId,
    store_initializers: []compiled.StoreInitializer,
) zx.HostError!?zx.Diagnostic {
    if (std.mem.indexOfScalar(u8, program.types.kinds, @backingInt(std.meta.Tag(ir.Type).type_param)) == null) return null;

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

    if (outcome.diagnostic.message.len != 0) return try diagnosticFromFacade(allocator, outcome.diagnostic);
    if (!outcome.changed) return null;

    if (outcome.types_delta.kinds.len != 0) {
        var storage: ir.TypeStorage = .{};

        try seedTypeStorage(allocator, &storage, program.types);
        try appendCopiedTypeDelta(allocator, &storage, outcome.types_delta);

        program.types = storage.view();
    }

    const copied_fns = try adoptCompleteFunctions(allocator, outcome.functions);

    program.functions = copied_fns.view();

    if (outcome.root_expressions) |root_exprs| {
        program.expressions = try copyExpressions(allocator, root_exprs);
    }

    entry_function.* = if (outcome.entry_fn) |id| @fromBackingInt(id) else null;

    for (store_initializers, outcome.extra_roots) |*init, id| {
        init.function = @fromBackingInt(id);
    }

    return null;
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

    functions.* = try adoptCompleteFunctions(allocator, outcome.functions);

    if (root_program) |prog| {
        if (outcome.root_expressions) |exprs| {
            prog.expressions = try copyExpressions(allocator, exprs);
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
        .labels = try copyStrings(allocator, delta.labels),
        .children = delta.children,
        .field_types = delta.field_types,
        .field_names = try copyStrings(allocator, delta.field_names),
        .names = try copyStrings(allocator, delta.names),
    };

    try storage.appendDelta(allocator, owned);
}

fn adoptCompleteFunctions(allocator: std.mem.Allocator, src: anytype) std.mem.Allocator.Error!ir.FunctionStorage {
    var storage: ir.FunctionStorage = .{};

    errdefer storage.deinit(allocator);

    const n = src.files.len;

    try storage.reserve(allocator, n);

    const ext_src = src.external;
    const ext_count = ext_src.modules.len;

    if (ext_count != 0) {
        try storage.external.reserve(allocator, ext_count);

        for (0..ext_count) |ei| {
            const raw_inputs = ext_src.inputs[ei];
            const copied_inputs = if (raw_inputs) |names| try copyOptionalStrings(allocator, names) else null;
            const raw_export = ext_src.exports[ei];
            const copied_export = if (raw_export) |text| try copyString(allocator, text) else null;
            const raw_errors = ext_src.errors[ei];
            const copied_errors = if (raw_errors) |errs| try copyStrings(allocator, errs) else null;

            storage.external.inputs.appendAssumeCapacity(copied_inputs);
            storage.external.modules.appendAssumeCapacity(ext_src.modules[ei]);
            storage.external.members.appendAssumeCapacity(try copyStrings(allocator, ext_src.members[ei]));
            storage.external.exports.appendAssumeCapacity(copied_export);
            storage.external.allocators.appendAssumeCapacity(ext_src.allocators[ei]);
            storage.external.io.appendAssumeCapacity(ext_src.io[ei]);
            storage.external.process.appendAssumeCapacity(ext_src.process[ei]);
            storage.external.tuples.appendAssumeCapacity(ext_src.tuples[ei]);
            storage.external.fallible.appendAssumeCapacity(ext_src.fallible[ei]);
            storage.external.errors.appendAssumeCapacity(copied_errors);
            storage.external.concurrent.appendAssumeCapacity(ext_src.concurrent[ei]);
        }
    }

    for (0..n) |i| {
        storage.files.appendAssumeCapacity(try copyString(allocator, src.files[i]));
        storage.input_types.appendAssumeCapacity(src.input_types[i]);
        storage.output_types.appendAssumeCapacity(src.output_types[i]);
        storage.ownership.appendAssumeCapacity(@fromBackingInt(@intCast(@backingInt(src.ownership[i]))));
        storage.mut_masks.appendAssumeCapacity(src.mut_masks[i]);
        storage.store_modes.appendAssumeCapacity(@fromBackingInt(@intCast(@backingInt(src.store_modes[i]))));
        storage.contracts.appendAssumeCapacity(try copyContracts(allocator, src.contracts[i]));
        storage.symbols.appendAssumeCapacity(try copySymbols(allocator, src.symbols[i]));
        storage.expressions.appendAssumeCapacity(try copyExpressions(allocator, src.expressions[i]));
        storage.control.appendAssumeCapacity(try copyControl(allocator, src.control[i]));
        storage.roots.appendAssumeCapacity(src.roots[i]);
        storage.stores.appendAssumeCapacity(try copyStores(allocator, src.stores[i]));
        storage.externals.appendAssumeCapacity(src.externals[i]);
    }

    return storage;
}

fn copyString(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    return if (text.len == 0) "" else try allocator.dupe(u8, text);
}

fn copyStrings(allocator: std.mem.Allocator, values: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (values.len == 0) return &.{};

    const result = try allocator.alloc([]const u8, values.len);

    for (values, result) |text, *slot| slot.* = try copyString(allocator, text);

    return result;
}

fn copyOptionalStrings(allocator: std.mem.Allocator, values: []const ?[]const u8) std.mem.Allocator.Error![]const ?[]const u8 {
    if (values.len == 0) return &.{};

    const result = try allocator.alloc(?[]const u8, values.len);

    for (values, result) |maybe_text, *slot| {
        slot.* = if (maybe_text) |text| try copyString(allocator, text) else null;
    }

    return result;
}

fn copySlice(comptime T: type, allocator: std.mem.Allocator, values: []const T) std.mem.Allocator.Error![]const T {
    return if (values.len == 0) &.{} else try allocator.dupe(T, values);
}

fn copySymbols(allocator: std.mem.Allocator, src: anytype) std.mem.Allocator.Error!ir.SymbolTable {
    const view = zx.columns.view(ir.SymbolTable, src);

    if (view.count() == 0) return .{};

    return .{
        .names = try copyStrings(allocator, view.names),
        .ownership = try copySlice(ir.SymbolTable.Ownership, allocator, view.ownership),
        .span_end = try copySlice(u64, allocator, view.span_end),
        .span_start = try copySlice(u64, allocator, view.span_start),
        .types = try copySlice(u32, allocator, view.types),
    };
}

fn copyExpressions(allocator: std.mem.Allocator, src: anytype) std.mem.Allocator.Error!ir.ExpressionTable {
    const view = zx.columns.view(ir.ExpressionTable, src);

    if (view.count() == 0 and view.extra.len == 0 and view.strings.len == 0) return .{};

    return .{
        .extra = try copySlice(u32, allocator, view.extra),
        .kinds = try copySlice(std.meta.Elem(@TypeOf(view.kinds)), allocator, view.kinds),
        .lhs = try copySlice(u32, allocator, view.lhs),
        .rhs = try copySlice(u32, allocator, view.rhs),
        .spans = try copySlice(u64, allocator, view.spans),
        .strings = try copyStrings(allocator, view.strings),
        .types = try copySlice(u32, allocator, view.types),
    };
}

fn copyControl(allocator: std.mem.Allocator, src: anytype) std.mem.Allocator.Error!ir.ControlTable {
    const view = zx.columns.view(ir.ControlTable, src);
    var result: ir.ControlTable = .{};

    inline for (@typeInfo(ir.ControlTable).@"struct".field_names) |name| {
        const slice = @field(view, name);

        if (slice.len != 0) @field(result, name) = try allocator.dupe(std.meta.Elem(@TypeOf(slice)), slice);
    }

    return result;
}

fn copyContracts(allocator: std.mem.Allocator, src: anytype) std.mem.Allocator.Error!ir.ContractTable {
    const view = zx.columns.view(ir.ContractTable, src);

    if (view.count() == 0) return .{};

    const copied_symbols = try allocator.alloc(ir.SymbolTable, view.symbols.len);

    for (view.symbols, copied_symbols) |row, *slot| slot.* = try copySymbols(allocator, row);

    const copied_expressions = try allocator.alloc(ir.ExpressionTable, view.expressions.len);

    for (view.expressions, copied_expressions) |row, *slot| slot.* = try copyExpressions(allocator, row);

    return .{
        .expressions = copied_expressions,
        .kinds = try copySlice(ir.ContractTable.Kind, allocator, view.kinds),
        .predicates = try copySlice(u32, allocator, view.predicates),
        .span_end = try copySlice(u64, allocator, view.span_end),
        .span_start = try copySlice(u64, allocator, view.span_start),
        .symbols = copied_symbols,
    };
}

fn copyStores(allocator: std.mem.Allocator, src: anytype) std.mem.Allocator.Error!ir.StoreTable {
    const view = zx.columns.view(ir.StoreTable, src);

    if (view.count() == 0) return .{};

    return .{
        .handles = try copyStrings(allocator, view.handles),
        .paths = try copyStrings(allocator, view.paths),
        .readable = try copySlice(bool, allocator, view.readable),
        .types = try copySlice(u32, allocator, view.types),
        .writable = try copySlice(bool, allocator, view.writable),
    };
}
