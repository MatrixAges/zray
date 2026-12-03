const std = @import("std");
const zx = @import("zx");
const Index = @import("hash_index.zig");
const Table = zx.ir.TypeTable;
const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeIndexRefresh", "type_index_refresh");
const Input = std.meta.Child(rule.Input);
pub const Layout = std.meta.Child(@FieldType(Input, "index"));

pub fn refresh(self: *Index, allocator: std.mem.Allocator, temporary: std.mem.Allocator, table: Table) std.mem.Allocator.Error!?Layout {
    if (table.count() < 64) return null;

    if (self.hashes.items.len != table.count()) {
        var scratch = std.heap.ArenaAllocator.init(temporary);

        defer scratch.deinit();

        const index = self.view(Layout);

        const update = rule.executeIn(scratch.allocator(), &Input{
            .table = &Table.borrow(std.meta.Child(@FieldType(Input, "table")), table),
            .index = &index,
        }) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (update.value) |plan| {
            var refreshed: Index = .{};

            errdefer refreshed.deinit(allocator);

            const target = if (plan.refreshed != null) &refreshed else self;

            try target.reserve(allocator, plan.refreshed, plan.rows.len);

            target.publish(plan.refreshed);

            for (plan.rows) |row| target.append(row.hash, @intCast(row.slot));

            if (plan.refreshed != null) {
                self.deinit(allocator);

                self.* = refreshed;
            }
        }
    }

    return self.view(Layout);
}

