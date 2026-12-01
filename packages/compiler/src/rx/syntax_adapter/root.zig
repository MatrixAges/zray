const std = @import("std");
const dsl = @import("dsl");
const zx = @import("zx");
const ast = dsl.ast;

pub const values = struct {
    pub fn materialize(comptime decode: anytype, allocator: std.mem.Allocator, source: []const u8, parts: anytype, length: u64) std.mem.Allocator.Error![]const u8 {
        if (length == 0) return &.{};

        const Parameter = @typeInfo(@TypeOf(decode)).@"fn".param_types[1].?;
        const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        const input: Input = .{ .source = source, .parts = parts };
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const output = decode(arena.allocator(), if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        std.debug.assert(output.len == length);

        return try allocator.dupe(u8, output);
    }
    pub fn raw(source: []const u8, value: anytype) []const u8 {
        return source[@intCast(value.span.start)..@intCast(value.span.end)];
    }
    pub fn select(original: []const u8, decoded: []const u8, value: anytype) []const u8 {
        if (value.decoded_start == value.decoded_end) return original;

        return decoded[@intCast(value.decoded_start)..@intCast(value.decoded_end)];
    }
};

const Document = struct { node: dsl.ast.Node, references: ?*const references.Index = null };

pub fn location(input: anytype) dsl.ast.Location {
    return .{ .offset = @intCast(input.offset), .line = @intCast(input.line), .column = @intCast(input.column) };
}

comptime {
    const Kind = @FieldType(ast.Attribute, "kind");

    std.debug.assert(@sizeOf(Kind) == 1 and @backingInt(Kind.string) == 0 and @backingInt(Kind.expression) == 1);
}

pub fn convert(comptime rules: anytype, allocator: std.mem.Allocator, temporary: std.mem.Allocator, source: []const u8, input: anytype, comptime indexed: bool) !Document {
    const tree = input.tree;

    if (indexed and tree.nodes.len > std.math.maxInt(u32)) return error.OutOfMemory;

    const decoded = try values.materialize(rules.decode, allocator, source, tree.parts, input.control.decoded_length);
    const nodes = try allocator.alloc(ast.Node, tree.nodes.len);
    const attributes = try allocator.alloc(ast.Attribute, tree.attributes.len);
    const text = try allocator.alloc(ast.Text, tree.text.len);
    const Parameter = @typeInfo(@TypeOf(rules.publish)).@"fn".param_types[1].?;
    const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;

    const publication: Input = .{
        .source = source,
        .decoded = decoded,
        .tree = .{
            .attributes = tree.attributes,
            .nodes = tree.nodes,
            .parts = tree.parts,
            .text = tree.text,
        },
        .root = input.control.result,
        .indexed = indexed,
    };

    const published = rules.publish(temporary, if (@typeInfo(Parameter) == .pointer) &publication else publication) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    for (published.attributes, 0..) |item, i| {
        attributes[i] = .{
            .kind = @fromBackingInt(@intCast(item.kind)),
            .name = item.name,
            .value = item.value,
            .raw_value = item.raw_value,
            .location = location(item.location),
            .value_location = location(item.value_location),
        };
    }

    for (published.text) |item| {
        text[@intCast(item.slot)] = .{
            .value = item.value,
            .location = location(item.location),
        };
    }

    for (published.nodes) |item| {
        const attr_start: usize = @intCast(item.attribute_start);
        const attr_count: usize = @intCast(item.attribute_count);
        const child_start: usize = @intCast(item.child_start);
        const child_count: usize = @intCast(item.child_count);
        const text_start: usize = @intCast(item.text_start);
        const text_count: usize = @intCast(item.text_count);

        nodes[@intCast(item.slot)] = .{
            .name = item.name,
            .location = location(item.location),
            .attributes = attributes[attr_start..][0..attr_count],
            .children = nodes[child_start..][0..child_count],
            .text = text[text_start..][0..text_count],
        };
    }

    return .{
        .node = nodes[0],
        .references = if (published.references) |result| try references.build(allocator, result, nodes, attributes) else null,
    };
}

pub const references = struct {
    pub const Target = enum { Module, Function, Store };
    pub const Role = enum { Dependency, Call, TypeImport };

    comptime {
        std.debug.assert(@sizeOf(Target) == 1 and @backingInt(Target.Module) == 0 and @backingInt(Target.Function) == 1 and @backingInt(Target.Store) == 2);
        std.debug.assert(@sizeOf(Role) == 1 and @backingInt(Role.Dependency) == 0 and @backingInt(Role.Call) == 1 and @backingInt(Role.TypeImport) == 2);
    }

    pub const Entry = struct {
        node: *const ast.Node,
        attribute: ?*const ast.Attribute = null,
        target: Target = .Module,
        role: Role = .Dependency,
        package_allowed: bool = false,
        graph: bool = false,
    };

    pub const Index = opaque {};

    const Storage = struct {
        root: *const ast.Node,
        entries: []const Entry,
        graph_references: usize,
        missing_input: ?*const ast.Node,
        attributes: []const ast.Attribute,
        flow: []const Fact,
        unit_firsts: []const u32,
        unit_counts: []const u32,
        step_rows: []const u32,
        events: []const Event,
        parallel_tasks: usize,
        capacity: Capacity,
        source_extent: usize,
    };
    pub const Capacity = struct {
        steps: u32,
        calls: u32,
        results: u32,
        tasks: u32,
        groups: u32,
        selections: u32,
    };

    pub const Action = enum(u3) {
        unsupported,
        call,
        task,
        parallel,
        switch_flow,
        if_flow,
        result,
        declaration,
    };

    pub const Fact = packed struct(u32) {
        returns: bool,
        terminates: bool,
        unreachable_step: bool,
        declaration: bool,
        alternate: bool,
        action: Action,
        reserved: u24,
    };

    pub const Event = packed struct(u64) {
        slot: u32,
        // The high word carries a task phase or a selection's last child slot.
        phase: enum(u32) { enter, check_task, _ },
    };
    pub const Flow = struct {
        base: [*]const ast.Node,
        facts: []const Fact,
        unit_firsts: []const u32,
        unit_counts: []const u32,
        step_rows: []const u32,
        events: []const Event,
        parallel_tasks: usize,
        capacity: Capacity,
        pub const Operation = Action;

        pub fn get(self: Flow, node: *const ast.Node) Fact {
            return self.facts[self.row(node)];
        }
        pub fn unit(self: Flow, node: *const ast.Node) Unit {
            const index = self.row(node);

            return .{ .first = self.unit_firsts[index], .count = self.unit_counts[index] };
        }
        pub fn row(self: Flow, node: *const ast.Node) usize {
            return (@intFromPtr(node) - @intFromPtr(self.base)) / @sizeOf(ast.Node);
        }

        pub const Unit = struct { first: u32 = 0, count: u32 = 0 };
    };
    pub fn flowForNode(index: *const Index, node: *const ast.Node) ?Flow {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        if (storage.flow.len == 0 or !ast.sameStorage(node, storage.root)) return null;

        return .{
            .base = @ptrCast(storage.root),
            .facts = storage.flow,
            .unit_firsts = storage.unit_firsts,
            .unit_counts = storage.unit_counts,
            .step_rows = storage.step_rows,
            .events = storage.events,
            .parallel_tasks = storage.parallel_tasks,
            .capacity = storage.capacity,
        };
    }

    pub fn forNode(index: *const Index, node: *const ast.Node) ?[]const Entry {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        return if (ast.sameStorage(node, storage.root)) storage.entries else null;
    }

    pub const GraphReferences = struct { entries: []const Entry, count: usize };

    pub fn graphForNode(index: *const Index, node: *const ast.Node) ?GraphReferences {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        if (!ast.sameStorage(node, storage.root)) return null;

        return .{ .entries = storage.entries, .count = storage.graph_references };
    }

    pub const Sequence = struct { missing: ?*const ast.Node };

    pub fn sequenceForNode(index: *const Index, node: *const ast.Node) ?Sequence {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        return if (ast.sameStorage(node, storage.root)) .{ .missing = storage.missing_input } else null;
    }
    pub fn root(index: *const Index) *const ast.Node {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        return storage.root;
    }
    pub fn sourceExtent(index: *const Index, node: *const ast.Node) ?usize {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        return if (ast.sameStorage(node, storage.root)) storage.source_extent else null;
    }
    pub const Positions = struct {
        attributes: []const ast.Attribute,
        pub fn attributeAt(self: Positions, offset: usize) ?*const ast.Attribute {
            const end = std.sort.upperBound(ast.Attribute, self.attributes, offset, struct {
                fn compare(value: usize, attribute: ast.Attribute) std.math.Order {
                    return std.math.order(value, attribute.value_location.offset);
                }
            }.compare);

            if (end == 0) return null;

            const attribute = &self.attributes[end - 1];

            if (offset - attribute.value_location.offset <= attribute.raw_value.?.len) return attribute;

            return null;
        }
    };
    pub fn positionsForNode(index: *const Index, node: *const ast.Node) ?Positions {
        const storage: *const Storage = @ptrCast(@alignCast(index));

        return if (ast.sameStorage(node, storage.root)) .{ .attributes = storage.attributes } else null;
    }
    fn build(allocator: std.mem.Allocator, result: anytype, nodes: []const ast.Node, attributes: []const ast.Attribute) std.mem.Allocator.Error!*const Index {
        const count = result.facts.len;
        const column_words = std.math.mul(usize, count, 4 * @sizeOf(u32) / @sizeOf(u64)) catch return error.OutOfMemory;
        const event_count: usize = result.events.len;
        const length = std.math.add(usize, column_words, event_count) catch return error.OutOfMemory;
        const data = try allocator.alloc(u64, length);
        const flow = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(data[0..column_words]));
        const facts = flow[0..count];
        const unit_firsts = flow[count..][0..count];
        const unit_counts = flow[2 * count ..][0..count];
        const step_rows = flow[3 * count ..];
        const events = data[column_words..];

        if (count != 0) {
            @memcpy(facts, result.facts);
            @memcpy(unit_firsts, result.unit_firsts);
            @memcpy(unit_counts, result.unit_counts);
            @memcpy(step_rows, result.step_rows);
        }

        if (event_count != 0) @memcpy(events, result.events);

        const entries = try allocator.alloc(Entry, result.entries.len);

        for (result.entries, 0..) |item, i| {
            entries[i] = .{
                .node = &nodes[@intCast(item.node_slot)],
                .attribute = if (item.attribute) |attr| &attributes[@intCast(attr)] else null,
                .target = @fromBackingInt(@intCast(item.target)),
                .role = @fromBackingInt(@intCast(item.role)),
                .package_allowed = item.package_allowed,
                .graph = item.graph,
            };
        }

        const index = try allocator.create(Storage);

        index.* = .{
            .root = &nodes[0],
            .entries = entries,
            .graph_references = @intCast(result.graph_references),
            .missing_input = if (result.missing_slot) |slot| &nodes[@intCast(slot)] else null,
            .attributes = attributes,
            .flow = @ptrCast(facts),
            .unit_firsts = unit_firsts,
            .unit_counts = unit_counts,
            .step_rows = step_rows,
            .events = @ptrCast(events[0..event_count]),
            .parallel_tasks = @intCast(result.parallel_tasks),
            .capacity = zx.columns.view(Capacity, result.capacity),
            .source_extent = @intCast(result.source_extent),
        };

        return @ptrCast(index);
    }
};
