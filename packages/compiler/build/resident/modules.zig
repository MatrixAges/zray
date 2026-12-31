const std = @import("std");
const rx = @import("rx");
const compiler = @import("compiler");
const selection = compiler.resident_modules;
const Self = @This();

const Version = struct {
    path: []const u8,
    parsed: rx.IndexedXml,
    capacity: usize,
    readers: usize = 1,
};

pub const Batch = struct {
    versions: []*Version,
    packages: [32]u8,
    readers: usize = 1,
};

gpa: std.mem.Allocator,
slots: [8]?*Batch = @splat(null),
pending: ?*Batch = null,
capacity: usize = 0,
versions: usize = 0,
parsed: usize = 0,
reused: usize = 0,
pub fn deinit(self: *Self) void {
    self.discard();

    for (&self.slots) |*slot| {
        if (slot.*) |batch| self.release(batch);

        slot.* = null;
    }

    std.debug.assert(self.versions == 0);
}

pub const Partitioned = struct { modules: []const rx.ModuleSource, stores: []const rx.ModuleSource };

fn partition(owner: std.mem.Allocator, all: []const rx.ModuleSource, regular_rows: []const u64, store_rows: []const u64) !Partitioned {
    if (store_rows.len == 0) return .{ .modules = all, .stores = &.{} };
    if (regular_rows.len == 0) return .{ .modules = &.{}, .stores = all };

    const rows = try owner.alloc(rx.ModuleSource, all.len);
    const modules = rows[0..regular_rows.len];
    const stores = rows[regular_rows.len..];

    for (regular_rows, modules) |index, *slot| slot.* = all[@intCast(index)];
    for (store_rows, stores) |index, *slot| slot.* = all[@intCast(index)];

    return .{ .modules = modules, .stores = stores };
}

/// Borrows unchanged XML and stages new versions until an analysis publishes them. Sources are sorted by path.
pub fn prepare(self: *Self, owner: std.mem.Allocator, sources: []const rx.TextSource, packages: [32]u8) !Partitioned {
    std.debug.assert(self.pending == null);

    const inputs = try owner.alloc(rx.ModuleSource, sources.len);
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const plan = try selection.prepare(scratch.allocator(), self.slots, sources, &packages);
    const matched = if (plan.matched) |slot| self.slots[slot] else null;
    const before = if (matched) |batch| batch.versions else &.{};

    if (plan.whole and matched != null) {
        self.moveToFront(.Promote, matched.?);

        for (before, inputs, sources, plan.is_store) |version, *input, source, store| input.* = view(version, source, !store);

        self.reused += before.len;

        return partition(owner, inputs, plan.regular_rows, plan.store_rows);
    }

    const batch = try self.gpa.create(Batch);

    errdefer self.gpa.destroy(batch);

    const next = try self.gpa.alloc(*Version, sources.len);

    errdefer self.gpa.free(next);

    var initialized: usize = 0;

    errdefer for (next[0..initialized]) |version| self.releaseVersion(version);

    var parse_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer parse_scratch.deinit();

    for (sources, inputs, next, plan.is_store, 0..) |source, *input, *version, store, row| {
        const position = plan.at(row);
        const reused = position != 0;

        if (reused) {
            version.* = before[@intCast(position - 1)];
            version.*.readers += 1;
            self.reused += 1;
        } else {
            self.parsed += 1;
            version.* = try self.parse(source, &parse_scratch);
        }

        initialized += 1;
        input.* = view(version.*, source, reused and !store);
    }

    for (plan.store_rows) |index| {
        const input = inputs[@intCast(index)];

        rx.validateSourcePath(self.gpa, input.path, .store) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return invalid(input.path, .{
                .code = .context,
                .location = input.node.location,
                .element = input.node.name,
                .message = "Store definition must have a project-relative .store.rx path",
            });
        };
    }

    const partitioned = try partition(owner, inputs, plan.regular_rows, plan.store_rows);
    var checked = try rx.validateModulePaths(std.heap.page_allocator, partitioned.modules);

    defer checked.deinit();

    if (checked.value == .diagnostic) {
        const issue = checked.value.diagnostic;
        const row: usize = @intCast(plan.regular_rows[issue.source_index]);

        return invalid(sources[row].path, issue.issue);
    }

    const regular_mut: []rx.ModuleSource = @constCast(partitioned.modules);

    for (plan.regular_rows, regular_mut) |index, *input| {
        rx.markModuleSchema(input, &next[@intCast(index)].parsed.xml.value.node);
    }

    batch.* = .{ .versions = next, .packages = packages };
    self.pending = batch;

    return partitioned;
}

pub fn publish(self: *Self) *Batch {
    if (self.pending) |batch| {
        self.pending = null;
        batch.readers += 1;

        self.moveToFront(.Push, batch);

        return batch;
    }

    const batch = self.slots[0].?;

    batch.readers += 1;

    return batch;
}

pub fn discard(self: *Self) void {
    if (self.pending) |batch| {
        self.pending = null;

        self.release(batch);
    }
}

/// Restores the successful batch after the inputs return to an earlier analysis revision.
pub fn restore(self: *Self, batch: *Batch) void {
    self.discard();
    self.moveToFront(.Restore, batch);
}

fn moveToFront(self: *Self, operation: selection.Operation, target: *Batch) void {
    const matched: ?u64 = for (self.slots, 0..) |slot, i| {
        if (slot == target) break i;
    } else null;

    const plan = selection.transition(operation, matched, self.slots.len);
    const end: usize = @intCast(plan.shift_end);
    const evicted = if (plan.evict) |slot| self.slots[@intCast(slot)] else null;

    if (plan.retain_target) target.readers += 1;

    std.mem.copyBackwards(?*Batch, self.slots[1 .. end + 1], self.slots[0..end]);

    self.slots[0] = target;

    if (evicted) |batch| self.release(batch);
}

pub fn release(self: *Self, batch: *Batch) void {
    batch.readers -= 1;

    if (batch.readers != 0) return;
    for (batch.versions) |version| self.releaseVersion(version);

    self.gpa.free(batch.versions);
    self.gpa.destroy(batch);
}

fn releaseVersion(self: *Self, version: *Version) void {
    version.readers -= 1;

    if (version.readers != 0) return;

    self.versions -= 1;
    self.capacity -= version.capacity;

    version.parsed.xml.deinit();
    self.gpa.destroy(version);
}

fn parse(self: *Self, source: rx.TextSource, parse_scratch: *std.heap.ArenaAllocator) !*Version {
    defer _ = parse_scratch.reset(.{ .retain_with_limit = 64 << 10 });

    var parsed = rx.parseBorrowedIndexedXmlWithScratch(self.gpa, parse_scratch.allocator(), source.source) catch |err| {
        std.debug.print("generate-parser: parse_rx path={s} err={s}\n", .{ source.path, @errorName(err) });

        return err;
    };

    errdefer parsed.xml.deinit();

    if (parsed.xml.value == .diagnostic) return invalid(source.path, parsed.xml.value.diagnostic);

    const path = try parsed.xml.arena.allocator().dupe(u8, source.path);
    const version = try self.gpa.create(Version);

    version.* = .{ .path = path, .parsed = parsed, .capacity = parsed.xml.arena.queryCapacity() };
    self.versions += 1;
    self.capacity += version.capacity;

    return version;
}

fn invalid(path: []const u8, issue: rx.Diagnostic) error{InvalidParserModule} {
    std.debug.print("{s}: {s}\n", .{ path, issue.message });

    return error.InvalidParserModule;
}

fn view(version: *const Version, source: rx.TextSource, schema: bool) rx.ModuleSource {
    const node = &version.parsed.xml.value.node;
    var input: rx.ModuleSource = .{ .path = source.path, .node = node.*, .alias_root = source.alias_root, .references = version.parsed.references, .packages = source.packages, .package_prefixes = source.package_prefixes, .path_prefixes = source.path_prefixes };

    if (schema) rx.markModuleSchema(&input, node);

    return input;
}
