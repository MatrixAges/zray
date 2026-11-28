const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const rx = @import("rx");
const Finished = @import("state.zig").Finished;
const State = @import("state.zig");
const generated = @import("rx_options").generated_graph;
const Source = enum { ZX, RX, Store };
pub const Action = enum { Skip, MissingSignature, AnalyzeZX, LowerRX };

pub fn run(comptime rule: type, backing: std.mem.Allocator, input: *const std.meta.Child(rule.Input), host: anytype) State.Error!void {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    return rule.executeIn(scratch.allocator(), input, host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        error.InvalidSourceGraph => error.InvalidSourceGraph,
        else => unreachable,
    };
}

pub fn effect(comptime rule: type) type {
    return std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
}

pub fn snapshot(comptime Store: type) std.meta.Child(Store) {
    return .{
        .step = .OpenZX,
        .checked = null,
        .entry = null,
        .message = null,
        .ready = false,
        .declared = false,
        .slots = 0,
    };
}

pub fn admitSeed(state: *const State, index: usize) Action {
    const source: Source = switch (state.graph.sources.at(index)) {
        .zx => .ZX,
        .rx => .RX,
        .store => .Store,
    };

    const signature = if (source == .ZX) state.signature_indices[index] else 0;

    return switch (source) {
        .ZX => if (signature == 0) .MissingSignature else if (signature < 0) .Skip else .AnalyzeZX,
        .RX => .LowerRX,
        .Store => .Skip,
    };
}

pub fn accept(state: *const State, original_native_modules: usize, original_initializers: usize, original_functions: usize, lowered_functions: ?usize) bool {
    if (comptime generated) {
        const rule = @import("generated_rx_mixed_body_accept");
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const input: std.meta.Child(rule.Input) = .{
            .native_modules = state.native_modules.count(),
            .original_native_modules = original_native_modules,
            .initializers = state.initializers.items.len,
            .original_initializers = original_initializers,
            .functions = if (lowered_functions != null) state.functions.count() else original_functions,
            .original_functions = original_functions,
            .lowered_functions = if (lowered_functions) |count| count else null,
        };

        return @import("zx").columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;
    }

    if (state.native_modules.count() != original_native_modules or state.initializers.items.len != original_initializers) return false;

    return if (lowered_functions) |count| count == original_functions or state.functions.count() == original_functions else true;
}

const SourceLink = frontend.project.artifact.source_link;
const Boundary = struct { functions: usize, types: usize };

pub fn link(state: *State, body: *const SourceLink.Input, prepared: Boundary, flow_location: ?rx.ast.Location, destination: Finished.Destination) State.Error!void {
    const current: Boundary = .{ .functions = state.functions.count(), .types = state.types.items.count() };
    const body_functions = body.program.functions.count();
    const source = flow_location == null;

    const publication: SourceLink.Body = .{
        .input = body,
        .destination = state.destination(),
        .output = destination.value,
        .prefix = prepared.functions,
        .verified = state.verified,
        .shared_initializers = state.initializers.items,
    };

    const location = flow_location orelse rx.ast.Location{ .offset = 0, .line = 1, .column = 1 };

    const Plan = struct {
        replace_prefix: bool,
        prefix: ?usize,
        share_initializers: bool,
        message: []const u8,
    };

    const plan: Plan = if (comptime generated) generated_plan: {
        const rule = @import("generated_rx_mixed_body_link");

        const input: std.meta.Child(rule.Input) = .{
            .source = source,
            .boundary = &.{
                .prepared = &.{ .functions = prepared.functions, .types = prepared.types },
                .current = &.{ .functions = current.functions, .types = current.types },
                .body_functions = body_functions,
            },
        };

        var scratch = std.heap.FixedBufferAllocator.init(&.{});

        const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        break :generated_plan .{
            .replace_prefix = result.replace_prefix,
            .prefix = if (result.type_prefix) |value| @intCast(value) else null,
            .share_initializers = result.shared_initializers,
            .message = result.message,
        };
    } else .{
        .replace_prefix = body_functions == prepared.functions,
        .prefix = if (current.functions == prepared.functions and current.types == prepared.types) null else prepared.types,
        .share_initializers = source,
        .message = if (source) "source module body cannot be linked to its shared compilation context" else "RX module body cannot be linked to its shared compilation context",
    };

    const initializers = if (plan.share_initializers) publication.shared_initializers else body.store_initializers;

    state.verified = try publication.link(plan.replace_prefix, plan.prefix, initializers) orelse return state.fail(location, plan.message);

    if (destination.present) |cell| cell.* = true;
}
