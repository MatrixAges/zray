const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("generated_ir_validation");
const Request = std.meta.Child(generated.Input);
/// IR produced inside this process is trusted; only debug builds re-check it. Loaded libraries and caches are validated at their boundary.
pub const internal = @import("builtin").mode == .debug;

pub const TypePrefix = if (@import("parser_options").generated_parser) blk: {
    const Program = std.meta.Child(@typeInfo(@FieldType(Request, "program")).optional.child);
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
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return verifyIn(arena.allocator(), program, verified, previous);
}

/// Uses the caller's scratch storage for a bounded verification pass.
pub fn verifyIn(scratch: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) std.mem.Allocator.Error!?Verification {
    const Storage = @import("canonical/validation/input.zig").Storage(
        std.meta.Child(@typeInfo(@FieldType(Request, "program")).optional.child),
    );

    var storage: Storage = undefined;

    storage.init(program, verified);

    var coverage: Coverage = .{};
    const comparison = if (previous) |prefix| coverage.bindChecked(&program.functions, prefix) else null;

    const input: Request = .{
        .program = &storage.input,
        .comparison = if (comparison) |*value| value else null,
        .types = null,
        .purity = null,
    };

    const output = generated.executeIn(scratch, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return null,
    };

    const result = output.verified orelse return null;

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

    const Value = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;
    const Input = @typeInfo(@FieldType(Value, "types")).optional.child;
    const Table = std.meta.Child(@FieldType(Input, "table"));
    const table = ir.TypeTable.borrow(Table, types);
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    const input: Value = .{
        .types = .{ .table = &table, .scalar_count = std.enums.values(ir.Scalar).len, .maximum_count = std.math.maxInt(u32), .trusted = false, .prefix = null },
        .program = null,
        .comparison = null,
        .purity = null,
    };

    const result = generated.executeValue(fixed.allocator(), input) catch unreachable;

    return result.valid;
}

pub fn programPure(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    return programPureWithSuffix(allocator, program, null);
}

pub fn programPureWithSuffix(allocator: std.mem.Allocator, program: ir.Program, suffix: ?*const ir.FunctionTable) std.mem.Allocator.Error!bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    if (comptime !@import("parser_options").generated_parser) {
        const seed = @import("seed_parallel.zig");
        const tail = suffix orelse return seed.programPure(allocator, program);
        const temporary = arena.allocator();
        var merged = program;
        merged.functions = try @import("../modules/link/function_table.zig").join(temporary, program.functions, tail.*);

        return seed.programPure(temporary, merged);
    }

    const Input = std.meta.Child(@typeInfo(@FieldType(Request, "purity")).optional.child);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const functions = zx.columns.view(Functions, program.functions);
    const suffix_view = if (suffix) |tail| zx.columns.view(Functions, tail.*) else null;
    const Value = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;

    const input: Value = .{
        .purity = &.{
            .functions = &functions,
            .suffix = if (suffix_view) |*tail| tail else null,
            .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
        },
        .program = null,
        .comparison = null,
        .types = null,
    };

    const result = generated.executeValue(arena.allocator(), input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };

    return result.valid;
}

pub const Coverage = struct {
    const Table = ir.FunctionTable;
    const Input = std.meta.Child(@typeInfo(@FieldType(Request, "comparison")).optional.child);
    const ColumnPointer = std.meta.Elem(@FieldType(Input, "columns"));
    const Column = std.meta.Child(ColumnPointer);
    const Tables = std.meta.Child(@typeInfo(@FieldType(Input, "tables")).optional.child);
    const Functions = std.meta.Child(@FieldType(Tables, "current"));
    const names = @typeInfo(Table).@"struct".field_names;

    columns: [names.len]Column = undefined,
    pointers: [names.len]ColumnPointer = undefined,
    current: Functions = undefined,
    verified: Functions = undefined,
    tables: Tables = undefined,
    pub fn bind(self: *Coverage, table: *const Table, prefix: *const Table, limit: usize, strict: bool) Input {
        inline for (names, 0..) |name, index| {
            const left = @field(table, name);
            const right = @field(prefix, name);
            const Element = std.meta.Elem(@TypeOf(left));
            const element = @typeInfo(Element);

            const kind: @FieldType(Column, "kind") = switch (element) {
                .optional => if (Element == ?u32) .Ids else if (@typeInfo(element.optional.child) == .pointer and @typeInfo(element.optional.child).pointer.size == .slice) .OptionalViews else @compileError("Unsupported optional function column"),
                .pointer => if (element.pointer.size == .slice) .Views else .Bytes,
                .bool, .@"enum", .int => .Bytes,
                else => @compileError("Unsupported function column"),
            };

            if ((element == .bool or element == .@"enum") and @sizeOf(Element) != 1) @compileError("Unsupported function tag size");

            self.columns[index] = .{
                .left = std.mem.sliceAsBytes(left),
                .right = std.mem.sliceAsBytes(right),
                .width = @sizeOf(Element),
                .kind = kind,
                .mask = if (element == .bool or element == .@"enum") std.math.maxInt(@Int(.unsigned, @bitSizeOf(Element))) else std.math.maxInt(u8),
            };

            self.pointers[index] = &self.columns[index];
        }

        return .{ .columns = &self.pointers, .limit = limit, .strict = strict, .tables = null };
    }

    pub fn bindChecked(self: *Coverage, table: *const Table, prefix: *const Table) Input {
        var input = self.bind(table, prefix, 0, false);

        self.current = zx.columns.view(Functions, table.*);
        self.verified = zx.columns.view(Functions, prefix.*);
        self.tables = .{ .current = &self.current, .verified = &self.verified, .maximum_count = std.math.maxInt(u32) };
        input.tables = &self.tables;

        return input;
    }
};
