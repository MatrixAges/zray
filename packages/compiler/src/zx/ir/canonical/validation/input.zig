const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const borrow = zx.columns;
const Verified = @import("../../validate.zig").Verified;
const Rows = @import("../../../analysis/constants/input.zig").Rows;
const names = ir.Export;

const c_export_fields = .{
    .symbol_names = "symbol_name",
    .function_ids = "function_id",
    .param_names = "param_names",
    .param_types = "param_types",
    .return_types = "return_type",
};

pub fn Storage(comptime Input: type) type {
    const Context = @FieldType(Input, "context");
    const Unit = @FieldType(Input, "unit");
    const Body = @FieldType(Unit, "body");
    const Prefix = @typeInfo(@FieldType(Context, "verified_types")).optional.child;
    const Functions = @FieldType(Context, "functions");
    const ExternalFunctions = @FieldType(Functions, "external");
    const CExports = @typeInfo(@FieldType(Input, "c_exports")).optional.child;

    return struct {
        const Self = @This();

        table: @FieldType(Context, "table"),
        functions: Functions,
        external_functions: ExternalFunctions,
        prefix: Prefix,
        body: Body,
        context: Context,
        unit: Unit,
        export_rows: names.NameRows,
        exports: @FieldType(Input, "exports"),
        constant_rows: Rows,
        constants: @typeInfo(@FieldType(Input, "constant_exports")).optional.child,
        c_export_rows: zx.memory.ReadFields(c_export_fields),
        c_exports: CExports,
        input: Input,
        pub fn init(self: *Self, allocator: std.mem.Allocator, program: *const ir.Program, verified: Verified) std.mem.Allocator.Error!void {
            _ = allocator;
            self.table = ir.TypeTable.borrow(@TypeOf(self.table), program.types);

            ir.FunctionTable.bind(Functions, &self.functions, &self.external_functions, &program.functions);

            if (verified.types) |value| self.prefix = zx.columns.view(Prefix, value);

            self.context = .{
                .table = self.table,
                .functions = self.functions,
                .modules = borrow.pointer(@FieldType(Context, "modules"), &program.native_modules),
                .max_offset = std.math.maxInt(usize),
                .scalar_count = std.enums.values(ir.Scalar).len,
                .maximum_count = std.math.maxInt(u32),
                .verified = verified.functions,
                .verified_types = if (verified.types != null) self.prefix else null,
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
                .body = self.body,
                .contracts = borrow.borrow(@FieldType(Unit, "contracts"), &program.contracts),
                .input_type = @backingInt(program.input_type),
                .output_type = @backingInt(program.output_type),
                .output_ownership = switch (program.output_ownership) {
                    .copy => .Copy,
                    .borrowed => .Borrowed,
                    .owned => .Owned,
                },
                .mut_mask = program.mut_mask,
                .transaction = program.store_mode == .transaction,
                .type_only = program.type_only,
            };

            self.export_rows = names.borrowNames(program.exports);
            self.exports = names.viewNames(@TypeOf(self.exports), &self.export_rows);

            if (program.constant_exports.len != 0) {
                self.constant_rows = Rows.borrow(program.constant_exports);
                self.constants = self.constant_rows.view(@TypeOf(self.constants));
            }

            if (program.c_exports.len != 0) {
                self.c_export_rows = zx.memory.borrowReadFields(c_export_fields, program.c_exports);
                self.c_exports = self.c_export_rows.bind(CExports);
            }

            self.input = .{
                .version = program.version,
                .expected_version = zx.ir_version,
                .context = self.context,
                .unit = self.unit,
                .exports = self.exports,
                .constant_exports = if (program.constant_exports.len != 0) self.constants else null,
                .c_exports = if (program.c_exports.len != 0) self.c_exports else null,
            };
        }
    };
}
