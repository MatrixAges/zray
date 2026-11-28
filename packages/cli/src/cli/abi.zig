const std = @import("std");
const input = @import("abi/input.zig");
const Loaded = @import("project.zig").Loaded;
const rule = @import("cli_source").render_bundle_abi;
pub const Input = std.meta.Child(rule.Input);
pub const Borrowed = input.Borrowed;
pub const File = struct { module: []const u8, name: []const u8, path: []const u8, source: []const u8 };
pub const Result = struct { source: []const u8, views: []const File = &.{} };

pub fn create(allocator: std.mem.Allocator, bundle: anytype, loaded: *const Loaded) !Result {
    var borrowed: Borrowed = undefined;
    const plan = borrowed.init(bundle.native_modules, bundle.modules, loaded);

    const rendered = rule.executeIn(allocator, &.{
        .names = bundle.type_names,
        .source = bundle.types,
        .identities = bundle.native_modules.identities,
        .plan = &plan,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };

    try requireValid(rendered.status);

    return files(allocator, rendered);
}

pub fn requireValid(status: anytype) error{ ConflictingNativeAbiAlias, NativeModuleNameConflict }!void {
    switch (status) {
        .Valid => {},
        .ConflictingAlias => return error.ConflictingNativeAbiAlias,
        .NameConflict => return error.NativeModuleNameConflict,
    }
}

pub fn files(allocator: std.mem.Allocator, rendered: anytype) std.mem.Allocator.Error!Result {
    const views = try allocator.alloc(File, rendered.views.len);

    for (rendered.views, views) |item, *slot| {
        slot.* = .{
            .module = item.module,
            .name = item.name,
            .path = item.path,
            .source = item.source,
        };
    }

    return .{ .source = rendered.source, .views = views };
}
