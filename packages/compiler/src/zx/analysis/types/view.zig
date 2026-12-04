const ast = @import("zx").ast;

pub const Native = struct {
    pub const Ref = *const ast.Type;

    items: []const ast.Declaration,
};

pub fn Indexed(comptime Storage: type) type {
    return struct {
        pub const Ref = union(enum) { node: usize, enumeration: usize };
        source: []const u8,
        storage: Storage,
    };
}
