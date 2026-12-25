pub const Analysis = struct {
    element_storage: []const bool = &.{},
    state_elements: []const bool = &.{},
    selected: []const bool,
    borrowed: []const bool,
    unboxed: []const bool = &.{},
    val_aliases_abi: []const bool = &.{},
    view_aliases_abi: []const bool = &.{},
    keys: []const [32]u8,
    queries: []const Queries.Kind = &.{},
    pub const Queries = struct {
        pub const Kind = @FieldType(@import("zx").facade.DerefOne(@typeInfo(@TypeOf(@import("generated_genz_exports").public_entry_policy)).@"fn".param_types[1].?), "input_query");
    };
};
