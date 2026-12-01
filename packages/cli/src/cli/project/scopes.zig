const std = @import("std");
const compiler = @import("compiler");
const Inputs = @import("watch_inputs").Inputs;
const State = @import("scopes/state.zig");
const rule = @import("cli_source").native_scope_load;
const memory = @import("zx").memory;
pub const NativeSettings = State.NativeSettings;
pub const Result = State.Result;

fn emptyRegistry(comptime Pointer: type) std.meta.Child(Pointer) {
    return .{ .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
}

pub fn load(io: std.Io, allocator: std.mem.Allocator, scopes: []compiler.project.PackageScope, manifests: []const *const State.Manifest, owner: usize, inputs: ?*Inputs) !Result {
    var state: State = .{
        .io = io,
        .allocator = allocator,
        .inputs = inputs,
        .scopes = scopes,
        .manifests = manifests,
    };

    defer state.close();

    const execution = Inputs.executionAllocator(inputs, allocator);
    const observation = if (inputs) |tracked| tracked.context() else undefined;
    var host = try Inputs.StoreHost(rule, emptyRegistry).init(execution, inputs);
    const roots = memory.borrowTextColumn("root", scopes);
    const initial = @import("cli_source").initial_native_scope;

    var input = (try initial.executeIn(allocator, &.{
        .roots = @ptrCast(&roots),
        .manifests = manifests,
        .entry_root = scopes[owner].root,
        .registration = if (inputs != null) &observation else null,
    })).*;

    const status = run: while (true) {
        const step = rule.executeIn(execution, &input, &host, io) catch |err| {
            if (err == error.Overflow or err == error.IntegerOverflow) return error.OutOfMemory;

            return err;
        };

        input = step.*;
        input.waiting = false;

        switch (input.phase) {
            .Artifact => input.library = try state.openNativeScopeArtifact(input.window.?.scope.owner, input.path.?),
            .Done => break :run input.status,
            .Next, .Open, .Interfaces, .Bind => unreachable,
        }
    };

    switch (status) {
        .Valid => return state.take(owner, input.published),
        inline else => |failure| return @field(anyerror, @tagName(failure)),
    }
}
