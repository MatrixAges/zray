const std = @import("std");
const zx = @import("zx");
const owner = @import("../../../project.zig");
const indexed = @import("../../../parse_cache.zig").indexed_enabled;
const Loading = @import("../../load/host.zig");
const Target = @import("../../target/host.zig");
const External = @import("../../../interface.zig").External;
const binding = @import("frame.zig").Delivery;
const entry = @import("generated_project_import_delivery");
const State = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const Effect = std.meta.Child(State);
const Self = @This();

const Item = union(enum) {
    native: @TypeOf(owner.import_view.get(@as(zx.syntax.header.Native, undefined), 0)),
    indexed: if (indexed) @TypeOf(owner.import_view.get(@as(*const @import("../../../../frontend/module_result.zig").Indexed, undefined).header(), 0)) else void,
};

walk: *Loading.Walk,
active: *owner.LoadFrame,
item: Item,
scope: Target.Scope = undefined,
route: Loading.DeliverySelection = undefined,
resolved: Target.Resolved = undefined,
imported: owner.Imported = undefined,
externals: []const External = &.{},
legacy_namespace: ?[]const u8 = null,
path_buffer: [512]u8 = undefined,
path_memory: std.heap.BufferFirstAllocator = undefined,
path_started: bool = false,
store_0: *State,
snapshot: *Effect,
pub fn commit(frame: *Self, pending: anytype) zx.Error!void {
    const effect = pending.store_0 orelse return;

    switch (effect.step) {
        .Route => {
            frame.snapshot.* = effect.*;

            const route = try frame.selectRoute();
            frame.snapshot.route = zx.columns.view(std.meta.Child(@FieldType(Effect, "route")), route);
            frame.snapshot.row = frame.route.legacy;
        },
        .RejectRoute => return frame.rejectRoute(effect.route.?, effect.message.?),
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
        .ResetVerified => {
            frame.walk.project.verified.functions = @intCast(effect.row.?);
            frame.walk.project.verified.native = effect.flag.?;

            return;
        },
        .RememberNative => return binding.rememberNative(frame, effect.native_row.?),
        .BindLegacy => return binding.bindLegacy(frame, effect.row.?, effect.name.?, effect.namespace),
        .RejectLegacy => return frame.walk.project.externalCollision(frame.itemSpan()),
        .Resolve => {
            frame.snapshot.* = effect.*;
            frame.snapshot.flag = try frame.resolvePath();
        },
        .SelectSource => {
            const plan = frame.selectSource();

            frame.snapshot.* = effect.*;
            frame.snapshot.action = zx.columns.view(std.meta.Child(@FieldType(Effect, "action")), plan.action);
            frame.snapshot.row = plan.index;
        },
        .LoadLibrary => return binding.loadLibrary(frame),
        .Bind => return binding.bind(frame, effect.target.?, effect.signature.?, effect.exported.?),
        .RejectSource => return frame.rejectSource(effect.action.?, effect.message.?),
        .Record => return binding.record(frame, effect.target.?),
    }

    frame.store_0.* = frame.snapshot;
}

fn itemSpan(self: *const Self) zx.Span {
    return switch (self.item) {
        inline else => |item| item.span,
    };
}

fn selectRoute(self: *Self) std.mem.Allocator.Error!Loading.DeliveryRoute {
    const project = self.walk.project;
    const options = &project.options;
    const scoped = self.scope.nativeInterfaces(options.native_interfaces);

    self.route = switch (self.item) {
        inline else => |item| try Loading.route(project.arena.child_allocator, &self.active.imported_names, options.internal_modules, scoped, self.externals, item),
    };

    return self.route.route;
}

fn rejectRoute(self: *Self, route: anytype, message: []const u8) error{InvalidSource}!void {
    const reporter = self.walk.project.reporter;

    if (route == .DuplicateBinding) return @errorCast(reporter.fail(.name, self.route.duplicate.?.span, message));

    return @errorCast(reporter.fail(if (route == .MissingLegacy) .capability else .module, self.itemSpan(), message));
}

fn resolvePath(self: *Self) zx.Error!bool {
    const project = self.walk.project;
    const path = project.units[self.active.index].path;
    self.path_memory = .init(&self.path_buffer, self.walk.paths.allocator());

    const scratch = self.path_memory.allocator();
    const memory: Target.Memory = .{ .source = scratch, .compiled = scratch };

    self.resolved = switch (self.item) {
        inline else => |item| try Target.resolveIndexed(memory, path, item.path, self.route.target, project.options, self.scope, null, project.reporter, item.span),
    };

    self.path_started = true;

    return self.resolved.target == .source;
}

fn selectSource(self: *Self) @typeInfo(@TypeOf(Loading.source)).@"fn".return_type.? {
    const project = self.walk.project;

    return switch (self.item) {
        inline else => |item| Loading.source(project.options.source_index.?, project.load_states, .{
            .path = self.resolved.target.source,
            .phase = self.walk.phase,
            .function_import = item.kind == .function,
            .exported = item.exported,
            .depth = project.load_frames.items.len,
            .row = self.resolved.source_row,
            .import_row = item.index,
            .cursor = &self.active.suspended_import,
        }),
    };
}

fn rejectSource(self: *Self, action: anytype, message: []const u8) error{InvalidSource}!void {
    const project = self.walk.project;

    return @errorCast(switch (action) {
        .RejectRx, .Missing => project.reporter.fail(.module, self.itemSpan(), message),
        .Cycle => project.dependencyCycle(),
        .Depth => project.dependencyDepth(),
        else => unreachable,
    });
}

pub fn sourceUnit(self: *const Self, row: u64) *const owner.Unit {
    const index: usize = @intCast(row);
    const project = self.walk.project;

    std.debug.assert(project.load_states[index] == .Done);

    return &project.units[index];
}

pub fn run(walk: *Loading.Walk, row: usize, completed: ?u64) zx.Error!?u64 {
    const Input = std.meta.Child(entry.Input);
    const Legacy = std.meta.Child(@typeInfo(@FieldType(Input, "legacy")).optional.child);
    const Rows = std.meta.Child(@FieldType(Legacy, "specifiers"));

    var snapshot: Effect = .{
        .step = .Route,
        .route = null,
        .action = null,
        .row = null,
        .native_row = null,
        .flag = null,
        .target = null,
        .signature = null,
        .exported = null,
        .message = null,
        .name = null,
        .namespace = null,
    };

    var store: State = &snapshot;

    var frame: Self = .{
        .store_0 = &store,
        .snapshot = &snapshot,
        .walk = walk,
        .active = walk.active(),
        .item = switch (walk.header) {
            .native => |header| .{ .native = owner.import_view.get(header, row) },
            .indexed => |header| if (indexed) .{ .indexed = owner.import_view.get(header, row) } else unreachable,
        },
    };

    defer if (frame.path_started) {
        _ = walk.paths.reset(.retain_capacity);
    };

    const project = walk.project;
    var specifiers: zx.memory.TextColumn = undefined;
    var exports: zx.memory.ReadColumn = undefined;
    var rows: Rows = undefined;
    var legacy: Legacy = undefined;

    if (completed == null) {
        const options = &project.options;
        const path = project.units[frame.active.index].path;

        frame.scope = frame.active.packageScope(options.package_scopes, path);
        frame.externals = frame.scope.externals(options.externals);
    }

    const has_legacy = frame.externals.len != 0 and switch (frame.item) {
        inline else => |item| item.kind == .function and item.nameCount() == 1,
    };

    if (has_legacy) {
        specifiers = zx.memory.borrowTextColumn("specifier", frame.externals);
        exports = zx.memory.borrowReadColumn(?[]const u8, "export_name", frame.externals);
        rows = .{ .items = @ptrCast(&specifiers), .length = specifiers.count };

        legacy = switch (frame.item) {
            inline else => |item| .{
                .specifiers = &rows,
                .exports = @ptrCast(&exports),
                .specifier = item.path,
                .local = item.nameAt(0).text,
            },
        };
    }

    const request: Input = .{
        .signature = walk.phase == .signature,
        .exported = switch (frame.item) {
            inline else => |item| item.exported,
        },
        .completed = completed,
        .cached = project.semantic_cache != null,
        .legacy = if (has_legacy) &legacy else null,
    };

    var arena = std.heap.ArenaAllocator.init(walk.project.arena.child_allocator);

    defer arena.deinit();

    var buffer: [256]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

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
        const native = frame.route.native.?;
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

        var arena = std.heap.ArenaAllocator.init(project.arena.child_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const selected = rule.executeIn(scratch.allocator(), &request) catch |err| return owner.executionError(err);

        if (!selected.valid) return project.reporter.fail(.module, span, "native import names must be nonempty UTF-8 strings");

        const id = selected.id orelse return error.OutOfMemory;

        if (selected.append) |names| {
            const allocator = project.allocator;
            const specifier = try allocator.dupe(u8, names.specifier);

            errdefer allocator.free(specifier);

            const import_name = try allocator.dupe(u8, names.import_name);

            errdefer allocator.free(import_name);

            const owned_identity = if (names.identity) |value| try allocator.dupe(u8, value) else null;

            errdefer if (owned_identity) |value| allocator.free(value);

            try project.native_modules.append(allocator, .{
                .specifier = specifier,
                .identity = owned_identity,
                .import_name = import_name,
            });
        }

        if (selected.verified) |reset| {
            project.verified.functions = @intCast(reset.functions);
            project.verified.native = reset.native;
        }

        return @fromBackingInt(id);
    }
    pub fn registerNative(frame: *Frame) zx.Error!u32 {
        const native = frame.route.native.?;

        const span = switch (frame.item) {
            inline else => |item| item.span,
        };

        const id = try register(frame.walk.project, native.specifier, native.identity, native.module, span);

        return @backingInt(id);
    }
    pub fn loadNative(frame: *Frame, row: u32) zx.Error!void {
        const span = switch (frame.item) {
            inline else => |item| item.span,
        };

        const loader = @import("../../../native.zig");
        const loaded = try loader.deliver(frame.walk.project, frame.route.native.?, @fromBackingInt(row), span);

        frame.imported = .{ .exports = loaded.exports, .members = loaded.members };
    }
    pub fn restoreNative(frame: *Frame, row: u32) zx.Error!void {
        const loaded = try frame.walk.project.loadCachedNative(frame.route.native.?, @fromBackingInt(row), frame.itemSpan());

        frame.imported = .{ .exports = loaded.exports, .members = loaded.members };
    }
    pub fn rememberNative(frame: *Frame, row: u32) error{OutOfMemory}!void {
        const project = frame.walk.project;
        const key = project.native_modules.at(row).key();

        try project.native_units.put(project.allocator, key, .{ .exports = frame.imported.exports, .members = frame.imported.members });
    }
    pub fn bindLegacy(frame: *Frame, row: u64, name: []const u8, namespace: ?[]const u8) zx.Error!void {
        const project = frame.walk.project;
        const entry_row = &frame.externals[@intCast(row)];
        const span = frame.itemSpan();
        const id = try register(project, entry_row.specifier, entry_row.identity, entry_row.implementation.module, span);
        var function = try @import("../../../external.zig").deliver(project, entry_row, id, span);
        const allocator = project.allocator;
        const imports = &frame.active.imports;

        try imports.ensureUnusedCapacity(allocator, 1);

        const owned_name = try allocator.dupe(u8, name);

        errdefer allocator.free(owned_name);

        if (namespace) |label| {
            if (frame.legacy_namespace == null) frame.legacy_namespace = try allocator.dupe(u8, label);
        }

        function.name = owned_name;
        function.namespace = frame.legacy_namespace;

        imports.appendAssumeCapacity(function);
    }
    pub fn loadLibrary(frame: *Frame) zx.Error!void {
        const target = frame.resolved.target.compiled;

        const span = switch (frame.item) {
            inline else => |item| item.span,
        };

        const project = frame.walk.project;

        frame.imported = try project.loadCompiled(project.units[frame.active.index].path, target, span);
    }
    pub fn bind(frame: *Frame, target: anytype, signature: bool, exported: bool) zx.Error!void {
        const project = frame.walk.project;
        const active = frame.active;
        var deferred: [1]Signature = undefined;

        const imported: Imported = switch (target.kind) {
            .Source => Project.importedSource(frame.sourceUnit(target.row.?), frame.walk.phase),
            .Deferred => result: {
                const path = try project.allocator.dupe(u8, frame.resolved.target.source);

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
            .Compiled => .{ .compiled = frame.resolved.target.compiled },
            .Native => .native,
            .External => .external,
            .Intrinsic => .intrinsic,
            .Deferred => unreachable,
        };

        const identity = if (target.kind == .Native) frame.route.native.?.key() else null;

        return switch (frame.item) {
            inline else => |item| frame.walk.project.rememberImport(frame.active, item, dependency, identity),
        };
    }
};
