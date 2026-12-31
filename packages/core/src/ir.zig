pub const containsNativeReference = @import("native_references.zig").contains;
pub const nativeReferenceOwner = @import("native_references.zig").owner;
const Span = @import("source.zig").Span;

pub const Operator = enum {
    coalesce,
    add,
    subtract,
    multiply,
    divide,
    remainder,
    equal,
    not_equal,
    less,
    less_equal,
    greater,
    greater_equal,
    logical_and,
    logical_or,
    bit_and,
    bit_or,
    bit_xor,
    shift_left,
    shift_right,
    wrap_add,
    wrap_sub,
    wrap_mul,
    sat_sub,
    vec_eq,
    vec_ne,
    vec_lt,
    vec_le,
    vec_gt,
    vec_ge,
    array_filled,
    same_storage,
};

pub const TypeId = @import("type_table/root.zig").Rows.TypeId;
pub const SymbolId = enum(u32) { _ };
pub const ExprId = enum(u32) { _ };
pub const BlockId = enum(u32) { _ };
pub const ControlBody = @import("control_table/root.zig");
pub const ControlTable = @import("control_table/model.zig").Table;
pub const ControlStorage = @import("control_table/storage.zig");
pub const Block = @import("control_table/model.zig").Rows.Block;
pub const FunctionId = enum(u32) { _ };
pub const ExternalTable = @import("external_table/root.zig");
pub const ExternalStorage = @import("external_table/storage.zig");
pub const Signature = @import("signature_table/root.zig").Signature;
pub const SignatureTable = @import("signature_table/root.zig");
pub const FunctionTable = @import("function_table/root.zig");
pub const FunctionView = @import("function_table/root.zig").View;
pub const FunctionStorage = @import("function_table/storage.zig");
pub const NativeModuleId = enum(u32) { _ };
pub const NativeModuleTable = @import("native_module_table/root.zig");
pub const NativeModuleStorage = @import("native_module_table/root.zig").Storage;
pub const NativeBindings = @import("native_module_table/root.zig").Bindings;
pub const Ownership = enum { copy, borrowed, owned };
pub const Scalar = @import("type_table/root.zig").Rows.Scalar;
pub const Type = @import("type_table/root.zig").Rows.Type;
pub const TypeValue = @import("type_table/root.zig").Rows.Value;
pub const TypeTable = @import("type_table/root.zig");
pub const TypeStorage = @import("type_table/storage.zig");
pub const TypeFields = @import("type_table/root.zig").Rows.Fields;
pub const TypeField = @import("type_table/root.zig").Rows.Field;
pub const ExpressionTable = @import("expression_table/model.zig").Table;
pub const ExpressionStorage = @import("expression_table/storage.zig");
pub const ExpressionRow = @import("expression_table/row.zig").Expression;
pub const ScopeRow = @FieldType(@FieldType(ExpressionRow, "value"), "scope");
pub const SymbolTable = @import("symbol_table/root.zig");
pub const SymbolStorage = @import("symbol_table/root.zig").Storage;
pub const Symbol = struct { name: []const u8, type_id: TypeId, span: Span, ownership: Ownership = .copy };

pub const Export = struct {
    name: []const u8,
    type_id: TypeId,
    const memory = @import("memory");

    pub const NameRows = memory.NamedRows;

    pub fn borrowNames(exports: []const Export) NameRows {
        return memory.borrowNamedRows("type_id", exports);
    }

    pub fn viewNames(comptime View: type, rows: *const NameRows) View {
        return .{ .rows = @import("columns.zig").pointer(@FieldType(View, "rows"), rows), .length = rows.count };
    }
};

pub const ConstantValue = @import("memory").Scalar;

pub const Constant = struct {
    name: []const u8,
    type_id: TypeId,
    value: ConstantValue,
    pub fn borrow(comptime Literal: type, constant: Constant) Literal {
        return .{
            .type_id = @backingInt(constant.type_id),
            .kind = switch (constant.value) {
                .integer, .negative_integer => .Integer,
                .float => .Float,
                .string => .String,
                .boolean => .Boolean,
                .enumeration => .EnumValue,
                .list => .List,
            },
            .integer = switch (constant.value) {
                .integer, .negative_integer => |magnitude| magnitude,
                else => 0,
            },
            .negative = constant.value == .negative_integer,
            .floating = if (constant.value == .float) constant.value.float else 0,
            .text = if (constant.value == .string) constant.value.string else "",
            .boolean = constant.value == .boolean and constant.value.boolean,
            .enumeration = if (constant.value == .enumeration) constant.value.enumeration else 0,
            .items = &.{},
        };
    }
};

pub const ListOperation = enum {
    push,
    pop,
    sort,
    reverse,
    splice,
    concat,
    slice,
    map_get,
    map_has,
    map_set,
    map_delete,
    set_add,
    set_has,
    set_delete,
    append,
    append_assume_capacity,
    append_slice_assume_capacity,
    assume_capacity_slice,
};

pub const SystemOpKind = enum {
    spin_loop_hint,
    atomic_init,
    atomic_load,
    atomic_store,
    atomic_fetch_add,
    atomic_fetch_sub,
    atomic_fetch_or,
    atomic_fetch_and,
    atomic_fetch_xor,
    atomic_cmp_xchg_weak,
    atomic_cmp_xchg_strong,
    aligned_slice_alloc,
    aligned_slice_as_slice,
    page_region_map,
    page_region_commit,
    page_region_release,
    page_region_as_aligned_slice,
    aligned_slice_write,
    aligned_slice_copy_from,
    aligned_slice_fill,
    page_region_write,
    page_region_set_byte,
    page_region_into_aligned_slice,
    fixed_array_filled,
    fixed_array_to_array,
    json_decode,
    json_try_decode,
    json_encode,
    json_encode_pretty,
};

pub const MapEntry = struct { key: ExprId, value: ExprId };
pub const Transform = struct { kind: enum { map, filter, reduce, every, some, sort, parallel_map }, target: ExprId, parameters: []const SymbolId, body: ExprId, initial: ?ExprId = null };
pub const Projection = struct { target: ExprId, index: u32 };
pub const Match = struct { subject: ?ExprId, arms: []const MatchArm, fallback: ExprId };
pub const MatchArm = struct { condition: ExprId, result: ExprId };
pub const UnionValue = struct { variant: u32, payload: ?ExprId = null };
pub const UnionMatch = struct { subject: ExprId, arms: []const UnionMatchArm, fallback: ?ExprId = null };
pub const UnionMatchArm = struct { variant: u32, symbol: ?SymbolId = null, result: ExprId };
pub const ScopeBinding = struct { symbol: ?SymbolId, value: ExprId, borrow: bool = false };
pub const Scope = struct { bindings: []const ScopeBinding, result: ExprId };
pub const ListUpdate = struct { target: ExprId, index: ExprId, value: ExprId };
pub const Task = struct { body: ExprId, captures: []const SymbolId };
pub const ParallelBranch = struct { task: ExprId, field: ?u32 };

pub const Iteration = struct {
    environment_symbol: ?SymbolId = null,
    initial: ExprId,
    condition_parameter: SymbolId,
    parameter: SymbolId,
    condition: ExprId,
    body: ExprId,
    postcondition: bool,
};

pub const Expression = struct {
    type_id: TypeId,
    span: Span,
    value: union(enum) {
        integer: u64,
        negative_integer: u64,
        float: f64,
        string: []const u8,
        boolean: bool,
        none,
        unit,
        some: ExprId,
        capture: ExprId,
        task: Task,
        await_task: ExprId,
        cancel_task: ExprId,
        parallel: []const ParallelBranch,
        optional_value: ExprId,
        enum_value: u32,
        error_value: u32,
        reference: SymbolId,
        store_get: u32,
        field: Projection,
        index: struct { target: ExprId, index: ExprId },
        length: ExprId,
        list: []const ExprId,
        tuple: []const ExprId,
        tuple_field: Projection,
        template: []const ExprId,
        map: []const MapEntry,
        list_operation: struct { kind: ListOperation, target: ExprId, arguments: []const ExprId },
        system_op: struct { kind: SystemOpKind, flags: u32 = 0, arguments: []const ExprId },
        transform: Transform,
        scope: Scope,
        iteration: Iteration,
        list_update: ListUpdate,
        call: struct { function: FunctionId, argument: ExprId, stores: []const u32 = &.{} },
        unary: struct {
            operator: enum {
                negate,
                not,
                copy,
                widen,
                int_to_f64,
                int_try_u8,
                int_try_u16,
                int_try_u32,
                abs,
                int_clz,
                int_ctz,
                int_pop_count,
                int_byte_swap,
                int_is_power_of_two,
                float_is_finite,
                float_is_infinite,
                float_floor,
                float_ceil,
                float_round,
                float_trunc,
                float_sqrt,
                float_widen,
                float_narrow,
                float_bits,
                bool_to_int,
                string_bytes,
                string_trim,
                string_trim_start,
                string_trim_end,
                enum_ordinal,
                tag_name,
                error_name,
                walk_limit,
                bit_not,
                int_bit_reverse,
                vec_splat,
                vec_reduce_max,
                vec_reduce_min,
                vec_reduce_or,
                vec_reduce_and,
                vec_reduce_add,
                array_with_capacity,
                int_bits_to_float,
                bytes_to_string,
                int_to_f32,
                int_try_u64,
                int_try_i32,
                int_try_i64,
                int_trunc,
                float_try_int,
                throw,
                map_values,
                map_keys,
                set_values,
            },
            operand: ExprId,
        },
        binary: struct { operator: Operator, left: ExprId, right: ExprId },
        conditional: struct { condition: ExprId, yes: ExprId, no: ExprId },
        match_expr: Match,
        object: struct { fields: []const ObjectField, evaluation: []const ExprId },
        union_value: UnionValue,
        union_match: UnionMatch,
        mut_ref: ExprId,
        mut_project: struct { place: ExprId, key: ?ExprId = null, default_value: ?ExprId = null },
        mut_write: struct { target: ExprId, value: ExprId },
    },
};

pub const ObjectField = struct { index: u32, value: ExprId };

pub const Statement = union(enum) {
    evaluate: ExprId,
    constant: struct { symbol: SymbolId, value: ExprId },
    parallel: []const ParallelCall,
    destructure: struct { symbols: []const ?SymbolId, value: ExprId },
    branch: struct { condition: ExprId, yes: BlockId, no: BlockId },
    switch_stmt: struct { subject: ExprId, cases: []const SwitchCase, exhaustive: bool },
    store_set: struct { slot: u32, value: ExprId },
    result: ?ExprId,
    mut_bind: struct { symbol: SymbolId, value: ExprId },
};

pub const ParallelCall = struct { symbol: ?SymbolId, value: ExprId };
pub const SwitchCase = struct { value: ?ExprId, body: BlockId };
const abi = @import("ir_abi");
pub const Layouts = if (@hasDecl(abi, "layouts")) abi.layouts.@"zig:memory/columns" else void;
pub const StoreMode = if (Layouts != void) Layouts.StoreMode else enum { transaction, orchestration };
pub const StoreTable = @import("store_table/root.zig");
pub const StoreStorage = @import("store_table/root.zig").Storage;
pub const StoreSlot = struct { path: []const u8, type_id: TypeId, handle: []const u8 = "", readable: bool = true, writable: bool = true };

pub const NativeModule = struct {
    specifier: []const u8,
    import_name: []const u8,
    identity: ?[]const u8 = null,
    type_namespace: []const []const u8 = &.{},
    types: NativeBindings = .{},
    pub fn key(self: NativeModule) []const u8 {
        return self.identity orelse self.specifier;
    }
};

pub const NativeType = struct { names: []const ?[]const u8 = &.{null} };

pub const External = struct {
    input: ?NativeType = null,
    module: NativeModuleId,
    member: []const []const u8,
    export_name: ?[]const u8 = null,
    allocator_argument: bool = false,
    io_argument: bool = false,
    process_argument: bool = false,
    expand_tuple: bool = false,
    fallible: bool = false,
    errors: ?[]const []const u8 = null,
    concurrent: bool = false,
    pub fn exportName(self: External) []const u8 {
        return self.export_name orelse self.member[self.member.len - 1];
    }
};

pub const ContractTable = @import("contract_table/root.zig");

pub const Contract = struct {
    kind: @import("syntax.zig").ContractKind,
    symbols: SymbolTable,
    expressions: ExpressionTable,
    predicate: ExprId,
    span: Span,
};

pub const Function = struct {
    stores: StoreTable = .{},
    store_mode: StoreMode = .transaction,
    output_ownership: Ownership = .borrowed,
    mut_mask: u32 = 0,
    contracts: ContractTable = .{},
    external: ?External = null,
    file_name: []const u8,
    input_type: TypeId,
    output_type: TypeId,
    symbols: SymbolTable,
    expressions: ExpressionTable,
    body: ControlBody,
};

pub const ExportConvention = enum(u8) { c = 0 };

pub const CExport = struct {
    symbol_name: []const u8,
    function_id: FunctionId,
    param_names: []const []const u8,
    param_types: []const TypeId,
    return_type: TypeId,
    convention: ExportConvention = .c,
};

pub const Program = struct {
    output_ownership: Ownership = .borrowed,
    mut_mask: u32 = 0,
    version: u32 = @import("root.zig").ir_version,
    store_mode: StoreMode = .transaction,
    contracts: ContractTable = .{},
    file_name: []const u8,
    types: TypeTable,
    symbols: SymbolTable,
    expressions: ExpressionTable,
    input_type: TypeId,
    output_type: TypeId,
    body: ControlBody,
    exports: []const Export = &.{},
    constant_exports: []const Constant = &.{},
    c_exports: []const CExport = &.{},
    functions: FunctionTable = .{},
    native_modules: NativeModuleTable = .{},
    stores: StoreTable = .{},
    type_only: bool = false,
    pub fn typeOf(self: Program, id: TypeId) Type {
        return self.types.get(id);
    }

    pub fn expression(self: Program, id: ExprId) ExpressionRow {
        return self.expressions.get(id);
    }
};

pub fn terminates(statements: Block) bool {
    if (statements.len == 0) return false;

    return switch (statements.at(statements.len - 1)) {
        .result => true,
        .branch => |branch| terminates(branch.yes) and terminates(branch.no),
        .switch_stmt => |selection| blk: {
            if (!selection.exhaustive) break :blk false;

            for (0..selection.cases.len) |index| if (!terminates(selection.cases.at(index).body)) {
                break :blk false;
            };

            break :blk true;
        },
        else => false,
    };
}
