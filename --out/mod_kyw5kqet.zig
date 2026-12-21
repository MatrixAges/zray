const std = @import("std");
const zx_abi = @import("zxc_abi");

pub fn call(allocator: ((std).mem).Allocator, in: []const u8, io: (std).Io) error{ WriteFailed, }!void {
    @setRuntimeSafety(((@import("builtin")).mode != .fast));

    const tuple_1 = zx_capture_3: {
        ((@import("mod_w8r384wl.zig")).call(allocator, in, io) catch |zx_error_2| break :zx_capture_3 @as((zx_abi).typ_ku1wcewd, .{ zx_error_2, {}, }));

        break :zx_capture_3 @as((zx_abi).typ_ku1wcewd, .{ null, {}, });
    };

    const value_1 = (tuple_1).@"0";

    if ((value_1 != null)) {
        return @as(error{ WriteFailed, }, error.WriteFailed);
    }
}

