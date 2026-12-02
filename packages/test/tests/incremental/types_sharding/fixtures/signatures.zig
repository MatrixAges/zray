const arity = @import("zxc_abi");

pub const used = struct {
    pub const call = fn (arity.Node) u32;
};

pub const unused = struct {
    pub const call = fn (arity.Unrelated) void;
};
