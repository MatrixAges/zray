const std = @import("std");
const zx_abi = @import("zxc_abi");

pub fn call(allocator: ((std).mem).Allocator, in: u64, io: (std).Io) error{ OutOfMemory, ReadFailed, StreamTooLong, }![]const u8 {
    @setRuntimeSafety(((@import("builtin")).mode != .fast));

    const tuple_1 = zx_capture_3: {
        break :zx_capture_3 @as((zx_abi).typ_4g2zhdsn, .{ null, @as(?[]const u8, ((@import("mod_tffpo9cl.zig")).call(allocator, in, io) catch |zx_error_2| break :zx_capture_3 @as((zx_abi).typ_4g2zhdsn, .{ zx_error_2, null, }))), });
    };

    const value_1 = (tuple_1).@"0";
    const value_2 = (tuple_1).@"1";

    if ((value_1 != null)) {
        if ((value_1.? == @as(error{ Canceled, InputOutput, OutOfMemory, ReadFailed, StreamTooLong, Timeout, Unexpected, }, error.OutOfMemory))) {
            return @as(error{ OutOfMemory, }, error.OutOfMemory);
        }

        if ((value_1.? == @as(error{ Canceled, InputOutput, OutOfMemory, ReadFailed, StreamTooLong, Timeout, Unexpected, }, error.StreamTooLong))) {
            return @as(error{ StreamTooLong, }, error.StreamTooLong);
        }

        return @as(error{ ReadFailed, }, error.ReadFailed);
    }

    return value_2.?;
}

