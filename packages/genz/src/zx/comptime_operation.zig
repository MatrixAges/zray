const std = @import("std");

pub fn Output(comptime Facade: type, comptime field: []const u8) type {
    const result = @typeInfo(@typeInfo(@TypeOf(Facade.executeValue)).@"fn".return_type.?).error_union.payload;

    return @typeInfo(@FieldType(result, field)).optional.child;
}

pub fn executeValue(comptime Facade: type, comptime tag: []const u8, comptime field: []const u8, comptime value: anytype) Output(Facade, field) {
    @setEvalBranchQuota(10_000);

    const Request = @typeInfo(@TypeOf(Facade.executeValue)).@"fn".param_types[1].?;
    var request = std.mem.zeroInit(Request, .{ .op = @field(@FieldType(Request, "op"), tag) });

    @field(request, field) = value;

    const response = Facade.executeValue(.failing, request) catch unreachable;

    return @field(response, field).?;
}
