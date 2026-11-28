const std = @import("std");
const frontend = @import("frontend");
const Graph = @import("../source_graph/model.zig").Graph;
const Sources = @import("../source_graph/model.zig").Sources;
const Module = frontend.project.signature_project.Module;
const Index = frontend.project.source_index.Map;
const Self = @This();
const generated = @import("rx_options").generated_graph;
const bulk_index = generated and @bitSizeOf(usize) == 64 and @alignOf(usize) >= @alignOf(u64) and @hasField(Index, "keys");

graph: Graph,
modules: []const Module,
indices: []const i64,
forwards: []const u64,
pub fn init(allocator: std.mem.Allocator, graph: Graph, modules: []const Module, paths: *const Index) std.mem.Allocator.Error!Self {
    if (comptime bulk_index) {
        if (modules.len != 0) {
            const indexed = try publishIndex(allocator, modules, paths, graph.sources);

            return .{ .graph = graph, .modules = modules, .indices = @ptrCast(indexed.indices), .forwards = indexed.forwards };
        }
    }

    const indices = try allocator.alloc(i64, graph.sources.zx_count);

    @memset(indices, 0);

    const forwards = try publishSeed(allocator, graph.sources, modules, indices, paths);

    return .{ .graph = graph, .modules = modules, .indices = indices, .forwards = forwards };
}

const publish_rule = @import("generated_rx_publish_signature_index");

fn publishIndex(allocator: std.mem.Allocator, modules: []const Module, paths: *const Index, sources: Sources) std.mem.Allocator.Error!@typeInfo(@TypeOf(publish_rule.executeIn(undefined, undefined))).error_union.payload {
    const memory = @import("zx").memory;
    const Input = std.meta.Child(publish_rule.Input);
    const Signature = @FieldType(Module, "signature");
    const base = @offsetOf(Module, "signature");
    const word = @sizeOf(u64);
    const bytes = std.mem.sliceAsBytes(modules);
    const words = std.mem.bytesAsSlice(u64, bytes);
    const store = base + @offsetOf(Signature, "has_store");
    const deferred = base + @offsetOf(Signature, "has_deferred_source");
    const source = @divExact(@offsetOf(Module, "source_row"), word);
    const path_offset = base + @offsetOf(Signature, "deferred_source");

    comptime {
        if (@sizeOf(@FieldType(Module, "source_row")) != word or @alignOf(Module) < @alignOf(u64) or
            @sizeOf(@FieldType(Signature, "has_store")) != @sizeOf(u8) or
            @sizeOf(@FieldType(Signature, "has_deferred_source")) != @sizeOf(u8) or
            @FieldType(Signature, "deferred_source") != []const u8)
        {
            @compileError("Incompatible layout for borrowing source signature rows");
        }
    }

    const deferred_paths: memory.TextColumn = .{
        .bytes = bytes,
        .count = modules.len,
        .stride = @sizeOf(Module),
        .offset = path_offset,
    };

    const input_rows: std.meta.Child(@FieldType(Input, "modules")) = .{
        .count = modules.len,
        .sources = words[source..],
        .word_stride = @divExact(@sizeOf(Module), word),
        .byte_stride = @sizeOf(Module),
        .store = bytes[store..],
        .deferred = bytes[deferred..],
        .paths = @ptrCast(&deferred_paths),
    };

    const input: Input = .{
        .modules = &input_rows,
        .source_count = sources.zx_count,
        .forwarding = &.{
            .keys = paths.keys,
            .buckets = @ptrCast(&paths.buckets),
            .capacity = paths.buckets.len,
            .sources = &.{ .zx_count = sources.zx_count, .rx_end = sources.rx_end },
        },
    };

    return publish_rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}

fn publishSeed(allocator: std.mem.Allocator, sources: Sources, modules: []const Module, indices: []i64, paths: *const Index) std.mem.Allocator.Error![]const u64 {
    var forwards: []u64 = &.{};

    for (modules, 0..) |module, index| {
        const source = module.source_row;

        if (indices[source] != 0) continue;

        const number: i64 = @intCast(index + 1);

        indices[source] = if (module.signature.has_store) -number else number;

        if (module.signature.has_deferred_source) {
            if (forwards.len == 0) {
                forwards = try allocator.alloc(u64, modules.len);

                @memset(forwards, 0);
            }

            forwards[index] = forwardSeed(paths, module.signature.deferred_source, sources);
        }
    }

    return forwards;
}

fn forwardSeed(paths: *const Index, path: []const u8, sources: Sources) u64 {
    const target = sources.at(paths.get(path) orelse return std.math.maxInt(u64));

    return if (target == .rx) @as(u64, target.rx) + 1 else std.math.maxInt(u64);
}

/// Source signatures use one-based indices; a negative index identifies a Store setter.
pub fn indexAt(indices: []const i64, target: usize) ?usize {
    if (target >= indices.len) return null;

    const index = @abs(indices[target]);

    return if (index != 0) @intCast(index - 1) else null;
}
