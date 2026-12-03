const std = @import("std");
const facade_scratch = @import("../backends/facade/scratch.zig");
const zx = @import("zx");
const InputDigest = Fingerprint.Digest;
const settings = @import("generated_bootstrap_constants").@"zx.constants";
pub const stamp_name = settings.generation_stamp_name;
pub const stamp_width = settings.generation_stamp_width;
pub const Stamp = [stamp_width]u8;

pub fn stamp(digest: *const InputDigest) Stamp {
    return std.fmt.bytesToHex(digest.*, .lower);
}

pub fn entries(allocator: std.mem.Allocator, source: anytype, roots: [][]const u8, exports: anytype) void {
    const memory = zx.memory;
    const columns = memory.borrowReadFields(.{ .paths = "path", .names = "name" }, source);
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationEntries", "generation_entries");
    var buffer: [2048]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const input = columns.bind(std.meta.Child(rule.Input));
    const rows = rule.executeIn(scratch.allocator(), &input) catch unreachable;

    for (rows, roots, exports) |row, *root, *exported| {
        root.* = row.path;
        exported.* = .{ .name = row.name, .path = row.path };
    }
}

pub const Counts = struct {
    entries: u64,
    analyzed: u64,
    reused: u64,
    bodies_only: bool,
    files: u64,
    generated: u64,
    cached: u64,
};

pub const Durations = struct { infer: u64, emit: u64, write: u64 };

pub fn report(allocator: std.mem.Allocator, counts: Counts, durations: Durations) ![]const u8 {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationReport", "generation_report");
    const Input = std.meta.Child(rule.Input);
    var buffer: [1024]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena = std.heap.ArenaAllocator.init(backing.allocator());

    defer arena.deinit();

    const input: Input = .{
        .counts = &zx.columns.view(std.meta.Child(@FieldType(Input, "counts")), &counts),
        .durations = &zx.columns.view(std.meta.Child(@FieldType(Input, "durations")), &durations),
    };

    return std.mem.concat(allocator, u8, try rule.executeIn(arena.allocator(), &input));
}

pub const Fingerprint = struct {
    pub const Digest = [zx.Sha256.digest_length]u8;
    pub const Frame = struct { content: Digest, shape: Digest };

    pub fn packages(_: std.mem.Allocator, records: anytype) std.mem.Allocator.Error!Digest {
        var hash = zx.Sha256.init(.{});

        for (records) |record| {
            field(&hash, record.specifier);
            field(&hash, record.entry);
        }

        return hash.finalResult();
    }
    pub fn snapshot(generator: *const Digest, partitions: u32, directory: []const u8, manifest: []const u8) Digest {
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputSnapshotDigest", "input_snapshot_digest");
        var buffer: [512 + facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const digest = rule.executeIn(scratch.allocator(), &.{
            .generator = generator,
            .partitions = partitions,
            .directory = directory,
            .manifest = manifest,
        }) catch unreachable;

        return digest[0..zx.Sha256.digest_length].*;
    }
    fn field(hash: *zx.Sha256, bytes: []const u8) void {
        integer(u64, hash, bytes.len);
        hash.update(bytes);
    }

    fn integer(comptime T: type, hash: *zx.Sha256, value: T) void {
        var encoded: [@sizeOf(T)]u8 = undefined;

        std.mem.writeInt(T, &encoded, value, .little);
        hash.update(&encoded);
    }
};

pub const FileVersions = struct {
    const memory = zx.memory;
    const retention = @import("frontend").cache_retention;
    pub const Version = struct { text: []const u8, mark: u64 };
    pub const Counters = struct { active: usize = 0, publishable: usize = 0, abortable: usize = 0 };
    pub const Read = struct {
        previous: ?Version,
        text: []const u8,
        borrowable: bool,
        clock: retention.Clock,
        counters: Counters,
    };

    pub const Update = struct { reuse: bool, mark: u64, previous: ?retention.Retention, counters: Counters };
    pub const Retired = struct { count: usize = 0, bytes: usize = 0 };
    const digest_rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputFileDigest", "input_file_digest");
    pub const Digest = digest_rule.Output;

    pub fn update(read: Read) Update {
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputFileUpdate", "input_file_update");
        const Input = std.meta.Child(rule.Input);
        const Previous = std.meta.Child(@typeInfo(@FieldType(Input, "previous")).optional.child);

        const input: Input = .{
            .previous = if (read.previous) |version| &zx.columns.view(Previous, version) else null,
            .text = read.text,
            .borrowable = read.borrowable,
            .clock = &zx.columns.view(std.meta.Child(@FieldType(Input, "clock")), read.clock),
            .counters = &.{ .active = read.counters.active, .publishable = read.counters.publishable, .abortable = read.counters.abortable },
        };

        var buffer: [1024 + facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const result = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;

        return .{
            .reuse = result.reuse,
            .mark = result.mark,
            .previous = zx.columns.view(?retention.Retention, result.previous),
            .counters = .{
                .active = @intCast(result.counters.active),
                .publishable = @intCast(result.counters.publishable),
                .abortable = @intCast(result.counters.abortable),
            },
        };
    }
    pub fn retire(pending: anytype, kept: [][]u8, published: bool) Retired {
        if (pending.len == 0) return .{};

        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputFileRetire", "input_file_retire");
        const texts = memory.borrowReadColumn([]u8, "text", pending);
        const publish = memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_publish" }, pending);
        const abort = memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_abort" }, pending);

        const input: std.meta.Child(rule.Input) = .{
            .pending = &.{
                .texts = @ptrCast(&texts),
                .publish = @ptrCast(&publish),
                .abort = @ptrCast(&abort),
                .count = pending.len,
            },
            .published = published,
        };

        var buffer: [4096]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

        defer arena.deinit();

        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const result = rule.executeIn(scratch.allocator(), &input) catch unreachable;

        for (result.rows, 0..) |row, index| {
            const position: usize = @intCast(row);
            kept[index] = pending[position].text;
            pending[position].text = "";
        }

        return .{ .count = result.rows.len, .bytes = @intCast(result.bytes) };
    }
    pub fn digest(stored: []const u8, text: []const u8, cached: bool) Digest {
        const input: std.meta.Child(digest_rule.Input) = .{ .stored = stored, .text = text, .cached = cached };
        var buffer: [facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return zx.columns.invoke(digest_rule.executeIn, scratch.allocator(), &input) catch unreachable;
    }
};

pub const ModuleVersions = struct {
    const memory = zx.memory;

    pub const Plan = struct {
        whole: bool,
        prefix: usize,
        tail: []const u64,
        pub fn at(self: Plan, row: usize) u64 {
            if (row < self.prefix) return row + 1;

            return if (self.tail.len == 0) 0 else self.tail[row - self.prefix];
        }
    };
    pub fn prepare(allocator: std.mem.Allocator, before: anytype, sources: anytype, previous_packages: ?*const [32]u8, packages: *const [32]u8) !Plan {
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputModuleVersions", "input_module_versions");
        const Input = std.meta.Child(rule.Input);
        const previous_paths = memory.borrowReferencedTextColumn("path", before);
        const previous_texts = memory.borrowReferencedTextPath(&.{ "parsed", "xml", "source" }, before);
        const paths = memory.borrowTextColumn("path", sources);
        const texts = memory.borrowTextColumn("source", sources);

        const input: Input = .{
            .prior = &.{ .paths = @ptrCast(&previous_paths), .texts = @ptrCast(&previous_texts), .count = before.len },
            .current = &.{ .paths = @ptrCast(&paths), .texts = @ptrCast(&texts), .count = sources.len },
            .before = if (previous_packages) |hash| hash else null,
            .packages = packages,
        };

        const result = try rule.executeIn(allocator, &input);

        return .{ .whole = result.whole, .prefix = @intCast(result.prefix), .tail = result.tail };
    }

    const transition_rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputModuleTransition", "input_module_transition");
    const TransitionInput = std.meta.Child(transition_rule.Input);
    pub const Operation = @FieldType(TransitionInput, "operation");
    pub const Slot = @FieldType(Transition, "next");
    pub const Transition = std.meta.Child(transition_rule.Output);

    pub fn transition(operation: Operation, pending: bool, already_current: bool) Transition {
        const input: TransitionInput = .{ .operation = operation, .pending = pending, .already_current = already_current };
        var memory_buffer: [128 + facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&memory_buffer);

        return (transition_rule.executeIn(scratch.allocator(), &input) catch unreachable).*;
    }
};

pub const Snapshot = struct {
    const reuse_rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputSnapshotReuse", "input_snapshot_reuse");
    pub const Input = std.meta.Child(reuse_rule.Input);
    pub const Files = std.meta.Child(@FieldType(Input, "current"));
    pub const Snapshot = std.meta.Child(@FieldType(Input, "previous"));
    pub const storage_limit: usize = settings.input_snapshot_snapshot_limit;
    const Hash = std.crypto.hash.Blake3;
    const Tag = [Hash.digest_length * 2]u8;
    pub const Time = struct { high: u32, low: u64 };
    pub const Metadata = struct { inode: std.Io.File.INode, size: u64, mtime: i96, ctime: i96 };
    pub const Observation = struct {
        path: []const u8,
        key: []const u8,
        inode: u64,
        size: u64,
        mtime_high: u32,
        mtime_low: u64,
        ctime_high: u32,
        ctime_low: u64,
        pub fn init(path: []const u8, key: []const u8, metadata: Metadata) Observation {
            const modified = timestamp(metadata.mtime);
            const changed = timestamp(metadata.ctime);

            return .{
                .path = path,
                .key = key,
                .inode = metadata.inode,
                .size = metadata.size,
                .mtime_high = modified.high,
                .mtime_low = modified.low,
                .ctime_high = changed.high,
                .ctime_low = changed.low,
            };
        }
    };
    pub fn open(allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!?[]const u8 {
        const accept = zx.facade.OperationWith(@import("generated_execution_compiler_facade"), "InputSnapshotAccept", "input_snapshot_accept", .{ .wrap_out = true });

        return accept.executeIn(allocator, bytes) catch |err| return envelopeFailure(err);
    }
    pub fn seal(payload: []const u8) ?Tag {
        const rule = zx.facade.OperationWith(@import("generated_execution_compiler_facade"), "InputSnapshotSeal", "input_snapshot_seal", .{ .wrap_out = true });
        var buffer: [4096 + facade_scratch.execution + facade_scratch.bytes(rule.Output)]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const tag = rule.executeIn(scratch.allocator(), payload) catch unreachable;

        return if (tag) |bytes| bytes[0..@sizeOf(Tag)].* else null;
    }
    fn envelopeFailure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };
    }
    pub fn timestamp(value: i96) Time {
        const parts = timeParts(value);
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputTimestampOrder", "input_timestamp_order");
        var buffer: [facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return .{ .high = rule.executeIn(scratch.allocator(), parts.high) catch unreachable, .low = parts.low };
    }

    pub const Borrow = struct { previous: u64 = 0, current: u64 = 0, borrowable: bool = false };

    pub fn residentMark(stored: Metadata, observed: Metadata, read: i96, borrow: Borrow) ?u64 {
        const rule = zx.facade.OperationWith(@import("generated_compiler_facade"), "InputResidentReuse", "input_resident_reuse", .{ .wrap_out = true });
        const Fields = std.meta.Child(rule.Input);
        const File = std.meta.Child(@FieldType(Fields, "stored"));
        const Span = std.meta.Child(@FieldType(File, "modified"));
        var buffer: [facade_scratch.compiler + facade_scratch.bytes(rule.Output)]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return rule.executeIn(scratch.allocator(), &.{
            .stored = &.{
                .inode = stored.inode,
                .size = stored.size,
                .modified = &zx.columns.view(Span, timeParts(stored.mtime)),
                .changed = &zx.columns.view(Span, timeParts(stored.ctime)),
            },
            .observed = &.{
                .inode = observed.inode,
                .size = observed.size,
                .modified = &zx.columns.view(Span, timeParts(observed.mtime)),
                .changed = &zx.columns.view(Span, timeParts(observed.ctime)),
            },
            .read = &zx.columns.view(Span, timeParts(read)),
            .borrow = &zx.columns.view(std.meta.Child(@FieldType(Fields, "borrow")), borrow),
        }) catch unreachable;
    }
    fn timeParts(value: i96) Time {
        const bits: u96 = @bitCast(value);

        return .{ .high = @truncate(bits >> 64), .low = @truncate(bits) };
    }
    pub fn reuse(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error!bool {
        return zx.columns.invoke(reuse_rule.executeIn, allocator, &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false,
        };
    }
};
