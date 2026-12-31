const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const source = @import("../../program.zig");
const merge_types = @import("../../../../analysis/semantic/merging/commit.zig");
const Origins = @import("../../../nominal_origins.zig");
const Nodes = @import("../../../artifact/nodes.zig");
const Registry = @import("../../../compiled.zig").InitializerRegistry;
const function_rows = @import("../../../artifact.zig").FunctionPublication;
const native_publication = @import("../../../native.zig").Publication;
const validation = @import("../../../../ir/validate.zig");
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceLinkPublication", "source_link_publication");
const preparation = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceLinkPreparation", "source_link_preparation");
const Input = generated.ValueInput;
const Check = preparation.ValueInput;
const Write = @typeInfo(@FieldType(Input, "write")).optional.child;
const Batch = @typeInfo(@FieldType(Write, "batch")).optional.child;
const Single = @typeInfo(@FieldType(Write, "root")).optional.child;
const View = @FieldType(Batch, "source");
const Root = @FieldType(Single, "source");

const RootStorage = struct {
    const Attributes = @FieldType(Root, "attributes");

    external: @typeInfo(@FieldType(Root, "external")).optional.child,
    attributes: Attributes,
    native_flags: @typeInfo(@FieldType(Attributes, "native")).optional.child,
};

pub const InitializerRegistration = @typeInfo(@FieldType(Write, "initializer")).optional.child;
const Mappings = @FieldType(Batch, "mappings");
const Mapping = @FieldType(Mappings, "types");
const Types = @FieldType(Check, "types");
const Native = @typeInfo(@FieldType(Check, "natives")).optional.child;

pub fn merge(comptime form: source.Form, program: *const ir.Program, origins: Origins.Table, destination: *const source.Destination, extension: if (form == .AnalyzedBody) *const source.Extension else void) source.Error!Nodes {
    const complete = form == .Program;
    const rows = if (complete) &program.functions else extension.tail;
    const native_count = program.native_modules.count();
    const first = destination.functions.count();
    const count = if (complete) program.functions.count() else extension.total;
    const base = if (complete) 0 else extension.base;
    const type_allocator = if (complete) destination.types.allocator else destination.temporary;
    var mapped_types = Nodes.typeMapping(Mapping, .{ .mapped = &.{} });
    const ids: Mapping = .{ .kind = .Range, .dense = &.{}, .sparse = &.{}, .planned = &.{}, .first = first, .count = count, .prefix = base };
    var mapped_natives: Mapping = .{ .kind = if (complete) .Sparse else .Range, .dense = &.{}, .sparse = &.{}, .planned = &.{}, .first = 0, .count = native_count, .prefix = 0 };
    const types: *[]u32 = @ptrCast(&mapped_types.dense);
    const natives: *[]?ir.NativeModuleId = @ptrCast(&mapped_natives.sparse);

    errdefer {
        type_allocator.free(types.*);
        destination.temporary.free(natives.*);
    }

    var arena = std.heap.ArenaAllocator.init(destination.temporary);

    defer arena.deinit();

    const temporary = arena.allocator();

    if (complete and try validation.validate(temporary, program.*) != null) return error.InvalidIr;

    const suffix = if (complete) null else extension.type_suffix;
    const source_first = if (suffix != null) extension.types else 0;
    const source_types = suffix orelse program.types;

    const registration: merge_types.Request = .{
        .allocator = destination.types.allocator,
        .mapping_allocator = type_allocator,
        .temporary = temporary,
        .source = source_types,
        .source_first = source_first,
        .origins = origins,
        .items = &destination.types.items,
        .base_index = &destination.types.base_index,
        .nominal = &destination.types.origins.items,
        .first = if (complete) 0 else extension.types,
        .checked = complete or validation.internal,
        .complete = complete,
    };

    var view: merge_types.Registration = undefined;

    try view.init(&registration);

    if (complete) view.mapping.input.validation = null;

    const has_natives = complete and native_count != 0;
    const NativeSource = @FieldType(Native, "source");
    const NativeBase = @FieldType(Native, "base");
    const native_source: NativeSource = if (has_natives) zx.columns.columns(NativeSource, program.native_modules) else undefined;
    const native_base: NativeBase = if (has_natives) zx.columns.columns(NativeBase, destination.native_modules.view()) else undefined;

    const bindings: Native = .{
        .source = native_source,
        .base = native_base,
    };

    const registration_view = view.bind(Types);
    const range: @FieldType(Check, "range") = .{ .first = first, .count = count, .prefix = base, .types = source_first + source_types.count(), .native_modules = native_count };

    const check: Check = .{
        .types = registration_view,
        .range = range,
        .natives = if (has_natives) bindings else null,
    };

    const prepared = preparation.executeCanonical(temporary, check) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => return error.InvalidModule,
    };

    try requireReady(prepared.status);

    if (prepared.native_rows) |native_rows| {
        try native_publication.publishRows(destination.allocator, destination.native_modules, native_rows);
    }

    const registered = prepared.registration.?;

    types.* = try type_allocator.dupe(u32, registered.mapping);

    if (has_natives) {
        const mapping: []const ?ir.NativeModuleId = @ptrCast(prepared.native_ids);

        natives.* = try destination.temporary.dupe(?ir.NativeModuleId, mapping);
    }

    var type_rows = try view.output.stage(registered.publication.?);

    errdefer type_rows.release();

    const mappings_view: Mappings = .{
        .types = mapped_types,
        .functions = ids,
        .natives = mapped_natives,
    };

    const result = execute(rows.*, destination.functions, &destination.allocator, &mappings_view, null, temporary) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => return error.InvalidModule,
    };

    try requireReady(result.status);

    type_rows.publish();

    if (registered.index_update) |update| try destination.types.base_index.apply(destination.types.index_allocator orelse destination.types.allocator, update.refreshed, update.rows);

    return .{
        .allocator = destination.allocator,
        .types = .{ .mapped = @ptrCast(types.*) },
        .functions = .{ .range = .{ .first = @intCast(first), .count = @intCast(count), .prefix = @intCast(base) } },
        .native_modules = if (complete) .{ .indexed = natives.* } else .{ .range = .{ .first = 0, .count = @intCast(native_count) } },
    };
}

pub fn append(nodes: *const Nodes, storage: *ir.FunctionStorage, value: anytype, initializer: ?*const InitializerRegistration, registry: ?*Registry, temporary: std.mem.Allocator) @import("../../../artifact.zig").Error!void {
    const types = Nodes.typeMapping(Mapping, nodes.types);
    const ids = Nodes.idMapping(Mapping, nodes.functions);
    const natives = Nodes.idMapping(Mapping, nodes.native_modules);

    const mappings_view: Mappings = .{
        .types = types,
        .functions = ids,
        .natives = natives,
    };

    const result = execute(value, storage, &nodes.allocator, &mappings_view, initializer, temporary) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidModule,
    };

    if (result.initializer) |entry| {
        const row: @import("../../../compiled.zig").StoreInitializer = .{
            .identity = entry.identity,
            .schema_version = entry.schema_version,
            .function = @fromBackingInt(entry.function),
        };

        const count = storage.count();

        registry.?.merge(nodes.allocator, &.{row}, .{ .count = count, .prefix = count }, &.{ .local = storage }, true) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidModule,
        };
    }

    return switch (result.status) {
        .Ready => {},
        .Exhausted => error.OutOfMemory,
        else => error.InvalidModule,
    };
}

fn requireReady(status: anytype) source.Error!void {
    switch (status) {
        .Ready => {},
        .InvalidIr => return error.InvalidIr,
        .MissingOrigin => return error.MissingNominalOrigin,
        .ConflictingType => return error.ConflictingNominalType,
        .ConflictingInterface => return error.ConflictingInterface,
        .Exhausted => return error.OutOfMemory,
        .Invalid => return error.InvalidModule,
    }
}

fn execute(value: anytype, storage: *ir.FunctionStorage, owner: *const std.mem.Allocator, mappings: *const Mappings, initializer: ?*const InitializerRegistration, allocator: std.mem.Allocator) !generated.ValueOutput {
    const batch = @TypeOf(value) == ir.FunctionTable;
    const InputRow = if (batch) Batch else Single;
    var input = TailStorage(InputRow).input();
    var root: if (batch) void else RootStorage = undefined;
    const ViewExternal = @FieldType(View, "external");
    var batch_view: if (batch) View else void = undefined;
    var batch_external: if (batch) ViewExternal else void = undefined;
    var root_view: if (batch) void else Root = undefined;

    if (batch) {
        ir.FunctionTable.bind(View, &batch_view, &batch_external, &value);
    } else {
        root_view = borrowRoot(value, &root, if (initializer) |entry| entry.identity else null);
    }

    const count = if (batch) value.count() else 1;
    const first = storage.count();

    if (count != 0) try storage.reserve(owner.*, count);

    input.first = first;
    input.source = if (batch) batch_view else root_view;
    input.mappings = mappings.*;

    const write: Write = .{
        .batch = if (batch) input else null,
        .root = if (batch) null else input,
        .initializer = if (initializer) |entry| entry.* else null,
    };

    var exec_scratch = std.heap.ArenaAllocator.init(allocator);

    defer exec_scratch.deinit();

    const result = try generated.executeCanonical(exec_scratch.allocator(), .{ .write = if (count != 0) write else null });

    for (result.rows, 0..) |row, index| try storage.publishColumnsCopied(owner.*, row, index);
    if (result.rows.len != 0) function_rows.publishLengths(storage, first + result.rows.len);

    var out = result;

    if (out.initializer) |*init| init.identity = try owner.dupe(u8, init.identity);

    out.rows = &.{};

    return out;
}

fn TailStorage(comptime TailInput: type) type {
    const Empty = @FieldType(TailInput, "empty");

    return struct {
        const empty: Empty = .{
            .control = zx.columns.pointer(@FieldType(Empty, "control"), (ir.ControlBody{}).control),
            .stores = zx.columns.pointer(@FieldType(Empty, "stores"), &ir.FunctionStorage.empty_stores),
        };

        pub fn input() TailInput {
            return .{
                .source = undefined,
                .first = undefined,
                .mappings = undefined,
                .empty = empty,
                .max_offset = std.math.maxInt(usize),
            };
        }
    };
}

fn borrowRoot(body: anytype, storage: *RootStorage, identity: ?[]const u8) Root {
    const view = ir.FunctionView.borrow(body);
    const native = view.signature.external;

    if (native) |value| {
        storage.external = @import("../../../artifact.zig").FunctionPublication.Descriptors.borrowExternal(@TypeOf(storage.external), value);
        storage.native_flags = zx.columns.view(@TypeOf(storage.native_flags), value);
    }

    storage.attributes = .{
        .ownership = @fromBackingInt(@intCast(@backingInt(view.signature.output_ownership))),
        .store_mode = @fromBackingInt(@intCast(@backingInt(view.store_mode))),
        .root = if (view.body.root) |id| @backingInt(id) else null,
        .mut_mask = view.signature.mut_mask,
        .initializer = identity != null,
        .native = if (native != null) storage.native_flags else null,
    };

    return .{
        .file = identity orelse view.signature.file_name,
        .input_type = @backingInt(view.signature.input_type),
        .output_type = @backingInt(view.signature.output_type),
        .attributes = storage.attributes,
        .native_module = if (native) |value| @backingInt(value.module) else null,
        .external = if (native != null) storage.external else null,
        .stores = zx.columns.pointer(@FieldType(Root, "stores"), view.stores),
        .symbols = zx.columns.pointer(@FieldType(Root, "symbols"), view.symbols),
        .expressions = zx.columns.pointer(@FieldType(Root, "expressions"), view.expressions),
        .contracts = zx.columns.borrow(@FieldType(Root, "contracts"), view.contracts),
        .control = zx.columns.pointer(@FieldType(Root, "control"), view.body.control),
    };
}
