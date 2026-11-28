const std = @import("std");
const zx = @import("zx");
const owner = @import("../../../project.zig");
const load = @import("../load.zig");
const input = @import("../../../module_input.zig");
const indexed = @import("../../../parse_cache.zig").indexed_enabled;
const Loading = @import("../../load/host.zig");
const Target = @import("../../target/host.zig");
const binding = @import("frame.zig").Delivery;
const entry = @import("generated_project_import_delivery");
const State = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const Effect = std.meta.Child(State);
const Self = @This();

const Item = union(enum) {
    native: @TypeOf(owner.import_view.get(@as(zx.syntax.header.Native, undefined), 0)),
    indexed: if (indexed) @TypeOf(owner.import_view.get(@as(input.Indexed, undefined).header(), 0)) else void,
};

walk: *load.Walk,
active: *owner.LoadFrame,
item: Item,
scope: Target.Scope = undefined,
route: Loading.Route = undefined,
duplicate: zx.ast.Name = undefined,
resolved: Target.Resolved = undefined,
imported: owner.Imported = undefined,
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
            frame.snapshot.route = zx.columns.view(std.meta.Child(@FieldType(Effect, "route")), try frame.selectRoute());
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
        .RememberNative => return binding.rememberNative(frame, effect.native_row.?),
        .BindLegacy => return binding.bindLegacy(frame),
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
    const path = project.units[self.active.index].path;

    self.scope = self.active.packageScope(options.package_scopes, path);

    const scoped = self.scope.nativeInterfaces(options.native_interfaces);
    const externals = self.scope.externals(options.externals);
    var decision: Loading.DeliveryRoute = undefined;

    const result = switch (self.item) {
        inline else => |item| try Loading.route(project.arena.child_allocator, &self.active.imported_names, options.internal_modules, scoped, externals, item, &decision),
    };

    switch (result) {
        .duplicate => |name| self.duplicate = name,
        .selected => |route| self.route = route,
    }

    return decision;
}

fn rejectRoute(self: *Self, route: anytype, message: []const u8) error{InvalidSource}!void {
    const reporter = self.walk.project.reporter;

    if (route == .DuplicateBinding) return @errorCast(reporter.fail(.name, self.duplicate.span, message));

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

pub fn run(walk: *load.Walk, row: usize, completed: ?u64) zx.Error!?u64 {
    const Input = std.meta.Child(entry.Input);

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

    const request: Input = .{
        .signature = walk.phase == .signature,
        .exported = switch (frame.item) {
            inline else => |item| item.exported,
        },
        .completed = completed,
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
    const Native = @import("../native.zig");
    const ModuleRecord = @import("../../../module_record.zig");
    const Project = @import("../../../project.zig").Project;
    const Imported = @import("../../../project.zig").Imported;
    const Signature = @import("../../../source_signature.zig").Member;

    pub fn reuseNative(frame: *Frame) bool {
        const project = frame.walk.project;
        const native = frame.route.interface.native;
        const key = native.key();
        const unit = project.native_units.get(key) orelse return false;

        frame.imported = .{ .exports = unit.exports, .members = unit.members };

        return true;
    }
    pub fn registerNative(frame: *Frame) zx.Error!u32 {
        const native = frame.route.interface.native;

        const span = switch (frame.item) {
            inline else => |item| item.span,
        };

        const id = try Native.register(frame.walk.project, native.specifier, native.identity, native.module, span);

        return @backingInt(id);
    }
    pub fn loadNative(frame: *Frame, row: u32) zx.Error!void {
        const span = switch (frame.item) {
            inline else => |item| item.span,
        };

        const loaded = try Native.load(frame.walk.project, frame.route.interface.native, @fromBackingInt(row), span);

        frame.imported = .{ .exports = loaded.exports, .members = loaded.members };
    }
    pub fn rememberNative(frame: *Frame, row: u32) error{OutOfMemory}!void {
        const project = frame.walk.project;
        const key = project.native_modules.at(row).key();

        try project.native_units.put(project.allocator, key, .{ .exports = frame.imported.exports, .members = frame.imported.members });
    }
    pub fn bindLegacy(frame: *Frame) zx.Error!void {
        const project = frame.walk.project;
        const externals = frame.scope.externals(project.options.externals);
        const first = frame.route.interface.legacy;

        switch (frame.item) {
            inline else => |item| try @import("../legacy.zig").bind(project, externals, first, item, &frame.active.imports),
        }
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
            .Intrinsic => .{ .exports = &.{}, .members = &@import("../../../intrinsic.zig").exports },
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

        const identity = if (target.kind == .Native) frame.route.interface.native.key() else null;

        return switch (frame.item) {
            inline else => |item| frame.walk.project.rememberImport(frame.active, item, dependency, identity),
        };
    }
};
