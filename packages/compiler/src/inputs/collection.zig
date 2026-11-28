const std = @import("std");
const zx = @import("zx");
const generated = @import("parser_options").generated_parser;
const file_kind = if (generated) @import("generated_input_file_kind") else void;
pub const Kind = if (generated) file_kind.Output else enum { Ignored, ZX, RX, Template };
pub const interface_seed = @import("collection/interface_seed.zig");

pub fn kind(name: []const u8) Kind {
    if (comptime generated) {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return file_kind.executeValue(empty.allocator(), name) catch unreachable;
    }

    if (std.mem.endsWith(u8, name, ".zx")) return .ZX;
    if (std.mem.endsWith(u8, name, ".rx")) return .RX;
    if (std.mem.endsWith(u8, name, ".tpl")) return .Template;

    return .Ignored;
}

pub fn qualify(allocator: std.mem.Allocator, prefix: []const u8, parent: []const u8, name: []const u8) std.mem.Allocator.Error![]const u8 {
    if (comptime generated) {
        const rule = @import("generated_input_logical_path");
        const Input = if (@typeInfo(rule.Input) == .pointer) std.meta.Child(rule.Input) else rule.Input;

        const request: Input = .{
            .prefix = prefix,
            .parent = parent,
            .name = name,
        };

        return zx.columns.invoke(rule.executeValue, allocator, &request);
    }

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
    pub fn prepare(allocator: std.mem.Allocator, files: []const Document) !Plan {
        if (comptime !order.available) return prepareSeed(allocator, files);

        const rule = @import("generated_input_catalog_plan");
        const paths = zx.memory.borrowTextColumn("path", files);
        const kinds = zx.memory.borrowReadColumn(u8, "kind", files);

        const input: std.meta.Child(rule.Input) = .{
            .order = &.{ .paths = @ptrCast(&paths), .count = files.len },
            .kinds = &.{ .rows = @ptrCast(&kinds), .zx = @backingInt(Kind.ZX), .rx = @backingInt(Kind.RX) },
        };

        const result = try zx.columns.invoke(rule.executeValue, allocator, &input);

        return .{
            .source_rows = result.sources,
            .module_rows = result.modules,
            .template_rows = result.templates,
            .sources = result.sources.len,
            .modules = result.modules.len,
        };
    }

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
    fn prepareSeed(allocator: std.mem.Allocator, files: []const Document) !Plan {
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
    pub const available = generated;

    pub fn positions(allocator: std.mem.Allocator, count: usize) ![]u64 {
        const rows = try allocator.alloc(u64, count);

        for (rows, 0..) |*row, index| row.* = index;

        return rows;
    }
    pub fn sort(comptime Row: type, backing: std.mem.Allocator, rows: []Row) !void {
        if (rows.len < 2) return;
        if (comptime !generated) return sortSeed(Row, rows);

        var scratch = std.heap.ArenaAllocator.init(backing);

        defer scratch.deinit();

        const allocator = scratch.allocator();
        const rule = @import("generated_input_path_apply");
        const paths = zx.memory.borrowTextColumn("path", rows);
        const input: std.meta.Child(rule.Input) = .{ .paths = @ptrCast(&paths), .count = rows.len };
        const plan = try zx.columns.invoke(rule.executeValue, allocator, &input);
        var start: usize = 0;

        for (plan.ends) |end_u64| {
            const end: usize = @intCast(end_u64);
            const cycle = plan.indices[start..end];
            const saved = rows[@intCast(cycle[0])];
            var index: usize = 0;

            while (index + 1 < cycle.len) : (index += 1) {
                rows[@intCast(cycle[index])] = rows[@intCast(cycle[index + 1])];
            }

            rows[@intCast(cycle[cycle.len - 1])] = saved;

            start = end;
        }
    }
    pub fn select(comptime Row: type, backing: std.mem.Allocator, source: []const Row, indices: []const u64, target: []Row) !void {
        if (comptime !generated) {
            for (target, indices) |*row, index| row.* = source[@intCast(index)];

            return;
        }

        var scratch = std.heap.ArenaAllocator.init(backing);

        defer scratch.deinit();

        const memory = zx.memory;
        const rule = @import("generated_input_row_selection");
        const from = memory.borrowNestedColumn(Row, &.{}, source);

        const input: std.meta.Child(rule.Input) = .{
            .source = @ptrCast(&from),
            .indices = indices,
            .width = @sizeOf(Row),
        };

        const records = try zx.columns.invoke(rule.executeValue, scratch.allocator(), &input);

        for (records, target) |record, *slot| {
            @memcpy(std.mem.asBytes(slot), record);
        }
    }
    fn sortSeed(comptime Row: type, rows: []Row) void {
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
        if (comptime !generated) {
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

        const rule = @import("generated_input_directory_file");

        const request: std.meta.Child(rule.Input) = .{
            .base = base,
            .parent = "",
            .name = name,
            .prefix_length = prefix_length,
            .lookup_limit = lookup_limit,
        };

        const selected = (try zx.columns.invoke(rule.executeValue, allocator, &request)) orelse return null;

        return .{
            .kind = @fromBackingInt(@intCast(@backingInt(selected.kind))),
            .path = selected.path,
            .relative = selected.relative,
            .lookup = selected.lookup,
            .retain = selected.retain,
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
    pub fn seedFlatten(allocator: std.mem.Allocator, listings: anytype, entries: anytype, prefix_length: usize, copy_paths: bool) !void {
        var next: usize = 0;

        for (listings) |listing| {
            const output = entries[next..][0..listing.files.len];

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
    const seed = @import("collection/darwin/seed.zig");
    pub const settings = if (generated) @import("generated_input_darwin_constants").@"zx.constants" else seed;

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
    pub fn decode(buffer: []const u8, offset: usize, rows: []Record, endian: std.builtin.Endian) error{InvalidDirectoryRecord}!usize {
        if (comptime !generated) return seed.decode(buffer, offset, rows, endian);

        const rule = @import("generated_input_darwin_decode");
        const Parameter = rule.Input;
        const Input = if (comptime @typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

        defer arena.deinit();

        var scratch_bytes: [4096]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_bytes, arena.allocator());

        const input: Input = .{
            .buffer = buffer,
            .offset = offset,
            .count = rows.len,
            .little_endian = endian == .little,
        };

        const decoded = (rule.executeValue(fallback.allocator(), if (comptime @typeInfo(Parameter) == .pointer) &input else input) catch return error.InvalidDirectoryRecord) orelse return error.InvalidDirectoryRecord;

        for (rows, decoded.rows) |*dst, src| {
            dst.* = .{
                .name = src.name,
                .kind = src.kind,
                .has_metadata = src.has_metadata,
                .inode = src.inode,
                .size = src.size,
                .modified_seconds = src.modified_seconds,
                .modified_nanos = src.modified_nanos,
                .changed_seconds = src.changed_seconds,
                .changed_nanos = src.changed_nanos,
            };
        }

        return @intCast(decoded.offset);
    }
};
