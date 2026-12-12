const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
pub const Passes = @import("program/bodies.zig").Prepared.Facts;
pub const PassesRef = *const Passes;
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
    pub fn copy(self: Plan, allocator: std.mem.Allocator) @import("root.zig").Error!Plan {
        const entry = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "UniquenessVisitReuse", "uniqueness_visit_reuse", .{ .wrap_out = true });
        const Input = zx.facade.DerefOne(entry.Input);
        const PlanIn = zx.facade.DerefOptionalField(Input, "plan");
        const src = self.columns(zx.facade.DerefField(PlanIn, "source"));
        const plan_val: PlanIn = .{ .source = zx.facade.ref(@FieldType(PlanIn, "source"), &src), .memo = null };

        const copied = (entry.executeValue(allocator, Input{
            .settlement = null,
            .demand = null,
            .plan = zx.facade.ref(@FieldType(Input, "plan"), &plan_val),
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => std.debug.panic("ownership record retention failed: {s}", .{@errorName(err)}),
        }).?;

        return fromColumns(copied.plan.?);
    }
};

pub const MarkColumns = struct {
    output: []const bool = &.{},
    functions: []const u32 = &.{},
    slots: []const u32 = &.{},
    wants: []const u8 = &.{},
};

const RenewalRows = struct {
    pub const Records = struct {
        keys: []const u64 = &.{},
        paths: []const []const u32 = &.{},
    };

    pub const none: Records = .{};
};
