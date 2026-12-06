const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const borrow = zx.columns;
const Verified = @import("../../validate.zig").Verified;
const Rows = @import("../../../analysis/constants/input.zig").Rows;
const names = ir.Export;

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn Storage(comptime Input: type) type {
    const Context = zx.facade.DerefOne(@FieldType(Input, "context"));
    const Unit = zx.facade.DerefOne(@FieldType(Input, "unit"));
    const Body = zx.facade.DerefOne(@FieldType(Unit, "body"));
    const Prefix = zx.facade.DerefOne(@typeInfo(@FieldType(Context, "verified_types")).optional.child);
    const Functions = zx.facade.DerefOne(@FieldType(Context, "functions"));
    const ExternalFunctions = zx.facade.DerefOne(@FieldType(Functions, "external"));

    return struct {
        const Self = @This();

        table: zx.facade.DerefOne(@FieldType(Context, "table")),
        functions: Functions,
        external_functions: ExternalFunctions,
        prefix: Prefix,
        body: Body,
        context: Context,
        unit: Unit,
        export_rows: names.NameRows,
        exports: zx.facade.DerefOne(@FieldType(Input, "exports")),
        constant_rows: Rows,
        constants: zx.facade.DerefOne(@typeInfo(@FieldType(Input, "constant_exports")).optional.child),
        input: Input,
        pub fn init(self: *Self, allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified) std.mem.Allocator.Error!void {
            self.table = ir.TypeTable.borrow(@TypeOf(self.table), program.types);

            try ir.FunctionTable.bindAlloc(Functions, allocator, &self.functions, &self.external_functions, &program.functions);
            if (verified.types) |value| self.prefix = zx.columns.view(Prefix, value);

            self.context = .{
                .table = ptrOrVal(@FieldType(Context, "table"), &self.table),
                .functions = ptrOrVal(@FieldType(Context, "functions"), &self.functions),
                .modules = borrow.pointer(@FieldType(Context, "modules"), &program.native_modules),
                .max_offset = std.math.maxInt(usize),
                .scalar_count = std.enums.values(ir.Scalar).len,
                .maximum_count = std.math.maxInt(u32),
                .verified = verified.functions,
                .verified_types = if (verified.types != null) ptrOrVal(@typeInfo(@FieldType(Context, "verified_types")).optional.child, &self.prefix) else null,
                .verified_native = verified.native,
            };

            self.body = .{
                .stores = borrow.pointer(@FieldType(Body, "stores"), &program.stores),
                .symbols = borrow.pointer(@FieldType(Body, "symbols"), &program.symbols),
                .expressions = borrow.pointer(@FieldType(Body, "expressions"), &program.expressions),
                .control = borrow.pointer(@FieldType(Body, "control"), program.body.control),
                .root = if (program.body.root) |root| @backingInt(root) else null,
            };

            self.unit = .{
                .body = ptrOrVal(@FieldType(Unit, "body"), &self.body),
                .contracts = try borrow.viewAlloc(@FieldType(Unit, "contracts"), allocator, &program.contracts, true),
                .input_type = @backingInt(program.input_type),
                .output_type = @backingInt(program.output_type),
                .output_ownership = switch (program.output_ownership) {
                    .copy => .Copy,
                    .borrowed => .Borrowed,
                    .owned => .Owned,
                },
                .transaction = program.store_mode == .transaction,
                .type_only = program.type_only,
            };

            self.export_rows = names.borrowNames(program.exports);
            self.exports = names.viewNames(@TypeOf(self.exports), &self.export_rows);

            if (program.constant_exports.len != 0) {
                self.constant_rows = Rows.borrow(program.constant_exports);
                self.constants = self.constant_rows.view(@TypeOf(self.constants));
            }

            self.input = .{
                .version = program.version,
                .expected_version = zx.ir_version,
                .context = ptrOrVal(@FieldType(Input, "context"), &self.context),
                .unit = ptrOrVal(@FieldType(Input, "unit"), &self.unit),
                .exports = ptrOrVal(@FieldType(Input, "exports"), &self.exports),
                .constant_exports = if (program.constant_exports.len != 0) ptrOrVal(@typeInfo(@FieldType(Input, "constant_exports")).optional.child, &self.constants) else null,
            };
        }
    };
}
