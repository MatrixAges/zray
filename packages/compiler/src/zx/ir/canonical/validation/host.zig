const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("generated_ir_validation");
const Request = std.meta.Child(generated.Input);
const Storage = @import("input.zig").Storage(std.meta.Child(@FieldType(Request, "program")));
const validation = @import("../../validate.zig");
const Verified = validation.Verified;

pub const Result = struct {
    verified: Verified,
    /// Present only when validation checked all function bodies.
    stores_owned: ?bool,
};

pub fn verify(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified) std.mem.Allocator.Error!?Result {
    return verifyWithPrefix(allocator, program, verified, null);
}

pub fn verifyWithPrefix(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) std.mem.Allocator.Error!?Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var storage: Storage = undefined;

    storage.init(arena.allocator(), program, verified);

    var coverage: @import("../../verified_prefix/host.zig").Storage = .{};
    const limit = if (previous) |prefix| @min(program.functions.count(), prefix.count()) else 0;
    const comparison = if (limit != 0) coverage.bindChecked(&program.functions, previous.?, limit) else null;
    const input: Request = .{ .program = &storage.input, .comparison = if (comparison) |*value| value else null };

    const output = zx.columns.invoke(generated.executeValue, arena.allocator(), @as(*const Request, &input)) catch |err| switch (@as(anyerror, err)) {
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
