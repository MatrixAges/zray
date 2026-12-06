const std = @import("std");
const zx = @import("zx");
const memory = @import("zx").memory;
const compiled = @import("../compiled.zig");
const Index = ExportIndex;
const Destination = @import("../compiled.zig").Loading.Destination;
const Project = @import("../project.zig").Options;
const Rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "CompiledImportExecute", "compiled_import_execute");
const Input = Rule.ValueInput;

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub const Initializers = std.ArrayList(compiled.StoreInitializer);
pub const Error = std.mem.Allocator.Error || error{ MissingLibrary, ConflictingArtifact, InvalidLibrary, MissingPublicModule };
const ResolutionError = std.mem.Allocator.Error || error{ MissingLibrary, ConflictingArtifact };

pub const Unit = struct {
    exports: []const compiled.Export,
    names: Index = .{},
};

pub const Snapshot = std.AutoHashMapUnmanaged(usize, Unit);

pub const Cache = struct {
    inherited: Snapshot = .empty,
    added: Snapshot = .empty,
    pub const empty: Cache = .{};

    pub fn count(self: *const Cache) usize {
        return @as(usize, self.inherited.count()) + self.added.count();
    }
};

pub fn load(allocator: std.mem.Allocator, project: *const Project, target: compiled.Target, destination: Destination, cache: *Cache, initializers: *Initializers) Error!*const compiled.Export {
    const index = try resolve(allocator, project, target);
    const inherited = cache.inherited.getPtr(index);
    const added = cache.added.getPtr(index);
    const library = &project.compiled_libraries[index];
    const added_names = if (added) |unit| memory.borrowTextColumn("name", unit.exports) else undefined;
    const inherited_names = if (inherited) |unit| memory.borrowTextColumn("name", unit.exports) else undefined;
    const Member = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "added")).optional.child);
    const added_member = if (added) |unit| unit.names.borrow(Member, &added_names, target.name) else null;
    const inherited_member = if (inherited) |unit| unit.names.borrow(Member, &inherited_names, target.name) else null;
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const init_view: zx.facade.DerefOptionalField(Input, "initializers") = .{
        .current = initializers.capacity,
        .used = initializers.items.len,
        .additional = library.store_initializers.len,
        .limit = std.math.maxInt(usize),
        .base = @max(1, std.atomic.cache_line / @sizeOf(compiled.StoreInitializer)),
    };

    const input: Input = .{
        .added = if (added_member) |*member| ptrOrVal(@typeInfo(@FieldType(Input, "added")).optional.child, member) else null,
        .inherited = if (inherited_member) |*member| ptrOrVal(@typeInfo(@FieldType(Input, "inherited")).optional.child, member) else null,
        .initializers = zx.facade.ref(@FieldType(Input, "initializers"), &init_view),
    };

    const result = Rule.executeCanonical(scratch.allocator(), input) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };

    if (result.capacity) |capacity| {
        const linked = try install(allocator, index, library, destination, &cache.added, initializers, @intCast(capacity));
        const row = linked.names.find(linked.exports, target.name) orelse return error.MissingPublicModule;

        return &linked.exports[row];
    }

    const row = result.row orelse return error.MissingPublicModule;
    const unit = if (result.inherited) inherited.? else added.?;

    return &unit.exports[@intCast(row)];
}

pub fn resolve(allocator: std.mem.Allocator, project: *const Project, target: compiled.Target) ResolutionError!usize {
    return switch (try compiled.resolve.library(allocator, project.compiled_libraries, project.root_dir, target)) {
        .found => |index| index,
        .conflict => error.ConflictingArtifact,
        .missing => error.MissingLibrary,
    };
}

fn install(allocator: std.mem.Allocator, index: usize, library: *const compiled.Library, destination: Destination, cache: *Snapshot, initializers: *Initializers, capacity: usize) (std.mem.Allocator.Error || error{InvalidLibrary})!*const Unit {
    try cache.ensureUnusedCapacity(allocator, 1);

    const names = try Index.init(allocator, library.exports.len);

    errdefer names.deinit(allocator);

    const used = initializers.items.len;
    const count = library.store_initializers.len;

    try initializers.ensureTotalCapacityPrecise(allocator, capacity);

    const linked = @import("host/root.zig").load(allocator, library.*, destination, .{
        .export_buckets = names.storage,
        .initializer_tail = initializers.unusedCapacitySlice()[0..count],
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidLibrary;

    const added = cache.getOrPutAssumeCapacity(index);

    std.debug.assert(!added.found_existing);

    added.value_ptr.* = .{ .exports = linked.exports, .names = names };
    initializers.items.len = used + count;

    return added.value_ptr;
}

pub fn message(err: Error) []const u8 {
    return switch (err) {
        error.MissingLibrary => "compiled library is missing from the input set",
        error.ConflictingArtifact => "compiled package instance has conflicting artifacts",
        error.InvalidLibrary => "compiled library has invalid IR or conflicting identities",
        error.MissingPublicModule => "compiled library does not export this public module",
        error.OutOfMemory => unreachable,
    };
}

pub const ExportIndex = struct {
    const Export = @import("../compiled.zig").Export;
    const Names = @import("../source_index.zig").Fixed;
    const Self = @This();

    storage: []u64 = &.{},
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Self {
        const size = if (count > 1) count else 0;

        return .{ .storage = try Names.bucketsFor(allocator, size) };
    }

    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        allocator.free(self.storage);
    }

    pub fn buckets(self: Self) ?[]u64 {
        return self.storage;
    }
    pub fn borrow(self: *const Self, comptime Lookup: type, names: *const zx.memory.TextColumn, name: []const u8) Lookup {
        const Buckets = @FieldType(Lookup, "buckets");

        const buckets_value: Buckets = if (comptime @typeInfo(Buckets) == .pointer)
            @ptrCast(&self.storage)
        else
            .{ .values = self.storage };

        return .{ .names = zx.columns.pointer(@FieldType(Lookup, "names"), names), .buckets = buckets_value, .capacity = self.storage.len, .count = names.count, .name = name };
    }
    pub fn find(self: *const Self, exports: []const Export, name: []const u8) ?usize {
        const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "CompiledImportFind", "compiled_import_find", .{ .wrap_out = true });
        const names = zx.memory.borrowTextColumn("name", exports);
        const input = self.borrow(rule.ValueInput, &names, name);
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const row = rule.executeCanonical(scratch.allocator(), input) catch unreachable;

        return if (row) |index| @intCast(index) else null;
    }
};
