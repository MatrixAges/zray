const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const rx = @import("rx");
const Module = @import("../../module.zig");
const Source = frontend.project.artifact.source_link;
const ir = @import("zx").ir;
const target = @import("../../call/target.zig");
const SourceGraph = @import("../source_graph.zig").Graph;
const Types = frontend.project.artifact.type_link.Table;
const Self = @This();
pub const Error = rx.HostError || error{InvalidSourceGraph};

pub const ContextReq = struct {
    identity: []const u8,
    value_type: ir.TypeId,
    default_program: ?ir.Program = null,
};

pub const ContextWrapKind = enum { struct_wrap, tuple_wrap, direct_wrap };

pub const ContextMeta = struct {
    orig_input: ir.TypeId,
    wrap_kind: ContextWrapKind,
};

pub const ListenerDispatcher = struct {
    dispatch_fn_id: ir.FunctionId,
    defer_fn_id: ir.FunctionId,
    payload_type: ?ir.TypeId,
    event_name: ?[]const u8 = null,
    stores: ir.StoreTable,
};

allocator: std.mem.Allocator,
backing: std.mem.Allocator,
scratch: std.heap.ArenaAllocator,
import_scratch: std.heap.ArenaAllocator,
options: frontend.project.Options,
graph: SourceGraph,
signatures: frontend.project.signature_project.Data,
definitions: []const @import("../../store.zig").Definition = &.{},
provided_refs: []const []const u8 = &.{},
types: Types,
type_epoch: usize = 0,
functions: ir.FunctionStorage = .{},
verified: usize = 0,
native_modules: ir.NativeModuleStorage = .{},
initializers: std.ArrayList(frontend.project.compiled.StoreInitializer) = .empty,
local_refs: std.ArrayList(@import("../../app_state.zig").StateRef) = .empty,
local_states: std.ArrayList(@import("../../store.zig").Object) = .empty,
provider_bindings: std.ArrayList(frontend.project.test_tier.ProviderBinding) = .empty,
libraries: frontend.project.compiled.imports.Cache = .empty,
finished: Finished,
generator_modules: std.ArrayList(frontend.project.GeneratorModule) = .empty,
signature_indices: []const i64,
owner: usize = 0,
issue: ?target.Diagnostic = null,
fn_contexts: zx.simd.SimdMap(u32, []const ContextReq, zx.simd.U32Context) = .empty,
fn_context_meta: zx.simd.SimdMap(u32, ContextMeta, zx.simd.U32Context) = .empty,
provider_identity_fns: zx.simd.SimdMap(u32, u32, zx.simd.U32Context) = .empty,
context_default_fns: zx.simd.SimdMap([]const u8, u32, zx.bytes.Context) = .empty,
ref_init_fns: zx.simd.SimdMap([]const u8, u32, zx.bytes.Context) = .empty,
listener_dispatchers: zx.simd.SimdMap([]const u8, ListenerDispatcher, zx.bytes.Context) = .empty,
listener_keys: std.ArrayList([]const u8) = .empty,
listeners_ready: bool = false,
effect_fn_ids: std.ArrayList(u32) = .empty,
pub fn init(allocator: std.mem.Allocator, backing: std.mem.Allocator, graph: SourceGraph, signatures: frontend.project.signature_project.Data, signature_indices: []const i64, types: ir.TypeTable, options: frontend.project.Options, definitions: []const @import("../../store.zig").Definition) Error!Self {
    var self = Self{
        .allocator = allocator,
        .backing = backing,
        .scratch = std.heap.ArenaAllocator.init(backing),
        .import_scratch = .init(backing),
        .options = options,
        .graph = graph,
        .signatures = signatures,
        .definitions = definitions,
        .types = .{ .allocator = allocator, .index_allocator = backing, .origins = .{ .allocator = allocator } },
        .finished = .{},
        .libraries = .{ .inherited = signatures.libraries },
        .signature_indices = signature_indices,
    };

    try self.initializers.appendSlice(allocator, signatures.store_initializers);

    {
        const rule = zx.facade.OperationWith(@import("generated_execution_rx_facade"), "RxOpenMixedState", "rx_open_mixed_state", .{ .wrap_out = true });
        const Origins = @TypeOf(self.types.origins);
        const Input = rule.ValueInput;
        const TableField = @FieldType(Input, "table");
        const ModulesField = @FieldType(Input, "modules");
        const OriginsField = @FieldType(Input, "origins");
        const table = ir.TypeTable.borrow(zx.facade.DerefOne(TableField), types);
        const natives = zx.columns.columns(zx.facade.DerefOne(ModulesField), options.context.native_modules);
        const origins = Origins.Table.borrow(zx.facade.DerefOne(OriginsField), options.context.nominal_types);

        const snapshot = (rule.executeCanonical(allocator, .{
            .table = table,
            .modules = natives,
            .origins = origins,
            .names = options.context.nominal_types.names,
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        }) orelse return error.InvalidSourceGraph;

        self.types.items = zx.columns.storage.adopt(ir.TypeStorage, snapshot.types);
        self.native_modules = zx.columns.storage.adopt(ir.NativeModuleStorage, snapshot.modules);
        self.types.origins.items = zx.columns.storage.adopt(Origins.Storage, snapshot.origins);
    }

    self.finished = try Finished.init(allocator, graph.modules.len);

    const functions = signatures.functions;

    try self.functions.reserve(allocator, functions.count() + graph.sources.rx_end);

    inline for (ir.FunctionStorage.hot_fields) |name| {
        @field(self.functions, name).appendSliceAssumeCapacity(@field(functions, name));
    }

    try self.functions.external.appendTable(allocator, functions.external);

    return self;
}

pub fn deinitTransient(self: *Self, backing: std.mem.Allocator) void {
    self.fn_contexts.deinit(backing);
    self.fn_context_meta.deinit(backing);
    self.provider_identity_fns.deinit(backing);
    self.context_default_fns.deinit(backing);
    self.ref_init_fns.deinit(backing);
    self.listener_dispatchers.deinit(backing);
    self.listener_keys.deinit(backing);
}

pub fn destination(self: *Self) frontend.project.artifact.program_link.Destination {
    return .{ .allocator = self.allocator, .temporary = self.scratch.allocator(), .types = &self.types, .functions = &self.functions, .native_modules = &self.native_modules };
}

/// Invalidates `types.base_index` after append-only growth of `types.items` outside `TypeMerge`.
/// Existing type IDs `< prev_count` remain unchanged, so append-compatible pre-analyses stay valid.
pub fn noteTypesAppended(self: *Self) void {
    self.types.base_index.invalidate();
}

/// Invalidates `types.base_index` and advances `type_epoch` after in-place mutation/remapping
/// of existing rows in `types.items`, rejecting pre-analysis snapshots captured before the remap.
pub fn noteTypesRemapped(self: *Self) void {
    self.types.base_index.invalidate();

    self.type_epoch += 1;
}

pub fn ensureContextDefaultFn(self: *Self, req: ContextReq) Error!ir.FunctionId {
    if (self.context_default_fns.get(req.identity)) |cached| return @fromBackingInt(cached);

    const prog = req.default_program.?;
    const void_type = frontend.types.scalarId(.void);
    const fn_slot = self.functions.count();
    var func = frontend.functionFromProgram(prog);
    func.input_type = void_type;
    func.file_name = try std.fmt.allocPrint(self.allocator, "__zx_ctx_default_{d}", .{fn_slot});

    func.symbols = try ir.SymbolTable.fromValues(self.allocator, &.{.{
        .name = "in",
        .type_id = void_type,
        .span = .{ .start = 0, .end = 0 },
        .ownership = .copy,
    }});

    try self.functions.append(self.allocator, func);
    try self.context_default_fns.put(self.backing, req.identity, @intCast(fn_slot));

    return @fromBackingInt(@as(u32, @intCast(fn_slot)));
}

pub fn ensureRefInitFn(self: *Self, rf: *const @import("../../app_state.zig").StateRef) Error!ir.FunctionId {
    if (self.ref_init_fns.get(rf.identity)) |cached| return @fromBackingInt(cached);

    const prog = rf.scoped_init_program.?;
    const vt = rf.value_type.?;
    const inner_id: u32 = @intCast(self.functions.count());
    var inner_func = frontend.functionFromProgram(prog);
    inner_func.file_name = try std.fmt.allocPrint(self.allocator, "__zx_ref_init_body_{d}", .{inner_id});
    inner_func.output_ownership = if (rf.owned) .owned else .copy;

    if (rf.init_arg_type == null) {
        const void_type = frontend.types.scalarId(.void);

        inner_func.input_type = void_type;

        if (inner_func.symbols.types.len != 0) {
            const sym_types = try self.allocator.dupe(u32, inner_func.symbols.types);
            sym_types[0] = @backingInt(void_type);
            inner_func.symbols.types = sym_types;
        }

        if (inner_func.expressions.types.len != 0 and inner_func.expressions.lhs[0] == 0 and inner_func.expressions.types[0] == 0) {
            const expr_types = try self.allocator.dupe(u32, inner_func.expressions.types);
            expr_types[0] = @backingInt(void_type);
            inner_func.expressions.types = expr_types;
        }

        try self.functions.append(self.allocator, inner_func);
        try self.ref_init_fns.put(self.backing, rf.identity, inner_id);

        return @fromBackingInt(inner_id);
    }

    try self.functions.append(self.allocator, inner_func);

    const outer_in = rf.init_arg_type.?;
    const outer_id: u32 = @intCast(self.functions.count());

    const syms = try ir.SymbolTable.fromValues(self.allocator, &.{.{
        .name = "in",
        .type_id = outer_in,
        .span = .{ .start = 0, .end = 0 },
        .ownership = .copy,
    }});

    const exprs = try ir.ExpressionTable.fromValues(self.allocator, &.{
        .{ .type_id = outer_in, .span = .{ .start = 0, .end = 0 }, .value = .{ .reference = @fromBackingInt(0) } },
        .{ .type_id = prog.input_type, .span = .{ .start = 0, .end = 0 }, .value = .{ .tuple = &.{@fromBackingInt(0)} } },
        .{ .type_id = vt, .span = .{ .start = 0, .end = 0 }, .value = .{ .call = .{ .function = @fromBackingInt(inner_id), .argument = @fromBackingInt(1), .stores = &.{} } } },
    });

    const ctrl = try self.allocator.create(ir.ControlTable);

    ctrl.* = .{
        .statement_kinds = &.{.Result},
        .statement_payloads = &.{0},
        .results = &.{2},
        .block_first = &.{0},
        .block_count = &.{1},
    };

    const outer_func = frontend.functionFromProgram(.{
        .file_name = try std.fmt.allocPrint(self.allocator, "__zx_ref_init_{d}", .{outer_id}),
        .types = self.types.items.view(),
        .symbols = syms,
        .expressions = exprs,
        .input_type = outer_in,
        .output_type = vt,
        .output_ownership = if (rf.owned) .owned else .copy,
        .body = .{ .control = ctrl, .root = @fromBackingInt(0) },
    });

    try self.functions.append(self.allocator, outer_func);
    try self.ref_init_fns.put(self.backing, rf.identity, outer_id);

    return @fromBackingInt(outer_id);
}

pub fn flowOptions(
    self: *Self,
    module: @import("../prepare.zig").Module,
    resolved: @import("../signatures.zig").Signature,
    ids: []const ir.FunctionId,
    arguments: @import("../prepare.zig").CallInputs.Module,
    input_type: ir.TypeId,
    orig_input_type: ir.TypeId,
    required_contexts: []const ContextReq,
    default_contexts: []const @import("../../module_compile.zig").DefaultContextBinding,
    pctx_providers: []const @import("../../module_compile.zig").PctxProvider,
    has_context_or_provider: bool,
) @import("../../module_compile.zig").Options {
    return .{
        .entry = self.owner == self.graph.entry,
        .aliases = module.value_imports,
        .module = module.source,
        .calls = module.calls,
        .ids = ids,
        .arguments = arguments,
        .plan = module.plan,
        .bindings = resolved.bindings,
        .tasks = resolved.tasks,
        .types = self.types.items.view(),
        .nominal_types = self.types.origins.items.view(),
        .native_modules = self.native_modules.view(),
        .shared_functions = self.functions.view(),
        .verified_functions = self.verifiedFunctions(),
        .store_initializers = self.initializers.items,
        .input_type = input_type,
        .orig_input_type = orig_input_type,
        .output_type = resolved.output_type,
        .fn_contexts = &self.fn_contexts,
        .fn_context_meta = &self.fn_context_meta,
        .required_contexts = required_contexts,
        .default_contexts = default_contexts,
        .pctx_providers = pctx_providers,
        .has_context_or_provider = has_context_or_provider,
    };
}

pub fn verifiedFunctions(self: *const Self) ir.FunctionTable {
    return self.functions.view().prefix(self.verified);
}

pub fn signature(self: *const Self, index: usize) ?frontend.project.signature_project.Module {
    const row = @import("../signatures.zig").SignatureIndex.indexAt(self.signature_indices, index) orelse return null;

    return self.signatures.modules[row];
}

pub fn fail(self: *Self, location: rx.ast.Location, message: []const u8) Error {
    return self.reject(location, "module", message);
}

pub fn reject(self: *Self, location: rx.ast.Location, code: []const u8, message: []const u8) Error {
    self.issue = .{ .path = self.graph.modules.items(.path)[self.owner], .location = location, .code = code, .message = try self.allocator.dupe(u8, message) };

    return error.InvalidSourceGraph;
}

pub fn cloneFunctionWithRemap(self: *Self, orig_id: u32, new_id: u32, remap_old: []const u32, remap_new: []const u32, store_old: []const []const u8, store_new: []const []const u8) rx.HostError!void {
    const orig = self.functions.at(orig_id);
    const extra = try self.allocator.dupe(u32, orig.expressions.extra);

    for (orig.expressions.kinds, orig.expressions.lhs) |k, l| {
        if (k != .Call) continue;

        for (remap_old, remap_new) |o, n| if (extra[l] == o) {
            extra[l] = n;

            break;
        };
    }

    var exprs, var stores = .{ orig.expressions, orig.stores };

    exprs.extra = extra;

    if (store_old.len != 0 and orig.stores.paths.len != 0) {
        const sp = try self.allocator.dupe([]const u8, orig.stores.paths);

        for (sp) |*p| for (store_old, store_new) |o, n| if (std.mem.eql(u8, p.*, o)) {
            p.* = try self.allocator.dupe(u8, n);

            break;
        };

        stores.paths = sp;
    }

    try self.appendClone(orig_id, new_id, "__root", exprs, stores);
}

pub fn appendClone(self: *Self, orig_id: u32, new_id: u32, tag: []const u8, exprs: ir.ExpressionTable, stores: ir.StoreTable) rx.HostError!void {
    const orig = self.functions.at(orig_id);
    const forwards = orig.stores.count() == 0 and stores.count() != 0;

    try self.functions.append(self.allocator, .{
        .stores = stores,
        .store_mode = if (forwards) .orchestration else orig.store_mode,
        .output_ownership = orig.output_ownership,
        .contracts = orig.contracts,
        .file_name = try std.fmt.allocPrint(self.allocator, "{s}::{s}_{d}", .{ orig.file_name, tag, new_id }),
        .input_type = orig.input_type,
        .output_type = orig.output_type,
        .symbols = orig.symbols,
        .expressions = exprs,
        .body = .{ .control = orig.body.control, .root = orig.body.root },
    });

    if (self.fn_contexts.get(orig_id)) |ctxs| try self.fn_contexts.put(self.backing, new_id, ctxs);
    if (self.fn_context_meta.get(orig_id)) |meta| try self.fn_context_meta.put(self.backing, new_id, meta);
    if (std.mem.indexOfScalar(u32, self.effect_fn_ids.items, orig_id) != null) try self.effect_fn_ids.append(self.allocator, new_id);
}

pub fn ensureRootInitializer(self: *Self, base_id: []const u8, scoped_id: []const u8) std.mem.Allocator.Error!void {
    for (self.initializers.items) |it| {
        if (std.mem.eql(u8, it.identity, scoped_id)) return;
    }

    for (self.initializers.items) |it| {
        if (std.mem.eql(u8, it.identity, base_id)) {
            try self.initializers.append(self.allocator, .{ .identity = try self.allocator.dupe(u8, scoped_id), .schema_version = it.schema_version, .function = it.function });

            return;
        }
    }
}

pub fn rewriteCallGetter(self: *Self, slot: *[]const @import("../../store.zig").Binding, idx: u32, new_path: []const u8) std.mem.Allocator.Error!void {
    const gs = try self.allocator.dupe(@import("../../store.zig").Binding, slot.*);
    gs[idx].path = try self.allocator.dupe(u8, new_path);
    slot.* = gs;
}

pub fn openEntry(state: *Self, output: *Module.Contract) Entry {
    const index = state.graph.entry;

    state.owner = index;

    return .{ .state = state, .output = output, .table = state.functions.view(), .loaded = state.finished.get(index) };
}

pub const Entry = struct {
    state: *Self,
    output: *Module.Contract,
    table: ir.FunctionTable,
    loaded: ?*const Source.Surface,
    pub fn installType(self: *const Entry, visible: usize) void {
        const state = self.state;
        const loaded = self.loaded.?;

        var program: ir.Program = .{
            .file_name = state.graph.modules.items(.path)[state.owner],
            .types = state.types.items.view(),
            .input_type = loaded.input_type,
            .output_type = loaded.output_type,
            .symbols = .{},
            .expressions = .{},
            .body = .{},
            .functions = self.table.prefix(visible),
            .native_modules = state.native_modules.view(),
            .type_only = true,
        };

        self.install(&program, null);
    }
    pub fn installFunction(self: *const Entry, id: ir.FunctionId, visible: usize, entry: ?ir.FunctionId) rx.HostError!void {
        const state = self.state;
        var program = try programView(state.allocator, self.table.get(id), id, self.table.prefix(visible), state.types.items.view(), state.native_modules.view());

        self.install(&program, entry);
    }
    fn install(self: *const Entry, program: *ir.Program, entry: ?ir.FunctionId) void {
        const state = self.state;
        const loaded = self.loaded.?;

        program.exports, program.constant_exports = .{ loaded.exports, loaded.constant_exports };

        self.output.* = .{
            .program = program.*,
            .types = program.types,
            .native_modules = program.native_modules,
            .nominal_types = state.types.origins.items.view(),
            .input_type = program.input_type,
            .output_type = program.output_type,
            .entry_function = entry,
            .public_functions = loaded.members,
            .store_initializers = state.initializers.items,
            .calls = &.{},
            .result = null,
        };
    }
    pub fn reject(self: *const Entry, message: []const u8) Error {
        return self.state.fail(.{ .offset = 0, .line = 1, .column = 1 }, message);
    }
};

pub fn surfaceLayout(comptime LayoutField: type) LayoutField {
    const Layout = zx.facade.DerefOne(LayoutField);
    const S = Source.Surface;
    const E, const C, const I, const M = .{ std.meta.Elem(@FieldType(S, "exports")), std.meta.Elem(@FieldType(S, "constant_exports")), std.meta.Elem(@FieldType(S, "store_initializers")), std.meta.Elem(@FieldType(S, "members")) };
    const ExportsField = @FieldType(Layout, "exports");
    const ConstantsField = @FieldType(Layout, "constants");
    const InitializersField = @FieldType(Layout, "initializers");
    const MembersField = @FieldType(Layout, "members");
    const exports_val = comptime zx.facade.DerefOne(ExportsField){ .offset = @offsetOf(S, "exports"), .width = @sizeOf(E), .id = @offsetOf(E, "type_id"), .name = @offsetOf(E, "name") };
    const constants_val = comptime zx.facade.DerefOne(ConstantsField){ .offset = @offsetOf(S, "constant_exports"), .width = @sizeOf(C), .type_id = @offsetOf(C, "type_id"), .name = @offsetOf(C, "name"), .value = @offsetOf(C, "value") };
    const initializers_val = comptime zx.facade.DerefOne(InitializersField){ .offset = @offsetOf(S, "store_initializers"), .width = @sizeOf(I) };
    const members_val = comptime zx.facade.DerefOne(MembersField){ .offset = @offsetOf(S, "members"), .width = @sizeOf(M), .namespace = @offsetOf(M, "namespace"), .name = @offsetOf(M, "name"), .id = @offsetOf(M, "id"), .input_type = @offsetOf(M, "input_type"), .output_type = @offsetOf(M, "output_type"), .mut_mask = @offsetOf(M, "mut_mask"), .intrinsic = @offsetOf(M, "intrinsic") };

    const value = comptime Layout{
        .input_type = @offsetOf(S, "input_type"),
        .output_type = @offsetOf(S, "output_type"),
        .exports = exports_val,
        .constants = constants_val,
        .initializers = initializers_val,
        .members = members_val,
    };

    return value;
}

pub fn initializerLayout(comptime InitializersField: type) InitializersField {
    const Initializers = zx.facade.DerefOne(InitializersField);
    const I = std.meta.Elem(@FieldType(Source.Surface, "store_initializers"));

    const value = comptime Initializers{
        .stride = @sizeOf(I),
        .identity_offset = @offsetOf(I, "identity"),
        .function_id = @offsetOf(I, "function"),
        .schema_version = @offsetOf(I, "schema_version"),
        .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
    };

    return value;
}

pub fn historySurfaces(comptime Target: type, current: *const Finished, previous: *const Finished, row: usize, sides: *[2]zx.facade.DerefOne(@FieldType(Target, "left"))) ?Target {
    const left = current.get(row) orelse return null;
    const right = previous.get(row) orelse return null;

    sides.* = .{
        .{ .bytes = std.mem.asBytes(left), .function = current.functions[row] },
        .{ .bytes = std.mem.asBytes(right), .function = previous.functions[row] },
    };

    return .{
        .left = sides[0],
        .right = sides[1],
        .layout = surfaceLayout(@FieldType(Target, "layout")),
        .initializers = initializerLayout(@FieldType(Target, "initializers")),
    };
}

pub fn programView(allocator: std.mem.Allocator, function: ir.Function, id: ir.FunctionId, functions: ir.FunctionTable, types: ir.TypeTable, native_modules: ir.NativeModuleTable) rx.HostError!ir.Program {
    var program = ir.Program{
        .file_name = function.file_name,
        .types = types,
        .input_type = function.input_type,
        .output_type = function.output_type,
        .output_ownership = function.output_ownership,
        .mut_mask = function.mut_mask,
        .symbols = function.symbols,
        .expressions = function.expressions,
        .body = function.body,
        .contracts = function.contracts,
        .stores = function.stores,
        .store_mode = function.store_mode,
        .functions = functions,
        .native_modules = native_modules,
    };

    if (function.external != null) try @import("frontend").writeExternalEntry(allocator, &program, id);

    return program;
}

const Compiled = frontend.project.compiled;
const Edge = @import("../source_graph/model.zig").Edge;

pub fn loadLibrary(state: *@This(), external: Compiled.Target, location: rx.ast.Location, source: []const u8) Error!Compiled.Export {
    const prev_types = state.types.items.count();

    const exported = Compiled.imports.load(state.allocator, &state.options, external, .{
        .types = &state.types.items,
        .origins = &state.types.origins,
        .functions = &state.functions,
        .native_modules = &state.native_modules,
    }, &state.libraries, &state.initializers) catch |err| {
        if (state.types.items.count() > prev_types) state.noteTypesAppended();
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return state.fail(Edge.locatePosition(location, source), Compiled.imports.message(err));
    };

    if (state.types.items.count() > prev_types) state.noteTypesAppended();

    return exported.*;
}

pub const Finished = struct {
    const Rows = @This();
    const Surface = Source.Surface;
    pub const Destination = struct { value: Source.Output, present: ?*bool = null };

    const Row = struct {
        surface: Surface,
        function: ?u32,
        generator_module: ?u32,
        generator_exports: []const frontend.project.GeneratorImport,
        present: bool,
    };

    surfaces: []Surface = &.{},
    functions: []?u32 = &.{},
    generator_modules: []?u32 = &.{},
    generator_exports: [][]const frontend.project.GeneratorImport = &.{},
    present: []bool = &.{},
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Rows {
        var storage: std.MultiArrayList(Row) = .empty;

        try storage.setCapacity(allocator, count);

        storage.len = count;

        const slice = storage.slice();
        const present = slice.items(.present);
        const generator_modules = slice.items(.generator_module);
        const generator_exports = slice.items(.generator_exports);

        @memset(present, false);
        @memset(generator_modules, null);
        @memset(generator_exports, &.{});

        return .{
            .surfaces = slice.items(.surface),
            .functions = slice.items(.function),
            .generator_modules = generator_modules,
            .generator_exports = generator_exports,
            .present = present,
        };
    }

    pub fn get(self: Rows, index: usize) ?*const Surface {
        return if (self.present[index]) self.getAssumePresent(index) else null;
    }
    pub fn getAssumePresent(self: Rows, index: usize) *const Surface {
        std.debug.assert(self.present[index]);

        return &self.surfaces[index];
    }
    pub fn function(self: Rows, index: usize) ?ir.FunctionId {
        return if (self.functions[index]) |id| @fromBackingInt(id) else null;
    }

    pub fn generatorModule(self: Rows, index: usize) ?u32 {
        return self.generator_modules[index];
    }
    pub fn generatorExports(self: Rows, index: usize) []const frontend.project.GeneratorImport {
        return self.generator_exports[index];
    }

    pub fn destination(self: Rows, index: usize) Destination {
        return .{
            .value = .{ .surface = &self.surfaces[index], .function = &self.functions[index] },
            .present = &self.present[index],
        };
    }
};
