const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analysis = @import("../../analysis/analyze.zig");
const Record = @import("../module_record.zig");
const Binding = @import("../function_import.zig");
const Origins = @import("../nominal_origins.zig").Table;
pub const Isolated = struct { analysis: Analysis.Result, record: Record };

pub const Builder = struct {
    scratch: std.heap.ArenaAllocator,
    origin_head: []const u32,
    origin_next: []const u32,
    pub fn init(backing: std.mem.Allocator, analysis: *const Analysis.Result) std.mem.Allocator.Error!Builder {
        var scratch = std.heap.ArenaAllocator.init(backing);

        errdefer scratch.deinit();

        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeBuilderInit", "type_builder_init");
        const input: std.meta.Child(rule.Input) = .{ .type_count = analysis.value.ir.types.count(), .origin_ids = analysis.nominal_types.ids };
        const index = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;

        return .{ .scratch = scratch, .origin_head = index.head, .origin_next = index.next };
    }

    pub fn deinit(self: *Builder) void { self.scratch.deinit(); }

    pub fn isolate(self: *Builder, allocator: std.mem.Allocator, analysis: *const Analysis.Result, record: Record) std.mem.Allocator.Error!?Isolated {
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeBuilderIsolate", "type_builder_isolate");
        const Input = std.meta.Child(rule.Input);
        const EntryIn = std.meta.Child(@FieldType(Input, "entry"));
        const RecIn = std.meta.Child(@FieldType(Input, "record"));
        const prog = &analysis.value.ir;
        const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "table")), prog.types);
        const functions = zx.columns.view(std.meta.Child(@FieldType(Input, "functions")), prog.functions);
        const exp_col = zx.memory.borrowReadColumn(ir.TypeId, "type_id", record.exports);
        const ti_col = zx.memory.borrowReadColumn(ir.TypeId, "type_id", record.type_imports);
        const ce_col = zx.memory.borrowReadColumn(ir.TypeId, "type_id", record.constant_exports);
        const ci_col = zx.memory.borrowReadColumn(ir.TypeId, "type_id", record.constant_imports);
        const fn_imp = Binding.Readable.borrowRows(record.function_imports);
        const fn_re = Binding.Readable.borrowRows(record.reexports.functions);
        const imp_cols = Record.Columns.borrow(record.imports);
        const imp_view = imp_cols.view(std.meta.Child(@FieldType(RecIn, "imports")));
        const fn_imp_view = fn_imp.view(std.meta.Child(@FieldType(RecIn, "function_imports")));
        const fn_re_view = fn_re.view(std.meta.Child(@FieldType(RecIn, "reexport_functions")));

        const req: Input = .{
            .table = &table,
            .functions = &functions,
            .natives = zx.columns.pointer(@FieldType(Input, "natives"), &prog.native_modules),
            .entry = &.{ .input_type = @backingInt(prog.input_type), .output_type = @backingInt(prog.output_type), .symbols = zx.columns.pointer(@FieldType(EntryIn, "symbols"), &prog.symbols), .expressions = zx.columns.pointer(@FieldType(EntryIn, "expressions"), &prog.expressions), .contracts = zx.columns.pointer(@FieldType(EntryIn, "contracts"), &prog.contracts), .stores = zx.columns.pointer(@FieldType(EntryIn, "stores"), &prog.stores) },
            .origins = &.{ .ids = analysis.nominal_types.ids, .kinds = analysis.nominal_types.kinds, .owners = analysis.nominal_types.owners, .members = analysis.nominal_types.members, .names = analysis.nominal_types.names },
            .origin_index = &.{ .head = self.origin_head, .next = self.origin_next },
            .record = &.{
                .type_start = record.type_range.start,
                .type_end = record.type_range.end,
                .export_types = @ptrCast(&exp_col),
                .type_import_types = @ptrCast(&ti_col),
                .constant_export_types = @ptrCast(&ce_col),
                .constant_import_types = @ptrCast(&ci_col),
                .function_imports = &fn_imp_view,
                .reexport_functions = &fn_re_view,
                .imports = &imp_view,
                .body_kind = switch (record.body) { .types => .Types, .entry => .Entry, .function => .Function },
                .body_function = if (record.body == .function) @backingInt(record.body.function) else null,
                .own_function = if (record.own_function) |id| @backingInt(id) else null,
            },
            .scalars = std.enums.values(ir.Scalar).len,
        };

        const out = (zx.columns.invoke(rule.executeIn, allocator, &req) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable).value orelse return null;
        var next_res = analysis.*;
        var next_prog = prog.*;
        next_prog.types, next_prog.native_modules, next_prog.functions = .{ zx.columns.view(ir.TypeTable, out.table), zx.columns.view(ir.NativeModuleTable, out.natives), zx.columns.view(ir.FunctionTable, out.functions) };
        next_prog.input_type, next_prog.output_type = .{ @fromBackingInt(out.entry_input_type), @fromBackingInt(out.entry_output_type) };
        next_prog.symbols, next_prog.expressions, next_prog.contracts, next_prog.stores = .{ zx.columns.view(ir.SymbolTable, out.entry_symbols), zx.columns.view(ir.ExpressionTable, out.entry_expressions), zx.columns.view(ir.ContractTable, out.entry_contracts), zx.columns.view(ir.StoreTable, out.entry_stores) };

        if (!out.keep_entry_body) next_prog.body = .{};

        next_res.value, next_res.nominal_types = .{ .{ .ir = next_prog }, zx.columns.view(Origins, out.origins) };

        var next_rec = record;

        next_rec.type_range = .{ .start = out.own_start, .end = out.own_end };
        next_rec.exports = try applyTypes(ir.Export, allocator, record.exports, out.export_types);
        next_rec.type_imports = try applyTypes(ir.Export, allocator, record.type_imports, out.type_import_types);
        next_rec.constant_exports = try applyTypes(ir.Constant, allocator, record.constant_exports, out.constant_export_types);
        next_rec.constant_imports = try applyTypes(ir.Constant, allocator, record.constant_imports, out.constant_import_types);
        next_rec.function_imports = try applyBindings(allocator, record.function_imports, out.function_imports);
        next_rec.reexports.functions = try applyBindings(allocator, record.reexports.functions, out.reexport_functions);

        if (out.body_function) |id| next_rec.body = .{ .function = @fromBackingInt(id) };
        if (out.own_function) |id| next_rec.own_function = @fromBackingInt(id);

        return .{ .analysis = next_res, .record = next_rec };
    }
};

fn applyTypes(comptime T: type, alloc: std.mem.Allocator, src: []const T, ids: []const u32) std.mem.Allocator.Error![]const T {
    const out = try alloc.dupe(T, src);

    for (out, ids) |*item, id| item.type_id = @fromBackingInt(id);

    return out;
}

fn applyBindings(alloc: std.mem.Allocator, src: []const Binding, mapped: anytype) std.mem.Allocator.Error![]const Binding {
    const out = try alloc.dupe(Binding, src);

    for (out, mapped) |*dst, m| dst.id, dst.input_type, dst.output_type = .{ if (m.id) |id| @fromBackingInt(id) else null, if (m.input_type) |t| @fromBackingInt(t) else null, if (m.output_type) |t| @fromBackingInt(t) else null };

    return out;
}
