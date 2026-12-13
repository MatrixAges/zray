const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");

pub const Result = union(enum) { ok: zx.ir.TypeId, fail: struct { code: []const u8, message: []const u8 } };

pub fn infer(allocator: std.mem.Allocator, temp: std.mem.Allocator, backing: std.mem.Allocator, p: anytype) rx.HostError!Result {
    const wrapped = try std.fmt.allocPrint(temp, "{{ {s} }}", .{p.raw});
    var parsed = try frontend.parseExpression(backing, wrapped, p.path);

    defer parsed.deinit();

    if (parsed.value == .diagnostic) return .{ .fail = .{ .code = @tagName(parsed.value.diagnostic.code), .message = try temp.dupe(u8, parsed.value.diagnostic.message) } };

    var comp = try frontend.expressions.compile(allocator, parsed.value.parsed, .{ .types = p.types.view(), .borrow_types = true, .type_storage = p.types, .type_allocator = allocator, .native_modules = p.natives, .aliases = p.aliases, .constants = p.constants, .scratch_backing = backing });

    defer comp.deinit();

    if (comp.value == .diagnostic) return .{ .fail = .{ .code = @tagName(comp.value.diagnostic.code), .message = try temp.dupe(u8, comp.value.diagnostic.message) } };

    const got = p.types.view().get(comp.value.ir.output_type);

    if (got != .object) return .{ .fail = .{ .code = "contract", .message = "getInitialState argument must be an object literal" } };

    const flds = got.object;
    const total = flds.len + 2;
    const names = try temp.alloc([]const u8, total);
    const tids = try temp.alloc(u32, total);

    names[0] = "entities";
    tids[0] = p.ent_tid;
    names[1] = "ids";
    tids[1] = p.ids_tid;

    for (0..flds.len) |i| {
        if (std.mem.eql(u8, flds.names[i], "ids") or std.mem.eql(u8, flds.names[i], "entities")) return .{ .fail = .{ .code = "contract", .message = "getInitialState extra fields cannot redefine ids or entities" } };

        names[2 + i] = flds.names[i];
        tids[2 + i] = flds.types[i];
    }

    for (1..total) |i| {
        var j = i;

        while (j > 0 and std.mem.order(u8, names[j], names[j - 1]) == .lt) : (j -= 1) {
            std.mem.swap([]const u8, &names[j], &names[j - 1]);
            std.mem.swap(u32, &tids[j], &tids[j - 1]);
        }
    }

    for (0..p.types.count()) |idx| {
        const cur = p.types.view().at(idx);

        if (cur == .object and cur.object.len == total) {
            const same = for (0..total) |k| {
                if (cur.object.types[k] != tids[k] or !std.mem.eql(u8, cur.object.names[k], names[k])) break false;
            } else true;

            if (same) return .{ .ok = @fromBackingInt(@as(u32, @intCast(idx))) };
        }
    }

    const new_id: zx.ir.TypeId = @fromBackingInt(@as(u32, @intCast(p.types.count())));

    try p.types.append(allocator, .{ .object = .{ .names = names, .types = tids, .len = total } });

    return .{ .ok = new_id };
}
