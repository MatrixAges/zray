const std = @import("std");
const zx = @import("zx");
const Native = @import("../../interface.zig").Native;
const Loaded = @import("../../native.zig");
const Artifact = @import("../../artifact/model.zig");
const restoring = @import("../native.zig");
const generated = @import("generated_native_restore");
const publishing = @import("generated_native_restore_publish");
const Input = InputFrame;
const Target = Publication;
const PublishInput = std.meta.Child(publishing.Input);

pub fn restore(allocator: std.mem.Allocator, artifact: *const Artifact.Module, entry: Native, current: restoring.Current, admitted: bool) restoring.RestoreError!Loaded.Result {
    var arena = std.heap.ArenaAllocator.init(current.backing);
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    var input: Input = undefined;
    var target: Target = undefined;
    const temp = scratch.allocator();

    target.init(allocator, current);
    input.init(artifact, entry, current, admitted);

    const prepared = generated.executeIn(temp, &input.input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    try mapStatus(prepared.status);

    const value = prepared.value orelse return error.InvalidModule;

    const publish_input: PublishInput = .{
        .types = try zx.columns.bridge(@FieldType(PublishInput, "types"), temp, value.types),
        .origins = try zx.columns.bridge(@FieldType(PublishInput, "origins"), temp, value.origins),
        .mapping = try zx.columns.bridge(@FieldType(PublishInput, "mapping"), temp, value.mapping),
        .signatures = try zx.columns.bridge(@FieldType(PublishInput, "signatures"), temp, &input.signatures),
        .exported = try zx.columns.bridge(@FieldType(PublishInput, "exported"), temp, &input.exports),
        .namespace = entry.namespace,
        .destination = zx.columns.pointer(@FieldType(PublishInput, "destination"), @as(*const @TypeOf(target.tail.target), &target.tail.target)),
        .members = &target.members,
        .module = @backingInt(current.module),
    };

    const published = publishing.executeIn(allocator, &publish_input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    try mapStatus(published.status);

    return target.commit(allocator, current, published.installation orelse unreachable);
}

fn mapStatus(status: anytype) restoring.RestoreError!void {
    return switch (status) {
        .Ready => {},
        .InvalidModule => error.InvalidModule,
        .InvalidIr => error.InvalidIr,
        .MissingNominalOrigin => error.MissingNominalOrigin,
        .ConflictingNominalType => error.ConflictingNominalType,
        .Full => error.OutOfMemory,
    };
}

const InputFrame = struct {
    const ir = zx.ir;
    const FunctionImport = @import("../../function_import.zig");
    const Current = @import("../native.zig").Current;
    const Origins = @import("../../nominal_origins.zig");
    const borrow = @import("../../../ir/canonical/borrow.zig");
    const names = @import("../../../ir/canonical/validation/names/view.zig");
    const RequestInput = std.meta.Child(@import("generated_native_restore").Input);
    const Validation = std.meta.Child(@FieldType(RequestInput, "validation"));
    const Request = std.meta.Child(@FieldType(Validation, "request"));
    const Admission = std.meta.Child(@typeInfo(@FieldType(RequestInput, "admission")).optional.child);
    const Ports = std.meta.Child(@FieldType(Admission, "ports"));
    const Self = @This();

    signatures: std.meta.Child(@FieldType(Request, "signatures")),
    modules: std.meta.Child(@FieldType(Request, "modules")),
    origins: std.meta.Child(@FieldType(Request, "origins")),
    declaration: std.meta.Child(@FieldType(Request, "declaration")),
    types: std.meta.Child(@FieldType(Validation, "types")),
    base: std.meta.Child(@FieldType(RequestInput, "base")),
    base_origins: std.meta.Child(@FieldType(RequestInput, "base_origins")),
    export_rows: names.Rows,
    exports: std.meta.Child(@FieldType(Request, "exports")),
    request: Request,
    validation: Validation,
    ports: FunctionImport.Readable,
    binding_names: zx.memory.TextColumn,
    namespaces: zx.memory.ReadColumn,
    port_rows: Ports,
    admission: Admission,
    input: RequestInput,
    pub fn init(self: *Self, artifact: *const Artifact.Module, entry: Native, current: Current, admitted: bool) void {
        self.signatures = borrow.columns(@TypeOf(self.signatures), artifact.functions);
        self.modules = borrow.columns(@TypeOf(self.modules), artifact.native_modules);
        self.origins = Origins.Table.borrow(@TypeOf(self.origins), artifact.nominal_types);
        self.declaration = .{ .identity = entry.identity, .specifier = entry.specifier, .path = entry.path, .import_name = entry.module, .namespace = entry.namespace };
        self.types = ir.TypeTable.borrow(@TypeOf(self.types), artifact.types);
        self.base = ir.TypeTable.borrow(@TypeOf(self.base), current.types.view());
        self.base_origins = Origins.Table.borrow(@TypeOf(self.base_origins), current.origins.items.view());
        self.export_rows = names.borrow(artifact.exports);
        self.exports = names.view(@TypeOf(self.exports), &self.export_rows);

        self.request = .{
            .path = artifact.path,
            .has_function = artifact.function != null,
            .dependency_count = artifact.dependencies.len,
            .type_import_count = artifact.type_imports.len,
            .constant_export_count = artifact.constant_exports.len,
            .constant_import_count = artifact.constant_imports.len,
            .store_count = artifact.stores.count(),
            .signatures = &self.signatures,
            .modules = &self.modules,
            .exports = &self.exports,
            .origins = &self.origins,
            .import_count = artifact.function_imports.len,
            .declaration = &self.declaration,
        };

        self.validation = .{
            .request = &self.request,
            .types = &self.types,
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
        };

        if (!admitted) {
            self.ports = FunctionImport.Readable.borrowRows(artifact.function_imports);
            self.binding_names = zx.memory.borrowTextColumn("name", artifact.function_imports);
            self.namespaces = zx.memory.borrowReadColumn(?[]const u8, "namespace", artifact.function_imports);
            self.port_rows = self.ports.view(Ports);

            self.admission = .{
                .ports = &self.port_rows,
                .names = @ptrCast(&self.binding_names),
                .namespaces = @ptrCast(&self.namespaces),
            };
        }

        self.input = .{
            .validation = &self.validation,
            .origin_names = artifact.nominal_types.names,
            .base = &self.base,
            .base_origins = &self.base_origins,
            .admission = if (admitted) null else &self.admission,
        };
    }
};

const Publication = struct {
    const ir = zx.ir;
    const Current = @import("../native.zig").Current;
    const publication = @import("../../native/publication/host.zig");
    const function_target = @import("../../artifact/materializing/descriptor.zig");
    const TypeTail = @import("../../../analysis/semantic/merging/publication/view.zig");
    const Publish = std.meta.Child(@import("generated_native_restore_publish").Input);
    const Members = std.meta.Child(@FieldType(Publish, "members"));
    const empty = function_target.emptyBody(std.meta.Child(@FieldType(Members, "empty")));
    const Self = @This();
    members: Members,
    offsets: TypeTail.Offsets,
    tail: TypeTail,
    pub fn init(self: *Self, allocator: std.mem.Allocator, current: Current) void {
        self.offsets = TypeTail.offsets(current.types);

        self.tail.init(.{
            .allocator = allocator,
            .payload = allocator,
            .types = current.types,
            .origins = &current.origins.items,
            .offsets = &self.offsets,
        });

        self.members = .{ .first = current.functions.count(), .empty = &empty };
    }
    pub fn commit(self: *Self, allocator: std.mem.Allocator, current: Current, value: anytype) std.mem.Allocator.Error!Loaded.Result {
        const exports = try allocator.alloc(ir.Export, value.exports.rows.len);

        errdefer allocator.free(exports);

        for (value.exports.rows, exports) |row, *slot| {
            slot.* = .{ .name = row.name, .type_id = @fromBackingInt(row.type_id) };
        }

        const members = try publication.ownBindings(allocator, value.members);

        errdefer allocator.free(members);

        try current.functions.reserve(allocator, value.functions.len);
        try self.tail.commit(value.publication);

        const module = @backingInt(current.module);

        publication.appendColumnsAssumeCapacity(current.functions, value.functions);

        current.modules.type_namespaces.items[module] = value.namespace;
        current.modules.type_names.items[module] = value.exports.names;
        current.modules.type_ids.items[module] = value.exports.ids;

        return .{ .types = current.types.view(), .exports = exports, .members = members };
    }
};
