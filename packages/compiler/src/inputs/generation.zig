const std = @import("std");
const facade_scratch = @import("../backends/facade/scratch.zig");
const zx = @import("zx");
const settings = @import("generated_bootstrap_constants").@"zx.constants";

pub const stamp_name = settings.generation_stamp_name;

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
};

pub const FileVersions = struct {
    const memory = zx.memory;
    const ParseCache = @import("frontend").project.ParseCache;
    pub const Clock = ParseCache.Clock;
    pub const Retention = struct { keep_on_publish: bool, keep_on_abort: bool };
    pub const publishClock = ParseCache.publishClock;
    pub const Version = struct { text: []const u8, mark: u64 };
    pub const Counters = struct { active: usize = 0, publishable: usize = 0, abortable: usize = 0 };
    pub const Read = struct {
        previous: ?Version,
        text: []const u8,
        borrowable: bool,
        clock: Clock,
        counters: Counters,
    };

    pub const Update = struct { reuse: bool, mark: u64, previous: ?Retention, counters: Counters };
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
            .previous = zx.columns.view(?Retention, result.previous),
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
        matched: ?usize,
        whole: bool,
        prefix: usize,
        tail: []const u64,
        is_store: []const bool,
        store_rows: []const u64,
        regular_rows: []const u64,
        pub fn at(self: Plan, row: usize) u64 {
            if (row < self.prefix) return row + 1;

            return if (self.tail.len == 0) 0 else self.tail[row - self.prefix];
        }
    };
    pub fn prepare(allocator: std.mem.Allocator, slots: anytype, sources: anytype, packages: *const [32]u8) !Plan {
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputModuleVersions", "input_module_versions");
        const Input = std.meta.Child(rule.Input);
        const SlotElem = std.meta.Elem(@FieldType(Input, "slots"));
        const slot_is_ptr = @typeInfo(SlotElem) == .pointer;
        const Slot = if (slot_is_ptr) std.meta.Child(SlotElem) else SlotElem;
        const PriorField = @FieldType(Slot, "prior");
        const prior_is_ptr = @typeInfo(PriorField) == .pointer;
        const Prior = if (prior_is_ptr) std.meta.Child(PriorField) else PriorField;
        var slot_paths: [8]memory.IndirectTextColumn = undefined;
        var slot_texts: [8]memory.IndirectTextColumn = undefined;
        var slot_priors: [8]Prior = undefined;
        var slot_rows: [8]Slot = undefined;
        var slot_ptrs: [8]SlotElem = undefined;
        var slot_count: usize = 0;

        for (slots) |maybe| {
            const batch = maybe orelse break;

            slot_paths[slot_count] = memory.borrowReferencedTextColumn("path", batch.versions);
            slot_texts[slot_count] = memory.borrowReferencedTextPath(&.{ "parsed", "xml", "source" }, batch.versions);
            slot_priors[slot_count] = .{ .paths = @ptrCast(&slot_paths[slot_count]), .texts = @ptrCast(&slot_texts[slot_count]), .count = batch.versions.len };
            slot_rows[slot_count] = .{ .prior = if (prior_is_ptr) &slot_priors[slot_count] else slot_priors[slot_count], .packages = &batch.packages };
            slot_ptrs[slot_count] = if (slot_is_ptr) &slot_rows[slot_count] else slot_rows[slot_count];
            slot_count += 1;
        }

        const paths = memory.borrowTextColumn("path", sources);
        const texts = memory.borrowTextColumn("source", sources);

        const input: Input = .{
            .slots = slot_ptrs[0..slot_count],
            .current = &.{ .paths = @ptrCast(&paths), .texts = @ptrCast(&texts), .count = sources.len },
            .packages = packages,
        };

        const result = try rule.executeIn(allocator, &input);

        return .{
            .matched = if (result.matched) |m| @intCast(m) else null,
            .whole = result.whole,
            .prefix = @intCast(result.prefix),
            .tail = result.tail,
            .is_store = result.is_store,
            .store_rows = result.store_rows,
            .regular_rows = result.regular_rows,
        };
    }

    const transition_rule = zx.facade.Operation(@import("generated_compiler_facade"), "InputModuleTransition", "input_module_transition");
    const TransitionInput = std.meta.Child(transition_rule.Input);
    pub const Operation = @FieldType(TransitionInput, "operation");
    pub const Transition = std.meta.Child(transition_rule.Output);

    pub fn transition(operation: Operation, matched: ?u64, capacity: u64) Transition {
        const input: TransitionInput = .{ .operation = operation, .matched = matched, .capacity = capacity };
        var memory_buffer: [128 + facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&memory_buffer);

        return (transition_rule.executeIn(scratch.allocator(), &input) catch unreachable).*;
    }
};

pub const Snapshot = struct {
    pub const Time = struct { high: u32, low: u64 };
    pub const Metadata = struct { inode: std.Io.File.INode, size: u64, mtime: i96, ctime: i96 };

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
};
