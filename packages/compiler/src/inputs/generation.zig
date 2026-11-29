const std = @import("std");
const zx = @import("zx");
const InputDigest = Fingerprint.Digest;
pub const generated = @import("parser_options").generated_parser;

const settings = if (generated) @import("generated_generation_constants").@"zx.constants" else struct {
    pub const stamp_name = ".zxc-inputs";
    pub const stamp_width = @sizeOf(InputDigest) * 2;
};

pub const stamp_name = settings.stamp_name;
pub const stamp_width = settings.stamp_width;
pub const Stamp = [stamp_width]u8;

pub fn stamp(digest: *const InputDigest) Stamp {
    return std.fmt.bytesToHex(digest.*, .lower);
}

pub fn entries(allocator: std.mem.Allocator, source: anytype, roots: [][]const u8, exports: anytype) void {
    if (comptime !generated) {
        for (source, roots, exports) |entry, *root, *exported| {
            root.* = entry.path;
            exported.* = .{ .name = entry.name, .path = entry.path };
        }

        return;
    }

    const memory = zx.memory;
    const paths = memory.borrowTextColumn("path", source);
    const names = memory.borrowTextColumn("name", source);
    const rule = @import("generated_generation_entries");
    var buffer: [2048]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const input: std.meta.Child(rule.Input) = .{
        .paths = @ptrCast(&paths),
        .names = @ptrCast(&names),
        .count = source.len,
    };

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
    if (comptime !generated) return std.fmt.allocPrint(allocator, "bootstrap: {d} entries, {d} modules analyzed, {d} reused{s}, {d} function files, {d} generated, {d} reused; infer {d}ms, emit {d}ms, write {d}ms\n", .{
        counts.entries, counts.analyzed,  counts.reused, if (counts.bodies_only) " (bodies only)" else "",
        counts.files,   counts.generated, counts.cached, durations.infer,
        durations.emit, durations.write,
    });

    const rule = @import("generated_generation_report");
    const Input = std.meta.Child(rule.Input);
    const values = zx.columns.view(std.meta.Child(@FieldType(Input, "counts")), &counts);
    var buffer: [1024]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena = std.heap.ArenaAllocator.init(backing.allocator());

    defer arena.deinit();

    const input: Input = .{
        .counts = &values,
        .durations = &.{ .infer = durations.infer, .emit = durations.emit, .write = durations.write },
    };

    const summary = try rule.executeIn(arena.allocator(), &input);

    return allocator.dupe(u8, summary);
}

pub const Fingerprint = struct {
    pub const Digest = [zx.Sha256.digest_length]u8;
    pub const Hash = struct {
        state: std.Io.Writer.Hashing(zx.Sha256),
        pub fn init(buffer: []u8) Hash {
            return .{ .state = .init(buffer) };
        }

        pub fn finish(self: *Hash) Digest {
            self.state.writer.flush() catch unreachable;

            var result: Digest = undefined;

            self.state.hasher.final(&result);

            return result;
        }
    };
    pub const Frame = struct { content: Digest, shape: Digest };

    pub fn seedFrame(generator: *const Digest, manifest: []const u8, modules: anytype, interfaces: anytype) Frame {
        var content_buffer: [1024]u8 = undefined;
        var shape_buffer: [1024]u8 = undefined;
        var content = Hash.init(&content_buffer);
        var shape = Hash.init(&shape_buffer);

        frameSeed(&content, generator, manifest, true, modules, interfaces);
        frameSeed(&shape, generator, manifest, false, modules, interfaces);

        return .{ .content = content.finish(), .shape = shape.finish() };
    }
    fn frameSeed(hash: *Hash, generator: *const Digest, manifest: []const u8, texts: bool, modules: anytype, interfaces: anytype) void {
        hash.state.hasher.update(generator);
        field(&hash.state.hasher, if (texts) "frame" else "shape");
        field(&hash.state.hasher, manifest);

        for (modules) |*module| {
            field(&hash.state.hasher, module.path);
            if (texts) hash.state.hasher.update(&module.digest);
        }

        for (interfaces) |interface| field(&hash.state.hasher, interface.source);
    }

    pub fn packages(_: std.mem.Allocator, records: anytype) std.mem.Allocator.Error!Digest {
        var buffer: [1024]u8 = undefined;
        var hash = Hash.init(&buffer);

        for (records) |record| {
            field(&hash.state.hasher, record.specifier);
            field(&hash.state.hasher, record.entry);
        }

        return hash.finish();
    }

    pub fn seedOutput(digest: *const Digest, partitions: u32, sources: anytype, templates: anytype, cache: anytype) Digest {
        var buffer: [1024]u8 = undefined;
        var hash = Hash.init(&buffer);
        const out = &hash.state.hasher;

        field(out, "zxc.bootstrap.inputs.v2");
        out.update(digest);
        integer(u32, out, partitions);

        inline for (.{ sources, templates }) |rows| {
            for (rows) |row| {
                field(out, row.path);
                out.update(&cache.digest(row.path, row.source));
            }
        }

        return hash.finish();
    }
    pub fn snapshot(generator: *const Digest, partitions: u32, directory: []const u8, manifest: []const u8) Digest {
        var buffer: [1024]u8 = undefined;
        var hash = Hash.init(&buffer);

        hash.state.hasher.update(generator);
        integer(u32, &hash.state.hasher, partitions);
        field(&hash.state.hasher, directory);
        hash.state.hasher.update(manifest);

        return hash.finish();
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
    const seed = @import("file_versions/seed.zig");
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
    pub const Digest = enum { Hash, Reuse, Save };

    pub fn update(read: Read) Update {
        if (comptime !generated) return seed.update(read);

        const rule = @import("generated_input_file_update");
        const Input = std.meta.Child(rule.Input);
        const Previous = std.meta.Child(@typeInfo(@FieldType(Input, "previous")).optional.child);
        const previous: Previous = if (read.previous) |version| .{ .text = version.text, .mark = version.mark } else undefined;

        const input: Input = .{
            .previous = if (read.previous != null) &previous else null,
            .text = read.text,
            .borrowable = read.borrowable,
            .clock = &.{ .current = read.clock.current, .published = read.clock.published },
            .counters = &.{ .active = read.counters.active, .publishable = read.counters.publishable, .abortable = read.counters.abortable },
        };

        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

        return .{
            .reuse = result.reuse,
            .mark = result.mark,
            .previous = if (result.previous) |version| .{ .keep_on_publish = version.keep_on_publish, .keep_on_abort = version.keep_on_abort } else null,
            .counters = .{
                .active = @intCast(result.counters.active),
                .publishable = @intCast(result.counters.publishable),
                .abortable = @intCast(result.counters.abortable),
            },
        };
    }
    pub fn retire(pending: anytype, kept: [][]u8, published: bool) Retired {
        if (pending.len == 0) return .{};
        if (comptime !generated) return seed.retire(pending, kept, published);

        const rule = @import("generated_input_file_retire");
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
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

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
        if (comptime !generated) {
            if (stored.ptr != text.ptr or stored.len != text.len) return .Hash;

            return if (cached) .Reuse else .Save;
        }

        const rule = @import("generated_input_file_digest");
        const input: std.meta.Child(rule.Input) = .{ .stored = stored, .text = text, .cached = cached };
        var scratch = std.heap.FixedBufferAllocator.init(&.{});
        const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

        return switch (result) {
            .Hash => .Hash,
            .Reuse => .Reuse,
            .Save => .Save,
        };
    }
};

pub const ModuleVersions = struct {
    const memory = zx.memory;
    const seed = @import("module_versions/seed.zig");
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
        if (comptime !generated) return seed.prepare(allocator, before, sources, previous_packages, packages);

        const rule = @import("generated_input_module_versions");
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

    pub const Operation = enum { Publish, Discard, Restore };
    pub const Slot = enum { Current, Pending, Previous };
    pub const Transition = struct { next: Slot, drop_current: bool, drop_pending: bool, retain: bool };

    pub fn transition(operation: Operation, pending: bool, already_current: bool) Transition {
        if (comptime !generated) return seed.transition(operation, pending, already_current);

        const rule = @import("generated_input_module_transition");
        const Input = if (@typeInfo(rule.Input) == .pointer) std.meta.Child(rule.Input) else rule.Input;

        const input: Input = .{
            .operation = @fromBackingInt(@intCast(@backingInt(operation))),
            .pending = pending,
            .already_current = already_current,
        };

        var memory_buffer: [128]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&memory_buffer);
        const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

        return .{
            .next = @fromBackingInt(@intCast(@backingInt(result.next))),
            .drop_current = result.drop_current,
            .drop_pending = result.drop_pending,
            .retain = result.retain,
        };
    }
};

pub const Snapshot = struct {
    const reuse_rule = @import("generated_input_snapshot");
    pub const Input = std.meta.Child(reuse_rule.Input);
    pub const Files = std.meta.Child(@FieldType(Input, "current"));
    pub const Snapshot = std.meta.Child(@FieldType(Input, "previous"));
    const source = @import("parser_options").generated_parser;
    const envelope_seed = @import("snapshot/envelope_seed.zig");
    pub const storage_limit: usize = if (source) @import("generated_input_snapshot_constants").@"zx.constants".snapshot_limit else envelope_seed.limit;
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
        if (comptime !source) return envelope_seed.open(bytes, checksum);

        const accept = @import("generated_input_snapshot_accept");

        return accept.executeIn(allocator, bytes) catch |err| return envelopeFailure(err);
    }
    pub fn seal(payload: []const u8) ?Tag {
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const allowed = if (comptime source) @import("generated_input_snapshot_fits").executeValue(empty.allocator(), payload.len) catch unreachable else envelope_seed.fits(payload.len);

        return if (allowed) checksum(payload) else null;
    }
    fn checksum(payload: []const u8) Tag {
        var digest: [Hash.digest_length]u8 = undefined;

        Hash.hash(payload, &digest, .{});

        return std.fmt.bytesToHex(digest, .lower);
    }
    fn envelopeFailure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };
    }
    pub fn timestamp(value: i96) Time {
        const bits: u96 = @bitCast(value);

        return .{ .high = @as(u32, @truncate(bits >> 64)) ^ (1 << 31), .low = @truncate(bits) };
    }

    pub const Borrow = struct { previous: u64 = 0, current: u64 = 0, borrowable: bool = false };

    pub fn residentMark(stored: Metadata, observed: Metadata, read: i96, borrow: Borrow) ?u64 {
        if (comptime source) {
            const rule = @import("generated_input_resident_reuse");
            const Fields = std.meta.Child(rule.Input);
            const File = std.meta.Child(@FieldType(Fields, "stored"));
            const Span = std.meta.Child(@FieldType(File, "modified"));
            const stored_mtime = timeFields(Span, stored.mtime);
            const stored_ctime = timeFields(Span, stored.ctime);
            const found_mtime = timeFields(Span, observed.mtime);
            const found_ctime = timeFields(Span, observed.ctime);
            const last_read = timeFields(Span, read);
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            return rule.executeValue(empty.allocator(), &.{
                .stored = &.{ .inode = stored.inode, .size = stored.size, .modified = &stored_mtime, .changed = &stored_ctime },
                .observed = &.{ .inode = observed.inode, .size = observed.size, .modified = &found_mtime, .changed = &found_ctime },
                .read = &last_read,
                .borrow = &.{ .previous = borrow.previous, .current = borrow.current, .borrowable = borrow.borrowable },
            }) catch unreachable;
        }

        if (stored.inode != observed.inode or stored.size != observed.size or stored.mtime != observed.mtime or stored.ctime != observed.ctime or observed.ctime + std.time.ns_per_s >= read) return null;

        return if (borrow.previous == 0 and borrow.borrowable) borrow.current else borrow.previous;
    }
    fn timeFields(comptime Fields: type, value: i96) Fields {
        const parts = timestamp(value);

        return .{ .high = parts.high, .low = parts.low };
    }
    pub fn reuse(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error!bool {
        return zx.columns.invoke(reuse_rule.executeValue, allocator, &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false,
        };
    }
};

/// Source collection used by the initial bootstrap, before generation_request can run.
pub const SeedCollection = struct {
    pub const Kind = enum { Ignored, ZX, RX, Template };
    pub const interface_seed = @import("collection/interface_seed.zig");

    pub fn kind(name: []const u8) Kind {
        if (std.mem.endsWith(u8, name, ".zx")) return .ZX;
        if (std.mem.endsWith(u8, name, ".rx")) return .RX;
        if (std.mem.endsWith(u8, name, ".tpl")) return .Template;

        return .Ignored;
    }
    pub fn qualify(allocator: std.mem.Allocator, prefix: []const u8, parent: []const u8, name: []const u8) std.mem.Allocator.Error![]const u8 {
        return std.mem.concat(allocator, u8, &.{ prefix, parent, if (parent.len == 0) "" else "/", name });
    }
    pub const catalog = struct {
        pub const Document = struct { path: []const u8, text: []const u8, kind: u8 };

        pub const Plan = struct {
            source_rows: []const u64,
            module_rows: []const u64,
            template_rows: []const u64,
            sources: usize,
            modules: usize,
        };
        pub fn publish(files: []const Document, plan: Plan, output: anytype, packages: anytype, attach_templates: bool) !void {
            const Source = std.meta.Child(@TypeOf(output.sources));
            const templates: @FieldType(Source, "templates") = if (attach_templates) output.templates else &.{};

            for (plan.source_rows, output.sources) |row, *slot| {
                const file = files[@intCast(row)];

                slot.* = .{ .path = file.path, .source = file.text, .templates = templates };
            }

            for (plan.module_rows, output.modules) |row, *slot| {
                const file = files[@intCast(row)];

                slot.* = .{ .path = file.path, .source = file.text, .packages = packages };
            }

            for (plan.template_rows, output.templates) |row, *slot| {
                const file = files[@intCast(row)];

                slot.* = .{ .path = file.path, .source = file.text };
            }
        }
        pub fn prepare(allocator: std.mem.Allocator, files: []const Document) !Plan {
            const indices = try order.positions(allocator, files.len);

            std.mem.sort(u64, indices, files, struct {
                fn less(items: []const Document, left: u64, right: u64) bool {
                    return std.mem.lessThan(u8, items[@intCast(left)].path, items[@intCast(right)].path);
                }
            }.less);

            var zxc: usize = 0;
            var rxc: usize = 0;
            var txc: usize = 0;

            for (files) |file| {
                switch (@as(Kind, @fromBackingInt(@intCast(file.kind)))) {
                    .ZX => zxc += 1,
                    .RX => rxc += 1,
                    .Template => txc += 1,
                    .Ignored => unreachable,
                }
            }

            const source_rows = try allocator.alloc(u64, zxc);
            const module_rows = try allocator.alloc(u64, rxc);
            const template_rows = try allocator.alloc(u64, txc);
            var si: usize = 0;
            var mi: usize = 0;
            var ti: usize = 0;

            for (indices) |row| {
                switch (@as(Kind, @fromBackingInt(@intCast(files[@intCast(row)].kind)))) {
                    .ZX => {
                        source_rows[si] = row;
                        si += 1;
                    },
                    .RX => {
                        module_rows[mi] = row;
                        mi += 1;
                    },
                    .Template => {
                        template_rows[ti] = row;
                        ti += 1;
                    },
                    .Ignored => unreachable,
                }
            }

            return .{
                .source_rows = source_rows,
                .module_rows = module_rows,
                .template_rows = template_rows,
                .sources = zxc,
                .modules = rxc,
            };
        }
    };
    pub const order = struct {
        pub fn positions(allocator: std.mem.Allocator, count: usize) ![]u64 {
            const rows = try allocator.alloc(u64, count);

            for (rows, 0..) |*row, index| row.* = index;

            return rows;
        }
        pub fn sort(comptime Row: type, _: std.mem.Allocator, rows: []Row) !void {
            if (rows.len < 2) return;

            std.mem.sort(Row, rows, {}, struct {
                fn less(_: void, left: Row, right: Row) bool {
                    return std.mem.lessThan(u8, left.path, right.path);
                }
            }.less);
        }
    };
    pub const directory = struct {
        pub const File = struct {
            kind: Kind,
            path: []const u8,
            relative: []const u8,
            lookup: bool,
            retain: bool,
        };
        pub const Schedule = struct { next: []const []const u8, files: usize };

        pub fn file(allocator: std.mem.Allocator, base: []const u8, name: []const u8, prefix_length: usize, lookup_limit: usize) !?File {
            const selected = kind(name);

            if (selected == .Ignored) return null;

            const path = try std.mem.concat(allocator, u8, &.{ base, name });

            return .{
                .kind = selected,
                .path = path,
                .relative = path[prefix_length..],
                .lookup = path.len <= lookup_limit,
                .retain = selected != .RX,
            };
        }
        pub fn seedSchedule(allocator: std.mem.Allocator, parents: []const []const u8, listings: anytype) !Schedule {
            var next: std.ArrayList([]const u8) = .empty;
            var files: usize = 0;

            for (parents, listings) |parent, listing| {
                files += listing.files.len;

                for (listing.directories) |name| try next.append(allocator, try qualify(allocator, "", parent, name));
            }

            return .{ .next = next.items, .files = files };
        }
        pub fn seedFlatten(allocator: std.mem.Allocator, listings: anytype, output_entries: anytype, prefix_length: usize, copy_paths: bool) !void {
            var next: usize = 0;

            for (listings) |listing| {
                const output = output_entries[next..][0..listing.files.len];

                @memcpy(output, listing.files);

                if (copy_paths) for (output) |*item| {
                    item.path = try allocator.dupe(u8, item.path);
                    item.relative = item.path[prefix_length..];
                };

                next += output.len;
            }
        }
    };
    pub const darwin_directory = struct {
        pub const settings = @import("collection/darwin/seed.zig");
        pub const decode = darwin_directory.settings.decode;
        pub const Record = struct {
            name: []const u8,
            kind: u8,
            has_metadata: bool,
            inode: u64,
            size: u64,
            modified_seconds: u64,
            modified_nanos: u64,
            changed_seconds: u64,
            changed_nanos: u64,
        };
    };
};
