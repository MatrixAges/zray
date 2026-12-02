const abi = @import("zxc_abi");

comptime {
    if (abi.Weight != u32) @compileError("unexpected weight type");
}
