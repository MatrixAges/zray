const std = @import("std");
const compiler = @import("compiler");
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
    reply: std.meta.Child(State.Publication) = undefined,
    pub fn commit(self: *StoreHost, pending: anytype) !void {
        if (pending.store_0) |next| self.store_0.* = next;

        if (pending.store_1) |next| {
            self.reply = next.*;
            self.reply.owned = try self.state.publish(next);
            self.store_1.* = &self.reply;

            self.state.finishScope();
        }
    }
};

pub fn load(io: std.Io, allocator: std.mem.Allocator, scopes: []compiler.project.PackageScope, manifests: []const *const State.Manifest, owner: usize, inputs: ?*Inputs) !Result {
    var state: State = .{
        .io = io,
        .allocator = allocator,
        .inputs = inputs,
        .scopes = scopes,
        .manifests = manifests,
    };

    defer state.close();

    var buffer: [name_workspace_size]u8 = undefined;
    var first = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var scratch = std.heap.ArenaAllocator.init(first.allocator());
    var active: memory.ArenaScope = .{ .active = scratch.allocator() };

    defer scratch.deinit();

    var publication: State.Publication = &.{ .owned = null, .row = 0, .declarations = null, .paths = &.{}, .settings = &.{}, .modules = &.{} };
    var registry: Registry = &.{ .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
    var host: StoreHost = .{ .state = &state, .store_0 = &registry, .store_1 = &publication };
    const roots = memory.borrowTextColumn("root", scopes);
    const initial = @import("cli_source").initial_native_scope;

    var input = (try initial.executeIn(active.allocator(), &.{
        .roots = @ptrCast(&roots),
        .manifests = manifests,
        .entry_root = scopes[owner].root,
    })).*;

    const status = run: while (true) {
        const step = rule.executeIn(active.allocator(), &input, &host) catch |err| {
            if (err == error.Overflow or err == error.IntegerOverflow) return error.OutOfMemory;

            return err;
        };

        input = step.*;
        input.waiting = false;

        switch (input.phase) {
            .Artifact => input.library = try state.openNativeScopeArtifact(input.window.?.scope.owner, input.path.?),
            .Read => input.source = try state.readNativeScopeInterface(active.allocator(), input.manifest.?.native_interfaces[@intCast(input.interface_row)], input.path.?),
            .Done => break :run input.status,
            .Next, .Open, .Interfaces, .Bind => unreachable,
        }
    };

    switch (status) {
        .Valid => return state.take(manifests[owner], input.published),
        inline else => |failure| return @field(anyerror, @tagName(failure)),
    }
}
