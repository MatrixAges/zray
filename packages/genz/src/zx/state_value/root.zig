const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const Lower = @import("../lower.zig");
pub const Analysis = @import("analysis.zig");
pub const conversion = @import("conversion.zig");
const Cache = @import("../expression_map.zig").Map(ir.ExprId);
const Represented = Scope.Frame(.Represented);
const Borrowed = Scope.Frame(.Borrowed);

pub fn enter(lowering: *Lower) Lower.Error!?Represented {
    if (!Scope.applies(lowering, .Represented)) return null;

    return try Represent.activate(lowering);
}

pub fn enterBorrowed(lowering: *Lower) Borrowed {
    return Scope.activate(lowering, .Borrowed, .{ .state_active = false });
}

pub const Scope = struct {
    const scope_fn = @import("generated_genz_exports").lowering_scopeValue;
    const Form = @typeInfo(@TypeOf(scope_fn)).@"fn".param_types[1].?;
    const Plan = @typeInfo(@typeInfo(@TypeOf(scope_fn)).@"fn".return_type.?).error_union.payload;
    const Field = @FieldType(Plan, "first");

    pub fn Frame(comptime form: Form) type {
        const fields = comptime fieldsFor(form);

        return struct {
            const Self = @This();
            pub const Values = FieldTypes(fields);
            lowering: *Lower,
            previous: Values,
            pub inline fn restore(self: Self) void {
                inline for (fields) |field| {
                    @field(self.lowering, name(field)) = @field(self.previous, name(field));
                }
            }
        };
    }

    pub inline fn activate(lowering: *Lower, comptime form: Form, next: Frame(form).Values) Frame(form) {
        var previous: Frame(form).Values = undefined;

        inline for (comptime fieldsFor(form)) |field| {
            const slot = comptime name(field);

            @field(previous, slot) = @field(lowering, slot);
            @field(lowering, slot) = @field(next, slot);
        }

        return .{ .lowering = lowering, .previous = previous };
    }

    pub inline fn applies(lowering: *const Lower, comptime form: Form) bool {
        const if_inactive = (comptime plan(form)).if_inactive;

        return !if_inactive or !lowering.state_active;
    }
    fn FieldTypes(comptime fields: []const Field) type {
        var names: [fields.len][]const u8 = undefined;
        var types: [fields.len]type = undefined;

        for (fields, &names, &types) |field, *key, *value| {
            key.* = name(field);
            value.* = @FieldType(Lower, key.*);
        }

        return @Struct(.auto, null, &names, &types, &@splat(.{}));
    }
    fn name(field: Field) []const u8 {
        return switch (field) {
            .StateActive => "state_active",
            .Cache => "cache",
            .Plan => "plan",
            .ValueOutput => "value_output",
            .IterationValue => "iteration_value",
            .LoopFields => "loop_fields",
            .DeferredLists => "deferred_lists",
        };
    }

    fn fieldsFor(comptime form: Form) []const Field {
        const grouping = comptime plan(form);

        return if (grouping.second) |second| &.{ grouping.first, second } else &.{grouping.first};
    }
    fn plan(comptime form: Form) Plan {
        @setEvalBranchQuota(10_000);

        return scope_fn(.failing, form) catch unreachable;
    }
};

pub const Represent = struct {
    const emission = @import("conversion.zig").Emission;

    pub fn activate(self: *Lower) Lower.Error!Scope.Frame(.Represented) {
        var cache = if (self.cache.count != 0) try emission.represent(self) else Cache.empty;
        cache.allocator = self.allocator;

        return Scope.activate(self, .Represented, .{ .cache = cache, .state_active = true });
    }
};
