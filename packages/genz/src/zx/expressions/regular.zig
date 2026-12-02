const std = @import("std");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const resolve = @import("requests.zig").resolve;

pub fn regular(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *std.meta.Child(entry.Input)) Lower.Error!entry.Output {
    const Resume = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(entry.Input), "resume")));
    const Receipt = std.meta.Child(@FieldType(Resume, "receipt"));
    var receipt: Receipt = undefined;
    var outcome = entry.executeIn(allocator, input) catch |err| return publication.failure(err);

    while (outcome.work) |work| {
        receipt = try resolve(self, allocator, work, Receipt);

        input.@"resume" = &.{ .state = outcome, .receipt = &receipt };
        outcome = entry.executeIn(allocator, input) catch |err| return publication.failure(err);
    }

    return outcome;
}
