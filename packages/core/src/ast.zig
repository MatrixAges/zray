const Span = @import("source.zig").Span;
const Operator = @import("syntax.zig").Operator;
pub const Name = struct { text: []const u8, span: Span };

pub const Type = union(enum) {
    named: Name,
    object: []const TypeField,
    optional: *const Type,
    list: *const Type,
    tuple: []const *const Type,
    enumeration: []const Name,
    application: struct { name: Name, argument: *const Type, arguments: []const *const Type = &.{} },
    selection: struct { name: Name, base: *const Type, keys: []const Name },
    intersection: struct { left: *const Type, right: *const Type, span: Span },
    tagged_union: []const EnumVariant,
    capability,
};

pub const EnumVariant = struct { name: Name, payload: ?*const Type = null };
pub const TypeField = struct { name: Name, value: *const Type, alignment: u32 = 0 };
pub const Declaration = struct { name: Name, value: *const Type, span: Span, c_extern: bool = false, hook: bool = false };
pub const Constant = struct { name: Name, annotation: *const Type, value: *const Expression, span: Span };
pub const Match = struct { subject: ?*const Expression, arms: []const MatchArm, fallback: *const Expression, has_fallback: bool = true };
pub const MatchArm = struct { condition: *const Expression, result: *const Expression };

pub const Expression = struct {
    span: Span,
    depth: u16,
    condition_list: bool = false,
    expression_list: bool = false,
    condition_terms: u16 = 1,
    parenthesized: bool = false,
    value: union(enum) {
        number: []const u8,
        string: []const u8,
        char: []const u8,
        boolean: bool,
        null_value,
        capture: *const Expression,
        propagate: *const Expression,
        task: *const Expression,
        await_task: *const Expression,
        cancel_task: *const Expression,
        yield_value: *const Expression,
        yield_all: *const Expression,
        throw_value: *const Expression,
        identifier: Name,
        field: struct { target: *const Expression, name: Name },
        index: struct { target: *const Expression, index: *const Expression },
        range: struct { start: *const Expression, end: *const Expression },
        list: []const *const Expression,
        call: struct { callee: *const Expression, arguments: []const *const Expression, type_argument: ?*const Type = null },
        lambda: struct { parameters: []const Name, body: *const Expression },
        state_block: Block,
        template: []const TemplatePart,
        unary: struct { operator: enum { negate, not }, operand: *const Expression },
        binary: struct { operator: Operator, left: *const Expression, right: *const Expression },
        pipeline: struct { input: *const Expression, stage: *const Expression },
        conditional: struct { condition: *const Expression, yes: *const Expression, no: *const Expression },
        match_expr: Match,
        object: []const Field,
        map: []const MapEntry,
        mut_arg: *const Expression,
    },
};

pub const Field = struct { name: Name, value: *const Expression, spread: bool = false };
pub const MapEntry = struct { key: *const Expression, value: *const Expression };
pub const TemplatePart = union(enum) { text: []const u8, expression: *const Expression };

pub const Statement = struct {
    span: Span,
    value: union(enum) {
        evaluate: *const Expression,
        state_update: struct { target: *const Expression, value: *const Expression, operator: ?Operator },
        constant: struct { name: Name, annotation: ?*const Type = null, value: *const Expression },
        mut_bind: struct { name: Name, annotation: ?*const Type = null, place: *const Expression, default_value: ?*const Expression = null },
        destructure: struct { names: []const Name = &.{}, pattern: ?*const BindingPattern = null, value: *const Expression },
        branch: struct { condition: *const Expression, yes: Block, no: ?Block },
        switch_stmt: struct { subject: *const Expression, cases: []const SwitchCase },
        store_set: struct { target: *const Expression, value: *const Expression },
        result: ?*const Expression,
        yield_value: *const Expression,
        yield_all: *const Expression,
    },
};

pub const BindingPattern = struct {
    span: Span,
    value: union(enum) {
        name: Name,
        object: []const BindingField,
        sequence: []const ?*const BindingPattern,
    },
};

pub const BindingField = struct { key: Name, pattern: *const BindingPattern };
pub const Block = struct { span: Span, statements: []const Statement };
pub const SwitchCase = struct { value: ?*const Expression, body: Block, span: Span };

pub const Import = struct {
    kind: enum(u8) { type_only, function, enumeration },
    names: []const Name,
    source_names: []const Name = &.{},
    exported: bool = false,
    wildcard: bool = false,
    path: []const u8,
    span: Span,
};

pub const Prefix = struct {
    name: Name,
    path: []const u8,
    span: Span,
};

pub const Contract = struct {
    kind: @import("syntax.zig").ContractKind,
    predicate: *const Expression,
    span: Span,
};

pub const PrivateParameter = struct {
    name: Name,
    value: *const Type,
    is_mut: bool = false,
};

pub const PrivateFunction = struct {
    name: Name,
    span: Span,
    parameters: []const PrivateParameter,
    return_type: *const Type,
    body: Block,
    generator: bool = false,
    before_default: bool = false,
    c_extern: bool = false,
    exported: bool = false,
};

pub const Program = struct {
    declarations: []const Declaration,
    constants: []const Constant = &.{},
    imports: []const Import = &.{},
    prefixes: []const Prefix = &.{},
    has_store: bool = false,
    generator: bool = false,
    generator_return_type: ?*const Type = null,
    contracts: []const Contract = &.{},
    private_functions: []const PrivateFunction = &.{},
    function_name: ?Name = null,
    function_start: usize,
    default_parameters: []const PrivateParameter = &.{},
    default_return_type: ?*const Type = null,
    body: ?Block,
};
