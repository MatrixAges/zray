const std = @import("std");
const abi = @import("cli_abi");
pub const Timestamp = abi.layouts.@"zig:snapshot_host".Timestamp;
pub const FileVersion = abi.layouts.@"zig:snapshot_host".FileVersion;
pub const VersionRequest = abi.layouts.@"zig:snapshot_host".VersionRequest;
pub const Reading = abi.layouts.@"zig:snapshot_host".Reading;
pub const ContentRequest = abi.layouts.@"zig:snapshot_host".ContentRequest;
pub const Comparison = abi.layouts.@"zig:snapshot_host".Comparison;
pub const Fact = abi.layouts.@"zig:snapshot_host".Fact;
pub const Publication = abi.layouts.@"zig:snapshot_host".Publication;
pub const Slot = abi.layouts.@"zig:snapshot_host".Slot;
pub const Classification = abi.layouts.@"zig:snapshot_host".Classification;
pub const Prior = abi.layouts.@"zig:snapshot_host".Prior;
pub const Error = error{ObservationFailure};
pub const registration = @import("registration.zig");
pub const scan = @import("../snapshot.zig");
pub const read = @import("read.zig");
pub const directory = @import("directory/digest.zig");

// The ABI borrows the handle. Its target remains writable across Source calls.
pub fn context(comptime Context: type, handle: *const anyopaque) *Context {
    return @as(*const *Context, @ptrCast(@alignCast(handle))).*;
}

pub fn retainFact(allocator: std.mem.Allocator, logical: []const u8, fact: Fact) !Fact {
    return .{
        .kind = fact.kind,
        .tag = fact.tag,
        .digest = try allocator.dupe(u8, fact.digest),
        .physical_path = if (std.mem.eql(u8, logical, fact.physical_path)) logical else try allocator.dupe(u8, fact.physical_path),
    };
}
