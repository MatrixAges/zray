const std = @import("std");
const zx = @import("zx");
const History = @import("../../history.zig");
const Reuse = @import("../reuse.zig");
const State = @import("../state.zig");
const alignment = @import("alignment.zig");
const compare = @import("frontend").compare_ir;
const link_columns = @import("link_columns.zig");
const columns = @import("../../history/columns.zig");
const Checkpoint = History.Checkpoint;

pub fn analyzed(reuse: *Reuse, state: *State, owner: *History.History, index: usize, position: usize) std.mem.Allocator.Error!void {
    const rule = @import("generated_rx_mixed_history_record");
    const Input = std.meta.Child(rule.Input);
    const Analysis = std.meta.Child(@typeInfo(@FieldType(Input, "analysis")).optional.child);
    const before = &reuse.boundaries[position];
    const after = &reuse.boundaries[position + 1];
    var storage: CaptureStorage = undefined;
    const capture = storage.bind(state);
    var borrowed: alignment.Borrowed = undefined;
    var types: std.meta.Child(@FieldType(Analysis, "alignment")) = undefined;
    var edges_input: std.meta.Child(@FieldType(Analysis, "dependencies")) = undefined;
    var functions_input: std.meta.Child(@FieldType(Analysis, "functions")) = undefined;
    const Comparison = std.meta.Child(@typeInfo(@FieldType(Analysis, "comparison")).optional.child);
    const Link = std.meta.Child(@FieldType(Comparison, "link"));
    const Range = std.meta.Child(@FieldType(Comparison, "functions"));
    var comparison_input: Comparison = undefined;
    var link_views: link_columns.Columns(Link) = undefined;
    var link: Link = undefined;
    var functions: Range = undefined;
    const prior = if (reuse.aligned) reuse.previous else null;

    const analysis: Analysis = if (prior) |previous| block: {
        const earlier = previous.boundaries[position..][0..2];
        const edges = state.graph.source_dependencies.?;

        types = borrowed.project(state, previous, before, &earlier[1], &storage.extent);

        edges_input = .{
            .dependencies = edges.targets,
            .redone = reuse.redone,
            .first = edges.starts[index],
            .end = edges.ends[index],
        };

        functions_input = .{
            .first = before.functions,
            .previous_first = earlier[0].functions,
            .linked = state.finished.present[index] and previous.finished.present[index],
            .store = state.graph.sources.at(index) == .store,
        };

        if (functions_input.linked) {
            link = link_views.bind(&state.finished, &previous.finished, index);
            functions = compare.range(Range, &previous.functions, &state.functions, before.functions, @intCast(storage.extent.functions));
            comparison_input = .{ .link = &link, .functions = &functions };
        }

        break :block .{
            .alignment = &types,
            .compiled_dependency = state.graph.modules.items(.compiled_dependency)[index],
            .dependencies = &edges_input,
            .functions = &functions_input,
            .comparison = if (functions_input.linked) &comparison_input else null,
        };
    } else undefined;

    const input: Input = .{
        .capture = &capture,
        .target = &.{
            .analyzed = owner.analyzed,
            .aligned = reuse.aligned,
        },
        .analysis = if (prior != null) &analysis else null,
    };

    var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer arena.deinit();

    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    publishCheckpoint(after, result.checkpoint);

    const recorded = result.recorded;
    owner.analyzed = @intCast(recorded.analyzed);
    reuse.redone[index] = recorded.redone;
    reuse.aligned = recorded.aligned;
}

const StartInput = std.meta.Child(@import("generated_rx_mixed_history_start").Input);
const Capture = std.meta.Child(@FieldType(StartInput, "capture"));
const Extent = std.meta.Child(@FieldType(Capture, "extent"));

const CaptureStorage = struct {
    types: [@typeInfo(@FieldType(Checkpoint, "types")).array.len]u64,
    origins: [@typeInfo(@FieldType(Checkpoint, "origins")).array.len]u64,
    extent: Extent,
    pub fn bind(self: *CaptureStorage, state: *State) Capture {
        self.types = columns.measureAs(u64, &state.types.items);
        self.origins = columns.measureAs(u64, &state.types.origins.items);

        self.extent = .{
            .functions = state.functions.count(),
            .native_modules = state.native_modules.count(),
            .initializers = state.initializers.items.len,
            .libraries = state.libraries.count(),
        };

        return .{ .types = &self.types, .origins = &self.origins, .extent = &self.extent };
    }
};

pub fn begin(state: *State, previous: ?*const History.Retained, shape: *const [32]u8, initial: *History.Checkpoint) std.mem.Allocator.Error!bool {
    var storage: CaptureStorage = undefined;
    const capture = storage.bind(state);
    const retained = previous orelse return checkStart(state.scratch.child_allocator, initial, &.{ .capture = &capture, .earlier = null });
    const boundary = &retained.boundaries[0];
    const checkpoint = columns.words(std.mem.asBytes(boundary));
    const earlier = &retained.derived.dependencies;
    const current = &state.graph;
    const earlier_paths = earlier.modules.items(.path);
    const current_paths = current.modules.items(.path);
    var borrowed: alignment.Borrowed = undefined;
    const types = borrowed.project(state, retained, &History.Checkpoint.zero, boundary, &storage.extent);
    const Earlier = std.meta.Child(@typeInfo(@FieldType(StartInput, "earlier")).optional.child);
    const Range = std.meta.Child(@FieldType(Earlier, "functions"));
    const functions = compare.range(Range, &retained.functions, &state.functions, 0, @intCast(storage.extent.functions));

    return checkStart(state.scratch.child_allocator, initial, &.{
        .capture = &capture,
        .earlier = &.{
            .inputs = &.{
                .earlier = &retained.shape,
                .current = shape,
                .earlier_count = earlier_paths.len,
                .current_count = current_paths.len,
            },
            .checkpoint = @ptrCast(&checkpoint),
            .graph = &.{
                .earlier_order = std.mem.sliceAsBytes(earlier.order),
                .current_order = std.mem.sliceAsBytes(current.order),
                .earlier_paths = earlier_paths,
                .current_paths = current_paths,
                .shared_paths = earlier_paths.ptr == current_paths.ptr,
            },
            .alignment = &types,
            .functions = &functions,
        },
    });
}

fn checkStart(backing: std.mem.Allocator, target: *History.Checkpoint, input: *const StartInput) std.mem.Allocator.Error!bool {
    const rule = @import("generated_rx_mixed_history_start");
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const result = rule.executeValue(scratch.allocator(), input) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    publishCheckpoint(target, result.checkpoint);

    return result.aligned;
}

fn publishCheckpoint(target: *Checkpoint, words: []const u64) void {
    const destination = std.mem.bytesAsSlice(usize, std.mem.asBytes(target));

    for (destination, words) |*slot, value| slot.* = @intCast(value);
}
