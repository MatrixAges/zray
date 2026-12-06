const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
pub const Passes = @import("program/bodies.zig").Prepared.Facts;
pub const PassesRef = *const Passes;
pub const Table = enum(u8) { input, output, inputs, outputs };
pub const Renewals = RenewalRows.Records;
pub const Flags = packed struct(u8) { frontier: bool = false, retract: bool = false, in_place: bool = false, normalize: bool = false, renew: bool = false, grow: bool = false, lazy: bool = false, buffered: bool = false };

pub const Plan = struct {
    const storage = RenewalRows;
    flags: []const Flags,
    renewals: Renewals = storage.none,
    transfers: []const u64 = &.{},
    slot_first: []const u32 = &.{},
    pub fn get(self: Plan, id: ir.ExprId) Flags {
        const index = @backingInt(id);

        return if (index < self.flags.len) self.flags[index] else .{};
    }
    pub fn fromColumns(record: anytype) Plan {
        return .{
            .flags = std.mem.bytesAsSlice(Flags, record.flags),
            .renewals = .{ .keys = record.renewals.keys, .paths = record.renewals.paths },
            .transfers = record.transfers,
            .slot_first = record.slot_first,
        };
    }

    pub fn columns(self: *const Plan, comptime View: type) View {
        return @import("zx").columns.storage.view(View, .{
            .flags = self.flags,
            .renewals = &self.renewals,
            .transfers = self.transfers,
            .slot_first = self.slot_first,
        });
    }
    pub fn copy(self: Plan, allocator: std.mem.Allocator) std.mem.Allocator.Error!Plan {
        const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessVisitAdoptPlan", "uniqueness_visit_adopt_plan");
        const rows = @import("row_output.zig");
        const Input = zx.facade.DerefOne(entry.Input);
        const src = self.columns(rows.Target(Input, "source"));

        const copied = try rows.Retain.retain(entry, allocator, Input{
            .source = zx.facade.ref(@FieldType(Input, "source"), &src),
            .memo = null,
        });

        return fromColumns(copied.plan);
    }
};

pub const MarkColumns = struct {
    output: []const bool = &.{},
    functions: []const u32 = &.{},
    slots: []const u32 = &.{},
    wants: []const u8 = &.{},
};

pub const ReadColumns = struct {
    kinds: []const u8 = &.{},
    functions: []const u32 = &.{},
    slots: []const u32 = &.{},
    values: []const u8 = &.{},
};

const RenewalRows = struct {
    pub const Records = struct {
        keys: []const u64 = &.{},
        paths: []const []const u32 = &.{},
    };

    pub const none: Records = .{};
};
