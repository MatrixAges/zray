const std = @import("std");
const Layouts = @import("../ir.zig").Layouts;
const ir = @import("../ir.zig");
const Self = @This();
const column_storage = @import("../columns.zig").storage;
pub const Kind = if (Layouts != void) Layouts.ContractKind else enum { Requires, Ensures };

expressions: []const ir.ExpressionTable = &.{},
kinds: []const Kind = &.{},
predicates: []const u32 = &.{},
span_end: []const u64 = &.{},
span_start: []const u64 = &.{},
symbols: []const ir.SymbolTable = &.{},
pub fn count(self: Self) usize {
    return self.kinds.len;
}

pub fn at(self: Self, index: usize) ir.Contract {
    return .{
        .kind = switch (self.kinds[index]) {
            .Requires => .requires,
            .Ensures => .ensures,
        },
        .symbols = self.symbols[index],
        .expressions = self.expressions[index],
        .predicate = @fromBackingInt(self.predicates[index]),
        .span = .{ .start = @intCast(self.span_start[index]), .end = @intCast(self.span_end[index]) },
    };
}

pub fn validStructure(self: Self) bool {
    if (self.count() > std.math.maxInt(u32)) return false;

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        if (@field(self, name).len != self.count()) return false;
    }

    for (self.span_start, self.span_end) |start, end| {
        if (start > std.math.maxInt(usize) or end > std.math.maxInt(usize)) return false;
    }

    return true;
}

pub fn fromValues(allocator: std.mem.Allocator, values: []const ir.Contract) std.mem.Allocator.Error!Self {
    var storage: Storage = .{};

    errdefer storage.deinit(allocator);

    for (values) |value| try storage.append(allocator, value);

    return storage.finish(allocator);
}

pub const Storage = struct {
    const Table = Self;

    expressions: column_storage.List(Table, "expressions") = .empty,
    kinds: column_storage.List(Table, "kinds") = .empty,
    predicates: column_storage.List(Table, "predicates") = .empty,
    span_end: column_storage.List(Table, "span_end") = .empty,
    span_start: column_storage.List(Table, "span_start") = .empty,
    symbols: column_storage.List(Table, "symbols") = .empty,
    pub fn count(self: *const Storage) usize {
        return self.kinds.items.len;
    }
    pub fn append(self: *Storage, allocator: std.mem.Allocator, value: ir.Contract) std.mem.Allocator.Error!void {
        if (self.count() == std.math.maxInt(u32)) return error.OutOfMemory;
        try column_storage.reserve(self, allocator, 1);

        self.kinds.appendAssumeCapacity(switch (value.kind) {
            .requires => .Requires,
            .ensures => .Ensures,
        });

        self.predicates.appendAssumeCapacity(@backingInt(value.predicate));
        self.span_start.appendAssumeCapacity(value.span.start);
        self.span_end.appendAssumeCapacity(value.span.end);
        self.symbols.appendAssumeCapacity(value.symbols);
        self.expressions.appendAssumeCapacity(value.expressions);
    }

    pub fn view(self: *const Storage) Table {
        return column_storage.items(Table, self);
    }
    pub fn finish(self: *Storage, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
        return column_storage.finish(Table, self, allocator);
    }
    pub fn deinit(self: *Storage, allocator: std.mem.Allocator) void {
        column_storage.deinit(self, allocator);
    }
};
