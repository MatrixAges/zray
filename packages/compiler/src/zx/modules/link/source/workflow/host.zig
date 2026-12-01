const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const source = @import("../../program.zig");
const merge_types = @import("../../../../analysis/semantic/merging/commit.zig");
const Origins = @import("../../../nominal_origins.zig");
const Nodes = @import("../../../artifact/nodes.zig");
const Registry = @import("../../../compiled/initializer_registry.zig");
const function_rows = @import("../../../artifact.zig").FunctionPublication;
const native_publication = @import("../../../native.zig").Publication;
const validation = @import("../../../../ir/validate.zig");
const generated = @import("generated_source_link_publication");
const preparation = @import("generated_source_link_preparation");
const StoreState = std.meta.Child(@FieldType(preparation.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    natives: *ir.NativeModuleStorage,
    allocator: std.mem.Allocator,
    pub fn commit(self: *StoreHost, pending: anytype) std.mem.Allocator.Error!void {
        if (pending.store_0) |next| self.store_0.* = next;
        if (pending.store_1) |row| try native_publication.publish(self.allocator, self.natives, row);
    }
};

const PublicationStoreHost = struct {
    visible: ?u64 = null,
    storage: *ir.FunctionStorage,
    allocator: std.mem.Allocator,
    pub fn commit(self: *PublicationStoreHost, pending: anytype) std.mem.Allocator.Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |name| {
            if (@field(pending, name)) |row| {
                if (comptime function_rows.pendingType(@TypeOf(row))) {
                    try function_rows.commit(self.storage, self.allocator, row);
                } else {
                    self.storage.publishColumns(row.function_row.?, @intCast(row.row));

                    self.visible = row.visible;
                }
            }
        }
    }
};

const Input = std.meta.Child(generated.Input);
const Reservation = std.meta.Child(@typeInfo(@FieldType(Input, "reserve")).optional.child);
const Check = std.meta.Child(preparation.Input);
const Write = std.meta.Child(@typeInfo(@FieldType(Input, "write")).optional.child);
const Batch = std.meta.Child(@typeInfo(@FieldType(Write, "batch")).optional.child);
const Single = std.meta.Child(@typeInfo(@FieldType(Write, "root")).optional.child);
const View = std.meta.Child(@FieldType(Batch, "source"));
const Root = std.meta.Child(@FieldType(Single, "source"));

const RootStorage = struct {
    const Attributes = std.meta.Child(@FieldType(Root, "attributes"));

    external: std.meta.Child(@typeInfo(@FieldType(Root, "external")).optional.child),
    attributes: Attributes,
    native_flags: std.meta.Child(@typeInfo(@FieldType(Attributes, "native")).optional.child),
};

pub const InitializerRegistration = std.meta.Child(@typeInfo(@FieldType(Write, "initializer")).optional.child);
const Mappings = std.meta.Child(@FieldType(Batch, "mappings"));
const Mapping = std.meta.Child(@FieldType(Mappings, "types"));
const Program = std.meta.Child(@typeInfo(@FieldType(Check, "validation")).optional.child);
const ValidationView = @import("../../../../ir/canonical/validation/input.zig").Storage(Program);
const Types = std.meta.Child(@FieldType(Check, "types"));
const Native = std.meta.Child(@typeInfo(@FieldType(Check, "natives")).optional.child);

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
    var arena_alive = true;

    defer if (arena_alive) arena.deinit();

    const temporary = arena.allocator();
    var checked: ValidationView = undefined;

    if (complete) checked.init(program, .{});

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
        .nominal = &destination.types.origins.items,
        .first = if (complete) 0 else extension.types,
        .checked = complete or validation.internal,
        .complete = complete,
    };

    var view: merge_types.Registration = undefined;

    view.init(&registration);

    if (complete) view.mapping.input.validation = null;

    const has_natives = complete and native_count != 0;
    const NativeSource = std.meta.Child(@FieldType(Native, "source"));
    const NativeBase = std.meta.Child(@FieldType(Native, "base"));
    const native_source: NativeSource = if (has_natives) zx.columns.columns(NativeSource, program.native_modules) else undefined;
    const native_base: NativeBase = if (has_natives) zx.columns.columns(NativeBase, destination.native_modules.view()) else undefined;
    const bindings: Native = .{ .source = &native_source, .base = &native_base };
    var state_value: std.meta.Child(StoreState) = .{ .started = false };
    var state_ptr: StoreState = &state_value;
    var host: StoreHost = .{ .store_0 = &state_ptr, .natives = destination.native_modules, .allocator = destination.allocator };
    const registration_view = view.bind(Types);
    const range: std.meta.Child(@FieldType(Check, "range")) = .{ .first = first, .count = count, .prefix = base, .types = source_first + source_types.count(), .native_modules = native_count };

    const check: Check = .{
        .validation = if (complete) &checked.input else null,
        .types = &registration_view,
        .range = &range,
        .natives = if (has_natives) &bindings else null,
    };

    const prepared = preparation.executeIn(temporary, &check, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return if (complete and !state_ptr.started) error.InvalidIr else error.InvalidModule,
    };

    try requireReady(prepared.status);

    const registered = prepared.registration.?;

    types.* = try type_allocator.dupe(u32, registered.mapping);

    if (has_natives) {
        const mapping: []const ?ir.NativeModuleId = @ptrCast(prepared.native_ids);

        natives.* = try destination.temporary.dupe(?ir.NativeModuleId, mapping);
    }

    var type_rows = try view.output.stage(registered.publication.?);

    errdefer type_rows.release();
    arena.deinit();

    arena_alive = false;

    const result = execute(rows.*, destination.functions, &destination.allocator, &.{ .types = &mapped_types, .functions = &ids, .natives = &mapped_natives }, null, destination.allocator) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    try requireReady(result.status);

    type_rows.publish();

    return .{
        .allocator = destination.allocator,
        .types = .{ .mapped = @ptrCast(types.*) },
        .functions = .{ .range = .{ .first = @intCast(first), .count = @intCast(count), .prefix = @intCast(base) } },
        .native_modules = if (complete) .{ .indexed = natives.* } else .{ .range = .{ .first = 0, .count = @intCast(native_count) } },
    };
}

pub fn append(nodes: *const Nodes, storage: *ir.FunctionStorage, value: anytype, initializer: ?*const InitializerRegistration, registry: ?*Registry) @import("../../../artifact.zig").Error!void {
    const types = Nodes.typeMapping(Mapping, nodes.types);
    const ids = Nodes.idMapping(Mapping, nodes.functions);
    const natives = Nodes.idMapping(Mapping, nodes.native_modules);

    const result = execute(value, storage, &nodes.allocator, &.{
        .types = &types,
        .functions = &ids,
        .natives = &natives,
    }, initializer, nodes.allocator) catch |err| return switch (@as(anyerror, err)) {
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

        registry.?.merge(nodes.allocator, &.{row}, .{ .count = count, .prefix = count }, &.{ .local = storage }, true) catch |err| switch (err) {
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

fn execute(value: anytype, storage: *ir.FunctionStorage, owner: *const std.mem.Allocator, mappings: *const Mappings, initializer: ?*const InitializerRegistration, allocator: std.mem.Allocator) !generated.Output {
    const batch = @TypeOf(value) == ir.FunctionTable;
    const InputRow = if (batch) Batch else Single;
    var input = TailStorage(InputRow).input();
    var host: PublicationStoreHost = .{ .storage = storage, .allocator = owner.* };

    defer function_rows.publishLengths(storage, host.visible);

    var root: if (batch) void else RootStorage = undefined;
    const input_rows = if (batch) zx.columns.view(View, value) else borrowRoot(value, &root, if (initializer) |entry| entry.identity else null);
    const count = if (batch) value.count() else 1;

    input.first = storage.count();
    input.source = &input_rows;
    input.mappings = mappings;
    const reserve: Reservation = .{ .current = storage.count(), .count = count };
    const write: Write = .{ .batch = if (batch) &input else null, .root = if (batch) null else &input, .initializer = initializer };

    return generated.executeIn(allocator, &.{ .reserve = if (count != 0) &reserve else null, .write = if (count != 0) &write else null }, &host);
}

fn borrow(comptime Target: type, pointer: anytype) Target {
    return zx.columns.pointer(Target, @as(*const std.meta.Child(@TypeOf(pointer)), pointer));
}

fn TailStorage(comptime TailInput: type) type {
    const Empty = std.meta.Child(@FieldType(TailInput, "empty"));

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
                .empty = &empty,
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
        .initializer = identity != null,
        .native = if (native != null) &storage.native_flags else null,
    };

    return .{
        .file = identity orelse view.signature.file_name,
        .input_type = @backingInt(view.signature.input_type),
        .output_type = @backingInt(view.signature.output_type),
        .attributes = &storage.attributes,
        .native_module = if (native) |value| @backingInt(value.module) else null,
        .external = if (native != null) &storage.external else null,
        .stores = zx.columns.pointer(@FieldType(Root, "stores"), view.stores),
        .symbols = zx.columns.pointer(@FieldType(Root, "symbols"), view.symbols),
        .expressions = zx.columns.pointer(@FieldType(Root, "expressions"), view.expressions),
        .contracts = zx.columns.pointer(@FieldType(Root, "contracts"), view.contracts),
        .control = zx.columns.pointer(@FieldType(Root, "control"), view.body.control),
    };
}
