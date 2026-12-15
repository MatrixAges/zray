const std = @import("std");
const frontend = @import("frontend");
const dsl = @import("dsl");
const rx = @import("rx");
const zx = @import("zx");
const target = @import("call/target.zig");
pub const registry = @import("store/registry.zig");
pub const Options = struct { aliases: []const zx.ir.Export = &.{}, owner: []const u8, node: rx.ast.Node, types: zx.ir.TypeTable = .{}, nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types") = .{}, native_modules: zx.ir.NativeModuleTable = .{} };

pub const Binding = struct {
    name: []const u8,
    path: []const u8,
    type_id: zx.ir.TypeId,
};

pub const ReferenceScope = zx.facade.Operation(
    @import("generated_execution_rx_facade"),
    "RxStoreReferenceColumns",
    "rx_store_reference_columns",
).ValueOutput;

pub const GetterScope = struct {
    const scope_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxStoreScopeBindings", "rx_store_scope_bindings");
    const Input = scope_rule.ValueInput;
    const GettersField = @FieldType(Input, "getters");
    const KnownOptChild = @typeInfo(@FieldType(Input, "known")).optional.child;
    pub const Known = zx.facade.DerefOne(KnownOptChild);

    pub fn plan(allocator: std.mem.Allocator, getters: []const Binding, known: ?*const Known) rx.HostError!scope_rule.ValueOutput {
        const Columns = zx.facade.DerefOne(GettersField);
        const names = zx.memory.borrowTextColumn("name", getters);
        const types = zx.memory.borrowReadColumn(zx.ir.TypeId, "type_id", getters);

        const columns: Columns = .{
            .names = zx.columns.pointer(@FieldType(Columns, "names"), &names),
            .types = zx.columns.pointer(@FieldType(Columns, "types"), &types),
            .count = getters.len,
        };

        return scope_rule.executeCanonical(allocator, .{ .getters = columns, .known = if (known) |k| k.* else null }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
    }
};

pub const Object = struct { name: []const u8, identity: []const u8, initial: zx.ir.Program };

pub const Definition = struct {
    source_path: []const u8,
    name: []const u8,
    version: u32,
    types: zx.ir.TypeTable,
    objects: []Object,
    default_slice: bool = false,
    slices: []const @import("app_state.zig").Slice = &.{},
    selectors: []const @import("app_state.zig").SliceSelector = &.{},
    actions: []const @import("app_state.zig").SliceAction = &.{},
    contexts: []const @import("app_state.zig").Context = &.{},
    refs: []const @import("app_state.zig").StateRef = &.{},
    roots: []@import("app_state.zig").StateRoot = &.{},
    listeners: []const @import("app_state.zig").StateListener = &.{},
};

pub const Value = union(enum) { definition: Definition, diagnostic: target.Diagnostic };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn analyze(allocator: std.mem.Allocator, options: Options) rx.HostError!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try analyzeWithValues(arena.allocator(), allocator, options, null);

    return .{ .arena = arena, .value = value };
}

pub fn analyzeWithValues(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options, value_imports: ?frontend.expressions.BindingColumns) rx.HostError!Value {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    var groups: ?rx.store.Groups = null;
    var checked = try dsl.validate(rx.store.Store, temporary, options.node, &groups);

    defer checked.deinit();

    if (checked.value == .diagnostic) {
        const issue = checked.value.diagnostic;

        return failure(allocator, options.owner, issue.location, @tagName(issue.code), issue.message);
    }

    const path = rx.normalizeStorePath(allocator, options.owner) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return failure(allocator, options.owner, options.node.location, "module", "Store definition must have a project-relative .store.rx path");
    };

    const attributes = checked.value.data.attributes;

    return prepareDefinition(allocator, temporary, backing, &options, path, attributes.name, attributes.version, groups.?, value_imports);
}

pub fn failure(allocator: std.mem.Allocator, path: []const u8, location: rx.ast.Location, code: []const u8, message: []const u8) std.mem.Allocator.Error!Value {
    const failed = try target.failure(allocator, .{ .path = path, .location = location, .code = code, .message = message });

    return .{ .diagnostic = failed.diagnostic };
}

const Initializer = frontend.project.SourceStoreInitializer.Borrowed;
const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxStoreInitializerSelection", "rx_store_initializer_selection");
const SelectionError = rx.HostError || error{InvalidAnalysis};

pub fn collectLibraryInitializers(allocator: std.mem.Allocator, scratch: std.mem.Allocator, contract: *const @import("module.zig").Contract) SelectionError![]const Initializer {
    return selectInitializers(allocator, scratch, contract.store_definitions, &contract.program, &.{}, contract.exports);
}

pub fn collectInitializers(allocator: std.mem.Allocator, definitions: []const Definition, program: *const zx.ir.Program, exported: []const frontend.project.FunctionImport) SelectionError![]const Initializer {
    if (definitions.len == 0) return &.{};
    if (program.stores.count() == 0 and exported.len == 0) return &.{};

    var scratch = std.heap.ArenaAllocator.init(allocator);
    var buffer: [std.heap.page_size_min / 16]u8 = undefined;
    var local = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temp = local.allocator();

    return selectInitializers(allocator, temp, definitions, program, exported, &.{});
}

fn selectInitializers(allocator: std.mem.Allocator, scratch: std.mem.Allocator, definitions: []const Definition, program: *const zx.ir.Program, exports: []const frontend.project.FunctionImport, facades: []const frontend.project.compiled.Export) SelectionError![]Initializer {
    const Input = rule.ValueInput;
    const MembersField = @FieldType(Input, "members");
    const Members = zx.facade.DerefOne(MembersField);
    const BindingsField = @FieldType(Members, "bindings");
    const Bindings = zx.facade.DerefOne(BindingsField);
    const bindings = frontend.project.FunctionImport.Readable.borrowRows(exports);
    const bindings_val = bindings.view(Bindings);
    const memory = zx.memory;
    const identities = memory.borrowListPath([]const u8, &.{"objects"}, &.{"identity"}, definitions);
    const entries = memory.borrowOptionalU32Column("function", facades);
    const members = memory.borrowListPath(?u32, &.{"members"}, &.{"id"}, facades);

    const members_val: Members = .{
        .bindings = bindings_val,
        .stores = zx.columns.slice(@FieldType(Members, "stores"), program.functions.stores),
        .entries = zx.columns.pointer(@FieldType(Members, "entries"), &entries),
        .named = zx.columns.pointer(@FieldType(Members, "named"), &members),
    };

    const input: Input = .{
        .entry = program.stores.paths,
        .members = members_val,
        .identities = zx.columns.pointer(@FieldType(Input, "identities"), &identities),
        .count = definitions.len,
    };

    const result = rule.executeCanonical(scratch, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (!result.valid) return error.InvalidAnalysis;

    const ref_count = countRefInitializers(program, definitions);
    const initializers = try allocator.alloc(Initializer, result.items.len + ref_count);

    for (result.items, initializers[0..result.items.len]) |item, *slot| {
        const definition = &definitions[@intCast(item.definition)];
        const object = &definition.objects[@intCast(item.object)];

        const owned_id = if (std.mem.eql(u8, item.identity, object.identity))
            object.identity

        else
            try allocator.dupe(u8, item.identity);

        slot.* = .{ .identity = owned_id, .schema_version = definition.version, .program = &object.initial };
    }

    appendRefInitializers(program, definitions, initializers[result.items.len..]);

    return initializers;
}

fn findStateRef(definitions: []const Definition, path: []const u8) ?struct { *const @import("app_state.zig").StateRef, u32 } {
    for (definitions) |*def| for (def.refs) |*rf| if (std.mem.eql(u8, rf.identity, path)) return .{ rf, def.version };

    return null;
}

fn isAnyRefPath(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "$ref.") or std.mem.startsWith(u8, path, "$lref.");
}

fn countRefInitializers(program: *const zx.ir.Program, definitions: []const Definition) usize {
    var count: usize = 0;

    for (program.stores.paths, 0..) |path, i| {
        if (!isAnyRefPath(path)) continue;

        if (for (program.stores.paths[0..i]) |p| {
            if (std.mem.eql(u8, p, path)) break true;
        } else false) continue;

        if (findStateRef(definitions, path) != null) count += 1;
    }

    return count;
}

fn appendRefInitializers(program: *const zx.ir.Program, definitions: []const Definition, dst: []Initializer) void {
    var pos: usize = 0;

    for (program.stores.paths, 0..) |path, i| {
        if (!isAnyRefPath(path)) continue;

        if (for (program.stores.paths[0..i]) |p| {
            if (std.mem.eql(u8, p, path)) break true;
        } else false) continue;

        const hit = findStateRef(definitions, path) orelse continue;
        const rf, const ver = hit;
        const kind: u8 = if (rf.is_atomic) 3 else if (rf.owned) 1 else 2;
        dst[pos] = .{ .identity = rf.identity, .schema_version = ver, .program = &rf.init_program.?, .ref_kind = kind, .ref_sync = rf.sync, .ref_name = rf.name, .dispose_program = if (rf.dispose_program) |*dp| dp else null };
        pos += 1;
    }
}

fn prepareDefinition(allocator: std.mem.Allocator, temporary: std.mem.Allocator, backing: std.mem.Allocator, options: *const Options, path: []const u8, name: []const u8, version: u32, groups: rx.store.Groups, value_imports: ?frontend.expressions.BindingColumns) rx.HostError!Value {
    const InitializerModule = @import("store/initializer.zig");
    const fragments = options.node.children[groups.first..];
    const offsets = groups.offsets orelse &[_]u64{ 0, fragments[0].children.len };
    const definition_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPrepareStoreDefinition", "rx_prepare_store_definition");
    const Input = definition_rule.ValueInput;
    const SharedField = @FieldType(Input, "shared");
    const Shared = zx.facade.DerefOne(SharedField);
    const AliasesField = @FieldType(Input, "aliases");
    const TableField = @FieldType(Input, "table");
    const Table = zx.facade.DerefOne(TableField);
    const NodeLayoutField = @FieldType(Table, "layout");
    const NodeLayout = zx.facade.DerefOne(NodeLayoutField);
    const table = zx.ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Shared, "table")), options.types);
    const origins = @TypeOf(options.nominal_types).borrow(zx.facade.DerefOne(@FieldType(Shared, "origins")), options.nominal_types);
    const aliases = zx.memory.borrowNamedRows("type_id", options.aliases);
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const layout_val = comptime rx.astLayout(NodeLayout);
    const object_table: Table = .{ .fragments = std.mem.sliceAsBytes(fragments), .starts = groups.starts, .offsets = offsets, .next = groups.next, .layout = layout_val };

    const shared_val: Shared = .{
        .table = table,
        .modules = zx.columns.pointer(@FieldType(Shared, "modules"), &options.native_modules),
        .origins = origins,
        .names = options.nominal_types.names,
        .scalar_count = std.enums.values(zx.ir.Scalar).len,
        .maximum_count = std.math.maxInt(u32),
    };

    const Aliases = zx.facade.DerefOne(AliasesField);
    const aliases_val: Aliases = .{ .aliases = zx.columns.pointer(@FieldType(Aliases, "aliases"), &aliases), .length = aliases.count, .type_count = options.types.count() };

    const plan = definition_rule.executeCanonical(arena.allocator(), .{
        .shared = shared_val,
        .aliases = aliases_val,
        .table = object_table,
        .owner = path,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (plan.issue) |message| {
        const issue = try InitializerModule.FieldTypes.locateDiagnostic(temporary, plan.layout, 0, 0, .contract, message);

        return failure(allocator, path, issue.location, @tagName(issue.issue.code), issue.issue.message);
    }

    const resolved = try InitializerModule.FieldTypes.resolve(allocator, temporary, path, plan.layout, options.types, options.aliases);

    if (resolved == .diagnostic) return failure(allocator, path, resolved.diagnostic.location, @tagName(resolved.diagnostic.issue.code), resolved.diagnostic.issue.message);

    var types = resolved.resolved.types;
    const values = value_imports orelse try @import("project/prepare.zig").TypeImports.values(temporary, types.view(), options.aliases);
    const natives = try frontend.native_context.copy(allocator, options.native_modules);
    const objects = try allocator.alloc(Object, plan.objects.len);

    for (plan.objects) |object| {
        const initialized = try InitializerModule.compile(allocator, backing, .{
            .owner = path,
            .location = fragments[object.first].location,
            .field_types = resolved.resolved.fields,
            .types = &types,
            .native_modules = natives,
            .aliases = values,
        }, object.fields);

        if (initialized == .diagnostic) return failure(allocator, path, initialized.diagnostic.location, @tagName(initialized.diagnostic.issue.code), initialized.diagnostic.issue.message);

        objects[@intCast(object.row)] = .{ .name = try allocator.dupe(u8, object.name), .identity = try allocator.dupe(u8, object.identity), .initial = initialized.program };
    }

    const complete = types.view();

    for (objects) |*object| object.initial.types = complete;

    return .{ .definition = .{ .source_path = path, .name = try allocator.dupe(u8, name), .version = version, .types = complete, .objects = objects } };
}
