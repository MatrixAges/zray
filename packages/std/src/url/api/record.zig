const std = @import("std");
const core = @import("../root.zig");
const Url = @import("../model.zig").Url;
const api = @import("zxc_abi").native.@"std:url";
const abi_helper = @import("../../abi.zig");

pub fn read(input: api.Url) Url {
    var result: Url = undefined;

    inline for (@typeInfo(Url).@"struct".field_names) |field| @field(result, field) = @field(input, field);

    return result;
}

pub fn copy(allocator: std.mem.Allocator, input: Url) !api.Url {
    const packed_url = try core.pack(allocator, input);
    const value = packed_url.value;

    var output: abi_helper.Value(api.Url) = undefined;

    inline for (@typeInfo(Url).@"struct".field_names) |field| {
        @field(output, field) = @field(value, field);
    }

    return abi_helper.box(api.Url, allocator, output);
}
