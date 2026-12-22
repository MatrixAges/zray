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

pub fn appendMissingFns(owned: std.mem.Allocator, backing: std.mem.Allocator, batch: *const modules.Batch, existing: []const modules.File, roots: []const *const zx.ir.Program, out: *std.ArrayList(modules.File)) modules.Error!void {
    if (roots.len == 0) return;

    const plan = try references.plan(backing, backing, batch.program.functions, roots, &.{});

    defer backing.free(plan.needed);

    for (plan.needed, 0..) |need, id| {
        if (!need) continue;

        const fn_name = batch.names.functions[id];

        if (hasFile(existing, fn_name) or hasFile(out.items, fn_name)) continue;

        const rendered = try batch.emitWithDeps(owned, backing, .{ .function = @fromBackingInt(@intCast(id)) });

        const raw_imps: []const []const u8 = if (batch.program.functions.readExternal(id)) |ext| blk: {
            const arr = try owned.alloc([]const u8, 1);
            arr[0] = batch.program.native_modules.import_names[@backingInt(ext.module)];

            break :blk arr;
        } else try references.imports(owned, backing, batch.program.functions.expressions[id], batch.program.functions.contracts[id], batch.names.functions, &.{});

        const imps = try appendImportIfNeeded(owned, raw_imps, "zxc_standard", rendered.uses_standard);

        try out.append(owned, .{ .name = fn_name, .source = rendered.source, .imports = imps });
    }
}

pub fn appendImportIfNeeded(owned: std.mem.Allocator, imps: []const []const u8, name: []const u8, needed: bool) std.mem.Allocator.Error![]const []const u8 {
    if (!needed) return imps;

    for (imps) |imp| if (std.mem.eql(u8, imp, name)) return imps;

    const updated = try owned.alloc([]const u8, imps.len + 1);

    @memcpy(updated[0..imps.len], imps);

    updated[imps.len] = name;

    return updated;
}

fn hasFile(files: []const modules.File, name: []const u8) bool {
    for (files) |f| if (std.mem.eql(u8, f.name, name)) return true;

    return false;
}

/// Keep the dependency byte out of the source-only cache used by bulk function generation.
pub const RenderCache = struct {
    pub fn key(digest: [32]u8) [32]u8 {
        var result: [32]u8 = undefined;

        zx.Sha256.hash(&("rendered-v1".* ++ digest), &result, .{});

        return result;
    }
    pub fn valid(data: []const u8) bool {
        return data.len != 0 and data[0] <= 1;
    }

    pub fn read(owned: std.mem.Allocator, data: []const u8) generating.Error!generating.Rendered {
        return .{ .source = try owned.dupe(u8, data[1..]), .uses_standard = data[0] == 1 };
    }

    pub fn put(store: *Cache, name: []const u8, digest: [32]u8, rendered: generating.Rendered) generating.Error!void {
        const data = try std.heap.smp_allocator.alloc(u8, rendered.source.len + 1);

        errdefer std.heap.smp_allocator.free(data);

        data[0] = @intFromBool(rendered.uses_standard);

        @memcpy(data[1..], rendered.source);

        try store.putSharedAt(store.entries.position(name), name, digest, data);

        store.generated += 1;
    }
};
