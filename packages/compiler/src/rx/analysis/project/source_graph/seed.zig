const std = @import("std");
const model = @import("model.zig");
const State = enum { unseen, visiting, done };
const Frame = struct { index: usize, dependency: usize = 0 };

/// Dependencies before their dependents. The first root's modules come first and close with it; the modules the other
/// roots add follow. Each part comes in order of depth, so the modules of one depth form runs that depend on no module
/// of their run.
pub fn build(allocator: std.mem.Allocator, scratch: std.mem.Allocator, modules: model.Modules.Slice, ranges: model.Sources, roots: []const u64, sources: []const @import("frontend").project.Source) std.mem.Allocator.Error!model.Scheduled {
    const states = try scratch.alloc(State, modules.len);

    defer scratch.free(states);

    @memset(states, .unseen);

    var pending: std.ArrayList(Frame) = .empty;
    var result: std.ArrayList(usize) = .empty;
    var closed: ?usize = null;

    defer pending.deinit(scratch);
    errdefer result.deinit(allocator);

    for (roots) |root| {
        const entry: usize = @intCast(root);

        if (states[entry] == .done) continue;
        if (result.items.len != 0 and closed == null) closed = result.items.len;
        try pending.append(scratch, .{ .index = entry });

        states[entry] = .visiting;

        while (pending.items.len != 0) {
            const frame = &pending.items[pending.items.len - 1];
            const module = modules.get(frame.index);

            if (frame.dependency == module.dependencies.len) {
                try result.append(allocator, frame.index);

                states[frame.index] = .done;
                _ = pending.pop();

                continue;
            }

            const edge = module.dependencies[frame.dependency];

            frame.dependency += 1;

            if (edge.target != .source) continue;

            const index = edge.target.source;

            switch (states[index]) {
                .done => {},
                .visiting => {
                    result.deinit(allocator);

                    return model.cycle(module, ranges.at(frame.index), edge, sources);
                },
                .unseen => {
                    states[index] = .visiting;

                    try pending.append(scratch, .{ .index = index });
                },
            }
        }
    }

    const order = try result.toOwnedSlice(allocator);

    errdefer allocator.free(order);

    const depths = try depth(scratch, modules, order);

    defer scratch.free(depths);

    const first = closed orelse order.len;

    std.sort.block(usize, order[0..first], depths, shallower);
    std.sort.block(usize, order[first..], depths, shallower);

    var ends: std.ArrayList(usize) = .empty;

    defer ends.deinit(scratch);

    if (order.len != 0) {
        for (order[1..], order[0 .. order.len - 1], 1..) |current, previous, position| {
            if (depths[current] != depths[previous]) try ends.append(scratch, position);
        }

        try ends.append(scratch, order.len);
    }

    return .{ .schedule = .{ .order = order, .batch_ends = try allocator.dupe(usize, ends.items) } };
}

/// Each module's depth: one more than its deepest source dependency, from a dependency order.
fn depth(allocator: std.mem.Allocator, modules: model.Modules.Slice, order: []const usize) std.mem.Allocator.Error![]u32 {
    const result = try allocator.alloc(u32, modules.len);

    @memset(result, 0);

    for (order) |index| {
        for (modules.items(.dependencies)[index]) |edge| {
            if (edge.target == .source) result[index] = @max(result[index], result[edge.target.source] + 1);
        }
    }

    return result;
}

fn shallower(depths: []const u32, left: usize, right: usize) bool {
    return depths[left] < depths[right];
}

pub const Frontier = struct {
    const Self = @This();
    const Edges = struct { targets: []const u64, end: usize };
    seen: []u32,
    queue: []u64,
    end: usize = 0,
    cursor: usize = 0,
    edge_end: usize = 0,
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Self {
        const seen = try allocator.alloc(u32, count);

        errdefer allocator.free(seen);

        const queue = try allocator.alloc(u64, count);

        @memset(seen, 0);

        return .{ .seen = seen, .queue = queue };
    }
    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        allocator.free(self.queue);
        allocator.free(self.seen);
    }

    pub fn advance(self: *Self, adjacency: *const model.Adjacency, edges: Edges) ?usize {
        if (self.cursor != 0) {
            const previous: usize = @intCast(self.queue[self.cursor - 1]);
            adjacency.starts[previous] = self.edge_end;
            adjacency.ends[previous] = edges.end;
        }

        self.edge_end = edges.end;

        for (edges.targets) |target| {
            const row: usize = @intCast(target);

            if (self.seen[row] != 0) continue;

            self.seen[row] = 1;
            self.queue[self.end] = target;
            self.end += 1;
        }

        if (self.cursor == self.end) return null;

        const owner: usize = @intCast(self.queue[self.cursor]);

        self.cursor += 1;

        return owner;
    }
};

pub fn scan(scan_state: *@import("collect.zig").Scan, adjacency: *model.Adjacency, roots: []const u64, retain_parses: bool) @import("collect.zig").Error!void {
    const collector = scan_state.collector;

    try scan_state.prefetch();

    var frontier = try Frontier.init(collector.backing, collector.modules.len);

    defer frontier.deinit(collector.backing);

    var next = frontier.advance(adjacency, .{ .targets = roots, .end = 0 });

    while (next) |owner| {
        switch (collector.sources.at(owner)) {
            .zx => try scan_state.collectZX(owner),
            .rx => |row| try scan_state.collectRX(owner, scan_state.modules[row]),
            .store => |row| try scan_state.collectRX(owner, scan_state.stores[row]),
        }

        const targets = try scan_state.publish(owner);

        next = frontier.advance(adjacency, .{ .targets = targets[frontier.edge_end..], .end = targets.len });
    }

    adjacency.targets = collector.targets.items;

    scan_state.finish(retain_parses);
}

const zx = @import("zx");
const rx = @import("rx");
const project = @import("frontend").project;
const Reference = @import("model.zig").Reference;
const dependency = rx.dependency_reference;
const Edge = @import("model.zig").Edge;

pub fn collectSeed(collector: anytype, source: rx.ModuleSource) @TypeOf(collector.*).Error!void {
    var references: dependency.Iterator = .{};
    const temporary = collector.temporary.allocator();

    defer references.deinit(temporary);
    references.reset(&source.node, source.references);

    while (try references.next(temporary, false)) |selection| {
        const value = selection.attribute orelse return collector.fail(selection.node.location, "source dependency requires an explicit target");

        try referenceSeed(collector, source.path, selection, value, Reference.fromXml(selection.role));
    }
}

fn referenceSeed(collector: anytype, owner: []const u8, selection: dependency.Entry, value: *const rx.ast.Attribute, role: Reference) @TypeOf(collector.*).Error!void {
    if (selection.package_allowed) {
        const packages = collector.dependencies();
        const selected = project.matchPackage(packages, value.value, true);

        if (selected.first != null) return collector.import(value.value, value.value_location, role, selected);
    }

    const temporary = collector.temporary.allocator();

    const path = switch (selection.target) {
        .Module => rx.resolveModulePath(temporary, owner, value.value),
        .Function => rx.resolveFunctionPath(temporary, owner, value.value),
        .Store => rx.resolveStorePath(temporary, owner, value.value),
    };

    const resolved = path catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return invalidPath(collector, value.value_location);
    };

    defer temporary.free(resolved);

    if (selection.target == .Store) return collector.store(resolved, value.value_location, owner);
    try local(collector, resolved, selection);
}

fn local(collector: anytype, path: []const u8, entry: dependency.Entry) @TypeOf(collector.*).Error!void {
    const attribute = entry.attribute.?;

    if (entry.role == .Call and entry.target == .Function) {
        if (project.module_path.callMember(attribute.value)) |member| {
            return collector.qualified(path, member, attribute.value_location);
        }
    }

    try collector.local(path, attribute.value_location, Reference.fromXml(entry.role));
}

fn invalidPath(collector: anytype, location: rx.ast.Location) @TypeOf(collector.*).Error {
    return collector.fail(location, "source dependency escapes the project root or is not a valid module path");
}

pub fn collectZxSeed(collector: anytype, header: anytype) @TypeOf(collector.*).Error!void {
    for (0..header.importCount()) |index| {
        const item = header.importAt(index);

        try collector.import(item.path, Edge.atOffset(item.span.start, @TypeOf(collector) != *@import("collect.zig")), .dependency, null);
    }
}
