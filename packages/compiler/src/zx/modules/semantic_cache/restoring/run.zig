const std = @import("std");
const zx = @import("zx");
const memory = zx.memory;
const Artifact = @import("../../artifact.zig");
const restore = @import("../restore.zig");
const Current = restore.Current;
const Publication = PublicationView;
const verification = @import("../../artifact/validation/view.zig");
const generated = @import("generated_semantic_restore");
const publish_entry = @import("generated_semantic_restore_publish");
const rollback = @import("generated_semantic_restore_rollback");
const Input = std.meta.Child(generated.Input);
const PublishInput = std.meta.Child(publish_entry.Input);

pub const Frame = struct {
    module: *const Artifact.Module,
    current: *const Current,
    decoded: bool,
    workspace: std.mem.Allocator,
    scratch: std.mem.Allocator,
    payload: std.mem.Allocator,
    publication: Publication = undefined,
    pub fn execute(self: *Frame, planning: @FieldType(Input, "planning")) Artifact.Error!restore.Restored {
        const current = self.current;
        const type_slots = memory.borrowColumnLengths(current.types);
        const origin_slots = memory.borrowColumnLengths(&current.origins.items);
        var type_counts: [type_slots.len]u64 = undefined;

        for (type_slots, &type_counts) |slot, *count| count.* = slot.*;

        const payload_position = current.payloads.checkpoint();

        self.publication.bind(self);

        const input: Input = .{
            .planning = planning,
            .checkpoint = &.{
                .types = &type_counts,
                .origin_count = origin_slots[0].*,
                .function_count = current.functions.count(),
            },
            .columns = if (self.publication.has_columns) &self.publication.columns else null,
        };

        const restored = (generated.executeIn(self.workspace, &input) catch |err|
            return verification.publicationError(err)) orelse return error.InvalidModule;

        errdefer {
            self.publication.surface.release(self.payload);

            var empty = std.heap.FixedBufferAllocator.init(&.{});

            const saved = rollback.executeValue(empty.allocator(), &.{
                .current_function_count = current.functions.count(),
                .function_count = restored.saved.function_count,
                .type_counts = restored.saved.type_counts,
                .origin_count = restored.saved.origin_count,
            }) catch unreachable;

            if (saved.function_count) |count| current.functions.retainPrefix(@intCast(count));

            for (type_slots, saved.type_counts) |length, count| length.* = @intCast(count);
            for (origin_slots) |length| length.* = @intCast(saved.origin_count);

            current.payloads.rewind(payload_position);
        }

        self.publication.map(restored.mappings);

        const publish_input: PublishInput = .{
            .views = &self.publication.input,
            .plan = try zx.columns.bridge(@FieldType(PublishInput, "plan"), self.workspace, &restored.plan),
        };

        var host = self.publication.surface.host(self.payload, current.functions, current.allocator);

        const published = publish_entry.executeIn(self.payload, &publish_input, &host) catch |err|
            return verification.publicationError(err);

        const committed = published orelse return error.InvalidModule;
        var types_pending = try self.publication.types.stage(committed.publication);

        errdefer types_pending.release();

        self.publication.validation.init(.{
            .types = &types_pending.types,
            .functions = current.functions,
            .native_modules = &current.native_modules,
            .verified = current.verified.*,
        }, &self.publication.surface, self.scratch);

        const verified = try self.publication.validation.execute(self.scratch, committed, &self.publication.empty);

        types_pending.publish();

        return self.publication.finish(current, committed, verified);
    }
};

pub fn run(module: *const Artifact.Module, current: *const Current, temporary: std.mem.Allocator, decoded: bool) Artifact.Error!restore.Restored {
    var workspace = zx.Arena.init(temporary);
    var scratch = std.heap.ArenaAllocator.init(temporary);

    defer workspace.deinit();
    defer scratch.deinit();

    var frame: Frame = .{
        .module = module,
        .current = current,
        .decoded = decoded,
        .workspace = workspace.allocator(),
        .scratch = scratch.allocator(),
        .payload = current.payloads.allocator(),
    };

    return PlanningView.execute(&frame);
}

pub const PublicationView = struct {
    const ir = zx.ir;
    const Nodes = @import("../../artifact/nodes.zig");
    const remap = @import("../../artifact/nodes/remap.zig");
    const result = @import("../../link/result/host.zig");
    const destination = @import("../../artifact/materializing/publication/host.zig").Descriptors;
    const Surface = @import("../../artifact/surface.zig").Publication;
    const Restored = @import("../restore.zig").Restored;
    const TypeTail = @import("../../../analysis/semantic/merging/publication/view.zig");
    const scalar_rows = @import("../../../analysis/type_table.zig").scalar_rows;
    const restore_entry = @import("generated_semantic_restore");
    const RestoreInput = std.meta.Child(restore_entry.Input);
    const PublicationInput = std.meta.Child(@FieldType(PublishInput, "views"));
    const Body = std.meta.Child(@typeInfo(@FieldType(PublicationInput, "body")).optional.child);
    const Control = @typeInfo(@FieldType(PublicationInput, "control")).optional.child;
    const Stores = std.meta.Child(@FieldType(PublicationInput, "stores"));
    const Attributes = std.meta.Child(@typeInfo(@FieldType(PublicationInput, "attributes")).optional.child);
    const Table = std.meta.Child(@typeInfo(@FieldType(PublicationInput, "scalars")).optional.child);
    const Destination = std.meta.Child(@FieldType(PublicationInput, "functions"));
    const Empty = std.meta.Child(@FieldType(PublicationInput, "empty"));
    const Columns = std.meta.Child(@typeInfo(@FieldType(RestoreInput, "columns")).optional.child);
    const Self = @This();
    offsets: TypeTail.Offsets,
    types: TypeTail,
    scalars: Table,
    body: remap.FunctionView(Body),
    attributes: Attributes,
    stores: Stores,
    columns: Columns,
    has_columns: bool,
    surface: Surface(std.meta.Child(@FieldType(PublicationInput, "surface"))),
    functions: Destination,
    empty: Empty,
    validation: verification.View,
    input: PublicationInput,
    pub fn bind(self: *Self, frame: *@import("run.zig").Frame) void {
        const module = frame.module;
        const target = frame.current;
        const source = if (module.function) |*value| value else null;
        var control_source: ?Control = null;

        self.surface.init(module.exports, module.constant_exports, .{ .mapped = &.{} });

        self.has_columns = source != null and !frame.decoded;

        if (source) |value| {
            const empty_nodes: Nodes = .{
                .allocator = frame.payload,
                .types = .{ .mapped = &.{} },
                .functions = .{ .indexed = &.{} },
                .native_modules = .{ .indexed = &.{} },
            };

            self.body.init(&empty_nodes, value, null);

            self.body.input.types = &self.surface.mapping;

            if (value.body.root != null) control_source = zx.columns.pointer(Control, value.body.control);

            self.attributes = .{
                .ownership = @fromBackingInt(@intCast(@backingInt(value.output_ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .root = if (value.body.root) |id| @backingInt(id) else null,
            };

            if (self.has_columns) self.columns = remap.functionColumns(Columns, value);
        }

        self.offsets = TypeTail.offsets(target.types);

        self.types.init(.{ .allocator = target.allocator, .payload = frame.payload, .types = target.types, .origins = &target.origins.items, .offsets = &self.offsets });

        const empty_types = target.types.count() == 0;

        if (empty_types) self.scalars = ir.TypeTable.borrow(Table, scalar_rows);

        self.stores = zx.columns.columns(Stores, module.stores);
        self.functions = .{ .current = target.functions.count() };
        self.empty = destination.emptyBody(Empty);

        self.input = .{
            .body = if (source != null) &self.body.input else null,
            .control = control_source,
            .attributes = if (source != null) &self.attributes else null,
            .stores = &self.stores,
            .types = zx.columns.pointer(@FieldType(PublicationInput, "types"), @as(*const TypeTail.Target, &self.types.target)),
            .scalars = if (empty_types) &self.scalars else null,
            .reuse_store_types = if (source) |value| sameColumn(module.stores.types, value.stores.types) else false,
            .surface = &self.surface.input,
            .functions = &self.functions,
            .empty = &self.empty,
            .path = target.path,
        };
    }

    pub fn map(self: *Self, mappings: anytype) void {
        self.surface.mapping.dense = mappings.types;

        if (self.input.body != null) {
            self.body.input.candidate = mappings.candidate;
            self.body.functions.sparse = mappings.functions;
            self.body.natives.sparse = mappings.modules;
        }
    }

    pub fn finish(self: *const Self, target: *const Current, plan: anytype, verified: verification.Verified) Restored {
        target.verified.* = verification.applyPrefix(verified);

        const tables: result.Tables = .{
            .types = target.types.view(),
            .functions = target.functions.view(),
            .native_modules = target.native_modules,
        };

        return .{
            .program = result.fromPublication(target.path, plan, tables, self.surface.exports(), self.surface.constants()),
            .recursive = if (plan.recursive) |id| @fromBackingInt(id) else null,
        };
    }

    fn sameColumn(left: []const u32, right: []const u32) bool {
        return left.len == right.len and (left.len == 0 or left.ptr == right.ptr);
    }
};

const PlanningView = struct {
    const ir = zx.ir;
    const FunctionImport = @import("../../function_import.zig");
    const names = ir.Export;
    const Transaction = std.meta.Child(@FieldType(RestoreInput, "planning"));
    const RestoreInput = std.meta.Child(generated.Input);
    const Rebind = std.meta.Child(@FieldType(Transaction, "rebind"));
    const TypeRequest = std.meta.Child(@FieldType(Transaction, "types"));
    const Aliases = std.meta.Child(@FieldType(Rebind, "aliases"));
    const Bindings = std.meta.Child(@FieldType(Rebind, "bindings"));
    const BindingColumns = std.meta.Child(@FieldType(Bindings, "previous"));
    const Signatures = std.meta.Child(@FieldType(Rebind, "signatures"));
    const Modules = std.meta.Child(@FieldType(Rebind, "modules"));
    const Origins = @import("../../nominal_origins.zig");
    const Merge = std.meta.Child(@FieldType(TypeRequest, "merge"));
    const Table = std.meta.Child(@FieldType(Merge, "source"));
    const Nominal = std.meta.Child(@FieldType(Merge, "origins"));
    const Constants = std.meta.Child(@FieldType(TypeRequest, "current_constants"));
    const ConstantRows = @import("../../../analysis/constants/columns.zig").Rows;
    const scalar_rows = @import("../../../analysis/type_table.zig").scalar_rows;

    fn execute(frame: *Frame) Artifact.Error!restore.Restored {
        const module = frame.module;
        const current = frame.current;
        const decoded = frame.decoded;
        const current_types = current.types.view();
        const source = ir.TypeTable.borrow(Table, module.types);
        const destination = ir.TypeTable.borrow(Table, current_types);
        const scalars = ir.TypeTable.borrow(Table, scalar_rows);
        const empty = ir.TypeTable.borrow(Table, .{});
        const origins = Origins.Table.borrow(Nominal, module.nominal_types);
        const base_origins = Origins.Table.borrow(Nominal, current.origins.items.view());

        const merge: Merge = .{
            .source = &source,
            .origins = &origins,
            .names = module.nominal_types.names,
            .base_origins = &base_origins,
        };

        const current_constants = ConstantRows.borrow(current.constant_imports);
        const cached_constants = ConstantRows.borrow(module.constant_imports);
        const cached_exports = ConstantRows.borrow(module.constant_exports);
        const current_constants_view = current_constants.view(Constants);
        const cached_constants_view = cached_constants.view(Constants);
        const cached_exports_view = cached_exports.view(Constants);

        const types_request: TypeRequest = .{
            .merge = &merge,
            .current_types = &destination,
            .scalar_types = &scalars,
            .empty = &empty,
            .current_constants = &current_constants_view,
            .cached_constants = &cached_constants_view,
            .cached_exports = &cached_exports_view,
            .scalar_count = scalar_rows.count(),
            .maximum_count = std.math.maxInt(u32),
            .decoded = decoded,
        };

        const SignatureTable = std.meta.Child(@FieldType(Signatures, "previous"));
        const NativeTable = std.meta.Child(@FieldType(Modules, "previous"));
        const previous_signatures = ir.SignatureTable.borrow(SignatureTable, &module.functions);
        const current_signatures = ir.SignatureTable.borrow(SignatureTable, current.functions);
        const previous_modules = zx.columns.columns(NativeTable, module.native_modules);
        const current_modules = zx.columns.columns(NativeTable, current.native_modules);
        const AliasRows = std.meta.Child(@FieldType(Aliases, "previous"));
        const previous_aliases = names.borrowNames(module.type_imports);
        const current_aliases = names.borrowNames(current.aliases);
        const previous_names = names.viewNames(AliasRows, &previous_aliases);
        const current_names = names.viewNames(AliasRows, &current_aliases);
        const old_imports = FunctionImport.borrowColumns(module.function_imports);
        const new_imports = FunctionImport.borrowColumns(current.imports);
        const old_members = FunctionImport.borrowColumns(module.members);
        const new_members = FunctionImport.borrowColumns(current.members);

        const input: Rebind = .{
            .aliases = &.{ .previous = &previous_names, .current = &current_names },
            .modules = &.{ .previous = &previous_modules, .current = &current_modules },
            .bindings = &.{ .previous = &old_imports.bind(BindingColumns), .current = &new_imports.bind(BindingColumns) },
            .members = &.{ .previous = &old_members.bind(BindingColumns), .current = &new_members.bind(BindingColumns) },
            .signatures = &.{ .previous = &previous_signatures, .current = &current_signatures },
            .has_body = module.function != null,
            .linked_count = current.functions.count(),
        };

        var preflight: AdmissionView = undefined;

        preflight.init(module, current, decoded, &previous_modules, &current_modules);

        const transaction: Transaction = .{
            .preflight = &preflight.input,
            .types = &types_request,
            .rebind = &input,
        };

        return frame.execute(&transaction);
    }
    const AdmissionView = struct {
        const Record = @import("../../module_record.zig");
        const RecordColumns = @import("../../module_record.zig").Columns;
        const AdmissionInput = std.meta.Child(@FieldType(Transaction, "preflight"));
        const CachedModules = std.meta.Child(@FieldType(AdmissionInput, "cached_modules"));
        const AdmissionSignatures = std.meta.Child(@FieldType(AdmissionInput, "signatures"));
        const Dependencies = std.meta.Child(@FieldType(AdmissionInput, "dependencies"));
        const Columns = std.meta.Child(@FieldType(Dependencies, "previous"));
        const Header = std.meta.Child(@FieldType(Columns, "header"));
        const Control = std.meta.Child(@typeInfo(@FieldType(AdmissionInput, "control")).optional.child);

        control: Control,
        signatures: AdmissionSignatures,
        previous: Rows,
        incoming: Rows,
        previous_header: Header,
        incoming_header: Header,
        previous_rows: Columns,
        incoming_rows: Columns,
        dependencies: Dependencies,
        input: AdmissionInput,
        const Self = @This();

        pub fn init(self: *Self, module: *const Artifact.Module, current: *const Current, decoded: bool, previous_modules: anytype, current_modules: anytype) void {
            const unchecked = if (decoded) null else if (module.function) |*value| value else null;

            if (unchecked) |value| {
                self.control = .{
                    .control = zx.columns.pointer(@FieldType(Control, "control"), value.body.control),
                    .root = if (value.body.root) |root| @backingInt(root) else null,
                };
            }

            self.previous = .borrow(module.dependencies);
            self.incoming = .borrow(current.dependencies);
            self.previous_header = self.previous.header.view(Header);
            self.incoming_header = self.incoming.header.view(Header);
            self.previous_rows = self.previous.view(&self.previous_header);
            self.incoming_rows = self.incoming.view(&self.incoming_header);
            self.dependencies = .{ .previous = &self.previous_rows, .current = &self.incoming_rows };
            self.signatures = ir.SignatureTable.borrow(AdmissionSignatures, &module.functions);

            self.input = .{
                .signatures = &self.signatures,
                .cached_modules = zx.columns.pointer(*const CachedModules, previous_modules),
                .current_modules = zx.columns.pointer(*const CachedModules, current_modules),
                .types = module.type_imports.len,
                .current_types = current.aliases.len,
                .functions = module.function_imports.len,
                .current_functions = current.imports.len,
                .constants = module.constant_imports.len,
                .current_constants = current.constant_imports.len,
                .members = module.members.len,
                .current_members = current.members.len,
                .decoded = decoded,
                .verified_native = current.verified.native,
                .dependencies = &self.dependencies,
                .control = if (unchecked != null) &self.control else null,
            };
        }
        const Rows = struct {
            header: RecordColumns,
            names: zx.memory.ReadColumn,
            source_names: zx.memory.ReadColumn,
            kind: zx.memory.ReadColumn,
            exported: zx.memory.ReadColumn,
            wildcard: zx.memory.ReadColumn,
            path: zx.memory.TextColumn,
            instance: zx.memory.TextColumn,
            member: zx.memory.TextColumn,
            fn borrow(items: []const Record.Import) Rows {
                return .{
                    .header = .borrow(items),
                    .names = memory.borrowReadColumn([]const []const u8, "names", items),
                    .source_names = memory.borrowReadColumn([]const []const u8, "source_names", items),
                    .kind = memory.borrowReadColumn(@FieldType(Record.Import, "kind"), "kind", items),
                    .exported = memory.borrowReadColumn(bool, "exported", items),
                    .wildcard = memory.borrowReadColumn(bool, "wildcard", items),
                    .path = memory.borrowNestedColumn([]const u8, &.{ "target", "path" }, items),
                    .instance = memory.borrowNestedColumn([]const u8, &.{ "target", "instance" }, items),
                    .member = memory.borrowNestedColumn([]const u8, &.{ "target", "member" }, items),
                };
            }
            fn view(self: *const Rows, header: *const Header) Columns {
                return .{
                    .header = header,
                    .names = @ptrCast(&self.names),
                    .source_names = @ptrCast(&self.source_names),
                    .kind = @ptrCast(&self.kind),
                    .exported = @ptrCast(&self.exported),
                    .wildcard = @ptrCast(&self.wildcard),
                    .path = @ptrCast(&self.path),
                    .instance = @ptrCast(&self.instance),
                    .member = @ptrCast(&self.member),
                };
            }
        };
    };
};
