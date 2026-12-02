const std = @import("std");
const zx = @import("zx");
const owner = @import("../../../project.zig");
const indexed = @import("../../../parse_cache.zig").indexed_enabled;
const Loading = @import("../../load/host.zig");
const Target = @import("../../target/host.zig");
const External = @import("../../../interface.zig").External;
const binding = @import("frame.zig").Delivery;
const entry = @import("generated_project_import_delivery");
const DeliveryInput = std.meta.Child(entry.Input);
const RouteView = Loading.RouteView(std.meta.Child(std.meta.Child(@FieldType(DeliveryInput, "route"))));
const EffectSlot = if (@hasField(std.meta.Child(std.meta.Child(@FieldType(entry.zx_pending, "store_0"))), "step")) "store_0" else "store_1";
const PublicationSlot = if (std.mem.eql(u8, EffectSlot, "store_0")) "store_1" else "store_0";
const State = std.meta.Child(@FieldType(entry.zx_pending, EffectSlot));
const Effect = std.meta.Child(State);
const PackageLibrary = std.meta.Child(std.meta.Child(@FieldType(Effect, "compiled")));
const Self = @This();

const Item = union(enum) {
    native: @TypeOf(owner.import_view.get(@as(zx.syntax.header.Native, undefined), 0)),
    indexed: if (indexed) @TypeOf(owner.import_view.get(@as(*const @import("../../../../frontend/module_result.zig").Indexed, undefined).header(), 0)) else void,
};

walk: *Loading.Walk,
active: *owner.LoadFrame,
item: Item,
scope: Target.Scope = undefined,
route: *RouteView,
native: ?*const owner.NativeInterface = null,
duplicate: ?zx.ast.Name = null,
imported: owner.Imported = undefined,
externals: []const External = &.{},
packages: []const owner.Package = &.{},
package_library: PackageLibrary = undefined,
legacy_namespace: ?[]const u8 = null,
store_0: @FieldType(entry.State, "store_0"),
store_1: @FieldType(entry.State, "store_1"),
snapshot: *Effect,
pub fn commit(frame: *Self, pending: anytype) zx.Error!void {
    if (@field(pending, PublicationSlot)) |result| {
        if (result.route) |route| frame.publishRoute(route);
        if (result.binding) |request| try binding.bind(frame, request.target, request.signature, request.exported);
        if (result.native) |native| try binding.rememberNative(frame, native.row, native.verified);
        if (result.record) |target| try binding.record(frame, target);
    }

    const effect = @field(pending, EffectSlot) orelse return;

    switch (effect.step) {
        .Reject => return frame.reject(effect.diagnostic.?),
        .ReuseNative => {
            frame.snapshot.* = effect.*;
            frame.snapshot.flag = binding.reuseNative(frame);
        },
        .RegisterNative => {
            frame.snapshot.* = effect.*;
            frame.snapshot.native_row = try binding.registerNative(frame);
        },
        .LoadNative => return binding.loadNative(frame, effect.native_row.?),
        .RestoreNative => return binding.restoreNative(frame, effect.native_row.?),
        .BindLegacy => return binding.bindLegacy(frame, effect.row.?, effect.name.?, effect.namespace),
        .ReadPackage => {
            const package = &frame.packages[@intCast(effect.row.?)];

            frame.snapshot.* = effect.*;
            frame.snapshot.entry = package.entry;

            if (package.compiled) |library| {
                frame.package_library = zx.columns.view(PackageLibrary, library);
                frame.snapshot.compiled = &frame.package_library;
            }
        },
        .LoadLibrary => return binding.loadLibrary(frame, zx.columns.view(owner.compiled.Target, effect.compiled.?.*)),
    }

    @field(frame, EffectSlot).* = frame.snapshot;
}

fn itemSpan(self: *const Self) zx.Span {
    return switch (self.item) {
        inline else => |item| item.span,
    };
}

fn publishRoute(self: *Self, result: anytype) void {
    self.route.publish(result.slots);

    if (result.duplicate) |offset| {
        self.duplicate = switch (self.item) {
            inline else => |item| item.nameAt(@intCast(offset)),
        };
    }

    const options = &self.walk.project.options;

    if (result.internal) |row| {
        self.native = &options.internal_modules[@intCast(row)];
    } else if (result.interface) |choice| {
        if (choice.native) |selected| {
            self.native = switch (selected.source) {
                .Standard => &@import("../../../interface.zig").standard[@intCast(selected.index)],
                .Scoped => &self.scope.nativeInterfaces(options.native_interfaces)[@intCast(selected.index)],
            };
        }
    }
}

fn reject(self: *Self, issue: anytype) error{InvalidSource}!void {
    const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code).?;

    const span: zx.Span = switch (issue.location) {
        .Import => self.itemSpan(),
        .Duplicate => self.duplicate.?.span,
        .Module => .{ .start = 0, .end = 0 },
    };

    return @errorCast(self.walk.project.reporter.fail(code, span, issue.message));
}

pub fn sourceUnit(self: *const Self, row: u64) *const owner.Unit {
    const index: usize = @intCast(row);
    const project = self.walk.project;

    std.debug.assert(project.load_states[index] == .Done);

    return &project.units[index];
}

pub fn run(walk: *Loading.Walk, row: usize, completed: ?u64) zx.Error!?u64 {
    const Legacy = std.meta.Child(@typeInfo(@FieldType(DeliveryInput, "legacy")).optional.child);
    var state: entry.State = .{ .arena = &walk.paths };

    state.initialize() catch |err| return owner.executionError(err);

    var snapshot: Effect = undefined;
    var route: RouteView = undefined;

    var frame: Self = .{
        .store_0 = state.store_0,
        .store_1 = state.store_1,
        .route = &route,
        .snapshot = &snapshot,
        .walk = walk,
        .active = walk.active(),
        .item = switch (walk.header) {
            .native => |header| .{ .native = owner.import_view.get(header, row) },
            .indexed => |header| if (indexed) .{ .indexed = owner.import_view.get(header, row) } else unreachable,
        },
    };

    defer _ = walk.paths.reset(.retain_capacity);
    const project = walk.project;
    var exports: zx.memory.ReadColumn = undefined;
    var legacy: Legacy = undefined;

    if (completed == null) {
        const options = &project.options;
        const path = project.units[frame.active.index].path;

        frame.scope = frame.active.packageScope(options.package_scopes, path);
        frame.externals = frame.scope.externals(options.externals);
        frame.packages = frame.scope.dependencies(options.packages);
        const scoped = frame.scope.nativeInterfaces(options.native_interfaces);

        switch (frame.item) {
            inline else => |item| try route.bind(project.arena.child_allocator, &frame.active.imported_names, options.internal_modules, scoped, frame.externals, item),
        }
    }

    const has_legacy = frame.externals.len != 0 and switch (frame.item) {
        inline else => |item| item.kind == .function and item.nameCount() == 1,
    };

    if (has_legacy) {
        exports = zx.memory.borrowReadColumn(?[]const u8, "export_name", frame.externals);

        legacy = switch (frame.item) {
            inline else => |item| .{
                .specifiers = &route.legacy_rows,
                .exports = @ptrCast(&exports),
                .specifier = item.path,
                .local = item.nameAt(0).text,
            },
        };
    }

    const index = project.options.source_index.?;
    const File = std.meta.Child(std.meta.Child(@FieldType(DeliveryInput, "file")));
    var file: Target.FileView(File) = undefined;

    if (completed == null) {
        const options = &project.options;
        const from = project.units[frame.active.index].path;

        const path = switch (frame.item) {
            inline else => |item| item.path,
        };

        file.bind(.{
            .from = from,
            .path = path,
            .root = frame.scope.root(options.root_dir),
            .table = index,
            .scope = frame.scope,
            .allow_rx = std.mem.endsWith(u8, from, ".rx"),
            .check_direction = true,
        });
    }

    const package_names = zx.memory.borrowTextColumn("specifier", frame.packages);
    const PackageRows = std.meta.Child(@FieldType(DeliveryInput, "packages"));

    const request: DeliveryInput = .{
        .signature = walk.phase == .signature,
        .exported = switch (frame.item) {
            inline else => |item| item.exported,
        },
        .completed = completed,
        .route = if (completed == null) &route.input else null,
        .cached = project.semantic_cache != null,
        .legacy = if (has_legacy) &legacy else null,
        .file = if (completed == null) &file.input else null,
        .packages = &.{ .items = zx.columns.pointer(@FieldType(PackageRows, "items"), &package_names), .length = package_names.count },
        .package_root = project.options.root_dir,
        .depth = walk.cursor.depth,
        .function_import = switch (frame.item) {
            inline else => |item| item.kind == .function,
        },
        .sources = &.{
            .keys = index.keys,
            .buckets = &.{ .values = index.buckets },
            .states = zx.columns.storage.view([]const u8, @as([]const Loading.State, project.load_states)),
        },
    };

    var buffer: [768]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, walk.paths.allocator());

    return entry.executeIn(scratch.allocator(), &request, &frame) catch |err| switch (@as(anyerror, err)) {
        error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @import("../../../project.zig").executionError(err),
    };
}

pub const Delivery = struct {
    const Frame = @import("frame.zig");
    const Binding = @import("../../../binding.zig");
    const ModuleRecord = @import("../../../module_record.zig");
    const Project = @import("../../../project.zig").Project;
    const Imported = @import("../../../project.zig").Imported;
    const Signature = @import("../../../source_signature.zig").Member;

    pub fn reuseNative(frame: *Frame) bool {
        const project = frame.walk.project;
        const native = frame.native.?;
        const key = native.key();
        const unit = project.native_units.get(key) orelse return false;

        frame.imported = .{ .exports = unit.exports, .members = unit.members };

        return true;
    }
    fn register(project: *Project, source: []const u8, identity: ?[]const u8, name: []const u8, span: zx.Span) zx.Error!zx.ir.NativeModuleId {
        const rule = @import("generated_project_register_native");
        const Input = std.meta.Child(rule.Input);

        const request: Input = .{
            .modules = &zx.columns.columns(std.meta.Child(@FieldType(Input, "modules")), project.native_modules.view()),
            .names = &.{ .specifier = source, .identity = identity, .import_name = name },
        };

        const selected = rule.executeIn(project.allocator, &request) catch |err| return owner.executionError(err);

        if (!selected.valid) return project.reporter.fail(.module, span, "native import names must be nonempty UTF-8 strings");

        const id = selected.id orelse return error.OutOfMemory;

        if (selected.append) |row| try project.native_modules.append(project.allocator, zx.columns.view(zx.ir.NativeModule, row));

        if (selected.verified) |reset| {
            project.verified.functions = @intCast(reset.functions);
            project.verified.native = reset.native;
        }

        return @fromBackingInt(id);
    }
    pub fn registerNative(frame: *Frame) zx.Error!u32 {
        const native = frame.native.?;
        const id = try register(frame.walk.project, native.specifier, native.identity, native.module, frame.itemSpan());

        return @backingInt(id);
    }
    pub fn loadNative(frame: *Frame, row: u32) zx.Error!void {
        const loader = @import("../../../native.zig");
        const loaded = try loader.deliver(frame.walk.project, frame.native.?, @fromBackingInt(row), frame.itemSpan());

        frame.imported = .{ .exports = loaded.exports, .members = loaded.members };
    }
    pub fn restoreNative(frame: *Frame, row: u32) zx.Error!void {
        const loaded = try frame.walk.project.loadCachedNative(frame.native.?, @fromBackingInt(row), frame.itemSpan());

        frame.imported = .{ .exports = loaded.exports, .members = loaded.members };
    }
    fn rememberNative(frame: *Frame, row: u32, verified: anytype) error{OutOfMemory}!void {
        const project = frame.walk.project;
        const key = project.native_modules.at(row).key();
        project.verified.functions = @intCast(verified.functions);
        project.verified.native = verified.native;

        try project.native_units.put(project.allocator, key, .{ .exports = frame.imported.exports, .members = frame.imported.members });
    }
    pub fn bindLegacy(frame: *Frame, row: u64, name: []const u8, namespace: ?[]const u8) zx.Error!void {
        const project = frame.walk.project;
        const entry_row = &frame.externals[@intCast(row)];
        const span = frame.itemSpan();
        const id = try register(project, entry_row.specifier, entry_row.identity, entry_row.implementation.module, span);
        const rule = @import("generated_external_interface_delivery");
        const TypeTail = @import("../../../../analysis/semantic/merging/publication/view.zig");
        const Input = std.meta.Child(rule.Input);
        const Analysis = std.meta.Child(@FieldType(Input, "analysis"));
        const SignatureRow = @import("../../../artifact.zig").FunctionPublication.Descriptors;
        const implementation = entry_row.implementation;
        const allocator = project.allocator;
        const offsets = TypeTail.offsets(&project.types);

        var types: TypeTail = undefined;

        types.init(.{ .allocator = allocator, .payload = allocator, .types = &project.types, .origins = &project.nominal_origins.items, .offsets = &offsets });

        const result = rule.executeIn(allocator, &.{
            .analysis = &.{
                .bytes = entry_row.signature,
                .type_base = &zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Analysis, "type_base")), project.types.view()),
                .nominal_base = &@import("../../../nominal_origins.zig").Table.borrow(std.meta.Child(@FieldType(Analysis, "nominal_base")), project.nominal_origins.items.view()),
                .span = &.{ .start = span.start, .end = span.end },
            },
            .identity = entry_row.identity,
            .types = zx.columns.pointer(@FieldType(Input, "types"), @as(*const TypeTail.Target, &types.target)),
            .empty = &SignatureRow.emptyBody(std.meta.Child(@FieldType(Input, "empty"))),
            .implementation = &.{
                .specifier = entry_row.specifier,
                .module = @backingInt(id),
                .member = implementation.member,
                .export_name = entry_row.export_name,
                .allocator_argument = implementation.allocator_argument,
                .io_argument = implementation.io_argument,
                .process_argument = implementation.process_argument,
                .expand_tuple = implementation.expand_tuple,
                .fallible = implementation.fallible,
                .errors = implementation.errors,
                .concurrent = implementation.concurrent,
            },
            .binding = &.{ .name = name, .namespace = namespace, .known_namespace = frame.legacy_namespace, .function = project.functions.count() },
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return project.reporter.fail(.contract, span, try std.fmt.allocPrint(allocator, "internal compiler error: generated external delivery failed with {s}", .{@errorName(err)})),
        };

        const published = result.binding orelse {
            if (result.publication) |plan| try types.commit(plan);

            const issue = result.diagnostic;
            const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable;

            return project.reporter.fail(code, .{ .start = @intCast(issue.start), .end = @intCast(issue.end) }, issue.message);
        };

        try project.functions.reserve(allocator, 1);
        try frame.active.imports.ensureUnusedCapacity(allocator, 1);
        if (result.publication) |plan| try types.commit(plan);

        project.functions.publishColumns(result.prepared.?, null);

        frame.legacy_namespace = published.namespace;

        frame.active.imports.appendAssumeCapacity(.{
            .name = published.name,
            .namespace = published.namespace,
            .id = @fromBackingInt(published.id),
            .input_type = @fromBackingInt(published.input_type),
            .output_type = @fromBackingInt(published.output_type),
        });
    }
    fn loadLibrary(frame: *Frame, target: owner.compiled.Target) zx.Error!void {
        const project = frame.walk.project;

        frame.imported = try project.loadCompiled(project.units[frame.active.index].path, target, frame.itemSpan());
    }
    pub fn bind(frame: *Frame, target: anytype, signature: bool, exported: bool) zx.Error!void {
        const project = frame.walk.project;
        const active = frame.active;
        var deferred: [1]Signature = undefined;

        const imported: Imported = switch (target.kind) {
            .Source => Project.importedSource(frame.sourceUnit(target.row.?), frame.walk.phase),
            .Deferred => result: {
                const path = try project.allocator.dupe(u8, target.path.?);

                deferred[0] = .{ .name = "", .kind = .deferred, .source = path };

                break :result .{ .exports = &.{}, .signatures = &deferred };
            },
            .Compiled, .Native => frame.imported,
            .Intrinsic => .{ .exports = &.{}, .members = &@import("../../../function_import.zig").Intrinsic.exports },
            .External => unreachable,
        };

        const functions: Binding.Members = .{
            .default = if (imported.default_member) |*member| member else null,
            .named = imported.members,
        };

        const symbols: Binding.Symbols = .{
            .target = if (signature) .source else switch (target.kind) {
                .Source => .source,
                .Compiled => .compiled,
                .Native, .Intrinsic => .native,
                .Deferred, .External => unreachable,
            },
            .types = project.types.view(),
            .exports = imported.exports,
            .constants = imported.constant_exports,
            .functions = functions.names(),
            .signatures = if (signature) imported.signatures else &.{},
        };

        const temporary = project.bindingAllocator();

        const lists: Binding.Lists = .{
            .types = .{
                .exports = imported.exports,
                .values = imported.constant_exports,
                .aliases = if (exported) &active.export_aliases else &active.aliases,
                .constants = if (exported) &active.export_constants else &active.constant_imports,
            },
            .functions = if (signature) null else .{
                .members = functions,
                .imports = if (exported) &active.export_functions else &active.imports,
            },
            .reexports = if (signature and exported) .{
                .signatures = imported.signatures,
                .bindings = functions,
                .stores = project.functions.stores.items,
                .rows = &active.signature_members,
                .backing = project.arena.child_allocator,
            } else null,
        };

        return switch (frame.item) {
            inline else => |item| Binding.deliver(project.allocator, temporary, item, &symbols, project.reporter, lists),
        };
    }
    pub fn record(frame: *Frame, target: anytype) error{OutOfMemory}!void {
        const dependency: ModuleRecord.Target.Wire = switch (target.kind) {
            .Source => .{ .source = frame.sourceUnit(target.row.?).path },
            .Compiled => .{ .compiled = zx.columns.view(owner.compiled.Target, target.compiled.?.*) },
            .Native => .native,
            .External => .external,
            .Intrinsic => .intrinsic,
            .Deferred => unreachable,
        };

        const identity = if (target.kind == .Native) frame.native.?.key() else null;

        return switch (frame.item) {
            inline else => |item| frame.walk.project.rememberImport(frame.active, item, dependency, identity),
        };
    }
};
