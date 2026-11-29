const std = @import("std");
const memory = @import("memory");
const Lock = @import("root.zig").Lock;
const selector = @import("pkgs_source").workspace_select;

pub fn markLocal(marks: []u8, packages: []const Lock.Package) void {
    for (packages, marks) |package, *mark| mark.* = @intFromBool(package.source == .workspace);
}

pub fn find(allocator: std.mem.Allocator, packages: []const Lock.Package, owner: usize, name: []const u8, requirement: []const u8) !usize {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var backing: [512]u8 = undefined;
    var buffer = std.heap.BufferFirstAllocator.init(&backing, arena.allocator());
    const scratch = buffer.allocator();
    const local = try scratch.alloc(u8, packages.len);

    markLocal(local, packages);

    var sample: Lock.Package = undefined;
    sample.source = .{ .workspace = undefined };

    const names = memory.borrowTextColumn("name", packages);
    const versions = memory.borrowTextColumn("version", packages);
    const paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);

    const selected = selector.executeIn(scratch, &.{
        .owner = owner,
        .name = name,
        .requirement = requirement,
        .names = @ptrCast(&names),
        .versions = @ptrCast(&versions),
        .paths = @ptrCast(&paths),
        .count = packages.len,
        .local = local,
        .limit = std.math.maxInt(usize),
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return switch (selected.status) {
        .Found => @intCast(selected.row),
        .Missing => error.InvalidLockWorkspaceTarget,
        inline else => |failure| @field(anyerror, @tagName(failure)),
    };
}
