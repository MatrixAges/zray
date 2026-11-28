const Lower = @import("lower.zig");
const scope = @import("functions/scope.zig");
const borrow = @import("expressions/evaluate.zig").borrow;

pub fn openPreconditionScope(parent: *anyopaque, child: *anyopaque, index: u64) Lower.Error!void {
    const self = borrow(parent);
    const contracts = &self.program.contracts;
    const row: usize = @intCast(index);
    const predicate = borrow(child);

    predicate.* = scope.inherit(self, .Predicate);

    scope.installPredicate(&predicate.program, contracts, row);

    try predicate.refreshEntry();
    try scope.reserve(predicate, self.allocator, .Predicate);
}

pub fn publishPreconditionScope(parent: *anyopaque, child: *anyopaque) void {
    scope.publish(borrow(parent), borrow(child), .Predicate);
}
