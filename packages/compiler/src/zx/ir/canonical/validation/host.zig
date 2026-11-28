const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("generated_ir_validation");
const Storage = @import("input.zig").Storage(std.meta.Child(generated.Input));
const validation = @import("../../validate.zig");
const Verified = validation.Verified;

pub const Result = struct {
    verified: Verified,
    /// Present only when validation checked all function bodies.
    stores_owned: ?bool,
};

pub fn verify(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified) std.mem.Allocator.Error!?Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var storage: Storage = undefined;

    storage.init(arena.allocator(), program, verified);

    const input: *const @TypeOf(storage.input) = &storage.input;

    const output = zx.columns.invoke(generated.executeValue, arena.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return null,
    };

    const result = output orelse return null;

    return .{
        .verified = .{
            .functions = @intCast(result.functions),
            .types = zx.columns.view(validation.TypePrefix, result.types),
            .native = result.native,
        },
        .stores_owned = result.stores_owned,
    };
}
