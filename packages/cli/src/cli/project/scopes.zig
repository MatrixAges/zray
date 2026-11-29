const std = @import("std");
const compiler = @import("compiler");
const model = @import("../../package/manifest/model.zig");
const Inputs = @import("watch_inputs").Inputs;
const State = @import("scopes/state.zig");
const rule = @import("cli_source").native_scope_load;
const memory = @import("zx").memory;
const name_workspace_size = 1024;
pub const NativeSettings = State.NativeSettings;
pub const Result = State.Result;
const Registry = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    state: *State,
    store_0: *Registry,
    store_1: *State.Publication,
    pub fn commit(self: *StoreHost, pending: anytype) std.mem.Allocator.Error!void {
        if (pending.store_0) |next| self.store_0.* = next;

        if (pending.store_1) |next| {
            try self.state.publish(next);

            self.store_1.* = next;

            self.state.finishScope();
        }
    }
};

pub fn load(io: std.Io, allocator: std.mem.Allocator, scopes: []compiler.project.PackageScope, manifests: []const model.Manifest, owner: usize, inputs: ?*Inputs) !Result {
    var state: State = .{
        .io = io,
        .allocator = allocator,
        .inputs = inputs,
        .scopes = scopes,
        .manifests = manifests,
        .entry_root = scopes[owner].root,
    };

    defer state.close();

    var buffer: [name_workspace_size]u8 = undefined;
    var first = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var scratch = std.heap.ArenaAllocator.init(first.allocator());
    var active: memory.ArenaScope = .{ .active = scratch.allocator() };

    defer scratch.deinit();

    state.workspace = .{
        .externals = &state.external_rows,
        .external_modules = @ptrCast(&state.external_modules),
        .interfaces = &state.interface_rows,
        .modules = &state.module_rows,
        .library = &state.compiled_view,
        .sources = &state.module_sources,
        .aliases = &state.alias_rows,
    };

    var publication: State.Publication = &.{ .paths = &.{}, .settings = &.{}, .modules = &.{} };
    var registry: Registry = &.{ .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
    var host: StoreHost = .{ .state = &state, .store_0 = &registry, .store_1 = &publication };

    var input: std.meta.Child(rule.Input) = .{
        .phase = .Next,
        .waiting = false,
        .count = scopes.len,
        .row = 0,
        .status = .Valid,
        .workspace = &state.workspace,
        .window = null,
        .interface_row = 0,
        .interfaces = &.{},
        .source = null,
        .path = null,
        .declarations = null,
        .binding = null,
    };

    const status = run: while (true) {
        const step = rule.executeIn(active.allocator(), &input, &host) catch |err| {
            if (err == error.Overflow or err == error.IntegerOverflow) return error.OutOfMemory;

            return err;
        };

        input = step.*;
        input.waiting = false;

        switch (input.phase) {
            .Open => input.window = try state.openNativeScope(active.allocator(), input.row),
            .Artifact => try state.openNativeScopeArtifact(input.path.?),
            .Read => input.source = try state.readNativeScopeInterface(active.allocator(), input.interface_row, input.path.?),
            .FinishDeclarations => {
                const plan = input.declarations.?;

                try state.finishNativeScopeDeclarations(plan.declarations, plan.externals, plan.bindings, plan.names);
            },
            .Done => break :run input.status,
            .Next, .Interfaces, .Bind => unreachable,
        }
    };

    switch (status) {
        .Valid => return state.take(manifests[owner]),
        .InvalidSpecifier => return error.InvalidSpecifier,
        .InvalidExternalSpecifier => return error.InvalidExternalSpecifier,
        .InvalidNativeInterfacePath => return error.InvalidNativeInterfacePath,
        .InvalidNativeModule => return error.InvalidNativeModule,
        .ReservedNativeModule => return error.ReservedNativeModule,
        .DuplicateNativeModule => return error.DuplicateNativeModule,
        .UnknownNativeDependency => return error.UnknownNativeDependency,
        .ConflictingNativeAbiAlias => return error.ConflictingNativeAbiAlias,
        .UnknownNativeAbiAlias => return error.UnknownNativeAbiAlias,
    }
}
