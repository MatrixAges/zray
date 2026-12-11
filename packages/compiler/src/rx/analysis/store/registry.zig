const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const Store = @import("../store.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Signatures = @import("../project/signatures.zig").SignatureIndex;
const Contract = @import("../module.zig").Contract;
const Imports = @import("../project/prepare.zig").TypeImports;
pub const Data = struct { definitions: []Store.Definition, context: frontend.Context };
pub const Value = union(enum) { data: Data, diagnostic: target.Diagnostic };

pub fn loadSignatures(allocator: std.mem.Allocator, sources: []const rx.ModuleSource, context: frontend.Context, edges: []const []const Graph.Edge, signatures: Signatures) rx.HostError!Value {
    return loadSignaturesIn(allocator, allocator, sources, context, edges, signatures);
}

pub fn loadSignaturesIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, sources: []const rx.ModuleSource, context: frontend.Context, edges: []const []const Graph.Edge, signatures: Signatures) rx.HostError!Value {
    if (sources.len == 0) return .{ .data = .{ .definitions = &.{}, .context = context } };

    var data: Data = .{ .definitions = try allocator.alloc(Store.Definition, sources.len), .context = context };
    var values = std.heap.ArenaAllocator.init(backing);

    defer values.deinit();

    var issue: ?target.Diagnostic = null;

    for (sources, edges, 0..) |source, source_edges, row| {
        const aliases = Imports.collect(allocator, values.allocator(), source, source_edges, signatures, data.context.types.kinds, &issue) catch |err| switch (err) {
            error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
            error.InvalidFlow => return .{ .diagnostic = issue.? },
        };

        const result = try Store.analyzeWithValues(allocator, backing, .{
            .owner = source.path,
            .node = source.node,
            .types = data.context.types,
            .nominal_types = data.context.nominal_types,
            .native_modules = data.context.native_modules,
            .aliases = aliases.types,
        }, aliases.values);

        if (result == .diagnostic) return .{ .diagnostic = result.diagnostic };

        data.definitions[row] = result.definition;
        data.context.types = result.definition.types;
        _ = values.reset(.retain_capacity);
    }

    return .{ .data = data };
}

pub fn publish(allocator: std.mem.Allocator, definitions: []Store.Definition, contract: *const Contract, retained: bool) std.mem.Allocator.Error![]Store.Definition {
    if (definitions.len == 0) return definitions;

    const published = if (retained) try allocator.dupe(Store.Definition, definitions) else definitions;

    for (published) |*definition| {
        const objects = if (retained) try allocator.dupe(Store.Object, definition.objects) else definition.objects;

        definition.types = contract.types;
        definition.objects = objects;

        for (objects) |*object| {
            object.initial.types = contract.types;
            object.initial.native_modules = contract.native_modules;
        }
    }

    return published;
}
