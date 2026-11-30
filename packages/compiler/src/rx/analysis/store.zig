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
    pub fn readSlot(self: Binding) zx.ir.StoreSlot {
        return .{ .path = self.path, .type_id = self.type_id, .writable = false };
    }
};

pub const Object = struct { name: []const u8, identity: []const u8, initial: zx.ir.Program };
pub const Definition = struct { source_path: []const u8, name: []const u8, version: u32, types: zx.ir.TypeTable, objects: []Object };
pub const Value = union(enum) { definition: Definition, diagnostic: target.Diagnostic };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn analyze(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try analyzeIn(arena.allocator(), allocator, options);

    return .{ .arena = arena, .value = value };
}

pub fn analyzeIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Value {
    return analyzeWithValues(allocator, backing, options, null);
}

pub fn analyzeWithValues(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options, value_imports: ?frontend.expressions.BindingColumns) std.mem.Allocator.Error!Value {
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

    var frame: Preparation = .{
        .allocator = allocator,
        .temporary = temporary,
        .backing = backing,
        .options = &options,
        .path = path,
        .name = attributes.name,
        .version = attributes.version,
        .groups = groups,
        .value_imports = value_imports,
    };

    return frame.run();
}

pub fn failure(allocator: std.mem.Allocator, path: []const u8, location: rx.ast.Location, code: []const u8, message: []const u8) std.mem.Allocator.Error!Value {
    const failed = try target.failure(allocator, .{ .path = path, .location = location, .code = code, .message = message });

    return .{ .diagnostic = failed.diagnostic };
}

const Initializer = frontend.project.SourceStoreInitializer.Borrowed;
const generated = @import("rx_options").generated_graph;
const rule = if (generated) @import("generated_rx_store_initializer_selection") else void;
const SelectionError = std.mem.Allocator.Error || error{InvalidAnalysis};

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

    if (comptime generated) return selectInitializers(allocator, temp, definitions, program, exported, &.{});

    return @import("store/initializer/seed.zig").collectInitializers(allocator, temp, definitions, program, exported);
}

fn selectInitializers(allocator: std.mem.Allocator, scratch: std.mem.Allocator, definitions: []const Definition, program: *const zx.ir.Program, exports: []const frontend.project.FunctionImport, facades: []const frontend.project.compiled.Export) SelectionError![]Initializer {
    const Input = std.meta.Child(rule.Input);
    const Members = std.meta.Child(@FieldType(Input, "members"));
    const Bindings = std.meta.Child(@FieldType(Members, "bindings"));
    const bindings = frontend.project.FunctionImport.Readable.borrowRows(exports);
    const memory = zx.memory;
    const identities = memory.borrowListPath([]const u8, &.{"objects"}, &.{"identity"}, definitions);
    const entries = memory.borrowOptionalU32Column("function", facades);
    const members = memory.borrowListPath(?u32, &.{"members"}, &.{"id"}, facades);

    const input: Input = .{
        .entry = program.stores.paths,
        .members = &.{
            .bindings = &bindings.view(Bindings),
            .stores = zx.columns.slice(@FieldType(Members, "stores"), program.functions.stores),
            .entries = @ptrCast(&entries),
            .named = @ptrCast(&members),
        },
        .identities = @ptrCast(&identities),
        .count = definitions.len,
    };

    const result = rule.executeIn(scratch, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (!result.valid) return error.InvalidAnalysis;

    const initializers = try allocator.alloc(Initializer, result.items.len);

    for (result.items, initializers) |item, *slot| {
        const definition = &definitions[@intCast(item.definition)];

        slot.* = borrowInitializer(definition, &definition.objects[@intCast(item.object)]);
    }

    return initializers;
}

pub fn borrowInitializer(definition: *const Definition, object: *const Object) Initializer {
    return .{ .identity = object.identity, .schema_version = definition.version, .program = &object.initial };
}

const Preparation = struct {
    const Error = std.mem.Allocator.Error || error{InvalidSource};
    const InitializerModule = @import("store/initializer.zig");
    const Layout = InitializerModule.Layout;
    allocator: std.mem.Allocator,
    temporary: std.mem.Allocator,
    backing: std.mem.Allocator,
    options: *const Options,
    path: []const u8,
    name: []const u8,
    version: u32,
    groups: ?rx.store.Groups,
    value_imports: ?frontend.expressions.BindingColumns,
    layout: Layout = undefined,
    types: zx.ir.TypeStorage = undefined,
    field_types: []const zx.ir.TypeId = undefined,
    values: frontend.expressions.BindingColumns = undefined,
    natives: zx.ir.NativeModuleTable = undefined,
    objects: []Object = undefined,
    complete: zx.ir.TypeTable = undefined,
    result: Value = undefined,
    fn diagnostic(self: *Preparation, issue: @import("expression.zig").Diagnostic) Error {
        self.result = try failure(self.allocator, self.path, issue.location, @tagName(issue.issue.code), issue.issue.message);

        return error.InvalidSource;
    }
    fn run(frame: *Preparation) std.mem.Allocator.Error!Value {
        if (comptime generated) {
            const definition_rule = @import("generated_rx_prepare_store_definition");
            const Input = std.meta.Child(definition_rule.Input);
            const Shared = std.meta.Child(@FieldType(Input, "shared"));
            const Table = std.meta.Child(@FieldType(Input, "table"));
            const NodeLayout = std.meta.Child(@FieldType(Table, "layout"));
            const options = frame.options;
            const table = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Shared, "table")), options.types);
            const origins = @TypeOf(options.nominal_types).borrow(std.meta.Child(@FieldType(Shared, "origins")), options.nominal_types);
            const aliases = zx.memory.borrowNamedRows("type_id", options.aliases);
            var arena = std.heap.ArenaAllocator.init(frame.backing);

            defer arena.deinit();

            const State = std.meta.Child(@FieldType(definition_rule.zx_pending, "store_0"));

            var snapshot: std.meta.Child(State) = .{
                .step = .CollectLayout,
                .message = null,
                .row = null,
                .count = null,
                .name = null,
                .identity = null,
            };

            var store: State = &snapshot;

            const Host = struct {
                frame: *Preparation,
                store_0: *State,
                snapshot: *std.meta.Child(State),
                table: *Table,
                pub fn commit(self: *@This(), pending: anytype) Error!void {
                    const effect = pending.store_0 orelse return;
                    const work = self.frame;

                    switch (effect.step) {
                        .CollectLayout => {
                            try collectLayout(work);

                            self.table.fragments = std.mem.sliceAsBytes(work.layout.fragments);
                            self.table.starts = work.layout.starts;
                        },
                        .RejectContext => return rejectContext(work, effect.message.?),
                        .ResolveTypes => try resolveTypes(work),
                        .ReserveObjects => {
                            self.snapshot.* = effect.*;
                            self.snapshot.count = try reserveObjects(work);
                            self.store_0.* = self.snapshot;
                        },
                        .CompileObject => try compileObject(work, effect.row.?, effect.name.?, effect.identity.?),
                        .FreezeTypes => work.complete = work.types.view(),
                        .FreezeObject => work.objects[@intCast(effect.row.?)].initial.types = work.complete,
                        .Publish => try publish(work),
                    }
                }
            };

            var object_table: Table = .{
                .fragments = &.{},
                .starts = &.{},
                .layout = &comptime rx.astLayout(NodeLayout),
            };

            var host: Host = .{ .frame = frame, .store_0 = &store, .snapshot = &snapshot, .table = &object_table };

            definition_rule.executeIn(arena.allocator(), &.{
                .shared = &.{
                    .table = &table,
                    .modules = zx.columns.pointer(@FieldType(Shared, "modules"), &options.native_modules),
                    .origins = &origins,
                    .names = options.nominal_types.names,
                    .scalar_count = std.enums.values(zx.ir.Scalar).len,
                    .maximum_count = std.math.maxInt(u32),
                },
                .aliases = &.{ .aliases = @ptrCast(&aliases), .length = aliases.count, .type_count = options.types.count() },
                .table = &object_table,
                .owner = frame.path,
            }, &host) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidSource => return frame.result,
                else => unreachable,
            };
        } else seed(frame) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSource => return frame.result,
        };

        return frame.result;
    }
    fn collectLayout(frame: *Preparation) std.mem.Allocator.Error!void {
        frame.layout = try Layout.build(frame.temporary, frame.options.node, frame.groups);
    }
    fn rejectContext(frame: *Preparation, message: []const u8) Error!void {
        return frame.diagnostic(try InitializerModule.FieldTypes.contextDiagnostic(frame.temporary, frame.layout, message));
    }
    fn resolveTypes(frame: *Preparation) Error!void {
        const result = try InitializerModule.FieldTypes.resolve(frame.allocator, frame.temporary, frame.path, frame.layout, frame.options.types, frame.options.aliases);

        if (result == .diagnostic) return frame.diagnostic(result.diagnostic);

        frame.types = result.resolved.types;
        frame.field_types = result.resolved.fields;
    }
    fn reserveObjects(frame: *Preparation) std.mem.Allocator.Error!u64 {
        frame.values = frame.value_imports orelse try @import("project/prepare.zig").TypeImports.values(frame.temporary, frame.types.view(), frame.options.aliases);
        frame.natives = try frontend.native_context.copy(frame.allocator, frame.options.native_modules);
        frame.objects = try frame.allocator.alloc(Object, frame.layout.starts.len);

        return frame.objects.len;
    }
    fn compileObject(frame: *Preparation, row: u64, name: []const u8, identity: []const u8) Error!void {
        const first = frame.layout.starts[@intCast(row)];

        const initialized = try InitializerModule.compile(frame.allocator, frame.backing, .{
            .owner = frame.path,
            .layout = frame.layout,
            .first = first,
            .field_types = frame.field_types,
            .types = &frame.types,
            .native_modules = frame.natives,
            .aliases = frame.values,
        });

        if (initialized == .diagnostic) return frame.diagnostic(initialized.diagnostic);

        frame.objects[@intCast(row)] = .{
            .name = try frame.allocator.dupe(u8, name),
            .identity = try frame.allocator.dupe(u8, identity),
            .initial = initialized.program,
        };
    }

    fn publish(frame: *Preparation) std.mem.Allocator.Error!void {
        frame.result = .{ .definition = .{
            .source_path = frame.path,
            .name = try frame.allocator.dupe(u8, frame.name),
            .version = frame.version,
            .types = frame.complete,
            .objects = frame.objects,
        } };
    }
    fn seed(frame: *Preparation) Error!void {
        const options = frame.options;
        const types = options.types;

        try collectLayout(frame);

        if (types.count() != 0 and !frontend.validateTypes(types)) return rejectContext(frame, "invalid shared Store type table");
        if (!frontend.native_context.valid(types, options.native_modules)) return rejectContext(frame, "invalid shared native module table");
        if (!try frontend.validateNominalTypes(types, options.nominal_types)) return rejectContext(frame, "invalid shared nominal type table");

        for (options.aliases) |alias| {
            if (@backingInt(alias.type_id) >= types.count()) return rejectContext(frame, "Store type alias is missing from the shared type table");
        }

        try resolveTypes(frame);

        const count = try reserveObjects(frame);

        for (0..count) |row| {
            const first = frame.layout.starts[row];
            const name = target.attribute(frame.layout.fragments[first], "name").value;
            const identity = try std.fmt.allocPrint(frame.temporary, "$store.{s}:{s}", .{ frame.path, name });

            try compileObject(frame, row, name, identity);
        }

        frame.complete = frame.types.view();

        for (frame.objects) |*object| object.initial.types = frame.complete;
        try publish(frame);
    }
};
