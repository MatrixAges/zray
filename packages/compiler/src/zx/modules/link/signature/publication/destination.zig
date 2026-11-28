const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn empty(comptime Body: type) Body {
    return .{
        .symbols = zx.columns.pointer(@FieldType(Body, "symbols"), &ir.FunctionStorage.empty_symbols),
        .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), &ir.FunctionStorage.empty_expressions),
        .contracts = zx.columns.pointer(@FieldType(Body, "contracts"), &ir.FunctionStorage.empty_contracts),
        .control = zx.columns.pointer(@FieldType(Body, "control"), (ir.ControlBody{}).control),
        .stores = zx.columns.pointer(@FieldType(Body, "stores"), &ir.FunctionStorage.empty_stores),
    };
}
