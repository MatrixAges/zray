const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "IrValidation", "ir_validation");
const Request = generated.ValueInput;
/// IR produced inside this process is trusted; only debug builds re-check it. Loaded libraries and caches are validated at their boundary.
pub const internal = @import("builtin").mode == .debug;

pub const TypePrefix = blk: {
    const Program = @typeInfo(@FieldType(Request, "program")).optional.child;
    const Context = @FieldType(Program, "context");

    break :blk @typeInfo(@FieldType(Context, "verified_types")).optional.child;
};

pub const Verified = struct {
    functions: usize = 0,
    types: ?TypePrefix = null,
    native: bool = false,
};

pub fn validate(allocator: std.mem.Allocator, program: zx.ir.Program) zx.HostError!?zx.Diagnostic {
    return validateProjectPrefix(allocator, program, .{});
}

pub fn validateExtending(allocator: std.mem.Allocator, program: zx.ir.Program, verified: zx.ir.FunctionTable) zx.HostError!?zx.Diagnostic {
    return diagnose(allocator, &program, .{}, &verified);
}

/// Verified rows and bindings must still refer to the unchanged parts of this program.
pub fn validateProjectPrefix(allocator: std.mem.Allocator, program: zx.ir.Program, verified: Verified) zx.HostError!?zx.Diagnostic {
    return diagnose(allocator, &program, verified, null);
}

const invalid: zx.Diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid ZX IR version, structure, types or bindings" };

pub const Verification = struct {
    verified: Verified,
    /// Present only when validation checked all function bodies.
    stores_owned: ?bool,
};

pub fn verifyGenerated(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) zx.HostError!?Verification {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return verifyIn(arena.allocator(), program, verified, previous);
}

/// Uses the caller's scratch storage for a bounded verification pass.
pub fn verifyIn(scratch: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) zx.HostError!?Verification {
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

fn diagnose(allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable) zx.HostError!?zx.Diagnostic {
    var buffer: [2048]u8 align(16) = undefined;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const result = try execute(scratch.allocator(), program, verified, previous, false) orelse return invalid;

    if (!result.valid or !validateCExports(program)) return invalid;

    return null;
}

fn isValidCAbiType(types: ir.TypeTable, type_id: ir.TypeId, is_return: bool) bool {
    const id = @backingInt(type_id);

    if (id >= types.kinds.len) return false;

    const kind: ir.TypeTable.Rows.Kind = @fromBackingInt(types.kinds[id]);

    if (kind == .scalar) {
        const s = types.first[id];

        if (s == @backingInt(ir.Scalar.void)) return is_return;

        return s >= @backingInt(ir.Scalar.bool) and s <= @backingInt(ir.Scalar.f64);
    }

    if (kind == .object or kind == .enumeration) {
        return std.mem.startsWith(u8, types.labels[id], ir.TypeTable.c_abi_label_prefix);
    }

    if (kind == .native_reference) {
        return !is_return or types.first[id] == 1;
    }

    return false;
}

fn validateCExports(program: *const ir.Program) bool {
    const exports = program.c_exports;
    const fn_count = program.functions.count();

    for (exports, 0..) |ce, i| {
        if (ce.symbol_name.len == 0) return false;
        if (@backingInt(ce.function_id) >= fn_count) return false;
        if (ce.param_names.len != ce.param_types.len) return false;
        if (!isValidCAbiType(program.types, ce.return_type, true)) return false;

        for (ce.param_types) |pt| {
            if (!isValidCAbiType(program.types, pt, false)) return false;
        }

        for (exports[0..i]) |prev| {
            if (std.mem.eql(u8, prev.symbol_name, ce.symbol_name)) return false;
        }
    }

    return true;
}

fn execute(scratch: std.mem.Allocator, program: *const ir.Program, verified: Verified, previous: ?*const ir.FunctionTable, details: bool) zx.HostError!?generated.Output {
    const Storage = @import("canonical/validation/input.zig").Storage(
        @typeInfo(@FieldType(Request, "program")).optional.child,
    );

    var storage: Storage = undefined;

    try storage.init(scratch, program, verified);

    var coverage: Coverage = .{};
    const comparison = if (previous) |prefix| coverage.bindChecked(&program.functions, prefix) else null;

    const v_in = std.mem.zeroInit(generated.Input, .{
        .details = details,
        .program = storage.input,
        .comparison = comparison,
    });

    return generated.executeCanonical(scratch, v_in) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => return null,
    };
}

pub fn validateTypes(types: ir.TypeTable) bool {
    const Input = @typeInfo(@FieldType(Request, "types")).optional.child;
    const Table = @FieldType(Input, "table");
    const table = ir.TypeTable.borrow(Table, types);
    var buffer: [2048]u8 align(16) = undefined;
    var arena = std.heap.ArenaAllocator.init(if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.page_allocator);

    defer arena.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const types_in: Input = .{ .table = table, .scalar_count = std.enums.values(ir.Scalar).len, .maximum_count = std.math.maxInt(u32), .trusted = false, .prefix = null };

    const v_in = std.mem.zeroInit(generated.Input, .{
        .types = types_in,
    });

    const result = generated.executeCanonical(scratch.allocator(), v_in) catch return false;

    return result.valid;
}

pub const ProgramEffects = struct {
    arena: std.heap.ArenaAllocator,
    entry: []const []const u8,
    functions: []const []const []const u8,
    pub fn deinit(self: *ProgramEffects) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn inferEffects(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!ProgramEffects {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const EffectsIn = @typeInfo(@FieldType(Request, "effects")).optional.child;
    const Functions = @FieldType(EffectsIn, "functions");
    const ExternalFunctions = @FieldType(Functions, "external");
    var funcs: Functions = undefined;
    var ext_funcs: ExternalFunctions = undefined;

    ir.FunctionTable.bind(Functions, &funcs, &ext_funcs, &program.functions);

    const eff_in: EffectsIn = .{
        .functions = funcs,
        .expressions = zx.columns.pointer(@FieldType(EffectsIn, "expressions"), &program.expressions),
        .stores = zx.columns.pointer(@FieldType(EffectsIn, "stores"), &program.stores),
        .table = ir.TypeTable.borrow(@FieldType(EffectsIn, "table"), program.types),
        .input_type = @backingInt(program.input_type),
    };

    const v_in = std.mem.zeroInit(generated.Input, .{ .effects = eff_in });

    const result = generated.executeCanonical(owned, v_in) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const eff = result.effects.?;

    return .{ .arena = arena, .entry = eff.entry, .functions = eff.functions };
}

pub fn programPure(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    return checkPurity(allocator, program, false, false);
}

pub fn programParallelSafe(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    return checkPurity(allocator, program, true, false);
}

pub fn programParallelStateSafe(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    return checkPurity(allocator, program, true, true);
}

fn checkPurity(allocator: std.mem.Allocator, program: ir.Program, concurrent: bool, allow_state_writes: bool) std.mem.Allocator.Error!bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const Input = @typeInfo(@FieldType(Request, "purity")).optional.child;
    const Functions = @FieldType(Input, "functions");
    const ExternalFunctions = @FieldType(Functions, "external");
    var functions: Functions = undefined;
    var external_functions: ExternalFunctions = undefined;

    ir.FunctionTable.bind(Functions, &functions, &external_functions, &program.functions);

    const purity_in: Input = .{
        .functions = functions,
        .suffix = null,
        .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .concurrent = concurrent,
        .allow_state_writes = if (allow_state_writes) true else null,
    };

    const v_in = std.mem.zeroInit(generated.Input, .{
        .purity = purity_in,
    });

    const result = generated.executeCanonical(arena.allocator(), v_in) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };

    return result.valid;
}

pub const Coverage = struct {
    const Table = ir.FunctionTable;
    const Input = @typeInfo(@FieldType(Request, "comparison")).optional.child;
    const Column = std.meta.Elem(@FieldType(Input, "columns"));
    const Tables = @typeInfo(@FieldType(Input, "tables")).optional.child;
    const Functions = @FieldType(Tables, "current");
    const ExternalFunctions = @FieldType(Functions, "external");
    const names = ir.FunctionTable.hot_fields;

    columns: [names.len]Column = undefined,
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
                .bool, .@"enum", .int, .@"struct" => .Bytes,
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
        }

        return .{ .columns = &self.columns, .limit = limit, .strict = strict, .tables = null };
    }

    pub fn bindChecked(self: *Coverage, table: *const Table, prefix: *const Table) Input {
        var input = self.bind(table, prefix, 0, false);

        ir.FunctionTable.bind(Functions, &self.current, &self.current_external, table);
        ir.FunctionTable.bind(Functions, &self.verified, &self.verified_external, prefix);

        self.tables = .{
            .current = self.current,
            .verified = self.verified,
            .maximum_count = std.math.maxInt(u32),
        };

        input.tables = self.tables;

        return input;
    }
};
