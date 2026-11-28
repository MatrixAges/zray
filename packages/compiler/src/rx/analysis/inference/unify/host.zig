const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Restriction = @import("../scalar.zig");
const execution = @import("../../project.zig").execution;
const merge_rule = @import("generated_rx_merge_unification");
const Merge = std.meta.Child(merge_rule.Input);
const View = std.meta.Child(@FieldType(Merge, "view"));
const Candidate = std.meta.Child(@FieldType(Merge, "candidate"));
const Stack = std.meta.Child(@FieldType(Merge, "stack"));
const Scalar = std.meta.Child(@FieldType(Merge, "scalar"));
const Row = std.meta.Child(@FieldType(Stack, "frame"));
const Frame = std.meta.Child(@FieldType(Candidate, "frame"));
const Known = std.meta.Child(@FieldType(Stack, "known"));
const inline_frames = 8;
const inline_field_bytes = std.heap.page_size_min / 16;

const Target = struct {
    graph: *Graph,
    span: zx.Span,
    parents: []u32 = undefined,
    view: View = undefined,
    scalar: Scalar = undefined,
    nodes: std.meta.Child(@FieldType(View, "graph")) = undefined,
    types: std.meta.Child(@FieldType(View, "types")) = undefined,
    pending: Frame = undefined,
    candidate: Candidate = undefined,
    walk: *Walk = undefined,
    fn bind(self: *Target) void {
        const graph = self.graph;
        const rows = graph.nodes.slice();
        const types = &graph.types.items;

        self.parents = graph.parents();
        self.scalar = zx.columns.view(Scalar, Restriction.borrowRestriction(graph, self.parents));
        const kinds: []const @import("../nodes.zig").Kind = rows.items(.kind);

        self.nodes = .{
            .kinds = zx.columns.slice(@FieldType(@TypeOf(self.nodes), "kinds"), kinds),
            .members = rows.items(.members),
            .arguments = rows.items(.argument),
        };

        self.types = .{
            .kinds = types.kinds.items,
            .arguments = types.first.items,
            .sizes = types.second.items,
            .children = types.children.items,
            .field_names = types.field_names.items,
            .field_values = types.field_types.items,
        };

        self.view = .{
            .parents = self.parents,
            .graph = &self.nodes,
            .types = &self.types,
            .kind_bytes = std.mem.sliceAsBytes(rows.items(.kind)),
            .allowed = rows.items(.allowed),
            .fallback = rows.items(.fallback),
        };
    }
};

const Alignment = struct {
    positions: []u64 = &.{},
    scanned: usize = 0,
    length: u64 = 0,
};

const Stored = struct { snapshot: Frame, fields: Alignment = .{} };

const Walk = struct {
    frames: std.mem.Allocator,
    fields: std.mem.Allocator,
    stack: std.ArrayList(Stored) = .empty,
    view: Stack = undefined,
    row: Row = undefined,
    known: Known = undefined,
    fn current(self: *Walk) *Stored {
        return &self.stack.items[self.stack.items.len - 1];
    }
    fn bind(self: *Walk) void {
        const item = self.current();

        self.row = .{ .snapshot = &item.snapshot, .positions = item.fields.positions[0..item.fields.scanned] };
    }
};

pub fn merge(graph: *Graph, left: Graph.Id, right: Graph.Id, span: zx.Span, depth: usize) zx.Error!void {
    const backing = graph.scratch;
    var frame_buffer: [inline_frames]Stored = undefined;
    var field_buffer: [inline_field_bytes]u8 = undefined;
    var frame_memory = std.heap.BufferFirstAllocator.init(std.mem.asBytes(&frame_buffer), backing);
    var field_memory = std.heap.BufferFirstAllocator.init(&field_buffer, backing);
    var walk: Walk = .{ .frames = frame_memory.allocator(), .fields = field_memory.allocator() };

    defer walk.stack.deinit(walk.frames);
    defer while (walk.stack.pop()) |frame| walk.fields.free(frame.fields.positions);

    var target: Target = .{ .graph = graph, .span = span, .walk = &walk };

    target.bind();

    target.candidate = .{ .frame = &target.pending };

    const input: Merge = .{
        .left = @backingInt(left),
        .right = @backingInt(right),
        .candidate = &target.candidate,
        .stack = &walk.view,
        .scalar = &target.scalar,
        .view = &target.view,
        .depth = depth,
    };

    const Store = std.meta.Child(@FieldType(merge_rule.zx_pending, "store_0"));

    const Host = struct {
        target: *Target,
        reply: *std.meta.Child(Store),
        store_0: *Store,
        pub fn commit(host: *@This(), pending: merge_rule.zx_pending) zx.Error!void {
            const effect = pending.store_0 orelse return;
            const work = host.target;

            switch (effect.step) {
                .BeginWalk => beginWalk(work),
                .CaptureFrame => work.pending = zx.columns.view(Frame, effect.frame.?),
                .Push => try appendFrame(work),
                .Align => try alignFields(work.walk, effect.existing_names, effect.existing_values.?, effect.incoming_values.?, effect.closed.?),
                .Pop => popFrame(work.walk),
                .DescribeFields => describeFields(work, host.reply),
                .PublishFields => {
                    host.reply.merged = try publishFields(work, effect.length.?, effect.capacity, effect.additions.?);
                    host.reply.positions = &.{};
                },
                .PublishShape => publishShape(work, effect),
                .PublishConstraints => try publishConstraints(work, effect),
                .Intern => host.reply.id = try internType(work, effect.type_id.?),
            }
        }
    };

    var reply = execution.snapshot(std.meta.Child(Store), .{
        .step = .CaptureFrame,
        .id = @as(u32, 0),
        .merged = @as([]const u32, &.{}),
        .field_names = @as([]const []const u8, &.{}),
        .field_values = @as([]const u32, &.{}),
        .positions = @as([]const u64, &.{}),
        .prefix = @as(u64, 0),
        .field_length = @as(u64, 0),
        .field_capacity = @as(u64, 0),
        .published = @as(u64, 0),
    });

    var store: Store = &reply;
    var host: Host = .{ .target = &target, .reply = &reply, .store_0 = &store };
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var cursor_buffer: [512]u8 = undefined;
    var cursor_memory = std.heap.BufferFirstAllocator.init(&cursor_buffer, arena.allocator());

    const result = merge_rule.executeIn(cursor_memory.allocator(), &input, &host) catch |err| return switch (@as(anyerror, err)) {
        error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => @import("frontend").project.executionError(err),
    };

    if (result) |issue| return graph.reporter.fail(if (issue.depth) .unsupported else .type_mismatch, span, issue.message);
}

fn beginWalk(target: *Target) void {
    const state = target.walk;

    state.known = target.graph.pending.known_types.borrow(Known);

    state.view = .{
        .frame = &state.row,
        .parents = target.parents,
        .known = &state.known,
    };
}

fn appendFrame(target: *Target) std.mem.Allocator.Error!void {
    const state = target.walk;

    try state.stack.append(state.frames, .{ .snapshot = target.pending });

    state.bind();
}

fn alignFields(state: *Walk, existing_names: ?[]const []const u8, existing_values: []const u32, incoming_values: []const u32, closed: bool) std.mem.Allocator.Error!void {
    const rule = @import("generated_rx_prepare_field_alignment");
    const existing = existing_names orelse Graph.Fields.viewFromValues(@ptrCast(existing_values)).names();
    const incoming = Graph.Fields.viewFromValues(@ptrCast(incoming_values)).names();
    var arena = std.heap.ArenaAllocator.init(state.fields);

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const input: std.meta.Child(rule.Input) = .{ .existing = existing, .incoming = incoming, .closed = closed };

    const aligned = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    state.current().fields = .{
        .positions = try state.fields.dupe(u64, aligned.positions),
        .scanned = @intCast(aligned.scanned),
        .length = aligned.length,
    };

    state.bind();
}

fn popFrame(state: *Walk) void {
    const frame = state.stack.pop().?;

    state.fields.free(frame.fields.positions);

    if (state.stack.items.len != 0) state.bind();
}

fn describeFields(target: *Target, reply: anytype) void {
    const frame = target.walk.current();
    const left = target.graph.mutableFields(frame.snapshot.left_members);
    const right = Graph.Fields.viewFromValues(@ptrCast(frame.snapshot.right_members));
    const layout = Graph.Fields.layout(left);

    reply.field_names = right.names();
    reply.field_values = @ptrCast(right.values());
    reply.positions = frame.fields.positions;
    reply.prefix = layout.prefix;
    reply.field_length = frame.fields.length;
    reply.field_capacity = layout.capacity;
    reply.published = layout.published;
}

fn publishFields(target: *Target, length: u64, reserved: ?u64, additions: anytype) std.mem.Allocator.Error![]const u32 {
    const graph = target.graph;
    const left = graph.mutableFields(target.walk.current().snapshot.left_members);

    if (length == left.len) return @ptrCast(left.values());

    const capacity = if (reserved) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null;
    const published = try Graph.Fields.grow(&graph.field_buffers, graph.allocator, left, @intCast(length), capacity);

    for (additions) |item| {
        published.set(@intCast(item.position), item.name, @fromBackingInt(item.value));
    }

    return @ptrCast(published.values());
}

fn publishShape(target: *Target, effect: anytype) void {
    const rows = target.graph.nodes.slice();
    const parent = effect.parent.?;
    const child = effect.child.?;

    rows.items(.kind)[parent] = @fromBackingInt(@intCast(effect.kind.?));
    rows.items(.argument)[parent] = effect.argument.?;
    rows.items(.members)[parent] = effect.members.?;

    if (parent != child) target.parents[child] = parent;
}

fn publishConstraints(target: *Target, effect: anytype) zx.Error!void {
    const graph = target.graph;
    const rows = graph.nodes.slice();
    const parent = effect.parent.?;

    rows.items(.fallback)[parent] = effect.fallback;

    if (effect.allowed) |mask| rows.items(.allowed)[parent] = mask;

    graph.revision += 1;
    graph.object_revision += 1;

    if (effect.message) |message| return graph.reporter.fail(.type_mismatch, target.span, message);
}

fn internType(target: *Target, type_id: u32) zx.Error!u32 {
    const result = try target.graph.known(@fromBackingInt(type_id), target.span);

    target.bind();

    target.walk.view.parents = target.parents;
    target.walk.known = target.graph.pending.known_types.borrow(Known);

    return @backingInt(result);
}
