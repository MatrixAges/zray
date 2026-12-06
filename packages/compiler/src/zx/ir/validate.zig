const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "IrValidation", "ir_validation");
const Request = generated.ValueInput;

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

/// IR produced inside this process is trusted; only debug builds re-check it. Loaded libraries and caches are validated at their boundary.
pub const internal = @import("builtin").mode == .debug;

pub const TypePrefix = blk: {
    const Program = zx.facade.DerefOne(@typeInfo(@FieldType(Request, "program")).optional.child);
    const Context = zx.facade.DerefOne(@FieldType(Program, "context"));

    break :blk zx.facade.DerefOne(@typeInfo(@FieldType(Context, "verified_types")).optional.child);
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
    return diagnose(allocator, &program, .{}, &verified);
}

/// Verified rows and bindings must still refer to the unchanged parts of this program.
pub fn validateProjectPrefix(allocator: std.mem.Allocator, program: zx.ir.Program, verified: Verified) std.mem.Allocator.Error!?zx.Diagnostic {
    return diagnose(allocator, &program, verified, null);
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
    const output = try execute(scratch, program, verified, previous, true) orelse return null;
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

fn diagnose(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) std.mem.Allocator.Error!?zx.Diagnostic {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const result = try execute(arena.allocator(), program, verified, previous, false) orelse return invalid;

    return if (result.valid) null else invalid;
}

fn execute(scratch: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable, details: bool) std.mem.Allocator.Error!?generated.DirectOutput {
    const Storage = @import("canonical/validation/input.zig").Storage(
        zx.facade.DerefOne(@typeInfo(@FieldType(Request, "program")).optional.child),
    );

    var storage: Storage = undefined;

    try storage.init(scratch, program, verified);

    var coverage: Coverage = .{};
    const comparison = if (previous) |prefix| try coverage.bindChecked(scratch, &program.functions, prefix) else null;
    const input: @typeInfo(@FieldType(Request, "program")).optional.child = ptrOrVal(@typeInfo(@FieldType(Request, "program")).optional.child, &storage.input);

    const v_in = std.mem.zeroInit(generated.DirectInput, .{
        .details = details,
        .program = generated.toView(@typeInfo(@FieldType(generated.DirectInput, "program")).optional.child, input),
        .comparison = if (comparison) |cmp| generated.toView(
            @typeInfo(@FieldType(generated.DirectInput, "comparison")).optional.child,
            .{ .columns = @as([]const Coverage.Column, &coverage.columns), .limit = cmp.limit, .strict = cmp.strict, .tables = cmp.tables },
        ) else null,
    });

    return generated.executeDirect(scratch, v_in) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return null,
    };
}

pub fn validateTypes(types: ir.TypeTable) bool {
    const Input = zx.facade.DerefOne(@typeInfo(@FieldType(Request, "types")).optional.child);
    const Table = zx.facade.DerefOne(@FieldType(Input, "table"));
    const table = ir.TypeTable.borrow(Table, types);
    var buffer: [2048]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const types_in: Input = .{ .table = ptrOrVal(@FieldType(Input, "table"), &table), .scalar_count = std.enums.values(ir.Scalar).len, .maximum_count = std.math.maxInt(u32), .trusted = false, .prefix = null };

    const v_in = std.mem.zeroInit(generated.DirectInput, .{
        .types = generated.toView(@typeInfo(@FieldType(generated.DirectInput, "types")).optional.child, &types_in),
    });

    const result = generated.executeDirect(fixed.allocator(), v_in) catch unreachable;

    return result.valid;
}

pub fn programPure(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    return checkPurity(allocator, program, false);
}

pub fn programParallelSafe(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    return checkPurity(allocator, program, true);
}

fn checkPurity(allocator: std.mem.Allocator, program: ir.Program, concurrent: bool) std.mem.Allocator.Error!bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const Input = zx.facade.DerefOne(@typeInfo(@FieldType(Request, "purity")).optional.child);
    const Functions = zx.facade.DerefOne(@FieldType(Input, "functions"));
    const ExternalFunctions = zx.facade.DerefOne(@FieldType(Functions, "external"));
    var functions: Functions = undefined;
    var external_functions: ExternalFunctions = undefined;

    try ir.FunctionTable.bindAlloc(Functions, arena.allocator(), &functions, &external_functions, &program.functions);

    const purity_in: Input = .{
        .functions = ptrOrVal(@FieldType(Input, "functions"), &functions),
        .suffix = null,
        .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .concurrent = concurrent,
    };

    const v_in = std.mem.zeroInit(generated.DirectInput, .{
        .purity = generated.toView(@typeInfo(@FieldType(generated.DirectInput, "purity")).optional.child, &purity_in),
    });

    const result = generated.executeDirect(arena.allocator(), v_in) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };

    return result.valid;
}

pub const Coverage = struct {
    const Table = ir.FunctionTable;
    const Input = zx.facade.DerefOne(@typeInfo(@FieldType(Request, "comparison")).optional.child);
    const ColumnPointer = std.meta.Elem(@FieldType(Input, "columns"));
    const Column = zx.facade.DerefOne(ColumnPointer);
    const Tables = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "tables")).optional.child);
    const Functions = zx.facade.DerefOne(@FieldType(Tables, "current"));
    const ExternalFunctions = zx.facade.DerefOne(@FieldType(Functions, "external"));
    const names = ir.FunctionTable.hot_fields;

    columns: [names.len]Column = undefined,
    pointers: [names.len]ColumnPointer = undefined,
    current: Functions = undefined,
    current_external: ExternalFunctions = undefined,
    verified: Functions = undefined,
    verified_external: ExternalFunctions = undefined,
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

            self.pointers[index] = ptrOrVal(ColumnPointer, &self.columns[index]);
        }

        return .{ .columns = &self.pointers, .limit = limit, .strict = strict, .tables = null };
    }

    pub fn bindChecked(self: *Coverage, allocator: std.mem.Allocator, table: *const Table, prefix: *const Table) std.mem.Allocator.Error!Input {
        var input = self.bind(table, prefix, 0, false);

        try ir.FunctionTable.bindAlloc(Functions, allocator, &self.current, &self.current_external, table);
        try ir.FunctionTable.bindAlloc(Functions, allocator, &self.verified, &self.verified_external, prefix);

        self.tables = .{
            .current = ptrOrVal(@FieldType(Tables, "current"), &self.current),
            .verified = ptrOrVal(@FieldType(Tables, "verified"), &self.verified),
            .maximum_count = std.math.maxInt(u32),
        };

        input.tables = ptrOrVal(@typeInfo(@FieldType(Input, "tables")).optional.child, &self.tables);

        return input;
    }
};
