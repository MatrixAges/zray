const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const History = @import("../../history.zig");
const Reuse = @import("../reuse.zig");
const State = @import("../state.zig");
const compare = frontend.compare_ir;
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
    var borrowed: AlignmentColumns = undefined;
    var types: std.meta.Child(@FieldType(Analysis, "alignment")) = undefined;
    var edges_input: std.meta.Child(@FieldType(Analysis, "dependencies")) = undefined;
    var functions_input: std.meta.Child(@FieldType(Analysis, "functions")) = undefined;
    const Comparison = std.meta.Child(@typeInfo(@FieldType(Analysis, "comparison")).optional.child);
    const Link = std.meta.Child(@FieldType(Comparison, "link"));
    const Range = std.meta.Child(@FieldType(Comparison, "functions"));
    var comparison_input: Comparison = undefined;
    var link_views: LinkColumns(Link) = undefined;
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

    const result = rule.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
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
        inline for (.{ &self.types, &self.origins }, .{ &state.types.items, &state.types.origins.items }) |lengths, table| {
            inline for (@typeInfo(@TypeOf(table.*)).@"struct".field_names, lengths) |name, *length| length.* = @field(table, name).items.len;
        }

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
    var borrowed: AlignmentColumns = undefined;
    const types = borrowed.project(state, retained, &std.mem.zeroes(History.Checkpoint), boundary, &storage.extent);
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

    const result = rule.executeIn(scratch.allocator(), input) catch |err| switch (err) {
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

const AlignmentColumns = struct {
    const Start = std.meta.Child(@import("generated_rx_mixed_history_start").Input);
    const Earlier = std.meta.Child(@typeInfo(@FieldType(Start, "earlier")).optional.child);
    const Input = std.meta.Child(@FieldType(Earlier, "alignment"));
    const Pair = std.meta.Child(@FieldType(Input, "columns"));
    const View = std.meta.Child(@FieldType(Pair, "left"));
    const AlignmentExtent = std.meta.Child(@FieldType(Input, "extent_left"));
    left: ViewColumns,
    right: ViewColumns,
    left_view: View,
    right_view: View,
    left_extent: AlignmentExtent,
    pair: Pair,
    pub fn project(self: *AlignmentColumns, state: *const State, previous: *const History.Retained, start: *const History.Checkpoint, earlier: *const History.Checkpoint, current: *const AlignmentExtent) Input {
        const starts = .{ start.types, start.origins };

        self.left = borrow(.{ previous.types, previous.origins }, starts, .{ earlier.types, earlier.origins });
        self.right = borrow(.{ state.types.items.view(), state.types.origins.items.view() }, starts, null);
        self.left_view = self.left.view(View);
        self.right_view = self.right.view(View);
        self.left_extent = extent(AlignmentExtent, earlier);
        self.pair = .{ .left = &self.left_view, .right = &self.right_view, .masks = &.{} };

        return .{ .extent_left = &self.left_extent, .extent_right = current, .columns = &self.pair };
    }
};

fn extent(comptime Target: type, value: *const History.Checkpoint) Target {
    return .{
        .functions = value.functions,
        .native_modules = value.native_modules,
        .initializers = value.initializers,
        .libraries = value.libraries,
    };
}

const ViewColumns = struct {
    words: [7][]const u8,
    text: [6][]const []const u8,
    fn view(self: *const ViewColumns, comptime Target: type) Target {
        return .{ .words = &self.words, .tags = &.{}, .options = &.{}, .text = &self.text };
    }
};

fn borrow(tables: anytype, start: anytype, end: ?@TypeOf(start)) ViewColumns {
    var result: ViewColumns = undefined;
    comptime var word = 0;
    comptime var text = 0;

    inline for (tables, 0..) |table, table_index| {
        inline for (@typeInfo(@TypeOf(table)).@"struct".field_names, 0..) |field, index| {
            const rows = @field(table, field);
            const limit = if (end) |counts| counts[table_index][index] else rows.len;
            const values = rows[start[table_index][index]..limit];

            switch (std.meta.Elem(@TypeOf(values))) {
                u8, u32 => {
                    result.words[word] = std.mem.sliceAsBytes(values);
                    word += 1;
                },
                []const u8 => {
                    result.text[text] = values;
                    text += 1;
                },
                else => @compileError("unsupported history column"),
            }
        }
    }

    comptime {
        if (word != @typeInfo(@FieldType(ViewColumns, "words")).array.len or text != @typeInfo(@FieldType(ViewColumns, "text")).array.len) {
            @compileError("history comparison does not cover all columns");
        }
    }

    return result;
}

const memory = @import("zx").memory;
const Finished = @import("../state.zig").Finished;
const Surface = frontend.project.artifact.source_link.Surface;
const Initializer = std.meta.Elem(@FieldType(Surface, "store_initializers"));
const little_endian = @import("builtin").target.cpu.arch.endian() == .little;

fn LinkColumns(comptime Link: type) type {
    const Ports = std.meta.Child(@FieldType(Link, "ports"));
    const Exports = std.meta.Child(@FieldType(Link, "exports"));
    const Initializers = std.meta.Child(@FieldType(Link, "initializers"));
    const Members = std.meta.Child(@FieldType(Link, "members"));
    const Constants = std.meta.Child(@FieldType(Link, "constants"));

    return struct {
        left: Side,
        right: Side,
        ports: Ports,
        exports: Exports,
        initializers: Initializers,
        members: Members,
        constants: Constants,
        const Side = struct {
            exports: memory.NamedRows,
            member_rows: frontend.project.FunctionImport.Columns,
            constant_rows: frontend.ConstantRows,
            port: std.meta.Child(@FieldType(Ports, "left")),
            initializers: std.meta.Child(@FieldType(Initializers, "left")),
            members: std.meta.Child(@FieldType(Members, "left")),
            constants: std.meta.Child(@FieldType(Constants, "left")),
            fn bind(self: *Side, surface: *const Surface, function: ?u32) void {
                self.exports = memory.borrowNamedRows("type_id", surface.exports);
                self.member_rows = frontend.project.FunctionImport.borrowColumns(surface.members);
                self.constant_rows = frontend.ConstantRows.borrow(surface.constant_exports);

                self.port = .{
                    .function = function,
                    .input_type = @backingInt(surface.input_type),
                    .output_type = @backingInt(surface.output_type),
                };

                self.initializers = .{
                    .data = std.mem.sliceAsBytes(surface.store_initializers),
                    .count = surface.store_initializers.len,
                };

                self.members = self.member_rows.bind(@TypeOf(self.members));
                self.constants = self.constant_rows.view(@TypeOf(self.constants));
            }
        };
        pub fn bind(self: *@This(), current: *const Finished, previous: *const Finished, row: usize) Link {
            const left = current.getAssumePresent(row);
            const right = previous.getAssumePresent(row);

            self.left.bind(left, current.functions[row]);
            self.right.bind(right, previous.functions[row]);

            self.ports = .{ .left = &self.left.port, .right = &self.right.port };

            self.exports = .{
                .left = @ptrCast(&self.left.exports),
                .right = @ptrCast(&self.right.exports),
                .left_count = self.left.exports.count,
                .right_count = self.right.exports.count,
                .shared = left.exports.ptr == right.exports.ptr,
            };

            self.initializers = .{
                .left = &self.left.initializers,
                .right = &self.right.initializers,
                .stride = @sizeOf(Initializer),
                .identity_offset = @offsetOf(Initializer, "identity"),
                .function_id = @offsetOf(Initializer, "function"),
                .schema_version = @offsetOf(Initializer, "schema_version"),
                .little_endian = little_endian,
                .shared = left.store_initializers.ptr == right.store_initializers.ptr,
                .identity = false,
                .function_prefix = null,
            };

            self.members = .{
                .left = &self.left.members,
                .right = &self.right.members,
                .shared = left.members.ptr == right.members.ptr,
            };

            self.constants = .{
                .left = &self.left.constants,
                .right = &self.right.constants,
                .shared = left.constant_exports.ptr == right.constant_exports.ptr,
            };

            return .{
                .ports = &self.ports,
                .exports = &self.exports,
                .initializers = &self.initializers,
                .members = &self.members,
                .constants = &self.constants,
            };
        }
    };
}
