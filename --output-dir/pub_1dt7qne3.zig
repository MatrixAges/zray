const std = @import("std");
const zx_abi = @import("zxc_abi");
pub const Input = (zx_abi).typ_5f4wz0ap;
pub const Output = (zx_abi).typ_el7go7qh;
pub const requires_io = false;
pub const requires_process = false;
const zx_shape_0 = .{ .kind = .scalar, };
const zx_shape_1 = .{ .kind = .object, .fields = .{ .n = zx_shape_0, }, };
const zx_shape_2 = .{ .kind = .list, .child = zx_shape_0, };
const zx_shape_3 = .{ .kind = .object, .fields = .{ .first = zx_shape_2, .next = zx_shape_2, }, };
pub const input_shape = zx_shape_1;
pub const output_shape = zx_shape_3;

pub fn executeIn(allocator: ((std).mem).Allocator, in: (zx_abi).typ_5f4wz0ap) error{ IndexOutOfBounds, OutOfMemory, Overflow, }!(zx_abi).typ_el7go7qh {
    @setRuntimeSafety(true);

    return block_3: {
        const operand_1 = in;
        const operand_2 = (try (@import("mod_ngonb491.zig")).callValue(allocator, operand_1));

        break :block_3 (zx_abi).typ_el7go7qh{ .first = ((operand_2).first).view(), .next = ((operand_2).next).view(), };
    };
}

pub fn execute(arena: *((std).heap).ArenaAllocator, in: (zx_abi).typ_5f4wz0ap) error{ IndexOutOfBounds, OutOfMemory, Overflow, }!(zx_abi).typ_el7go7qh {
    return executeIn((arena).allocator(), in);
}

pub const executeState = (@import("mod_ngonb491.zig")).callValue;

pub fn executeValue(allocator: ((std).mem).Allocator, in: (zx_abi).typ_5f4wz0ap) error{ IndexOutOfBounds, OutOfMemory, Overflow, }!(zx_abi).viw_cta3ixly {
    @setRuntimeSafety(true);

    const operand_4 = (try (@import("mod_ngonb491.zig")).callValue(allocator, in));

    return (zx_abi).viw_cta3ixly{ .first = ((operand_4).first).view(), .next = ((operand_4).next).view(), };
}

