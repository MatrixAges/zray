const Lower = @import("lower.zig");
const scope = @import("functions/scope.zig");

pub fn open(self: *Lower, predicate: *Lower, index: u64) Lower.Error!void {
    const contracts = &self.program.contracts;
    const row: usize = @intCast(index);

    predicate.* = scope.inherit(self, .Predicate);

    scope.installPredicate(&predicate.program, contracts, row);

    try predicate.refreshEntry();
    try scope.reserve(predicate, self.allocator, .Predicate);
}

pub fn publish(parent: *Lower, predicate: *const Lower) void {
    scope.publish(parent, predicate, .Predicate);
}
