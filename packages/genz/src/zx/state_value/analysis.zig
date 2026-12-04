const std = @import("std");

element_storage: []const bool = &.{},
selected: []const bool,
borrowed: []const bool,
unboxed: []const bool = &.{},
keys: []const [32]u8,
queries: []const Queries.Kind = &.{},

pub const Queries = struct {
    pub const Kind = @FieldType(std.meta.Child(@typeInfo(@TypeOf(@import("generated_genz_exports").public_entry_policy)).@"fn".param_types[1].?), "input_query");
};
