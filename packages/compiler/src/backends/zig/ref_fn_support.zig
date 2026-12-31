const std = @import("std");
const zx = @import("zx");
const modules = @import("modules.zig");
const generating = @import("genz").zx.modules;
const names_mod = @import("genz").zx.names;
const references = @import("genz").zx.references;
const Cache = @import("cache.zig");

pub fn createBatch(owned: std.mem.Allocator, backing: std.mem.Allocator, scratch: std.mem.Allocator, app: *const zx.ir.Program, nominal_types: anytype, cache: ?*Cache) modules.Error!modules.Batch {
    const prep = try @import("genz").zx.prepareWithWorkspace(scratch, backing, app.*);
    var facts = try generating.Analysis.create(backing, prep);

    errdefer facts.deinit();

    const full = try names_mod.createWith(owned, backing, prep, nominal_types, .{ .io = facts.value.io, .process = facts.value.process });

    return modules.Batch.fromAnalysis(backing, prep, full, cache, facts);
}

pub fn appendMissingFns(owned: std.mem.Allocator, backing: std.mem.Allocator, batch: *const modules.Batch, roots: []const *const zx.ir.Program, calls: []const []const []const u8, out: *std.ArrayList(modules.File)) modules.Error!void {
    if (roots.len == 0) return;

    const plan = try references.plan(backing, backing, batch.program.functions, roots, &.{});

    defer backing.free(plan.needed);

    const units = try modules.publishFunctionUnits(backing, plan, &.{}, batch.analysis.value.value.values);

    defer backing.free(units);

    const files = try modules.functionFilesFrom(owned, batch, units, batch.program.native_modules.import_names, calls, &.{});

    for (files) |file| {
        for (out.items) |*existing| {
            if (!std.mem.eql(u8, existing.name, file.name)) continue;
            if (hasCall(file) and !hasCall(existing.*)) existing.* = file;

            break;
        } else try out.append(owned, file);
    }
}

fn hasCall(file: modules.File) bool {
    for (file.variants) |variant| if (std.mem.eql(u8, variant, "call")) return true;

    return false;
}

pub fn appendImportIfNeeded(owned: std.mem.Allocator, imps: []const []const u8, name: []const u8, needed: bool) std.mem.Allocator.Error![]const []const u8 {
    if (!needed) return imps;

    for (imps) |imp| if (std.mem.eql(u8, imp, name)) return imps;

    const updated = try owned.alloc([]const u8, imps.len + 1);

    @memcpy(updated[0..imps.len], imps);

    updated[imps.len] = name;

    return updated;
}

pub fn appendReferencedNativeImports(owned: std.mem.Allocator, imps: []const []const u8, source: []const u8, native_names: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    var current = imps;
    var buf: [256]u8 = undefined;

    for (native_names) |name| {
        const needle = if (name.len + 11 <= buf.len)
            std.fmt.bufPrint(&buf, "@import(\"{s}\")", .{name}) catch unreachable

        else
            try std.fmt.allocPrint(owned, "@import(\"{s}\")", .{name});

        const present = std.mem.indexOf(u8, source, needle) != null;

        current = try appendImportIfNeeded(owned, current, name, present);
    }

    return current;
}

/// Entries and bulk functions share one versioned format.
pub const RenderCache = struct {
    pub fn key(digest: [32]u8) [32]u8 {
        var result: [32]u8 = undefined;

        zx.Sha256.hash(&("rendered-v2".* ++ digest), &result, .{});

        return result;
    }

    pub fn encode(allocator: std.mem.Allocator, rendered: generating.Rendered) generating.Error![]u8 {
        var size: usize = 5 + rendered.source.len;

        for (rendered.regular_calls) |name| size += 4 + name.len;

        const data = try allocator.alloc(u8, size);
        var cursor: usize = 5;

        data[0] = @intFromBool(rendered.uses_standard);

        std.mem.writeInt(u32, data[1..5], @intCast(rendered.regular_calls.len), .little);

        for (rendered.regular_calls) |name| {
            std.mem.writeInt(u32, data[cursor..][0..4], @intCast(name.len), .little);

            cursor += 4;

            @memcpy(data[cursor..][0..name.len], name);

            cursor += name.len;
        }

        @memcpy(data[cursor..], rendered.source);

        return data;
    }

    pub const View = struct { source: []const u8, regular_calls: []const []const u8 };

    pub fn view(allocator: std.mem.Allocator, data: []const u8) generating.Error!View {
        const calls = try allocator.alloc([]const u8, std.mem.readInt(u32, data[1..5], .little));
        const start = Cache.sourceStart(data, calls) orelse unreachable;

        return .{ .source = data[start..], .regular_calls = calls };
    }
    pub fn read(owned: std.mem.Allocator, data: []const u8) generating.Error!generating.Rendered {
        const decoded = try view(owned, data);

        defer owned.free(decoded.regular_calls);

        const source = try owned.dupe(u8, decoded.source);

        errdefer owned.free(source);

        return .{ .source = source, .uses_standard = data[0] == 1, .regular_calls = try generating.Rendered.dupeCalls(owned, decoded.regular_calls) };
    }

    pub fn put(store: *Cache, name: []const u8, digest: [32]u8, rendered: generating.Rendered) generating.Error!void {
        const data = try encode(std.heap.smp_allocator, rendered);

        errdefer std.heap.smp_allocator.free(data);

        try store.putRendered(name, digest, data, .shared);

        store.generated += 1;
    }
};
