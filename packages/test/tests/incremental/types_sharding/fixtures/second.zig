const zx_abi = @import("zxc_abi");

export fn second() u32 {
    return @bitSizeOf((zx_abi).Unrelated);
}
