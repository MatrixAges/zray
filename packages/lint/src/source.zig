const std = @import("std");
const zx = @import("zx");
const generated = zx.facade.Operation(@import("lint_facade"), "LintSource", "lint_source");
const shortcuts_op = zx.facade.Operation(@import("lint_facade"), "LintShortcuts", "lint_shortcuts");
const semantic_shortcuts_op = zx.facade.Operation(@import("lint_cli_facade"), "LintSemanticShortcuts", "lint_semantic_shortcuts");
const pitfall_source_op = zx.facade.Operation(@import("lint_cli_facade"), "LintPitfallSource", "lint_pitfall_source");
const pitfall_semantic_op = zx.facade.Operation(@import("lint_cli_facade"), "LintPitfallSemantic", "lint_pitfall_semantic");
const pipeline_op = zx.facade.Operation(@import("lint_cli_facade"), "LintPipeline", "lint_pipeline");
const generators_op = zx.facade.Operation(@import("lint_cli_facade"), "LintGenerators", "lint_generators");
const generator_source_op = zx.facade.Operation(@import("lint_cli_facade"), "LintGeneratorSource", "lint_generator_source");
const redundant_widen_op = zx.facade.Operation(@import("lint_cli_facade"), "LintRedundantWiden", "lint_redundant_widen");
const barrel_op = zx.facade.Operation(@import("lint_cli_facade"), "LintBarrel", "lint_barrel");
const policy_op = zx.facade.Operation(@import("lint_cli_facade"), "LintPolicy", "lint_policy");
const tuple_input_op = zx.facade.Operation(@import("lint_cli_facade"), "LintTupleInput", "lint_tuple_input");
const duplicates_op = zx.facade.Operation(@import("lint_cli_facade"), "LintDuplicates", "lint_duplicates");
const BorrowedRequest = generated.ValueInput;
const Header = zx.syntax.header;
pub const formatting_required = "import order, blank lines or indentation require formatting";
pub const ShortcutWarning = struct { span: zx.Span, message: []const u8 };

pub const PolicyFinding = struct {
    kind: u8,
    line: u64,
    column: u64,
    start: u64,
    end: u64,
    text: []const u8,
    extra: []const u8,
};

pub const PolicyAnalysis = struct {
    arena: std.heap.ArenaAllocator,
    parsed: bool,
    items: []const PolicyFinding,
    pub fn deinit(self: *PolicyAnalysis) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn analyzePolicy(allocator: std.mem.Allocator, path: []const u8, source: []const u8) std.mem.Allocator.Error!PolicyAnalysis {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const res = policy_op.executeCanonical(arena.allocator(), .{
        .path = path,
        .source = source,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const items = try arena.allocator().alloc(PolicyFinding, res.items.len);

    for (res.items, items) |item, *out| out.* = .{
        .kind = item.kind,
        .line = item.line,
        .column = item.column,
        .start = item.start,
        .end = item.end,
        .text = item.text,
        .extra = item.extra,
    };

    return .{ .arena = arena, .parsed = res.parsed, .items = items };
}

pub const Input = struct {
    source: []const u8,
    comments: []const zx.Span,
    program: zx.ast.Program,
};

pub fn check(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error!?zx.Diagnostic {
    return checkView(allocator, input.source, input.comments, Header.Native{ .program = input.program }, input.program.contracts, input.program.body);
}

pub fn checkView(allocator: std.mem.Allocator, source: []const u8, _: anytype, view: anytype, contracts: anytype, body: anytype) std.mem.Allocator.Error!?zx.Diagnostic {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const output = try execute(temporary, try prepareView(temporary, false, source, view, contracts, body));
    const message = output.message orelse return null;

    return .{
        .code = if (output.naming == true) .naming else if (output.style == true) .style else .spacing,
        .span = .{ .start = @intCast(output.first_start), .end = @intCast(output.first_end) },
        .message = message,
    };
}

fn execute(temporary: std.mem.Allocator, request: BorrowedRequest) std.mem.Allocator.Error!generated.ValueOutput {
    return generated.executeCanonical(temporary, request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}

fn prepareView(temporary: std.mem.Allocator, apply: bool, source: []const u8, view: anytype, contracts: anytype, body: anytype) std.mem.Allocator.Error!BorrowedRequest {
    const indexed = @TypeOf(view) != void and @hasField(@TypeOf(view), "storage");
    const HeaderField = @typeInfo(@FieldType(BorrowedRequest, "header")).optional.child;
    var tree: @FieldType(BorrowedRequest, "tree") = null;

    if (comptime indexed) {
        if (comptime @typeInfo(@TypeOf(body)).optional.child != zx.ast.Block) {
            if (body) |value| tree = try borrowedTree(temporary, value.statements.context, @intCast(value.index));
        }

        if (comptime @typeInfo(@TypeOf(contracts)) == .@"struct") {
            if (tree == null and contracts.len != 0) tree = try borrowedTree(temporary, contracts.context, null);
        }
    } else if (comptime @TypeOf(view) == void) {
        tree = try borrowedTree(temporary, body.context, @intCast(body.index));
    }

    return .{
        .apply = apply,
        .source = source,
        .edits = null,
        .header = if (comptime indexed) (if (comptime @typeInfo(HeaderField) == .pointer) zx.columns.pointer(HeaderField, view.storage) else zx.columns.view(HeaderField, view.storage.*)) else null,
        .tree = tree,
    };
}

pub fn checkIndexedExpression(text: []const u8, expression: anytype) ?zx.Diagnostic {
    return checkView(std.heap.page_allocator, text, {}, {}, {}, expression) catch @panic("out of memory checking expression style");
}

pub fn collectSourceShortcuts(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]ShortcutWarning {
    return collectShortcutsView(allocator, text, null, null, null);
}

pub fn collectDeepRelativeImports(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]ShortcutWarning {
    return collectBarrelMode(allocator, text, 0);
}

pub fn collectBarrelIssues(allocator: std.mem.Allocator, text: []const u8, is_index: bool) std.mem.Allocator.Error![]ShortcutWarning {
    return collectBarrelMode(allocator, text, if (is_index) 3 else 2);
}

pub fn collectBarrelSyntaxIssues(allocator: std.mem.Allocator, text: []const u8, is_index: bool) std.mem.Allocator.Error![]ShortcutWarning {
    return collectBarrelMode(allocator, text, if (is_index) 3 else 1);
}

fn collectBarrelMode(allocator: std.mem.Allocator, text: []const u8, mode: u8) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const res = barrel_op.executeCanonical(arena.allocator(), .{
        .source = text,
        .mode = mode,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

pub fn collectIndexedExpressionShortcuts(allocator: std.mem.Allocator, text: []const u8, expression: anytype) std.mem.Allocator.Error![]ShortcutWarning {
    return collectShortcutsView(allocator, text, {}, {}, expression);
}

pub fn collectSemanticShortcuts(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, types: zx.ir.TypeTable) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const tmp = arena.allocator();
    const Req = semantic_shortcuts_op.ValueInput;
    const req: Req = .{ .source = source, .expr_kinds = zx.columns.view(@FieldType(Req, "expr_kinds"), expressions.kinds), .expr_types = expressions.types, .expr_lhs = expressions.lhs, .expr_rhs = expressions.rhs, .expr_extra = expressions.extra, .expr_spans = expressions.spans, .control_case_values = control.case_values, .type_kinds = types.kinds, .type_second = types.second, .fn_externals = functions.externals, .ext_modules = functions.external.modules, .ext_members = functions.external.members, .native_specifiers = native_modules.specifiers };

    const res = semantic_shortcuts_op.executeCanonical(tmp, req) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

pub fn collectRedundantWidens(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const tmp = arena.allocator();
    const Req = redundant_widen_op.ValueInput;
    const req: Req = .{ .source = source, .expr_kinds = zx.columns.view(@FieldType(Req, "expr_kinds"), expressions.kinds), .expr_types = expressions.types, .expr_lhs = expressions.lhs, .expr_rhs = expressions.rhs, .expr_extra = expressions.extra, .expr_spans = expressions.spans, .control_results = control.results, .control_setter_values = control.setter_values, .control_case_values = control.case_values, .control_constant_symbols = control.constant_symbols, .control_constant_values = control.constant_values, .symbol_span_end = symbols.span_end, .fn_externals = functions.externals, .ext_modules = functions.external.modules, .ext_members = functions.external.members, .native_specifiers = native_modules.specifiers };

    const res = redundant_widen_op.executeCanonical(tmp, req) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

pub fn collectPitfallSourceHints(allocator: std.mem.Allocator, path: []const u8, text: []const u8) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const res = pitfall_source_op.executeCanonical(arena.allocator(), .{ .source = text, .path = path }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

pub fn collectPitfallSemanticHints(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, types: zx.ir.TypeTable) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const tmp = arena.allocator();
    const Req = pitfall_semantic_op.ValueInput;
    const req: Req = .{ .source = source, .expr_kinds = zx.columns.view(@FieldType(Req, "expr_kinds"), expressions.kinds), .expr_types = expressions.types, .expr_lhs = expressions.lhs, .expr_rhs = expressions.rhs, .expr_extra = expressions.extra, .expr_spans = expressions.spans, .control_statement_kinds = zx.columns.view(@FieldType(Req, "control_statement_kinds"), control.statement_kinds), .control_statement_payloads = control.statement_payloads, .control_constant_symbols = control.constant_symbols, .control_constant_values = control.constant_values, .control_evaluations = control.evaluations, .control_block_first = control.block_first, .control_block_count = control.block_count, .control_destructure_values = control.destructure_values, .control_destructure_first = control.destructure_first, .control_destructure_count = control.destructure_count, .control_destructure_symbols = control.destructure_symbols, .control_branch_conditions = control.branch_conditions, .control_branch_yes = control.branch_yes, .control_branch_no = control.branch_no, .control_results = control.results, .type_kinds = types.kinds, .type_first = types.first, .type_second = types.second, .type_names = types.names, .type_children = types.children, .fn_stores = zx.columns.slice(@FieldType(Req, "fn_stores"), functions.stores), .fn_externals = functions.externals, .ext_modules = functions.external.modules, .ext_io = functions.external.io, .ext_process = functions.external.process, .ext_exports = functions.external.exports, .ext_members = functions.external.members, .native_specifiers = native_modules.specifiers };

    const res = pitfall_semantic_op.executeCanonical(tmp, req) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

pub fn collectPipelineHints(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const tmp = arena.allocator();
    const Req = pipeline_op.ValueInput;
    const req: Req = .{ .source = source, .expr_kinds = zx.columns.view(@FieldType(Req, "expr_kinds"), expressions.kinds), .expr_types = expressions.types, .expr_lhs = expressions.lhs, .expr_rhs = expressions.rhs, .expr_extra = expressions.extra, .expr_spans = expressions.spans, .control_block_first = control.block_first, .control_block_count = control.block_count, .control_statement_kinds = zx.columns.view(@FieldType(Req, "control_statement_kinds"), control.statement_kinds), .control_statement_payloads = control.statement_payloads, .control_constant_symbols = control.constant_symbols, .control_constant_values = control.constant_values, .control_results = control.results, .symbol_types = symbols.types, .symbol_span_start = symbols.span_start, .symbol_span_end = symbols.span_end, .symbol_names = symbols.names, .fn_stores = zx.columns.slice(@FieldType(Req, "fn_stores"), functions.stores), .fn_externals = functions.externals, .ext_modules = functions.external.modules, .ext_io = functions.external.io, .ext_process = functions.external.process, .native_specifiers = native_modules.specifiers };

    const res = pipeline_op.executeCanonical(tmp, req) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

pub fn collectGeneratorCandidates(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, types: zx.ir.TypeTable, input_type: u32, output_type: u32) std.mem.Allocator.Error![]ShortcutWarning {
    return collectGeneratorCandidatesWithMode(allocator, source, expressions, control, symbols, types, input_type, output_type, true);
}

pub fn collectG1GeneratorCandidates(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, types: zx.ir.TypeTable, input_type: u32, output_type: u32) std.mem.Allocator.Error![]ShortcutWarning {
    return collectGeneratorCandidatesWithMode(allocator, source, expressions, control, symbols, types, input_type, output_type, false);
}

pub fn collectGeneratorSourceHints(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const res = generator_source_op.executeCanonical(arena.allocator(), .{ .source = text }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

fn collectGeneratorCandidatesWithMode(allocator: std.mem.Allocator, source: []const u8, expressions: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, types: zx.ir.TypeTable, input_type: u32, output_type: u32, include_g2: bool) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const tmp = arena.allocator();
    const Req = generators_op.ValueInput;
    const req: Req = .{ .source = source, .expr_kinds = zx.columns.view(@FieldType(Req, "expr_kinds"), expressions.kinds), .expr_types = expressions.types, .expr_lhs = expressions.lhs, .expr_rhs = expressions.rhs, .expr_extra = expressions.extra, .expr_spans = expressions.spans, .control_block_first = control.block_first, .control_block_count = control.block_count, .control_statement_kinds = zx.columns.view(@FieldType(Req, "control_statement_kinds"), control.statement_kinds), .control_statement_payloads = control.statement_payloads, .control_constant_symbols = control.constant_symbols, .control_constant_values = control.constant_values, .control_results = control.results, .control_branch_conditions = control.branch_conditions, .control_selection_subjects = control.selection_subjects, .control_evaluations = control.evaluations, .control_destructure_values = control.destructure_values, .control_parallel_values = control.parallel_values, .control_setter_values = control.setter_values, .control_case_values = control.case_values, .symbol_types = symbols.types, .symbol_span_start = symbols.span_start, .symbol_span_end = symbols.span_end, .type_kinds = types.kinds, .type_first = types.first, .type_second = types.second, .type_children = types.children, .type_field_names = types.field_names, .type_field_types = types.field_types, .fn_input_type = input_type, .fn_output_type = output_type, .include_g2 = include_g2 };

    const res = generators_op.executeCanonical(tmp, req) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

fn dupeStrSlice(allocator: std.mem.Allocator, list: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (list.len == 0) return &.{};

    const out = try allocator.alloc([]const u8, list.len);

    for (list, out) |s, *d| d.* = try allocator.dupe(u8, s);

    return out;
}

pub fn collectTupleInputHints(allocator: std.mem.Allocator, root: []const u8, standalone: bool, public_paths: []const []const u8, files: anytype) std.mem.Allocator.Error![]const u8 {
    if (standalone or files.len <= 1) return "";

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var step_arena = std.heap.ArenaAllocator.init(allocator);

    defer step_arena.deinit();

    const out_alloc = arena.allocator();
    const Summary = std.meta.Elem(@FieldType(std.meta.Child(@FieldType(tuple_input_op.ValueInput, "finalize")), "summaries"));
    const summaries = try out_alloc.alloc(Summary, files.len);

    for (files, summaries) |file, *slot| {
        _ = step_arena.reset(.retain_capacity);

        const extracted = tuple_input_op.executeCanonical(step_arena.allocator(), .{ .extract = .{ .root = root, .path = file.path, .source = file.source }, .finalize = null }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        const sum = extracted.summary.?;

        slot.* = .{
            .paths = try dupeStrSlice(out_alloc, sum.paths),
            .stems = try dupeStrSlice(out_alloc, sum.stems),
            .candidate = if (sum.candidate) |c| .{ .path = file.path, .norm_path = try out_alloc.dupe(u8, c.norm_path), .abs_path = try out_alloc.dupe(u8, c.abs_path), .base = try out_alloc.dupe(u8, c.base), .line = c.line, .column = c.column } else null,
        };
    }

    const res = tuple_input_op.executeCanonical(out_alloc, .{ .extract = null, .finalize = .{ .root = root, .public_paths = public_paths, .summaries = summaries } }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return allocator.dupe(u8, res.output);
}

fn collectShortcutsView(allocator: std.mem.Allocator, source: []const u8, view: anytype, contracts: anytype, body: anytype) std.mem.Allocator.Error![]ShortcutWarning {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const tmp = arena.allocator();

    const header, const tree = if (comptime @TypeOf(view) == @TypeOf(null)) .{ null, null } else blk: {
        const full = try prepareView(tmp, false, source, view, contracts, body);

        break :blk .{ full.header, full.tree };
    };

    const res = shortcuts_op.executeCanonical(tmp, .{ .source = source, .header = header, .tree = tree }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return dupeWarnings(allocator, res.items);
}

fn dupeWarnings(allocator: std.mem.Allocator, items: anytype) std.mem.Allocator.Error![]ShortcutWarning {
    const result = try allocator.alloc(ShortcutWarning, items.len);

    for (items, 0..) |item, i| result[i] = .{ .span = .{ .start = @intCast(item.span.start), .end = @intCast(item.span.end) }, .message = try allocator.dupe(u8, item.message) };

    return result;
}

pub const DuplicateFinding = struct {
    path: []const u8,
    line: u64,
    other_path: []const u8,
    other_line: u64,
    lines: u64,
};

pub fn collectDuplicateBodies(allocator: std.mem.Allocator, paths: []const []const u8, sources: []const []const u8) std.mem.Allocator.Error![]DuplicateFinding {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const res = duplicates_op.executeCanonical(arena.allocator(), .{
        .paths = paths,
        .sources = sources,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const items = try allocator.alloc(DuplicateFinding, res.items.len);

    for (res.items, items) |item, *out| out.* = .{
        .path = try allocator.dupe(u8, item.path),
        .line = item.line,
        .other_path = try allocator.dupe(u8, item.other_path),
        .other_line = item.other_line,
        .lines = item.lines,
    };

    return items;
}

fn borrowedTree(allocator: std.mem.Allocator, context: anytype, root: ?u64) std.mem.Allocator.Error!@FieldType(BorrowedRequest, "tree") {
    const TreeField = @typeInfo(@FieldType(BorrowedRequest, "tree")).optional.child;
    const TreeValue = if (@typeInfo(TreeField) == .pointer) std.meta.Child(TreeField) else TreeField;

    const value = zx.columns.view(TreeValue, .{
        .root = root,
        .blocks = context.storage.blocks,
        .expressions = context.storage.expressions,
        .types = context.storage.types,
    });

    if (comptime @typeInfo(TreeField) != .pointer) return value;

    const result = try allocator.create(TreeValue);

    result.* = value;

    return result;
}
