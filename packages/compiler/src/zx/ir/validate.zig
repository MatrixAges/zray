const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
/// IR produced inside this process is trusted; only debug builds re-check it. Loaded libraries and caches are validated at their boundary.
pub const internal = @import("builtin").mode == .debug;

pub const TypePrefix = if (@import("parser_options").generated_parser) blk: {
    const generated = @import("generated_ir_validation");
    const Input = std.meta.Child(generated.Input);
    const Program = std.meta.Child(@FieldType(Input, "program"));
    const Context = std.meta.Child(@FieldType(Program, "context"));

    break :blk std.meta.Child(@typeInfo(@FieldType(Context, "verified_types")).optional.child);
} else struct {
    rows: u64,
    children: u64,
    fields: u64,
    names: u64,
};

pub const Verified = struct {
    functions: usize = 0,
    types: ?TypePrefix = null,
    native: bool = false,
};

pub fn validate(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!?zx.Diagnostic {
    return validateProjectPrefix(allocator, program, .{});
}

pub fn validateExtending(allocator: std.mem.Allocator, program: zx.ir.Program, verified: zx.ir.FunctionTable) std.mem.Allocator.Error!?zx.Diagnostic {
    if (comptime @import("parser_options").generated_parser) {
        if (try verifyGenerated(allocator, &program, .{}, &verified) != null) return null;

        return invalid;
    }

    const trusted = @import("verified_prefix.zig").count(program.functions, verified);

    return validateProjectPrefix(allocator, program, .{ .functions = trusted });
}

/// Verified rows and bindings must still refer to the unchanged parts of this program.
pub fn validateProjectPrefix(allocator: std.mem.Allocator, program: zx.ir.Program, verified: Verified) std.mem.Allocator.Error!?zx.Diagnostic {
    if (comptime !@import("parser_options").generated_parser) return @import("seed_validate.zig").validate(allocator, program, verified.functions);
    if (try verifyGenerated(allocator, &program, verified, null) != null) return null;

    return invalid;
}

const invalid: zx.Diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid ZX IR version, structure, types or bindings" };

pub const Verification = struct {
    verified: Verified,
    /// Present only when validation checked all function bodies.
    stores_owned: ?bool,
};

pub fn verifyGenerated(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) std.mem.Allocator.Error!?Verification {
    const generated = @import("generated_ir_validation");
    const Request = std.meta.Child(generated.Input);

    const Storage = @import("canonical/validation/input.zig").Storage(
        std.meta.Child(@FieldType(Request, "program")),
    );

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var storage: Storage = undefined;

    storage.init(program, verified);

    var coverage: @import("verified_prefix/host.zig").Storage = .{};
    const limit = if (previous) |prefix| @min(program.functions.count(), prefix.count()) else 0;
    const comparison = if (limit != 0) coverage.bindChecked(&program.functions, previous.?, limit) else null;
    const input: Request = .{ .program = &storage.input, .comparison = if (comparison) |*value| value else null };

    const output = generated.executeIn(arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return null,
    };

    const result = output orelse return null;

    return .{
        .verified = .{
            .functions = @intCast(result.functions),
            .types = zx.columns.view(TypePrefix, result.types),
            .native = result.native,
        },
        .stores_owned = result.stores_owned,
    };
}

pub fn validateTypes(types: ir.TypeTable) bool {
    if (!@import("parser_options").generated_parser) return @import("seed_type_rules.zig").validate(types);

    const generated = @import("generated_type_validation");
    const Input = @typeInfo(generated.Input).pointer.child;
    const Table = @typeInfo(@FieldType(Input, "table")).pointer.child;
    const table = ir.TypeTable.borrow(Table, types);
    const input: Input = .{ .table = &table, .scalar_count = std.enums.values(ir.Scalar).len, .maximum_count = std.math.maxInt(u32), .trusted = false, .prefix = null };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    var arena = std.heap.ArenaAllocator.init(fixed.allocator());

    defer arena.deinit();

    return generated.execute(&arena, &input) catch unreachable;
}
