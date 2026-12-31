const std = @import("std");
const compiler = @import("compiler");
const Ast = std.zig.Ast;
const testing = std.testing;

fn printZxDiagnostic(source: []const u8, issue: compiler.Diagnostic) void {
    const loc = std.zig.findLineColumn(source, issue.span.start);
    const line = loc.line + 1;
    const col = loc.column + 1;
    const line_text = std.mem.trimEnd(u8, loc.source_line, "\r");

    std.debug.print("unexpected ZX diagnostic ({s}) at {d}:{d}: {s}\n  line {d}: {s}\n", .{
        @tagName(issue.code), line, col, issue.message, line, line_text,
    });
}

fn compileZx(source: []const u8) !Ast {
    const allocator = testing.allocator;
    const result = try compiler.compile(allocator, source, "cz1_compact_codegen.zx");

    defer result.deinit(allocator);

    const code = switch (result) {
        .diagnostic => |issue| {
            printZxDiagnostic(source, issue);

            return error.TestUnexpectedCompileFailure;
        },
        .source => |text| try allocator.dupeSentinel(u8, text, 0),
    };

    errdefer allocator.free(code);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{code});

    var ast = try Ast.parse(allocator, code, .{ .mode = .zig });

    errdefer ast.deinit(allocator);

    try testing.expectEqual(@as(usize, 0), ast.errors.len);
    try testing.expect(std.mem.indexOf(u8, code, "\n    ") == null);
    try testing.expect(std.mem.indexOf(u8, code, "\n\n") == null);

    return ast;
}

fn freeZig(ast: *Ast) void {
    const source = ast.source;

    ast.deinit(testing.allocator);
    testing.allocator.free(source);
}

fn userCode(source: []const u8) ![]const u8 {
    const start = std.mem.indexOf(u8, source, "\npub fn executeIn(") orelse return error.MissingEntryFunction;

    return source[start + 1 ..];
}

fn executeInBody(source: []const u8) ![]const u8 {
    const user = try userCode(source);
    const tail = std.mem.indexOfPos(u8, user, 1, "\npub fn ") orelse user.len;

    return user[0..tail];
}

fn numberedTail(text: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, prefix)) return null;

    var end = prefix.len;

    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;

    return if (end == prefix.len) null else text[end..];
}

fn hasNumbered(body: []const u8, prefix: []const u8, suffix: []const u8) bool {
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, body, pos, prefix)) |start| {
        pos = start + prefix.len;

        if (start > 0 and std.ascii.isAlphabetic(prefix[0]) and
            (std.ascii.isAlphanumeric(body[start - 1]) or body[start - 1] == '_')) continue;

        const tail = numberedTail(body[start..], prefix) orelse continue;

        if (std.mem.startsWith(u8, tail, suffix)) return true;
    }

    return false;
}

fn hasNumberedLabel(body: []const u8, prefix: []const u8) bool {
    return hasNumbered(body, prefix, ":");
}

fn hasAssignedLabel(body: []const u8, comptime prefix: []const u8) bool {
    return hasNumberedLabel(body, "= " ++ prefix);
}

fn isNumberedDecl(line: []const u8, prefix: []const u8) bool {
    const tail = numberedTail(line, prefix) orelse return false;

    return std.mem.startsWith(u8, tail, ":") or std.mem.startsWith(u8, tail, " =");
}

fn hasNumberedDecl(body: []const u8, prefix: []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, body, '\n');

    while (lines.next()) |line| {
        if (isNumberedDecl(std.mem.trimStart(u8, line, " \t"), prefix)) return true;
    }

    return false;
}

fn isTempValueConstLine(line: []const u8) bool {
    return std.mem.startsWith(u8, line, "const value_") or isNumberedDecl(line, "const v");
}

fn findLoopStateLine(body: []const u8) !usize {
    var lines = std.mem.splitScalar(u8, body, '\n');
    var start: usize = 0;

    while (lines.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t");

        if (std.mem.startsWith(u8, trimmed, "var state_") or isNumberedDecl(trimmed, "var s")) return start;

        start += line.len + 1;
    }

    return error.MissingLoopState;
}

fn expectDirectState(declaration: []const u8) !void {
    try testing.expect(std.mem.indexOf(u8, declaration, " = value_") == null);
    try testing.expect(!hasNumbered(declaration, " = v", ";"));
}

test "compact Zig omits redundant parentheses in calls, slices, indexing and control flow" {
    var ast = try compileZx(
        \\export type Input = { xs: u64[], start: u64, enabled: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (!in.enabled) {
        \\        return 0
        \\    }
        \\
        \\    return sum(in.xs.slice(in.start, in.xs.length))
        \\}
        \\
        \\function sum(xs: u64[]): u64 {
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < xs.length,
        \\        next: s => {
        \\            s.total += xs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const user = try userCode(ast.source);

    try testing.expect(std.mem.indexOf(u8, user, "if (") != null);
    try testing.expect(std.mem.indexOf(u8, user, "while (") != null);

    const tags = ast.nodes.items(.tag);

    try testing.expect(std.mem.indexOfScalar(Ast.Node.Tag, tags, .array_access) != null);

    try testing.expect(std.mem.indexOfScalar(Ast.Node.Tag, tags, .slice) != null or
        std.mem.indexOfScalar(Ast.Node.Tag, tags, .slice_open) != null);

    for ([_][]const u8{ "if ((", "while ((", "(in).", "(xs).", "(s).", "(std).", "(zx).", "(zx_abi).", "(in)[", "(xs)[", "((@import" }) |pattern| {
        if (std.mem.indexOf(u8, user, pattern) != null) {
            std.debug.print("unexpected pattern '{s}' in:\n{s}\n", .{ pattern, user });

            return error.TestUnexpectedResult;
        }
    }
}

fn expectGrouped(ast: *const Ast, outer: Ast.Node.Tag, side: enum { left, right, unary }, inner: Ast.Node.Tag) !void {
    for (ast.nodes.items(.tag), ast.nodes.items(.data)) |tag, data| {
        if (tag != outer) continue;

        const operand = switch (side) {
            .left => data.node_and_node[0],
            .right => data.node_and_node[1],
            .unary => data.node,
        };

        if (ast.nodeTag(operand) != .grouped_expression) continue;
        if (ast.nodeTag(ast.nodeData(operand).node_and_token[0]) == inner) return;
    }

    std.debug.print("missing grouped {t} on {t} of {t}:\n{s}\n", .{ inner, side, outer, ast.source });

    return error.TestUnexpectedResult;
}

test "compact Zig preserves precedence, non-associative comparisons and right operands" {
    var ast = try compileZx(
        \\export type Input = { a: u64, b: u64, c: u64, flag: bool }
        \\
        \\export type Output = [u64, bool, bool, u64, u64]
        \\
        \\export default function (in: Input): Output {
        \\    const product = (in.a + in.b) * in.c
        \\    const different = !(in.a == in.b)
        \\    const same = (in.a == in.b) == in.flag
        \\    const masked = in.a & (in.b | in.c)
        \\    const delta = in.a - (in.b - in.c)
        \\
        \\    return [product, different, same, masked, delta]
        \\}
    );

    defer freeZig(&ast);

    try expectGrouped(&ast, .mul, .left, .add);
    try expectGrouped(&ast, .bool_not, .unary, .equal_equal);
    try expectGrouped(&ast, .equal_equal, .left, .equal_equal);
    try expectGrouped(&ast, .bit_and, .right, .bit_or);
    try expectGrouped(&ast, .sub, .right, .sub);
}

fn expectRhsCast(ast: *const Ast, op: Ast.Node.Tag, lhs: []const u8, target: []const u8) ![]const u8 {
    for (ast.nodes.items(.tag), ast.nodes.items(.data)) |tag, data| {
        if (tag != op) continue;

        const left, const right = data.node_and_node;

        if (!std.mem.eql(u8, ast.getNodeSource(left), lhs)) continue;

        var buffer: [2]Ast.Node.Index = undefined;
        const args = ast.builtinCallParams(&buffer, right) orelse return error.MissingOperandCast;

        try testing.expectEqualStrings("@as", ast.tokenSlice(ast.nodeMainToken(right)));
        try testing.expectEqual(@as(usize, 2), args.len);
        try testing.expectEqualStrings(target, ast.getNodeSource(args[0]));

        return ast.getNodeSource(args[1]);
    }

    return error.MissingBinaryExpression;
}

test "compact Zig keeps f32 operands in arithmetic and comparisons" {
    var ast = try compileZx(
        \\export type Input = { x: f32 }
        \\
        \\export type Output = [f32, f32, bool]
        \\
        \\export default function (in: Input): Output {
        \\    return [in.x * 0.5, in.x + 1.5, in.x < 2.0]
        \\}
    );

    defer freeZig(&ast);

    // The hex literal inside the operand cast can itself be printed as f64.
    for ([_]Ast.Node.Tag{ .mul, .add, .less_than }) |op| {
        _ = try expectRhsCast(&ast, op, "in.x", "f32");
    }
}

test "compact Zig keeps chained additions tight and groups subtraction on the right" {
    var ast = try compileZx(
        \\export type Input = { a: i32, b: i32, c: i32 }
        \\
        \\export type Output = [i32, i32, i32]
        \\
        \\export default function (in: Input): Output {
        \\    return [in.a + in.b + in.c, in.a + (0 - in.b), in.a + (-in.b)]
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, "in.a+in.b+in.c") != null);
    try expectGrouped(&ast, .add, .right, .sub);

    for (ast.nodes.items(.tag), ast.nodes.items(.data)) |tag, data| {
        if (tag == .negation and std.mem.eql(u8, ast.getNodeSource(data.node), "in.b")) return;
    }

    return error.MissingNegation;
}

test "compact Zig flattens a chained else if" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in < 10) {
        \\        return 1
        \\    } else if (in < 20) {
        \\        return 2
        \\    } else {
        \\        return 3
        \\    }
        \\}
    );

    defer freeZig(&ast);

    const user = try userCode(ast.source);

    try testing.expect(std.mem.indexOf(u8, user, "else if (") != null);
    try testing.expect(std.mem.indexOf(u8, user, "else {\nif (") == null);
}

test "compact Zig returns bounds errors directly for a u64 payload" {
    var ast = try compileZx(
        \\export type Input = { xs: u64[], index: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs[in.index]
        \\}
    );

    defer freeZig(&ast);

    const user = try userCode(ast.source);

    try testing.expect(std.mem.indexOf(u8, user, "return error.IndexOutOfBounds;") != null);
    try testing.expect(std.mem.indexOf(u8, user, "zx_err_b_") == null);
    try testing.expect(std.mem.indexOf(u8, user, "eb0:") == null);
    try testing.expect(std.mem.indexOf(u8, user, "return eb") == null);
}

test "compact Zig finite hex literals preserve every f64 bit including negative zero and subnormals" {
    var ast = try compileZx(
        \\export type Input = void
        \\
        \\export type Output = [f64, f64, f64, f64, f64, f64]
        \\
        \\export default function (in: Input): Output {
        \\    return [0.0, -0.0, 1.0, 1.5, -3.141592653589793, 5e-324]
        \\}
    );

    defer freeZig(&ast);

    const code = try executeInBody(ast.source);
    const prefix = "@as(f64, ";

    const expected = [_]u64{
        0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000,
        0x3ff8000000000000, 0xc00921fb54442d18, 0x0000000000000001,
    };

    try testing.expect(std.mem.indexOf(u8, code, "@bitCast") == null);
    try testing.expect(std.mem.indexOf(u8, code, prefix) != null);

    var offset: usize = 0;

    for (expected) |bits| {
        const cast = std.mem.indexOfPos(u8, code, offset, prefix) orelse return error.MissingFloatCast;
        var start = cast + prefix.len;

        // The ZX type conversion may wrap the printer's own f64 cast.
        while (std.mem.startsWith(u8, code[start..], prefix)) start += prefix.len;

        const end = std.mem.indexOfPos(u8, code, start, ")") orelse return error.MissingFloatLiteral;
        const literal = code[start..end];
        const value = try std.fmt.parseFloat(f64, literal);
        const signed = if (cast > 0 and code[cast - 1] == '-') -value else value;

        try testing.expectEqual(bits, @as(u64, @bitCast(signed)));

        if (value != 0) try testing.expect(std.mem.indexOf(u8, literal, "0x") != null);

        offset = end + 1;
    }

    try testing.expect(std.mem.indexOfPos(u8, code, offset, prefix) == null);
}

test "compact Zig uses zx.errReturn for large >16B struct error returns" {
    var ast = try compileZx(
        \\export type Input = { xs: u64[], index: u64 }
        \\
        \\export type Output = { a: u64, b: u64, c: u64, d: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const v = in.xs[in.index]
        \\
        \\    return { a: v, b: v + 1, c: v + 2, d: v + 3 }
        \\}
    );

    defer freeZig(&ast);

    const user = try userCode(ast.source);

    try testing.expect(std.mem.indexOf(u8, ast.source, "pub inline fn errReturn(") != null);
    try testing.expect(std.mem.indexOf(u8, user, "zx.errReturn(error.IndexOutOfBounds)") != null);
    try testing.expect(std.mem.indexOf(u8, user, "eb0:") == null);
    try testing.expect(std.mem.indexOf(u8, user, "zx_err_b_") == null);
}

test "compact Zig elides redundant @as casts and object type prefixes in typed contexts" {
    var ast = try compileZx(
        \\export type Input = { flag: bool, count: u64 }
        \\
        \\export type Row = { active: bool, count: u64, delta: u64 }
        \\
        \\export type Output = [Row, Row]
        \\
        \\export default function (in: Input): Output {
        \\    const is_fast: bool = in.flag || in.count == 0
        \\    const picked: u64 = is_fast ? 10 : 20
        \\    const row: Row = { active: is_fast, count: in.count, delta: picked }
        \\
        \\    return [row, row]
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, ".{") != null);
    try testing.expect(std.mem.indexOf(u8, body, "@as(bool") == null);
    try testing.expect(std.mem.indexOf(u8, body, "@as(u64") == null);
}

test "compact Zig flattens single-break and void-tuple blocks and preserves operator precedence" {
    var ast = try compileZx(
        \\export type Input = { xs: u64[], a: u64, b: u64, c: u64 }
        \\
        \\export type Output = { items: u64[], scaled: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const items = in.xs.push(9).value
        \\
        \\    return { items, scaled: (in.a + in.b) * in.c }
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, ".@\"0\"") == null);
    try testing.expect(std.mem.indexOf(u8, body, "block_") == null);
    try testing.expect(!hasNumberedLabel(body, "l"));
    try expectGrouped(&ast, .mul, .left, .add);
}

test "compact Zig keeps user locals with temporary-looking names" {
    var ast = try compileZx(
        \\export type Input = { low: u64, n: u64, high: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const value_x = in.low < in.n
        \\    const index_0 = in.n < in.high
        \\
        \\    return value_x && index_0
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, body, "\nconst "));
}

const extract = compiler.zig.file_ledger.tree.extractRawSource;
const extractWith = compiler.zig.file_ledger.tree.extractRawSourceWith;
const Bundle = std.meta.Child(@typeInfo(@TypeOf(extract)).@"fn".param_types[1].?);

fn functionBundle(comptime name: []const u8, comptime params: u32, comptime statements: u32) Bundle {
    var bundle = std.mem.zeroes(Bundle);

    bundle.range_starts = &.{0};
    bundle.range_lens = &.{1};
    bundle.statements.variable_synthetic = &.{};
    bundle.expressions.call_kind = &.{};
    bundle.expressions.block_synthetic = &.{};

    const decls = &bundle.declarations;

    decls.tags = &.{.Function};
    decls.offsets = &.{0};
    decls.function_name = &.{name};
    decls.function_parameters_start = &.{0};
    decls.function_parameters_len = &.{params};
    decls.function_return_type = &.{0};
    decls.function_body_start = &.{0};
    decls.function_body_len = &.{statements};
    decls.function_exported = &.{true};
    decls.function_abi_export = &.{false};
    decls.function_inlined = &.{false};
    decls.function_no_inline = &.{false};
    decls.function_calling_convention = &.{null};

    return bundle;
}

test "compact Zig preserves the u32 literal that widens a u8 addition" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    // ZX can widen the left operand first. Exercise the printer with only the RHS widened.
    var bundle = functionBundle("addWide", 1, 1);
    bundle.fields.name = &.{"byte"};
    bundle.fields.value = &.{1};
    bundle.fields.default_value = &.{null};
    bundle.fields.comptime_parameter = &.{false};
    bundle.fields.alignment = &.{0};
    bundle.statements.tags = &.{.Result};
    bundle.statements.offsets = &.{0};
    bundle.statements.result = &.{5};
    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Primitive, .Primitive, .Identifier, .Integer, .Builtin, .Binary };
    exprs.offsets = &.{ 0, 1, 0, 0, 0, 0 };
    exprs.primitive = &.{ .U32, .U8 };
    exprs.identifier = &.{"byte"};
    exprs.builtin_name = &.{.As};
    exprs.builtin_arguments = &.{&.{ 0, 3 }};
    exprs.binary_operator = &.{.Add};
    exprs.binary_left = &.{2};
    exprs.binary_right = &.{4};

    inline for (.{ 1000, 1 }) |value| {
        exprs.integer = &.{value};

        const rendered = try extract(allocator, &bundle);

        try testing.expectEqual(@as(usize, 1), rendered.sources.len);

        const code = try allocator.dupeSentinel(u8, rendered.sources[0], 0);
        var ast = try Ast.parse(allocator, code, .{ .mode = .zig });

        defer ast.deinit(allocator);

        try testing.expectEqual(@as(usize, 0), ast.errors.len);

        const literal = try expectRhsCast(&ast, .add, "byte", "u32");

        try testing.expectEqualStrings(std.fmt.comptimePrint("{d}", .{value}), literal);
    }
}

fn printBinding(allocator: std.mem.Allocator, name: []const u8, origin: u8, repeated: bool) ![]const u8 {
    var bundle = functionBundle("checkBinding", 0, 2);
    const stmts = &bundle.statements;
    stmts.tags = &.{ .Constant, .Result };
    stmts.offsets = &.{ 0, 0 };
    stmts.constant_name = &.{name};
    stmts.constant_synthetic = &.{origin};
    stmts.constant_type_expr = &.{null};
    stmts.constant_value = &.{1};
    stmts.constant_exported = &.{false};
    stmts.result = &.{if (repeated) 3 else 2};

    const exprs = &bundle.expressions;

    exprs.tags = &.{ .Primitive, .Boolean, .Identifier, .Binary };
    exprs.offsets = &.{ 0, 0, 0, 0 };
    exprs.primitive = &.{.Bool};
    exprs.boolean = &.{true};
    exprs.identifier = &.{name};
    exprs.binary_operator = &.{.LogicalAnd};
    exprs.binary_left = &.{2};
    exprs.binary_right = &.{2};

    const rendered = try extract(allocator, &bundle);

    try testing.expectEqual(@as(usize, 1), rendered.sources.len);

    return rendered.sources[0];
}

test "constant origin controls inlining independently of the printed name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    const user = 0;
    const temp = 1;
    const native_result = 2;

    for ([_][]const u8{ "value_x", "index_0", "v0" }) |name| {
        const kept = try printBinding(allocator, name, user, false);
        const folded = try printBinding(allocator, name, temp, false);

        try testing.expectEqual(@as(usize, 2), std.mem.count(u8, kept, name));
        try testing.expect(std.mem.indexOf(u8, folded, name) == null);
        try testing.expect(std.mem.indexOf(u8, folded, "return true;") != null);
    }

    const alias = try printBinding(allocator, "native_result", temp, true);
    const protected = try printBinding(allocator, "r0", native_result, true);

    try testing.expect(std.mem.indexOf(u8, alias, "native_result") == null);
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, protected, "r0"));
}

test "compact Zig drops same-width integer casts on either side and keeps widening" {
    var ast = try compileZx(
        \\export type Input = { x: u64, byte: u8 }
        \\
        \\export type Output = [u64, u64, u64, u32]
        \\
        \\export default function (in: Input): Output {
        \\    const widened: u32 = in.byte
        \\
        \\    return [in.x + 1, in.x & 255, 1 + in.x, widened + 1000]
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    for ([_][]const u8{ "in.x+1", "in.x&255", "1+in.x" }) |expr| {
        try testing.expect(std.mem.indexOf(u8, body, expr) != null);
    }

    try testing.expect(std.mem.indexOf(u8, body, "@as(u32, in.byte)") != null or
        std.mem.indexOf(u8, body, ": u32 = in.byte") != null);

    try testing.expect(std.mem.indexOf(u8, body, "1000") != null);
}

test "compact Zig uses a bare constant shift count" {
    var ast = try compileZx(
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.x << 3
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, "in.x<<3") != null);
    try testing.expect(std.mem.indexOf(u8, body, "@truncate(") == null);
}

test "compact Zig shares the scalar shape of distinct numeric fields" {
    var ast = try compileZx(
        \\export type Input = { small: u8, large: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.large + in.small
        \\}
    );

    defer freeZig(&ast);

    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, ast.source, "const zx_shape_"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, ast.source, ".kind = .scalar"));
    try testing.expect(std.mem.indexOf(u8, ast.source, ".small = zx_shape_0") != null);
    try testing.expect(std.mem.indexOf(u8, ast.source, ".large = zx_shape_0") != null);
}

test "read-only bytes omit sorting and comparison helpers" {
    var ast = try compileZx(
        \\export type Input = u8[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.length
        \\}
    );

    defer freeZig(&ast);

    for ([_][]const u8{ "sortSlice", "eqlBytes", "lessThanBytes" }) |helper| {
        try testing.expect(std.mem.indexOf(u8, ast.source, helper) == null);
    }
}

test "string equality emits byte equality without ordering or sorting" {
    var ast = try compileZx(
        \\export type Input = { a: string, b: string }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.a == in.b
        \\}
    );

    defer freeZig(&ast);

    try testing.expect(std.mem.indexOf(u8, ast.source, "fn eqlBytes(") != null);
    try testing.expect(std.mem.indexOf(u8, ast.source, "lessThanBytes") == null);
    try testing.expect(std.mem.indexOf(u8, ast.source, "sortSlice") == null);
}

test "sorting strings emits ordering and sort helpers and runs in lexical order" {
    var ast = try compileZx(
        \\export type Input = { items: string[] }
        \\
        \\export type Output = string[]
        \\
        \\export default function (in: Input): Output {
        \\    return sorted(in.items)
        \\}
        \\
        \\function sorted(items: string[]): string[] {
        \\    return copy(items).sort().value
        \\}
    );

    defer freeZig(&ast);

    try testing.expect(std.mem.indexOf(u8, ast.source, "fn sortSlice(") != null);
    try testing.expect(std.mem.indexOf(u8, ast.source, ".mem.sortSlice(") != null);
    try testing.expect(std.mem.indexOf(u8, ast.source, "fn lessThanBytes(") != null);
    try testing.expect(std.mem.indexOf(u8, ast.source, "eqlBytes") == null);

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "gen.zig", .data = ast.source });

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "runner.zig", .data =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "sort strings with a common prefix" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const items = [_][]const u8{ "plum", "apple", "app" };
        \\    const out = try gen.executeIn(arena.allocator(), .{ .items = &items });
        \\
        \\    try std.testing.expectEqual(@as(usize, 3), out.len);
        \\    try std.testing.expectEqualStrings("app", out[0]);
        \\    try std.testing.expectEqualStrings("apple", out[1]);
        \\    try std.testing.expectEqualStrings("plum", out[2]);
        \\}
    });

    const path = try tmp.dir.realPathFileAlloc(testing.io, "runner.zig", testing.allocator);

    defer testing.allocator.free(path);

    const proc = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ "zig", "test", path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer testing.allocator.free(proc.stdout);
    defer testing.allocator.free(proc.stderr);

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("{s}\n{s}\n", .{ proc.stdout, proc.stderr });

        return error.ChildProcessFailed;
    }
}

test "a sharded NamespaceType uses the nested zx_abi binding for large error returns" {
    const source =
        \\export type Input = { xs: u64[], index: u64 }
        \\
        \\export type Output = { a: u64, b: u64, c: u64, d: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const v = in.xs[in.index]
        \\
        \\    return { a: v, b: v + 1, c: v + 2, d: v + 3 }
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "read.zx", .source = source }}, .{ .entry = "read.zx" });

    defer analysis.deinit();

    var lib = try compiler.library.link(testing.allocator, &.{.{ .name = ".", .analysis = &analysis }});

    defer lib.deinit();

    var files = try compiler.zig.emitLibraryFilesCachedConcurrentWith(testing.allocator, testing.allocator, &lib, null, .{});

    defer files.deinit();

    var found = false;

    for (files.modules) |file| {
        if (std.mem.indexOf(u8, file.source, "error.IndexOutOfBounds") == null) continue;
        try testing.expect(std.mem.indexOf(u8, file.source, "zx_abi.zx.errReturn(error.IndexOutOfBounds)") != null);
        try testing.expect(std.mem.indexOf(u8, file.source, "return eb") == null);

        found = true;
    }

    try testing.expect(found);
}

fn runGeneratedLoop(source: []const u8, types: ?[]const u8, runner: []const u8) !void {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "gen.zig", .data = source });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "runner.zig", .data = runner });

    if (types) |abi| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "types.zig", .data = abi });
    }

    const path = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);

    defer testing.allocator.free(path);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const argv: []const []const u8 = if (types == null) &.{
        "zig", "test", "runner.zig",
    } else if (std.mem.indexOf(u8, source, "@import(\"zxc_standard\")") == null) &.{
        "zig", "test", "--dep", "zxc_abi", "-Mroot=runner.zig", "-Mzxc_abi=types.zig",
    } else blk: {
        const allocator = arena.allocator();
        const root = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, "../std/src", allocator);

        break :blk &.{
            "zig",
            "test",
            "--dep",
            "zxc_abi",
            "--dep",
            "zxc_standard",
            "-Mroot=runner.zig",
            "-Mzxc_abi=types.zig",
            "--dep",
            "zxc_abi",
            "--dep",
            "sha256_backend",
            "--dep",
            "bytes_backend",
            try std.fmt.allocPrint(allocator, "-Mzxc_standard={s}/root.zig", .{root}),
            try std.fmt.allocPrint(allocator, "-Msha256_backend={s}/crypto/sha256.zig", .{root}),
            try std.fmt.allocPrint(allocator, "-Mbytes_backend={s}/bytes/fast.zig", .{root}),
        };
    };

    const proc = try std.process.run(testing.allocator, testing.io, .{
        .cwd = .{ .path = path },
        .argv = argv,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer testing.allocator.free(proc.stdout);
    defer testing.allocator.free(proc.stderr);

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("{s}\n{s}\n{s}\n", .{ source, proc.stdout, proc.stderr });

        return error.ChildProcessFailed;
    }
}

test "compact Zig flattens loop state assignments while preserving update order" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, a: 0, b: 1 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            const sum = s.a + s.b
        \\
        \\            s.a = s.b
        \\            s.b = sum
        \\            s.i += 1
        \\        },
        \\        return: s => s.a
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, "while (") != null);
    try testing.expect(std.mem.indexOf(u8, body, "= block_") == null);
    try testing.expect(!hasAssignedLabel(body, "l"));
    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "successive Fibonacci pairs" {
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(std.testing.allocator, 0));
        \\    try std.testing.expectEqual(@as(u64, 55), try gen.executeIn(std.testing.allocator, 10));
        \\}
    );
}

test "compact Zig inlines a same-type temporary into the typed loop state initializer" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ remaining: in, total: 0 }, {
        \\        while: s => s.remaining.is_not_zero,
        \\        next: s => {
        \\            s.total += s.remaining
        \\            s.remaining -= 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);
    const state = try findLoopStateLine(body);
    var lines = std.mem.tokenizeScalar(u8, body[0..state], '\n');

    while (lines.next()) |line| {
        if (isTempValueConstLine(std.mem.trimStart(u8, line, " \t"))) {
            try testing.expect(std.mem.indexOf(u8, line, " = .{") == null);
        }
    }

    const declaration = std.mem.sliceTo(body[state..], '\n');

    try testing.expect(std.mem.indexOf(u8, declaration, ": ") != null);
    try expectDirectState(declaration);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "sum down from the initial state" {
        \\    try std.testing.expectEqual(@as(u64, 21), try gen.executeIn(std.testing.allocator, 6));
        \\}
    );
}

test "compact Zig omits discarded tuples of captures used by the loop" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const stride = in + 1
        \\    const bias = in + 2
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.total += s.i * stride + bias
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, "while (") != null);
    try testing.expect(std.mem.indexOf(u8, body, "_ = @as(") == null);
    try testing.expect(std.mem.indexOf(u8, body, "_ = .{") == null);

    const state = try findLoopStateLine(body);
    const declaration = std.mem.sliceTo(body[state..], '\n');

    try expectDirectState(declaration);
    try testing.expect(std.mem.indexOf(u8, declaration, " = .{") != null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "both captures contribute to the result" {
        \\    try std.testing.expectEqual(@as(u64, 27), try gen.executeIn(std.testing.allocator, 3));
        \\}
    );
}

test "compact Zig omits the synthetic capture tuple when a loop result feeds another expression" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const step = in + 2
        \\    const limit = in + 1
        \\
        \\    const out = loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < limit,
        \\        next: s => {
        \\            s.total += step
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\
        \\    return out + 1
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);
    const state = try findLoopStateLine(body);
    const declaration = std.mem.sliceTo(body[state..], '\n');

    try testing.expect(std.mem.indexOf(u8, body, "_ = @as(") == null);
    try testing.expect(std.mem.indexOf(u8, body, "_ = .{") == null);
    try expectDirectState(declaration);
    try testing.expect(std.mem.indexOf(u8, declaration, " = .{") != null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "use the total after the loop" {
        \\    try std.testing.expectEqual(@as(u64, 21), try gen.executeIn(std.testing.allocator, 3));
        \\}
    );
}

test "compact Zig keeps a required discard for a local unused by the loop" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const unused = in + 1
        \\    const factor = in + 2
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.total += factor
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "only the used capture contributes" {
        \\    try std.testing.expectEqual(@as(u64, 15), try gen.executeIn(std.testing.allocator, 3));
        \\}
    );
}

test "compact Zig rebuilds loop state with a direct borrow of the seed field" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export type Payload = { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const field: Payload = { a: in, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 }
        \\
        \\    return loop({ field, i: 0, total: 0 }, {
        \\        while: s => s.i < s.field.a,
        \\        next: s => {
        \\            s.total += s.field.h
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, "loop_seed_") != null or hasNumberedDecl(body, "const d"));
    try testing.expect(std.mem.indexOf(u8, body, "_ = &state_") == null);
    try testing.expect(!hasNumbered(body, "_ = &s", "."));
    try testing.expect(std.mem.indexOf(u8, body, ".field = block_") == null);
    try testing.expect(!hasNumberedLabel(body, ".field = l"));
    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "read the borrowed field across iterations" {
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(std.testing.allocator, 0));
        \\    try std.testing.expectEqual(@as(u64, 24), try gen.executeIn(std.testing.allocator, 3));
        \\}
    );
}

test "read-only bytes keep Slice without growth or memory helpers in the ABI" {
    const source =
        \\export type Input = u8[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.length
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "read.zx", .source = source }}, .{ .entry = "read.zx" });

    defer analysis.deinit();

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    try testing.expect(std.mem.indexOf(u8, bundle.types, "pub fn Slice(") != null);

    for ([_][]const u8{ "fn allocate(", "fn reserve(", "fn drop(", "fn copy(", "fn convert(", "pub const mem = struct" }) |helper| {
        try testing.expect(std.mem.indexOf(u8, bundle.types, helper) == null);
    }
}

fn expectNoRedundantAliases(types: []const u8) !void {
    var lines = std.mem.tokenizeScalar(u8, types, '\n');

    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "pub const val_") or std.mem.startsWith(u8, line, "pub const viw_")) {
            errdefer std.debug.print("unexpected ABI alias: {s}\n", .{line});

            try testing.expect(std.mem.indexOf(u8, line, " = typ_") == null);
        }
    }
}

fn expectAbiReuse(source: []const u8, prefix: []const u8) !void {
    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "record.zx", .source = source }}, .{ .entry = "record.zx" });

    defer analysis.deinit();

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    try testing.expect(std.mem.indexOf(u8, bundle.types, "pub const typ_") != null);
    try expectNoRedundantAliases(bundle.types);

    var declarations = std.mem.tokenizeScalar(u8, bundle.types, '\n');

    while (declarations.next()) |line| {
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        try testing.expect(std.mem.indexOf(u8, line, " = struct {") == null);
    }
}

test "pure value structs reuse the ABI type without a duplicate struct" {
    try expectAbiReuse(
        \\export type Input = { x: u64, y: u64 }
        \\
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\    return { x: in.y, y: in.x }
        \\}
    , "pub const val_");
}

test "views of slice-bearing structs reuse the ABI type" {
    try expectAbiReuse(
        \\export type Input = { items: u64[], count: u64 }
        \\
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\    return { items: in.items, count: in.items.length }
        \\}
    , "pub const viw_");
}

test "CZ-4: a single library entry keeps only the live record and reuses its list view" {
    const record =
        \\import helper from "./helper"
        \\
        \\export type Input = { items: u32[] }
        \\
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\    return { items: in.items }
        \\}
    ;
    const helper =
        \\export type Input = void
        \\
        \\export type Output = { payload: string[] }
        \\
        \\export default function (in: Input): Output {
        \\    return { payload: [] }
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{
        .{ .path = "record.zx", .source = record },
        .{ .path = "helper.zx", .source = helper },
    }, .{ .entry = "record.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("diagnostic ({s}): {s}\n", .{ @tagName(analysis.value.diagnostic.code), analysis.value.diagnostic.message });

        return error.TestUnexpectedResult;
    }

    var lib = try compiler.library.link(testing.allocator, &.{.{ .name = ".", .analysis = &analysis }});

    defer lib.deinit();

    var bundle = try compiler.zig.emitLibrary(testing.allocator, &lib);

    defer bundle.deinit();

    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, bundle.types, "pub const typ_"));
    try testing.expect(std.mem.indexOf(u8, bundle.types, "items:") != null);
    try testing.expect(std.mem.indexOf(u8, bundle.types, "[]const u32") != null);
    try testing.expect(std.mem.indexOf(u8, bundle.types, "payload:") == null);
    try testing.expect(std.mem.indexOf(u8, bundle.types, "pub const viw_") == null);
}

test "std:bytes without SIMD operations omits vector helpers from the ABI" {
    const source =
        \\import bytes from "std:bytes"
        \\
        \\export type Input = u8[]
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return bytes.readU32Le(in, 0)
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "equal.zx", .source = source }}, .{ .entry = "equal.zx" });

    defer analysis.deinit();

    var lib = try compiler.library.link(testing.allocator, &.{.{ .name = ".", .analysis = &analysis }});

    defer lib.deinit();

    var files = try compiler.zig.emitLibraryFilesCachedConcurrentWith(testing.allocator, testing.allocator, &lib, null, .{});

    defer files.deinit();

    try testing.expect(std.mem.indexOf(u8, files.types, "pub const vec = struct") == null);
}

test "an entry returning an allocated slice uses the shared Arena allocator" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return [in, in + 1]
        \\}
    );

    defer freeZig(&ast);

    try testing.expect(std.mem.indexOf(u8, ast.source, ".Arena.stdAllocator(arena)") != null);
    try testing.expect(std.mem.indexOf(u8, ast.source, "fn zxArenaAlloc(") == null);
}

test "pure loop state uses the ABI type directly without a public value alias" {
    const source =
        \\export type Input = { x: u64, y: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ x: in.x, y: in.y }, {
        \\        while: s => s.x.is_not_zero,
        \\        next: s => {
        \\            s.y += s.x
        \\            s.x -= 1
        \\        },
        \\        return: s => s.y
        \\    })
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "sum.zx", .source = source }}, .{ .entry = "sum.zx" });

    defer analysis.deinit();

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    const body = try executeInBody(bundle.entry.source);

    try testing.expect(std.mem.indexOf(u8, body, "zx_abi.typ_") != null);
    try testing.expect(std.mem.indexOf(u8, body, "zx_abi.val_") == null);
    try testing.expect(std.mem.indexOf(u8, body, "zx_abi.viw_") == null);
    try expectNoRedundantAliases(bundle.types);

    var ast = try compileZx(source);

    defer freeZig(&ast);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "accumulate a pure pair" {
        \\    const sum = try gen.executeIn(std.testing.allocator, .{ .x = 4, .y = 3 });
        \\
        \\    try std.testing.expectEqual(@as(u64, 13), sum);
        \\}
    );
}

test "a read-only entry forwards the standard allocator without an Arena wrapper" {
    const source =
        \\export type Input = u8[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.length
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "read.zx", .source = source }}, .{ .entry = "read.zx" });

    defer analysis.deinit();

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    try testing.expect(std.mem.indexOf(u8, bundle.types, "pub const Arena = struct") == null);

    var ast = try compileZx(source);

    defer freeZig(&ast);

    for ([_][]const u8{ bundle.entry.source, ast.source }) |entry| {
        try testing.expect(std.mem.indexOf(u8, entry, "zx_exec_arena") == null);
        try testing.expect(std.mem.indexOf(u8, entry, ".Arena.stdAllocator") == null);
        try testing.expect(std.mem.indexOf(u8, entry, "arena.allocator()") != null);
    }

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "read length through both entry points without allocating" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.failing_allocator);
        \\
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(u64, 4), try gen.execute(&arena, "read"));
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(std.testing.failing_allocator, ""));
        \\}
    );
}

test "compact operand names avoid parameters and preserve fields and readable output" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var bundle = functionBundle("doubleField", 1, 2);
    bundle.fields.name = &.{"o0"};
    bundle.fields.value = &.{1};
    bundle.fields.default_value = &.{null};
    bundle.fields.comptime_parameter = &.{false};
    bundle.fields.alignment = &.{0};
    const stmts = &bundle.statements;
    stmts.tags = &.{ .Constant, .Result };
    stmts.offsets = &.{ 0, 0 };
    stmts.constant_name = &.{"operand_1"};
    stmts.constant_synthetic = &.{4}; // constant_temp_operand
    stmts.constant_type_expr = &.{0};
    stmts.constant_value = &.{3};
    stmts.constant_exported = &.{false};
    stmts.result = &.{5};

    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Primitive, .Primitive, .Identifier, .Field, .Identifier, .Binary };
    exprs.offsets = &.{ 0, 1, 0, 0, 1, 0 };
    exprs.primitive = &.{ .U64, .Anytype };
    exprs.identifier = &.{ "o0", "operand_1" };
    exprs.field_target = &.{2};
    exprs.field_name = &.{"operand_1"};
    exprs.binary_operator = &.{.Add};
    exprs.binary_left = &.{4};
    exprs.binary_right = &.{4};

    const compact = (try extractWith(allocator, &bundle, true)).sources[0];
    const readable = (try extractWith(allocator, &bundle, false)).sources[0];

    for ([_]bool{ true, false }) |mode| {
        const span = try Bundle.render.renderPureSpansWith(allocator, testing.allocator, &bundle, mode);

        try testing.expectEqualStrings(if (mode) compact else readable, std.mem.trimEnd(u8, span, "\n"));
    }

    try testing.expectEqualStrings(compact, (try extract(allocator, &bundle)).sources[0]);
    try testing.expect(std.mem.indexOf(u8, compact, "const o1: u64 = o0.operand_1;") != null);
    try testing.expect(std.mem.indexOf(u8, compact, "return o1+o1;") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, compact, "operand_1"));
    try testing.expect(std.mem.indexOf(u8, compact, "\n    ") == null);
    try testing.expect(std.mem.indexOf(u8, readable, "\n    const operand_1: u64 = o0.operand_1;") != null);
    try testing.expect(std.mem.indexOf(u8, readable, "return operand_1 + operand_1;") != null);

    const user = try printBinding(allocator, "operand_1", 0, true);
    const value = try printBinding(allocator, "value_0", 0, true);

    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, user, "operand_1"));
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, value, "value_0"));
    try testing.expect(std.mem.indexOf(u8, value, "v0") == null);

    // Keep the typed binding live and count only its declaration and two reads.
    stmts.constant_synthetic = &.{1}; // constant_temp
    exprs.field_name = &.{"field"};

    const temp = (try extract(allocator, &bundle)).sources[0];

    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, temp, "operand_1"));

    stmts.constant_name = &.{"operand_1x"};
    exprs.identifier = &.{ "o0", "operand_1x" };

    const non_numeric = (try extract(allocator, &bundle)).sources[0];

    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, non_numeric, "operand_1x"));

    var ast = try compileZx(
        \\export type Input = { raw: u8[], trim: u64 }
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const o0 = in.trim
        \\
        \\    return in.raw[o0 + 1]
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, "operand_") == null);
    try testing.expect(std.mem.indexOf(u8, body, "const o1 =") != null or std.mem.indexOf(u8, body, "const o2 =") != null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "the checked subscript uses the same temporary for both reads" {
        \\    const alloc = std.testing.allocator;
        \\    const byte = try gen.executeIn(alloc, .{ .raw = "abc", .trim = 1 });
        \\
        \\    try std.testing.expectEqual(@as(u8, 'c'), byte);
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{ .raw = "abc", .trim = 2 }));
        \\}
    );
}

fn emitLoopModes(source: []const u8) ![2]compiler.zig.Bundle {
    const allocator = testing.allocator;
    var analysis = try compiler.project.analyze(allocator, &.{.{ .path = "sum.zx", .source = source }}, .{ .entry = "sum.zx" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        printZxDiagnostic(source, analysis.value.diagnostic);

        return error.TestUnexpectedCompileFailure;
    }

    const compact = try compiler.zig.emitBundleWith(allocator, analysis.value.ir, true);

    errdefer compact.deinit(allocator);

    const readable = try compiler.zig.emitBundleWith(allocator, analysis.value.ir, false);

    return .{ compact, readable };
}

test "compact vs readable emitBundleWith switches formatting, spacing, and short names with identical execution" {
    const source =
        \\export type Input = { x: u64, data: u8[] }
        \\
        \\export type Output = u64
        \\
        \\export type Payload = { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const stride = in.x + 1
        \\    const field: Payload = { a: stride, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 }
        \\
        \\    return stride + loop({ field, i: 0, total: 0 }, {
        \\        while: s => s.i < in.data.length,
        \\        next: s => {
        \\            s.total += s.field.a + s.field.h
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    const compact, const readable = try emitLoopModes(source);

    defer compact.deinit(testing.allocator);
    defer readable.deinit(testing.allocator);

    const tight = try executeInBody(compact.source);
    const spaced = try executeInBody(readable.source);

    errdefer std.debug.print("compact:\n{s}\nreadable:\n{s}\n", .{ tight, spaced });

    for ([_][]const u8{ "operand_", "value_", "state_", "block_", "loop_seed_", "\n    " }) |needle| {
        try testing.expect(std.mem.indexOf(u8, compact.source, needle) == null);
    }

    try testing.expect(hasNumberedDecl(tight, "var s"));
    try testing.expect(hasNumberedDecl(tight, "const d"));
    try testing.expect(hasNumberedDecl(tight, "const v"));
    try testing.expect(hasNumberedLabel(tight, "l"));
    try testing.expect(std.mem.indexOf(u8, tight, "s0.") != null);
    try testing.expect(std.mem.indexOf(u8, tight, "const d0:") != null);
    try testing.expect(std.mem.indexOf(u8, tight, "in.x+") != null);
    try testing.expect(std.mem.indexOf(u8, spaced, "\n    ") != null);
    try testing.expect(std.mem.indexOf(u8, spaced, " + ") != null);
    try testing.expect(hasNumberedDecl(spaced, "const value_"));
    try testing.expect(hasNumberedDecl(spaced, "var state_"));

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "same sum for empty and nonempty input" {
        \\    const alloc = std.testing.allocator;
        \\
        \\    try std.testing.expectEqual(@as(u64, 6), try gen.executeIn(alloc, .{ .x = 5, .data = "" }));
        \\    try std.testing.expectEqual(@as(u64, 47), try gen.executeIn(alloc, .{ .x = 2, .data = "abcd" }));
        \\}
    ;

    try runGeneratedLoop(compact.source, compact.types, runner);
    try runGeneratedLoop(readable.source, readable.types, runner);
}

test "compact Zig inlines view().len and collapses fromSlice(s, 0).view().len in loop bounds" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    // Exercise the exact chain even when lowering already uses a plain slice.
    var bundle = functionBundle("length", 2, 1);
    bundle.fields.name = &.{ "T", "data" };
    bundle.fields.value = &.{ 1, 1 };
    bundle.fields.default_value = &.{ null, null };
    bundle.fields.comptime_parameter = &.{ true, false };
    bundle.fields.alignment = &.{ 0, 0 };
    bundle.statements.tags = &.{.Result};
    bundle.statements.offsets = &.{0};
    bundle.statements.result = &.{9};
    const exprs = &bundle.expressions;

    exprs.tags = &.{ .Primitive, .Primitive, .Identifier, .Identifier, .Field, .Integer, .Call, .Field, .Call, .Field };
    exprs.offsets = &.{ 0, 1, 0, 1, 0, 0, 0, 1, 1, 2 };
    exprs.primitive = &.{ .U64, .Anytype };
    exprs.identifier = &.{ "T", "data" };
    exprs.field_target = &.{ 2, 6, 8 };
    exprs.field_name = &.{ "fromSlice", "view", "len" };
    exprs.integer = &.{0};
    exprs.call_callee = &.{ 4, 7 };
    exprs.call_arguments = &.{ &.{ 3, 5 }, &.{} };

    const alloc = arena.allocator();

    exprs.call_kind = &.{ 2, 1 }; // call_list_from_slice, call_list_view

    for ([_]bool{ true, false }) |compact| {
        const folded = (try extractWith(alloc, &bundle, compact)).sources[0];

        try testing.expect(std.mem.indexOf(u8, folded, "return data.len;") != null);
    }

    exprs.integer = &.{1};

    const retained = (try extract(alloc, &bundle)).sources[0];

    try testing.expect(std.mem.indexOf(u8, retained, ".fromSlice(") != null);
    try testing.expect(std.mem.indexOf(u8, retained, ".view().len") != null);

    exprs.integer = &.{0};
    exprs.call_kind = &.{ 0, 0 }; // call_regular

    for ([_]bool{ true, false }) |compact| {
        const regular = (try extractWith(alloc, &bundle, compact)).sources[0];

        try testing.expect(std.mem.indexOf(u8, regular, ".fromSlice(") != null);
        try testing.expect(std.mem.indexOf(u8, regular, ".view().len") != null);
    }

    var ast = try compileZx(
        \\export type Input = u8[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const data = in
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < data.length,
        \\        next: s => {
        \\            s.total += data[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);
    const start = std.mem.indexOf(u8, body, "while (") orelse return error.MissingLoop;
    const condition = std.mem.sliceTo(body[start..], '{');

    try testing.expect(std.mem.indexOf(u8, condition, ".len") != null);
    try testing.expect(std.mem.indexOf(u8, condition, ".fromSlice(") == null);

    try testing.expect(std.mem.indexOf(u8, body, ".fromSlice(") == null or
        std.mem.indexOf(u8, body, ".view().len") == null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "sum exactly the bytes in the slice" {
        \\    const alloc = std.testing.allocator;
        \\
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(alloc, ""));
        \\    try std.testing.expectEqual(@as(u64, 294), try gen.executeIn(alloc, "abc"));
        \\}
    );
}

fn parseLoopBounds(allocator: std.mem.Allocator, body: []const u8) !Ast {
    const code = try allocator.dupeSentinel(u8, body, 0);
    const ast = try Ast.parse(allocator, code, .{ .mode = .zig });

    try testing.expectEqual(@as(usize, 0), ast.errors.len);

    // Projected loops may test the bound on entry and again before the next iteration.
    var found = false;

    for (ast.nodes.items(.tag), ast.nodes.items(.data)) |tag, data| {
        if (tag != .less_than) continue;

        const left, const right = data.node_and_node;

        if (!std.mem.endsWith(u8, ast.getNodeSource(left), ".i")) continue;

        const bound = ast.getNodeSource(right);

        try testing.expect(std.mem.indexOf(u8, bound, ".view().len") != null or
            std.mem.indexOf(u8, bound, ".data.len") != null or
            std.mem.indexOf(u8, bound, ".data.*.len") != null);

        try testing.expect(std.mem.indexOf(u8, bound, ".fromSlice(") == null);

        found = true;
    }

    try testing.expect(found);

    return ast;
}

test "both Zig modes preserve user value_0 and simplify the same loop bounds" {
    const compact, const readable = try emitLoopModes(
        \\export type Input = { value_0: u64, data: u8[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const offset = in.value_0 + 1
        \\    const data = in.data
        \\
        \\    return offset + loop({ data, i: 0, total: 0 }, {
        \\        while: s => s.i < s.data.length,
        \\        next: s => {
        \\            s.total += offset + s.data[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer compact.deinit(testing.allocator);
    defer readable.deinit(testing.allocator);

    const tight = try executeInBody(compact.source);
    const spaced = try executeInBody(readable.source);

    errdefer std.debug.print("compact:\n{s}\nreadable:\n{s}\n", .{ tight, spaced });

    for ([_][]const u8{ tight, spaced }) |body| {
        try testing.expect(std.mem.indexOf(u8, body, "in.value_0") != null);
    }

    try testing.expect(std.mem.indexOf(u8, tight, "var s0:") != null);
    try testing.expect(std.mem.indexOf(u8, tight, "const v0:") != null);
    try testing.expect(std.mem.indexOf(u8, tight, "const d0:") != null);
    try testing.expect(hasNumberedDecl(spaced, "var state_"));
    try testing.expect(hasNumberedDecl(spaced, "const value_"));
    try testing.expect(hasNumberedDecl(spaced, "const loop_seed_"));

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const tight_ast = try parseLoopBounds(arena.allocator(), tight);
    const spaced_ast = try parseLoopBounds(arena.allocator(), spaced);

    try testing.expectEqualSlices(Ast.Node.Tag, tight_ast.nodes.items(.tag), spaced_ast.nodes.items(.tag));

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "add the offset once and once per byte" {
        \\    const alloc = std.testing.allocator;
        \\
        \\    try std.testing.expectEqual(@as(u64, 6), try gen.executeIn(alloc, .{ .value_0 = 5, .data = "" }));
        \\    try std.testing.expectEqual(@as(u64, 306), try gen.executeIn(alloc, .{ .value_0 = 2, .data = "abc" }));
        \\}
    ;

    try runGeneratedLoop(compact.source, compact.types, runner);
    try runGeneratedLoop(readable.source, readable.types, runner);
}

test "CZ-3: local concrete bindings omit redundant nominal ABI and constructor types while literals retain types" {
    const main_source =
        \\import describe from "./helper"
        \\
        \\export type Input = { items: u8[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const row = describe(in.items)
        \\    const empty: u8[] = []
        \\
        \\    return loop({ a: 0, b: 0, items: empty }, {
        \\        while: s => s.a < row.a,
        \\        next: s => {
        \\            s.items = s.items.push(row.items[s.a]).value
        \\            s.b += row.b
        \\            s.a += 1
        \\        },
        \\        return: s => s.b + s.items[1]
        \\    })
        \\}
    ;
    const helper_source =
        \\export type Input = u8[]
        \\
        \\export type Output = { a: u64, b: u64, items: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const total = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < in.length,
        \\        next: s => {
        \\            s.acc += in[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return { a: in.length, b: total, items: in }
        \\}
    ;
    const source =
        \\export type Input = { items: u8[] }
        \\
        \\export type Row = { a: u64, b: u64, items: u8[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const row = describe(in.items)
        \\    const empty: u8[] = []
        \\
        \\    return loop({ a: 0, b: 0, items: empty }, {
        \\        while: s => s.a < row.a,
        \\        next: s => {
        \\            s.items = s.items.push(row.items[s.a]).value
        \\            s.b += row.b
        \\            s.a += 1
        \\        },
        \\        return: s => s.b + s.items[1]
        \\    })
        \\}
        \\
        \\function describe(items: u8[]): Row {
        \\    const total = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < items.length,
        \\        next: s => {
        \\            s.acc += items[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return { a: items.length, b: total, items }
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{
        .{ .path = "main.zx", .source = main_source },
        .{ .path = "helper.zx", .source = helper_source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("diagnostic ({s}): {s}\n", .{ @tagName(analysis.value.diagnostic.code), analysis.value.diagnostic.message });

        return error.TestUnexpectedResult;
    }

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    const body = try executeInBody(bundle.entry.source);

    errdefer std.debug.print("generated entry:\n{s}\n", .{body});

    const state = std.mem.sliceTo(body[try findLoopStateLine(body)..], '\n');

    try testing.expect(hasNumbered(state, "var s", ": zx_abi."));
    try testing.expect(std.mem.indexOf(u8, state, " = .{") != null);

    var lines = std.mem.tokenizeScalar(u8, body, '\n');
    var found_call = false;

    while (lines.next()) |line| {
        const eq = std.mem.indexOf(u8, line, " = ") orelse continue;
        const lhs = line[0..eq];
        const rhs = line[eq + 3 ..];

        if (isNumberedDecl(line, "const v") and !std.mem.startsWith(u8, rhs, ".{")) {
            try testing.expect(!hasNumbered(lhs, "const v", ": zx_abi.typ_"));
            try testing.expect(!hasNumbered(lhs, "const v", ": zx_abi.val_"));

            if (std.mem.indexOf(u8, rhs, "try ") != null) {
                try testing.expect(hasNumbered(line, "const v", " = "));

                found_call = true;
            }
        }

        const colon = std.mem.indexOf(u8, lhs, ": ") orelse continue;
        const ty = lhs[colon + 2 ..];

        if (!std.mem.startsWith(u8, rhs, ty)) continue;
        try testing.expect(!std.mem.startsWith(u8, rhs[ty.len..], ".fromSlice("));
        try testing.expect(!std.mem.startsWith(u8, rhs[ty.len..], ".empty;"));
    }

    try testing.expect(found_call);

    try emitAndRun(source,
        \\test "the accumulated row uses the helper and copied bytes" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const result = try gen.execute(&arena, .{ .items = &.{ 2, 5, 9 } });
        \\    try testing.expectEqual(@as(u64, 53), result);
        \\}
    );
}

test "CZ-3: a single-use local inlines into arithmetic without losing its integer width" {
    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const low = in.trunc_u8
        \\
        \\    return low +% 1
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated entry:\n{s}\n", .{body});

    try testing.expect(!hasNumberedDecl(body, "const v"));
    try testing.expect(std.mem.indexOf(u8, body, "return @as(u8, @truncate(in))") != null);
    try testing.expect(std.mem.indexOf(u8, body, "+%") != null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "truncate before wrapping addition" {
        \\    try std.testing.expectEqual(@as(u8, 0), try gen.executeIn(std.testing.allocator, 511));
        \\    try std.testing.expectEqual(@as(u8, 2), try gen.executeIn(std.testing.allocator, 257));
        \\}
    );
}

test "CZ-3: loop body trampoline discard block flattens and executes" {
    var ast = try compileZx(@embedFile("fixtures/cz1/cz3_flatten_loop_discard.zx"));

    defer freeZig(&ast);

    const generated = try executeInBody(ast.source);

    errdefer std.debug.print("generated loop:\n{s}\n", .{generated});

    try testing.expect(std.mem.indexOf(u8, generated, "while (") != null);
    try testing.expect(std.mem.indexOf(u8, generated, "_ = l") == null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "count only ASCII bytes after the last non-ASCII byte" {
        \\    const alloc = std.testing.allocator;
        \\
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(alloc, ""));
        \\    try std.testing.expectEqual(@as(u64, 2), try gen.executeIn(alloc, "abc\x80\x7fz"));
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(alloc, "xy\xff"));
        \\}
    );
}

test "CZ-3: indexed assignment absorbs trivial temp alias" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    var bundle = functionBundle("store", 2, 2);

    bundle.fields.name = &.{ "s0", "v0" };
    bundle.fields.value = &.{ 1, 2 };
    bundle.fields.default_value = &.{ null, null };
    bundle.fields.comptime_parameter = &.{ false, false };
    bundle.fields.alignment = &.{ 0, 0 };
    const stmts = &bundle.statements;
    stmts.tags = &.{ .Constant, .Assignment };
    stmts.offsets = &.{ 0, 0 };
    stmts.constant_name = &.{"o0"};
    stmts.constant_synthetic = &.{4}; // constant_temp_operand
    stmts.constant_type_expr = &.{null};
    stmts.constant_value = &.{4};
    stmts.constant_exported = &.{false};
    stmts.assignment_target = &.{8};
    stmts.assignment_value = &.{5};

    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Primitive, .Primitive, .Primitive, .Identifier, .Identifier, .Identifier, .Field, .Integer, .Index };
    exprs.offsets = &.{ 0, 1, 2, 0, 1, 2, 0, 0, 0 };
    exprs.primitive = &.{ .Void, .Anytype, .U64 };
    exprs.identifier = &.{ "s0", "v0", "o0" };
    exprs.field_target = &.{3};
    exprs.field_name = &.{"ptr"};
    exprs.integer = &.{0};
    exprs.index_target = &.{6};
    exprs.index_index = &.{7};

    const generated = (try extract(arena.allocator(), &bundle)).sources[0];

    errdefer std.debug.print("generated assignment:\n{s}\n", .{generated});

    try testing.expect(std.mem.indexOf(u8, generated, "s0.ptr[0] = v0;") != null);
    try testing.expect(std.mem.indexOf(u8, generated, "const o0") == null);
}

test "CZ-3: !uses_allocator external wrapper folds native_result into return" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    var bundle = functionBundle("wrapper", 2, 3);
    bundle.fields.name = &.{ "allocator", "foo" };
    bundle.fields.value = &.{ 1, 1 };
    bundle.fields.default_value = &.{ null, null };
    bundle.fields.comptime_parameter = &.{ false, true };
    bundle.fields.alignment = &.{ 0, 0 };
    const stmts = &bundle.statements;
    stmts.tags = &.{ .Discard, .Constant, .Result };
    stmts.offsets = &.{ 0, 0, 0 };
    stmts.discard = &.{2};
    stmts.constant_name = &.{"native_result"};
    stmts.constant_synthetic = &.{2}; // constant_native_result
    stmts.constant_type_expr = &.{null};
    stmts.constant_value = &.{4};
    stmts.constant_exported = &.{false};
    stmts.result = &.{5};

    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Primitive, .Primitive, .Identifier, .Identifier, .Call, .Identifier };
    exprs.offsets = &.{ 0, 1, 0, 1, 0, 2 };
    exprs.primitive = &.{ .U64, .Anytype };
    exprs.identifier = &.{ "allocator", "foo", "native_result" };
    exprs.call_kind = &.{0};
    exprs.call_callee = &.{3};
    exprs.call_arguments = &.{&.{}};

    const generated = (try extract(arena.allocator(), &bundle)).sources[0];

    errdefer std.debug.print("generated wrapper:\n{s}\n", .{generated});

    try testing.expect(std.mem.indexOf(u8, generated, "_ = allocator;\nreturn foo();") != null);
    try testing.expect(std.mem.indexOf(u8, generated, "native_result") == null);
}

test "CZ-3: a single-use typed local feeds a loop field assignment directly" {
    var ast = try compileZx(@embedFile("fixtures/cz1/cz3_loop_field_assign.zx"));

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated entry:\n{s}\n", .{body});

    try testing.expect(std.mem.indexOf(u8, body, "s0.count = s0.count+1;") != null);
    try testing.expect(std.mem.indexOf(u8, body, "s0.count = v") == null);
    try testing.expect(std.mem.indexOf(u8, body, "s0.i = ") != null);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "the assigned field absorbs the incremented sum" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.execute(&arena, 0));
        \\    try std.testing.expectEqual(@as(u64, 14), try gen.execute(&arena, 4));
        \\}
    );
}

test "CZ-3: assignment can absorb typed arithmetic but must preserve a narrower truncate target" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    // Unlike ZX's explicit @as(u8, @truncate(...)), a bare @truncate needs the binding type.
    var bundle = functionBundle("update", 1, 4);

    bundle.fields.name = &.{"initial"};
    bundle.fields.value = &.{1};
    bundle.fields.default_value = &.{null};
    bundle.fields.comptime_parameter = &.{false};
    bundle.fields.alignment = &.{0};
    const stmts = &bundle.statements;
    stmts.tags = &.{ .Variable, .Constant, .Assignment, .Result };
    stmts.offsets = &.{ 0, 0, 0, 0 };
    stmts.variable_name = &.{"state"};
    stmts.variable_synthetic = &.{0};
    stmts.variable_type_expr = &.{null};
    stmts.variable_value = &.{3};
    stmts.variable_exported = &.{false};
    stmts.constant_name = &.{"v"};
    stmts.constant_synthetic = &.{1}; // constant_temp
    stmts.constant_type_expr = &.{0};
    stmts.constant_value = &.{7};
    stmts.constant_exported = &.{false};
    stmts.assignment_target = &.{5};
    stmts.assignment_value = &.{8};
    stmts.result = &.{5};

    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Primitive, .Primitive, .Primitive, .Identifier, .Identifier, .Field, .Integer, .Binary, .Identifier, .Builtin };
    exprs.offsets = &.{ 0, 1, 2, 0, 1, 0, 0, 0, 2, 0 };
    exprs.primitive = &.{ .U64, .Anytype, .U8 };
    exprs.identifier = &.{ "initial", "state", "v" };
    exprs.field_target = &.{4};
    exprs.field_name = &.{"i"};
    exprs.integer = &.{1};
    exprs.binary_operator = &.{.Add};
    exprs.binary_left = &.{5};
    exprs.binary_right = &.{6};
    exprs.builtin_name = &.{.Truncate};
    exprs.builtin_arguments = &.{&.{5}};

    const direct = (try extract(arena.allocator(), &bundle)).sources[0];

    try testing.expect(std.mem.indexOf(u8, direct, "state.i = state.i+1;") != null);
    try testing.expect(std.mem.indexOf(u8, direct, "const v") == null);

    stmts.constant_type_expr = &.{2};
    stmts.constant_value = &.{9};
    const narrowed = (try extract(arena.allocator(), &bundle)).sources[0];

    try testing.expect(std.mem.indexOf(u8, narrowed, "const v: u8 = @truncate(state.i);") != null);
    try testing.expect(std.mem.indexOf(u8, narrowed, "state.i = v;") != null);

    try runGeneratedLoop(narrowed, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "truncate to a byte before assigning to a wider field" {
        \\    const State = struct { i: u64 };
        \\    try std.testing.expectEqual(@as(u64, 1), gen.update(State{ .i = 257 }));
        \\}
    );
}

test "CZ-3: comparisons, logic, negation and boolean literals infer their binding types" {
    var ast = try compileZx(@embedFile("fixtures/cz1/cz3_bool_bindings.zx"));

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated entry:\n{s}\n", .{body});

    try testing.expect(std.mem.indexOf(u8, body, ": bool = ") == null);

    for ([_][]const u8{ " = in.x<in.y;", " = !in.flag;", " and ", " or ", " = true;", " = false;" }) |expr| {
        try testing.expect(std.mem.indexOf(u8, body, expr) != null);
    }

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "compare and negate independently" {
        \\    const alloc = std.testing.allocator;
        \\    const a = try gen.executeIn(alloc, .{ .x = 1, .y = 2, .flag = false });
        \\    const b = try gen.executeIn(alloc, .{ .x = 2, .y = 1, .flag = false });
        \\    const c = try gen.executeIn(alloc, .{ .x = 2, .y = 2, .flag = true });
        \\
        \\    try std.testing.expect(a.both and a.either and a.yes and !a.no);
        \\    try std.testing.expect(!b.both and b.either);
        \\    try std.testing.expect(!c.both and !c.either);
        \\}
    );
}

test "CZ-3: matching fromSlice and empty constructors need no outer cast" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    // Pin both casts in the printer input even when ZX lowers [] directly to a slice.
    var bundle = functionBundle("choose", 3, 1);
    bundle.fields.name = &.{ "T", "data", "keep" };
    bundle.fields.value = &.{ 1, 2, 3 };
    bundle.fields.default_value = &.{ null, null, null };
    bundle.fields.comptime_parameter = &.{ true, false, false };
    bundle.fields.alignment = &.{ 0, 0, 0 };
    bundle.statements.tags = &.{.Result};
    bundle.statements.offsets = &.{0};
    bundle.statements.result = &.{12};
    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Identifier, .Primitive, .Primitive, .Primitive, .Identifier, .Identifier, .Field, .Integer, .Call, .Field, .Builtin, .Builtin, .Conditional };
    exprs.offsets = &.{ 0, 0, 1, 2, 1, 2, 0, 0, 0, 1, 0, 1, 0 };
    exprs.identifier = &.{ "T", "data", "keep" };
    exprs.primitive = &.{ .Type, .Anytype, .Bool };
    exprs.field_target = &.{ 0, 0 };
    exprs.field_name = &.{ "fromSlice", "empty" };
    exprs.integer = &.{0};
    exprs.call_kind = &.{2}; // call_list_from_slice
    exprs.call_callee = &.{6};
    exprs.call_arguments = &.{&.{ 4, 7 }};
    exprs.builtin_name = &.{ .As, .As };
    exprs.builtin_arguments = &.{ &.{ 0, 8 }, &.{ 0, 9 } };
    exprs.conditional_condition = &.{5};
    exprs.conditional_yes = &.{10};
    exprs.conditional_no = &.{11};
    exprs.conditional_capture = &.{null};
    exprs.conditional_error_capture = &.{null};

    const generated = (try extract(arena.allocator(), &bundle)).sources[0];

    errdefer std.debug.print("generated constructors:\n{s}\n", .{generated});

    try testing.expect(std.mem.indexOf(u8, generated, "T.fromSlice(data, 0)") != null);
    try testing.expect(std.mem.indexOf(u8, generated, "T.empty") != null);
    try testing.expect(std.mem.indexOf(u8, generated, "@as(") == null);
    try runGeneratedLoop(generated, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const List = struct {
        \\    items: []const u8,
        \\    pub const empty: List = .{ .items = "" };
        \\
        \\    pub fn fromSlice(items: []const u8, _: usize) List {
        \\        return .{ .items = items };
        \\    }
        \\};
        \\
        \\test "both branches produce the requested type" {
        \\    try std.testing.expectEqualStrings("abc", gen.choose(List, "abc", true).items);
        \\    try std.testing.expectEqualStrings("", gen.choose(List, "abc", false).items);
        \\}
    );
}

test "CZ-4: empty State list emits default brace literal instead of fromSlice comptime empty slice" {
    var ast = try compileZx(@embedFile("fixtures/cz1/cz3_empty_state_list.zx"));

    defer freeZig(&ast);
    errdefer std.debug.print("generated list module:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, ".fromSlice(@as([]const u64, comptime &[_]u64{})") == null);

    var found_empty = false;

    for (1..ast.nodes.len) |i| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
        var fields: [2]Ast.Node.Index = undefined;

        if (ast.fullStructInit(&fields, node)) |init| {
            if (init.ast.fields.len != 0) continue;

            const literal = ast.getNodeSource(node);

            if (std.mem.eql(u8, literal, ".{ }") or std.mem.eql(u8, literal, ".{}") or std.mem.startsWith(u8, literal, "val_")) {
                found_empty = true;
            }

            continue;
        }

        var buffer: [1]Ast.Node.Index = undefined;
        const call = ast.fullCall(&buffer, node) orelse continue;
        const callee = ast.getNodeSource(call.ast.fn_expr);

        if (!std.mem.endsWith(u8, callee, ".fromSlice")) continue;

        const items = ast.getNodeSource(call.ast.params[0]);

        try testing.expect(std.mem.indexOf(u8, items, "{}") == null);
    }

    try testing.expect(found_empty);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "return an empty list or grow it from the first index" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqualSlices(u64, &.{}, try gen.execute(&arena, 0));
        \\    try std.testing.expectEqualSlices(u64, &.{ 0, 1, 2, 3 }, try gen.execute(&arena, 4));
        \\}
    );
}

test "CZ-3: a list selected from a borrowed slice or an empty literal grows without duplicate casts" {
    var ast = try compileZx(@embedFile("fixtures/cz1/cz3_list_select_push.zx"));

    defer freeZig(&ast);

    for (0..ast.nodes.len) |i| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
        var buffer: [2]Ast.Node.Index = undefined;
        const args = ast.builtinCallParams(&buffer, node) orelse continue;

        if (!std.mem.eql(u8, ast.tokenSlice(ast.nodeMainToken(node)), "@as")) continue;

        const ty = ast.getNodeSource(args[0]);
        const value = ast.getNodeSource(args[1]);

        if (!std.mem.startsWith(u8, value, ty)) continue;

        const member = value[ty.len..];

        try testing.expect(!std.mem.startsWith(u8, member, ".fromSlice("));
        try testing.expect(!std.mem.eql(u8, member, ".empty"));
    }

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "append to both selected lists" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const kept = try gen.execute(&arena, .{ .data = "abc", .keep = true });
        \\    const fresh = try gen.execute(&arena, .{ .data = "abc", .keep = false });
        \\
        \\    try std.testing.expectEqualStrings("abc!", kept);
        \\    try std.testing.expectEqualStrings("!", fresh);
        \\}
    );
}

test "CZ-3: field-chain .view() bindings inline and literal @intCast index simplifies to ptr[N]" {
    const source =
        \\export type Input = { nums: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.nums[0] + in.nums[1]
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated entry:\n{s}\n", .{body});

    for ([_][]const u8{ ".ptr[0]", ".ptr[1]", ".len" }) |pattern| {
        try testing.expect(std.mem.indexOf(u8, body, pattern) != null);
    }

    try testing.expect(std.mem.indexOf(u8, body, ".view()") == null);
    try testing.expect(std.mem.indexOf(u8, body, "@intCast(@as(") == null);

    try emitAndRun(source,
        \\test "sum the first two elements and check the second bound" {
        \\    const sum = try gen.executeIn(testing.allocator, .{ .nums = &.{ 3, 7, 11 } });
        \\    try testing.expectEqual(@as(u64, 10), sum);
        \\    try testing.expectError(error.IndexOutOfBounds, gen.executeIn(testing.allocator, .{ .nums = &.{3} }));
        \\}
    );
}

test "CZ-3: compact Zig reads list length and elements directly and inlines literal casts" {
    var ast = try compileZx(
        \\export type Input = { items: u32[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < in.items.length,
        \\        next: s => {
        \\            s.total += in.items[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(std.mem.indexOf(u8, body, ".len") != null);
    try testing.expect(std.mem.indexOf(u8, body, ".ptr[") != null);
    try testing.expect(std.mem.indexOf(u8, body, ".view().len") == null);
    try testing.expect(std.mem.indexOf(u8, body, ".view().ptr[") == null);

    for (0..ast.nodes.len) |i| {
        const decl = ast.fullVarDecl(@fromBackingInt(@intCast(i))) orelse continue;
        const name = ast.tokenSlice(decl.ast.mut_token + 1);
        const tail = numberedTail(name, "v") orelse continue;

        if (tail.len != 0 or ast.tokenTag(decl.ast.mut_token) != .keyword_const) continue;

        const init = decl.ast.init_node.unwrap() orelse continue;
        var buffer: [2]Ast.Node.Index = undefined;
        const args = ast.builtinCallParams(&buffer, init) orelse continue;

        if (std.mem.eql(u8, ast.tokenSlice(ast.nodeMainToken(init)), "@as")) {
            try testing.expect(ast.nodeTag(args[1]) != .number_literal);
        }
    }
}

test "CZ-3: compact Zig skips unchanged loop fields but retains genuine updates" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var bundle = functionBundle("updateField", 1, 6);
    bundle.fields.name = &.{"init"};
    bundle.fields.value = &.{1};
    bundle.fields.default_value = &.{null};
    bundle.fields.comptime_parameter = &.{false};
    bundle.fields.alignment = &.{0};
    const stmts = &bundle.statements;
    stmts.tags = &.{ .Variable, .Constant, .Constant, .Assignment, .Assignment, .Result };
    stmts.offsets = &.{ 0, 0, 1, 0, 1, 0 };
    stmts.variable_name = &.{"s"};
    stmts.variable_synthetic = &.{0};
    stmts.variable_type_expr = &.{null};
    stmts.variable_value = &.{2};
    stmts.variable_exported = &.{false};
    stmts.constant_name = &.{ "copy", "next" };
    stmts.constant_synthetic = &.{ 0, 0 };
    stmts.constant_type_expr = &.{ null, null };
    stmts.constant_value = &.{ 4, 7 };
    stmts.constant_exported = &.{ false, false };
    stmts.assignment_target = &.{ 4, 9 };
    stmts.assignment_value = &.{ 5, 8 };
    stmts.result = &.{3};

    const exprs = &bundle.expressions;
    exprs.tags = &.{ .Primitive, .Primitive, .Identifier, .Identifier, .Field, .Identifier, .Integer, .Binary, .Identifier, .Field };
    exprs.offsets = &.{ 0, 1, 0, 1, 0, 2, 0, 0, 3, 1 };
    exprs.primitive = &.{ .U64, .Anytype };
    exprs.identifier = &.{ "init", "s", "copy", "next" };
    exprs.field_target = &.{ 3, 3 };
    exprs.field_name = &.{ "field", "total" };
    exprs.integer = &.{1};
    exprs.binary_operator = &.{.Add};
    exprs.binary_left = &.{5};
    exprs.binary_right = &.{6};

    const generated = (try extract(allocator, &bundle)).sources[0];

    try testing.expect(std.mem.indexOf(u8, generated, "s.field =") == null);
    try testing.expect(std.mem.indexOf(u8, generated, "s.total = next;") != null);

    var ast = try compileZx(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ field: in, i: 0, total: 0 }, {
        \\        while: s => s.i < s.field,
        \\        next: s => {
        \\            s.total += s.field
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    var ast_updates: usize = 0;

    for (ast.nodes.items(.tag), ast.nodes.items(.data)) |tag, data| {
        if (tag != .assign) continue;

        const target = ast.getNodeSource(data.node_and_node[0]);

        try testing.expect(!hasNumbered(target, "s", ".field"));
        if (hasNumbered(target, "s", ".total") or hasNumbered(target, "s", "")) ast_updates += 1;
    }

    try testing.expect(ast_updates >= 1);

    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "each iteration adds the unchanged field" {
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(std.testing.allocator, 0));
        \\    try std.testing.expectEqual(@as(u64, 16), try gen.executeIn(std.testing.allocator, 4));
        \\}
    );
}

test "compact Zig shortens synthetic loop variables and block labels while updating a slice" {
    const compact, const readable = try emitLoopModes(
        \\export type Input = { data: u8[], prefix: u8[] }
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const first = in.data[0]
        \\    const second = in.data[1]
        \\    const window: FixedArray<u8, 2> = [first, second]
        \\
        \\    return loop({ data: in.data, out: in.prefix, window, i: 2 }, {
        \\        while: s => s.i < s.data.length,
        \\        next: s => {
        \\            const slot = s.i % 2
        \\
        \\            s.out = s.out.push(s.window[slot]).value
        \\            s.window[slot] = s.data[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
    );

    defer compact.deinit(testing.allocator);
    defer readable.deinit(testing.allocator);

    const tight = try executeInBody(compact.source);
    const spaced = try executeInBody(readable.source);

    errdefer std.debug.print("compact:\n{s}\nreadable:\n{s}\n", .{ tight, spaced });

    for ([_][]const u8{ "state_", "loop_seed_", "operand_", "block_" }) |prefix| {
        try testing.expect(std.mem.indexOf(u8, tight, prefix) == null);
    }

    try testing.expect(hasNumberedDecl(tight, "var s"));
    try testing.expect(hasNumberedDecl(tight, "var o"));
    try testing.expect(hasNumberedDecl(tight, "const d"));
    try testing.expect(hasNumberedDecl(tight, "const k"));
    try testing.expect(hasNumberedLabel(tight, "l"));
    try testing.expect(hasNumberedDecl(spaced, "var state_"));
    try testing.expect(hasNumberedDecl(spaced, "var operand_"));
    try testing.expect(hasNumberedDecl(spaced, "const loop_seed_"));
    try testing.expect(hasNumberedDecl(spaced, "const loop_fields_"));
    try testing.expect(hasNumberedLabel(spaced, "block_"));

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "append all but the last two bytes to the prefix" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\
        \\    defer arena.deinit();
        \\
        \\    const alloc = arena.allocator();
        \\
        \\    try std.testing.expectEqualStrings("x", try gen.executeIn(alloc, .{ .data = "ab", .prefix = "x" }));
        \\    try std.testing.expectEqualStrings("xabcd", try gen.executeIn(alloc, .{ .data = "abcdef", .prefix = "x" }));
        \\}
    ;

    try runGeneratedLoop(compact.source, compact.types, runner);
    try runGeneratedLoop(readable.source, readable.types, runner);
}

test "short names avoid collisions with user locals and Zig primitive types" {
    var ast = try compileZx(
        \\export type Input = { x: u64, data: u8[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const v0 = in.x + 1
        \\    const s0 = v0 + 1
        \\    const o0 = s0 + 1
        \\    const d0 = o0 + 1
        \\    const k0 = d0 + 1
        \\    const l0 = k0 + 1
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < s0,
        \\        next: s => {
        \\            s.total += v0 + s0 + in.data[o0] + d0 + k0 + l0
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    try testing.expect(hasNumberedDecl(body, "var s"));
    try testing.expect(hasNumberedDecl(body, "const v"));
    try runGeneratedLoop(ast.source, null,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "locals survive renaming and indexing" {
        \\    const alloc = std.testing.allocator;
        \\
        \\    try std.testing.expectEqual(@as(u64, 138), try gen.executeIn(alloc, .{ .x = 0, .data = "012345" }));
        \\    try std.testing.expectEqual(@as(u64, 225), try gen.executeIn(alloc, .{ .x = 1, .data = "012345" }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{ .x = 1, .data = "0123" }));
        \\}
    );
}

fn emitZxBundle(source: []const u8) !compiler.zig.Bundle {
    const allocator = testing.allocator;
    var analysis = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        printZxDiagnostic(source, analysis.value.diagnostic);

        return error.TestUnexpectedCompileFailure;
    }

    return compiler.zig.emitBundle(allocator, analysis.value.ir);
}

fn emitAndRun(source: []const u8, comptime runner: []const u8) !void {
    const bundle = try emitZxBundle(source);

    defer bundle.deinit(testing.allocator);

    try expectNoRedundantAliases(bundle.types);

    const imports =
        \\const std = @import("std");
        \\const testing = std.testing;
        \\const gen = @import("gen.zig");
        \\const abi = @import("zxc_abi");
        \\const zx = abi.zx;
        \\
        \\
    ;

    try runGeneratedLoop(bundle.source, bundle.types, imports ++ runner);
}

test "CZ-4: owned loop-carried list updates emit drop without duplicate/mem while aliased snapshots preserve duplicate" {
    const init =
        \\export type Item = { nums: u64[] }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const ring0: Item[] = Array.withCapacity(8)
        \\
        \\    const ring = loop({ i: 0, ring: ring0 }, {
        \\        while: s => s.i < 8,
        \\        next: s => {
        \\            s.ring = s.ring.appendAssumeCapacity(item(s.i))
        \\            s.i += 1
        \\        },
        \\        return: s => s.ring
        \\    })
        \\
        \\    return loop({ i: 0, acc: 0, ring }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            const idx = s.i % 8
        \\
    ;
    const owned =
        \\
        \\            s.acc += s.ring[idx].nums[0]
        \\            s.ring[idx] = item(s.i + 8)
        \\
    ;
    const aliased =
        \\            const snap = s.ring
        \\
        \\            s.ring[idx] = item(s.i + 8)
        \\            s.acc += snap[idx].nums[0]
        \\
    ;
    const finish =
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc * 100 + s.ring[0].nums[0]
        \\    })
        \\}
        \\
        \\function item(n: u64): Item {
        \\    const nums: u64[] = Array.withCapacity(1)
        \\
        \\    return { nums: nums.appendAssumeCapacity(n) }
        \\}
    ;

    for ([_]bool{ false, true }) |snapshot| {
        const source: []const u8 = if (snapshot) init ++ aliased ++ finish else init ++ owned ++ finish;
        var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx" });

        defer analysis.deinit();

        if (analysis.value == .diagnostic) {
            std.debug.print("diagnostic ({s}): {s}\n", .{ @tagName(analysis.value.diagnostic.code), analysis.value.diagnostic.message });

            return error.TestUnexpectedResult;
        }

        var lib = try compiler.library.link(testing.allocator, &.{.{ .name = ".", .analysis = &analysis }});

        defer lib.deinit();

        var bundle = try compiler.zig.emitLibrary(testing.allocator, &lib);

        defer bundle.deinit();

        for ([_][]const u8{ "fn duplicate(", "fn reserveExclusive(" }) |helper| {
            try testing.expectEqual(snapshot, std.mem.indexOf(u8, bundle.types, helper) != null);
        }

        if (!snapshot) {
            try testing.expect(std.mem.indexOf(u8, bundle.types, "pub fn drop(") != null);

            for ([_][]const u8{ "fn allocate(", "pub const mem", "pub fn convert(" }) |helper| {
                try testing.expect(std.mem.indexOf(u8, bundle.types, helper) == null);
            }
        }

        try emitAndRun(source,
            \\test "nine replacements read old values zero through eight and leave sixteen in slot zero" {
            \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
            \\    defer arena.deinit();
            \\
            \\    try testing.expectEqual(@as(u64, 3616), try gen.execute(&arena, 9));
            \\}
        );
    }
}

test "CZ-4: replacing preallocated records keeps drop without growth or unused vector operations" {
    try emitAndRun(
        \\import encoding from "std:encoding"
        \\
        \\export type Slot = { nums: u64[], label: string }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: Slot[] = Array.withCapacity(2)
        \\    const ring = empty.appendAssumeCapacity(slot(0)).appendAssumeCapacity(slot(1))
        \\
        \\    return loop({ ring, i: 0 }, {
        \\        while: s => s.i < s.ring.length,
        \\        next: s => {
        \\            s.ring[s.i] = slot(in + s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => s.ring[0].nums[0] * 1000 + s.ring[1].label.bytes[0]
        \\    })
        \\}
        \\
        \\function slot(n: u64): Slot {
        \\    const nums: u64[] = Array.withCapacity(1)
        \\    const bytes: u8[] = Array.withCapacity(1)
        \\    const label = try! encoding.decodeUtf8(bytes.appendAssumeCapacity((97 + n).trunc_u8))
        \\
        \\    return { nums: nums.appendAssumeCapacity(n), label }
        \\}
    ,
        \\test "replace both slots and read the new number and label" {
        \\    try testing.expect(@hasDecl(zx, "drop"));
        \\    inline for (.{ "mem", "reserveExclusive", "renew", "allocate", "pushExclusive" }) |name| {
        \\        try testing.expect(!@hasDecl(zx, name));
        \\    }
        \\
        \\    if (comptime @hasDecl(zx, "vec")) {
        \\        inline for (.{ "unary", "eql", "get" }) |name| {
        \\            try testing.expect(!@hasDecl(zx.vec, name));
        \\        }
        \\    }
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(u64, 7105), try gen.execute(&arena, 7));
        \\}
    );
}

test "CZ-3 & CZ-4: concrete Vec binding omits annotation and prunes dead native Vec structs" {
    const bundle = try emitZxBundle(@embedFile("fixtures/cz1/cz3_vec_binding_elide.zx"));

    defer bundle.deinit(testing.allocator);

    const body = try executeInBody(bundle.source);

    errdefer std.debug.print("generated SIMD entry:\n{s}\n", .{body});

    var lines = std.mem.tokenizeScalar(u8, body, '\n');

    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, ".vec.splat(") == null) continue;
        try testing.expect(std.mem.indexOf(u8, line, "const ") != null);
        try testing.expect(std.mem.indexOf(u8, line, ": zx_abi.zx.Vec(") == null);
        try testing.expect(std.mem.indexOf(u8, line, ": zx.Vec(") == null);

        break;
    } else return error.MissingVectorBinding;

    try testing.expect(std.mem.indexOf(u8, bundle.types, "movemask16") != null);

    for ([_][]const u8{ "Vec16x3", "Vec8x3", "Vec16x4", "Vec24" }) |name| {
        try testing.expect(std.mem.indexOf(u8, bundle.types, name) == null);
    }

    try runGeneratedLoop(bundle.source, bundle.types,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "each lane contributes its high bit to the mask" {
        \\    const alloc = std.testing.allocator;
        \\
        \\    try std.testing.expectEqual(@as(u16, 0), try gen.executeIn(alloc, 0x7f));
        \\    try std.testing.expectEqual(@as(u16, 0xffff), try gen.executeIn(alloc, 0x80));
        \\}
    );
}

test "CZ-4: vector selection emits only the operations used by the entry" {
    try emitAndRun(
        \\export type Input = Vec<u8, 4>
        \\
        \\export type Output = Vec<u8, 4>
        \\
        \\export default function (in: Input): Output {
        \\    const delta: Vec<u8, 4> = Vec.splat(3)
        \\
        \\    return in.gt(delta).select(in + delta, delta)
        \\}
    ,
        \\test "select the sum only above the threshold" {
        \\    inline for (.{ "splat", "binary", "compare", "select" }) |name| {
        \\        try testing.expect(@hasDecl(zx.vec, name));
        \\    }
        \\    inline for (.{ "load16", "reduce", "get" }) |name| {
        \\        try testing.expect(!@hasDecl(zx.vec, name));
        \\    }
        \\
        \\    const out: [4]u8 = try gen.executeIn(testing.allocator, .{ 2, 4, 3, 7 });
        \\
        \\    try testing.expectEqualSlices(u8, &.{ 3, 7, 3, 10 }, &out);
        \\}
    );
}

test "CZ-4: borrowed replacement needs duplicate while push needs reserve and byte copying" {
    try emitAndRun(
        \\export type Input = { items: u64[], index: u64, value: u64 }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.items.with(in.index, in.value)
        \\}
    ,
        \\test "replacement leaves the borrowed slice intact" {
        \\    try testing.expect(@hasDecl(zx, "duplicate"));
        \\    try testing.expect(!@hasDecl(zx, "mem"));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const original = [_]u64{ 3, 5, 7 };
        \\    const out = try gen.execute(&arena, .{ .items = &original, .index = 1, .value = 11 });
        \\
        \\    try testing.expectEqualSlices(u64, &.{ 3, 11, 7 }, out);
        \\    try testing.expectEqualSlices(u64, &.{ 3, 5, 7 }, &original);
        \\}
    );

    try emitAndRun(@embedFile("fixtures/cz1/dx60_u8_push_simd.zx"),
        \\test "push preserves the prefix when growing" {
        \\    try testing.expect(@hasDecl(zx, "reserveExclusive"));
        \\    try testing.expect(@hasDecl(zx.mem, "copy"));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqualStrings("abc!", try gen.execute(&arena, "abc"));
        \\}
    );
}

test "CZ-4: native SIMD signatures include the called table lookup without its siblings" {
    try emitAndRun(
        \\import simd from "std:simd"
        \\
        \\export type Input = Vec<u8, 16>
        \\
        \\export type Output = Vec<u8, 16>
        \\
        \\export default function (in: Input): Output {
        \\    const table: Vec<u8, 16> = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
        \\
        \\    return simd.tableLookup16(table, in)
        \\}
    ,
        \\test "shuffle the table and zero out-of-range lanes" {
        \\    const simd = abi.native.@"std:simd";
        \\
        \\    try testing.expect(@hasDecl(simd, "tableLookup16"));
        \\    inline for (.{ "tableLookup16Or", "tableLookup64", "pairAdd16", "loadVec16", "movemask16" }) |name| {
        \\        try testing.expect(!@hasDecl(simd, name));
        \\    }
        \\
        \\    const out: [16]u8 = try gen.executeIn(testing.allocator, .{ 15, 0, 16, 255, 7, 3, 2, 1, 4, 5, 6, 8, 9, 10, 11, 12 });
        \\
        \\    try testing.expectEqualSlices(u8, &.{ 16, 1, 0, 0, 8, 4, 3, 2, 5, 6, 7, 9, 10, 11, 12, 13 }, &out);
        \\}
    );
}

test "DX-53: constant tables, nested sequences and multiple spreads preserve values and order" {
    var source: std.Io.Writer.Allocating = .init(testing.allocator);

    defer source.deinit();

    try source.writer.writeAll("export const table: u32[] = [0");
    for (1..1024) |i| try source.writer.print(", {d}", .{i * 3});

    try source.writer.writeAll(
        \\]
        \\
        \\export type Input = u64
        \\
        \\export type Output = { value: u32, count: u64, extra: u64, field: u64, kept: u64, order: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const rows: u64[][] = [[1, 2], [3, 4]]
        \\    const base = { nested: { field: 9, kept: 7 }, count: table.length }
        \\    const item = { value: table[in] }
        \\    const merged = { ...base, ...item, extra: 1, nested.field: 2 }
        \\    const order = rows[0][0] * 1000 + rows[0][1] * 100 + rows[1][0] * 10 + rows[1][1]
        \\
        \\    return {
        \\        value: merged.value,
        \\        count: merged.count,
        \\        extra: merged.extra,
        \\        field: merged.nested.field,
        \\        kept: merged.nested.kept,
        \\        order
        \\    }
        \\}
    );

    try emitAndRun(source.written(),
        \\test "both spreads and the nested override survive every lookup" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    for (0..1024) |i| {
        \\        const out = try gen.execute(&arena, i);
        \\
        \\        try testing.expectEqual(@as(u32, @intCast(i * 3)), out.value);
        \\        try testing.expectEqual(@as(u64, 1024), out.count);
        \\        try testing.expectEqual(@as(u64, 1), out.extra);
        \\        try testing.expectEqual(@as(u64, 2), out.field);
        \\        try testing.expectEqual(@as(u64, 7), out.kept);
        \\        try testing.expectEqual(@as(u64, 1234), out.order);
        \\    }
        \\}
    );
}

test "DX-59: inline struct list elements containing nested lists keep view ABI consistent without viw_" {
    const source = @embedFile("fixtures/cz1/dx59_nested_list_view.zx");
    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx" });

    defer analysis.deinit();

    try testing.expect(analysis.value == .ir);

    const bundle = try compiler.zig.emitBundle(testing.allocator, analysis.value.ir);

    defer bundle.deinit(testing.allocator);

    try testing.expect(std.mem.indexOf(u8, bundle.types, "viw_") == null);
    try emitAndRun(source,
        \\test "the updated row retains its nested slice and the helper reads the original row" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const nums: []const u64 = &.{ 10, 20 };
        \\    const input: gen.Input = .{
        \\        .items = &.{.{ .nums = nums, .tag = 3 }},
        \\        .count = 5,
        \\    };
        \\    const out = try gen.execute(&arena, input);
        \\
        \\    try testing.expectEqual(@as(usize, 1), out.items.len);
        \\    try testing.expectEqualSlices(u64, nums, out.items[0].nums);
        \\    try testing.expectEqual(@as(u64, 4), out.items[0].tag);
        \\    try testing.expectEqual(@as(u64, 18), out.count);
        \\
        \\    const via_state = try gen.executeValue(arena.allocator(), input);
        \\    try testing.expectEqual(@as(usize, 1), via_state.items.len);
        \\    try testing.expectEqualSlices(u64, nums, via_state.items[0].nums);
        \\    try testing.expectEqual(@as(u64, 4), via_state.items[0].tag);
        \\    try testing.expectEqual(@as(u64, 18), via_state.count);
        \\}
    );
}

test "DX-59: push growth omits copyBytesFixed, non-byte appendSlice omits copyBytes, and byte concat retains copyBytesFixed" {
    const integers = @embedFile("fixtures/cz1/dx60_u64_push_no_simd.zx");
    var ast = try compileZx(integers);

    defer freeZig(&ast);

    try testing.expect(std.mem.indexOf(u8, ast.source, "use_simd") == null);

    try emitAndRun(integers,
        \\test "integer growth preserves the prefix without byte copy helpers" {
        \\    try testing.expect(@hasDecl(zx, "reserveExclusive"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytes"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytesLarge"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytesFixed"));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.execute(&arena, .{ .items = &.{ 3, 5, 7 }, .x = 11 });
        \\
        \\    try testing.expectEqualSlices(u64, &.{ 3, 5, 7, 11 }, out);
        \\}
    );

    try emitAndRun(@embedFile("fixtures/cz1/dx60_u8_push_simd.zx"),
        \\test "byte growth copies a variable-length prefix" {
        \\    try testing.expect(@hasDecl(zx.mem, "copy"));
        \\    try testing.expect(@hasDecl(zx.mem, "copyBytes"));
        \\    try testing.expect(@hasDecl(zx.mem, "copyBytesLarge"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytesFixed"));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqualStrings("abc!", try gen.execute(&arena, "abc"));
        \\}
    );

    try emitAndRun(
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(4)
        \\
        \\    return buf.appendSliceAssumeCapacity(in)
        \\}
    ,
        \\test "appending integers uses only generic copy" {
        \\    try testing.expect(@hasDecl(zx.mem, "copy"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytes"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytesFixed"));
        \\    try testing.expect(!@hasDecl(zx.mem, "copyBytesLarge"));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqualSlices(u64, &.{ 3, 5, 7 }, try gen.execute(&arena, &.{ 3, 5, 7 }));
        \\}
    );

    try emitAndRun(
        \\export type Input = u8[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.concat("!").value
        \\}
    ,
        \\test "byte concatenation copies a fixed-length suffix" {
        \\    try testing.expect(@hasDecl(zx.mem, "copyBytesFixed"));
        \\    try testing.expect(@hasDecl(zx.mem, "copyBytes"));
        \\    try testing.expect(@hasDecl(zx.mem, "copyBytesLarge"));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqualStrings("hi!", try gen.execute(&arena, "hi"));
        \\}
    );
}

fn expectDirectLoopCaptures(code: []const u8) !usize {
    errdefer std.debug.print("generated loops:\n{s}\n", .{code});

    for ([_][]const u8{ "while (l", "while (block_", "_ = l", "_ = block_" }) |prefix| {
        try testing.expect(!hasNumberedLabel(code, prefix));
    }

    try testing.expect(std.mem.indexOf(u8, code, "_ = .{") == null);
    try testing.expect(std.mem.indexOf(u8, code, "_ = @as(") == null);

    return std.mem.count(u8, code, "while (");
}

test "CZ-3: loop capturing in eliminates capture tuples and multi-level discard blocks while preserving mut" {
    const source = @embedFile("fixtures/cz1/cz3_loop_capture_in.zx");
    var analysis = try compiler.project.analyze(testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        printZxDiagnostic(source, analysis.value.diagnostic);

        return error.TestUnexpectedCompileFailure;
    }

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    var loops = try expectDirectLoopCaptures(bundle.entry.source);

    for (bundle.modules) |module| {
        if (std.mem.indexOf(u8, module.source, "while (") == null) continue;

        loops += try expectDirectLoopCaptures(module.source);
    }

    try testing.expect(loops >= 3);

    try emitAndRun(source,
        \\test "the mutable accumulator receives the byte sum before adding the weights" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(u64, 0), try gen.execute(&arena, 0));
        \\    try testing.expectEqual(@as(u64, 5 + 10 + 38), try gen.execute(&arena, 2));
        \\    try testing.expectEqual(@as(u64, 35 + 28 + 209), try gen.execute(&arena, 5));
        \\}
    );
}

test "CZ-3: post-loop state snapshot aliases directly without copying while preserving pre-mutation snapshots" {
    const source = @embedFile("fixtures/cz1/cz3_post_loop_state_copy.zx");
    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated loop:\n{s}\n", .{body});

    const state = try findLoopStateLine(body);
    const loop_start = std.mem.indexOfPos(u8, body, state, "while (") orelse return error.MissingLoop;
    var lines = std.mem.tokenizeScalar(u8, body[loop_start..], '\n');

    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "const ")) {
            try testing.expect(!hasNumbered(line, " = s", ";"));
        }
    }

    try emitAndRun(source,
        \\test "both exit branches read the final state and each increment uses the old accumulator" {
        \\    const alloc = testing.allocator;
        \\    const empty = try gen.executeIn(alloc, 0);
        \\    const odd = try gen.executeIn(alloc, 3);
        \\    const even = try gen.executeIn(alloc, 4);
        \\
        \\    try testing.expectEqual(@as(u64, 0), empty.tail_sum);
        \\    try testing.expectEqual(@as(u64, 0), empty.snap_diff);
        \\    try testing.expectEqual(@as(u64, 15), odd.tail_sum);
        \\    try testing.expectEqual(@as(u64, 6), odd.snap_diff);
        \\    try testing.expectEqual(@as(u64, 22), even.tail_sum);
        \\    try testing.expectEqual(@as(u64, 10), even.snap_diff);
        \\}
    );
}

test "SIMD vector, pair and five-field record helpers emit inline functions" {
    const bundle = try emitZxBundle(@embedFile("fixtures/cz1/simd_leaf.zx"));

    defer bundle.deinit(testing.allocator);
    errdefer std.debug.print("generated SIMD helpers:\n{s}\n", .{bundle.source});

    var helpers: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, bundle.source, '\n');

    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "fn function_") == null) continue;
        try testing.expect(hasNumbered(line, "inline fn function_", ""));

        helpers += 1;
    }

    try testing.expect(helpers >= 4);
}

test "copy, reserved and filled arrays, and calls to allocating scalar helpers prevent forced inlining" {
    const bundle = try emitZxBundle(@embedFile("fixtures/cz1/allocating_scalar_helpers.zx"));

    defer bundle.deinit(testing.allocator);
    errdefer std.debug.print("generated scalar helpers:\n{s}\n", .{bundle.source});

    try testing.expect(std.mem.count(u8, bundle.source, "fn function_") >= 4);
    try testing.expect(!hasNumbered(bundle.source, "inline fn function_", ""));
}

test "loops and allocations keep helpers out of forced inlining" {
    const cases = [_]struct { source: []const u8, allocates: bool }{
        .{ .source = @embedFile("fixtures/cz1/loop_leaf.zx"), .allocates = false },
        .{ .source = @embedFile("fixtures/cz1/allocating_leaf.zx"), .allocates = true },
    };

    for (cases) |case| {
        const bundle = try emitZxBundle(case.source);

        defer bundle.deinit(testing.allocator);
        errdefer std.debug.print("generated helper:\n{s}\n", .{bundle.source});

        try testing.expect(hasNumbered(bundle.source, "fn function_", ""));
        try testing.expect(!hasNumbered(bundle.source, "inline fn function_", ""));

        const entry = try executeInBody(bundle.source);

        try testing.expectEqual(case.allocates, std.mem.indexOf(u8, entry, "zx_iteration_arena") != null);
    }
}

test "a callee that catches decodeHex errors still uses the caller's iteration arena" {
    const source = @embedFile("fixtures/cz1/capture_hex.zx");
    const bundle = try emitZxBundle(source);

    defer bundle.deinit(testing.allocator);

    const entry = try executeInBody(bundle.source);

    errdefer std.debug.print("generated caller:\n{s}\n", .{entry});

    try testing.expect(std.mem.indexOf(u8, entry, "zx_iteration_arena") != null);
    try testing.expect(std.mem.indexOf(u8, entry, ".rewindRetainingCapacity()") != null);

    try testing.expect(hasNumbered(entry, "function_", "(zx_iteration_allocator,") or
        hasNumbered(entry, "function_", "_value(zx_iteration_allocator,"));

    try emitAndRun(source,
        \\test "valid and invalid hex share scratch space without leaking" {
        \\    const input = [_][]const u8{ "010203", "zz", "f", "ff", "", "abcd" };
        \\    const total = try gen.executeIn(testing.allocator, &input);
        \\
        \\    try testing.expectEqual(@as(u64, 6), total);
        \\}
    );
}

test "std:integer.parseDecimalU64 accepts only one to twenty digits within u64 without allocation" {
    try emitAndRun(@embedFile("fixtures/cz1/decimal_u64.zx"),
        \\test "short inputs, full words, tails and overflow" {
        \\    const valid = [_]struct { []const u8, u64 }{
        \\        .{ "0", 0 },
        \\        .{ "007", 7 },
        \\        .{ "1234567", 1234567 },
        \\        .{ "12345678", 12345678 },
        \\        .{ "123456789", 123456789 },
        \\        .{ "123456789012345", 123456789012345 },
        \\        .{ "1234567890123456", 1234567890123456 },
        \\        .{ "12345678901234567", 12345678901234567 },
        \\        .{ "9999999999999999999", 9999999999999999999 },
        \\        .{ "00000000000000000007", 7 },
        \\        .{ "18446744073709551615", std.math.maxInt(u64) },
        \\    };
        \\
        \\    for (valid) |case| {
        \\        const parsed = try gen.executeIn(testing.failing_allocator, case[0]);
        \\
        \\        try testing.expectEqual(@as(?u64, case[1]), parsed);
        \\    }
        \\
        \\    const invalid = [_][]const u8{
        \\        "", "+1", "-0", "1_2", " 5", "9 ", "1\x002", "1234567:", "\xff2345678",
        \\        "12345678/1234567", "1234567890123456x", "0000000000000000000a",
        \\        "18446744073709551616", "18446744073709551620", "99999999999999999999",
        \\        "000000000000000000000",
        \\    };
        \\
        \\    for (invalid) |text| {
        \\        try testing.expect((try gen.executeIn(testing.failing_allocator, text)) == null);
        \\    }
        \\}
    );
}

fn findHelperContaining(source: []const u8, needle: []const u8) ![]const u8 {
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, source, pos, "fn function_")) |fn_pos| {
        pos = fn_pos + "fn function_".len;
        const inline_kw = "inline ";

        const has_inline = fn_pos >= inline_kw.len and
            std.mem.eql(u8, source[fn_pos - inline_kw.len .. fn_pos], inline_kw);

        const start = if (has_inline) fn_pos - inline_kw.len else fn_pos;

        if (start > 0 and source[start - 1] != '\n') continue;

        const next_priv = std.mem.indexOfPos(u8, source, pos, "\nfn ") orelse source.len;
        const next_inl = std.mem.indexOfPos(u8, source, pos, "\ninline fn ") orelse source.len;
        const next_pub = std.mem.indexOfPos(u8, source, pos, "\npub fn ") orelse source.len;
        const next_pub_inl = std.mem.indexOfPos(u8, source, pos, "\npub inline fn ") orelse source.len;
        const end = @min(@min(next_priv, next_inl), @min(next_pub, next_pub_inl));

        if (std.mem.indexOf(u8, source[start..end], needle) != null) {
            return source[start..end];
        }
    }

    return error.MissingHelperFunction;
}

test "KIT-6D: cow_prelude hoists reserveExclusive before loop and matches shared vs exclusive slices" {
    const source =
        \\export type Input = { xs: u32[], n: u64 }
        \\
        \\export type Output = { shared: u64, exclusive: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const shared_buf = in.xs.slice(0, in.xs.length)
        \\    const excl_buf = copy(in.xs)
        \\
        \\    fillSquares(mut shared_buf, in.n)
        \\    fillSquares(mut excl_buf, in.n)
        \\
        \\    return { shared: sumU32(shared_buf), exclusive: sumU32(excl_buf) }
        \\}
        \\
        \\function fillSquares(mut buf: u32[], n: u64): void {
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < n && s.i < buf.length,
        \\        next: s => {
        \\            const v = s.i.trunc_u32
        \\
        \\            buf[s.i] = v * v
        \\            s.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\function sumU32(xs: u32[]): u64 {
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < xs.length,
        \\        next: s => {
        \\            const val: u64 = xs[s.i]
        \\
        \\            s.total += val
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const helper = findHelperContaining(ast.source, "reserveExclusive") catch |err| {
        std.debug.print("generated Zig:\n{s}\n", .{ast.source});

        return err;
    };

    errdefer std.debug.print("generated fillSquares:\n{s}\n", .{helper});

    const reserve_pos = std.mem.indexOf(u8, helper, "reserveExclusive") orelse return error.MissingReserve;
    const loop_pos = std.mem.indexOf(u8, helper, "while (") orelse return error.MissingLoop;

    try testing.expect(std.mem.indexOf(u8, helper, "@branchHint(.cold)") != null);

    try testing.expect(std.mem.indexOf(u8, helper, "cap==0") != null or
        std.mem.indexOf(u8, helper, "cap == 0") != null);

    try testing.expect(reserve_pos < loop_pos);
    try testing.expect(std.mem.indexOf(u8, helper[loop_pos..], "reserveExclusive") == null);
    try emitAndRun(source,
        \\test "shared (cap == 0) and exclusive (cap > 0) slices produce identical sums without mutating input" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const input_xs = [_]u32{ 10, 20, 30, 40, 50 };
        \\    const full = try gen.executeIn(arena.allocator(), .{ .xs = &input_xs, .n = 5 });
        \\
        \\    try testing.expectEqual(@as(u64, 30), full.shared);
        \\    try testing.expectEqual(@as(u64, 30), full.exclusive);
        \\    try testing.expectEqualSlices(u32, &.{ 10, 20, 30, 40, 50 }, &input_xs);
        \\
        \\    const partial = try gen.executeIn(arena.allocator(), .{ .xs = &input_xs, .n = 3 });
        \\
        \\    try testing.expectEqual(@as(u64, 95), partial.shared);
        \\    try testing.expectEqual(@as(u64, 95), partial.exclusive);
        \\    try testing.expectEqualSlices(u32, &.{ 10, 20, 30, 40, 50 }, &input_xs);
        \\
        \\    const empty = try gen.executeIn(arena.allocator(), .{ .xs = &.{}, .n = 0 });
        \\
        \\    try testing.expectEqual(@as(u64, 0), empty.shared);
        \\    try testing.expectEqual(@as(u64, 0), empty.exclusive);
        \\}
    );
}

test "KIT-6D: stack_arrays promotes non-loop fixed Array.filled used in concat" {
    const source =
        \\export type Input = u32[]
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    const out = copy(in)
        \\
        \\    appendPad(mut out)
        \\
        \\    return out
        \\}
        \\
        \\function appendPad(mut dst: u32[]): void {
        \\    const pad: u32[] = Array.filled(32, 7)
        \\
        \\    dst = dst.concat(pad).value
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, "[32]u32 = undefined;") != null);
    try emitAndRun(source,
        \\test "concatenated padding matches expected elements" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const empty = try gen.executeIn(arena.allocator(), &.{});
        \\
        \\    try testing.expectEqual(@as(usize, 32), empty.len);
        \\
        \\    for (empty) |elem| {
        \\        try testing.expectEqual(@as(u32, 7), elem);
        \\    }
        \\
        \\    const prefix = [_]u32{ 1, 2, 3 };
        \\    const out = try gen.executeIn(arena.allocator(), &prefix);
        \\
        \\    try testing.expectEqual(@as(usize, 35), out.len);
        \\    try testing.expectEqualSlices(u32, &prefix, out[0..3]);
        \\
        \\    for (out[3..]) |elem| {
        \\        try testing.expectEqual(@as(u32, 7), elem);
        \\    }
        \\}
    );
}

test "KIT-6D: stack_arrays promotes loop-carried Array.withCapacity(8) with appendAssumeCapacity and read-only mut callee" {
    const source =
        \\export type SumState = { total: u64 }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const limit = in < 8 ? in : 8
        \\    const acc0: u32[] = Array.withCapacity(8)
        \\
        \\    const acc = loop({ i: 0, acc: acc0 }, {
        \\        while: s => s.i < limit,
        \\        next: s => {
        \\            s.acc = s.acc.appendAssumeCapacity((s.i + 1).trunc_u32)
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    const out: SumState = { total: 0 }
        \\
        \\    addSum(mut out, acc)
        \\
        \\    return out.total
        \\}
        \\
        \\function addSum(mut out: SumState, xs: u32[]): void {
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < xs.length,
        \\        next: s => {
        \\            const val: u64 = xs[s.i]
        \\
        \\            out.total += val
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, "[8]u32 = undefined;") != null);

    try emitAndRun(source,
        \\test "loop-carried stack array passes read-only to mut callee with zero heap allocation" {
        \\    try testing.expectEqual(@as(u64, 0), try gen.executeIn(testing.failing_allocator, 0));
        \\    try testing.expectEqual(@as(u64, 15), try gen.executeIn(testing.failing_allocator, 5));
        \\    try testing.expectEqual(@as(u64, 36), try gen.executeIn(testing.failing_allocator, 8));
        \\    try testing.expectEqual(@as(u64, 36), try gen.executeIn(testing.failing_allocator, 12));
        \\}
    );
}

test "KIT-6D: stack_arrays promotes dynamic Array.filled with <= 128 fast path and heap fallback" {
    const source =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u32[] = Array.filled(in.n * 3, 0)
        \\
        \\    const filled = loop({ i: 0, buf }, {
        \\        while: s => s.i < s.buf.length,
        \\        next: s => {
        \\            s.buf[s.i] = (s.i + 1).trunc_u32
        \\            s.i += 1
        \\        },
        \\        return: s => s.buf
        \\    })
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < filled.length,
        \\        next: s => {
        \\            const val: u64 = filled[s.i]
        \\
        \\            s.total += val
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, "[128]u32 = undefined;") != null);

    try testing.expect(std.mem.indexOf(u8, ast.source, "<=128") != null or
        std.mem.indexOf(u8, ast.source, "<= 128") != null);

    try emitAndRun(source,
        \\test "dynamic Array.filled uses stack fast path up to 128 elements and falls back to heap" {
        \\    try testing.expectEqual(@as(u64, 0), try gen.executeIn(testing.failing_allocator, .{ .n = 0 }));
        \\    try testing.expectEqual(@as(u64, 465), try gen.executeIn(testing.failing_allocator, .{ .n = 10 }));
        \\    try testing.expectEqual(@as(u64, 8001), try gen.executeIn(testing.failing_allocator, .{ .n = 42 }));
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(u64, 8385), try gen.executeIn(arena.allocator(), .{ .n = 43 }));
        \\    try testing.expectEqual(@as(u64, 16290), try gen.executeIn(arena.allocator(), .{ .n = 60 }));
        \\}
    );
}

test "KIT-6D: stack_arrays skips escaping, mut-field stored, and growing arrays" {
    const cases = [_][]const u8{
        \\export type Input = void
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    return Array.filled(8, 1)
        \\}
        ,
        \\export type Holder = { buf: u32[] }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const st: Holder = { buf: [] }
        \\    const head: u64 = setBuf(mut st)
        \\
        \\    return st.buf.length + head + in
        \\}
        \\
        \\function setBuf(mut st: Holder): u32 {
        \\    st.buf = Array.filled(8, 1)
        \\
        \\    return st.buf[0]
        \\}
        ,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init: u32[] = Array.withCapacity(8)
        \\
        \\    const grown = loop({ i: 0, a: init }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.a = s.a.push(s.i.trunc_u32).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.a
        \\    })
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < grown.length,
        \\        next: s => {
        \\            const val: u64 = grown[s.i]
        \\
        \\            s.total += val
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
        ,
    };

    for (cases) |source| {
        var ast = try compileZx(source);

        defer freeZig(&ast);
        errdefer std.debug.print("unexpected stack array buffer in:\n{s}\n", .{ast.source});

        try testing.expect(std.mem.indexOf(u8, ast.source, "u32 = undefined;") == null);
        try testing.expect(std.mem.indexOf(u8, ast.source, "zx_arr_buf_") == null);
    }
}

test "KIT-6E: stack_arrays promotes arrays passed through non-growing mut return helper" {
    const source =
        \\export type State = { level: u32, total: u64 }
        \\
        \\export type Input = { new_lvl: u32 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const st: State = { level: 2, total: 0 }
        \\    const update0: u32[] = Array.filled(16, 0)
        \\
        \\    const update = loop({ i: 0, update: update0 }, {
        \\        while: s => s.i < 16,
        \\        next: s => {
        \\            s.update[s.i] = (s.i + 1).trunc_u32
        \\            s.i += 1
        \\        },
        \\        return: s => s.update
        \\    })
        \\
        \\    const old_lvl = st.level
        \\
        \\    const raised = raiseLevels(mut st, {
        \\        old_lvl,
        \\        new_lvl: in.new_lvl,
        \\        update
        \\    })
        \\
        \\    applyUpdate(mut st, raised.update)
        \\
        \\    return st.total
        \\}
        \\
        \\function raiseLevels(
        \\    mut st: State,
        \\    args: {
        \\        old_lvl: u32,
        \\        new_lvl: u32,
        \\        update: u32[]
        \\    }
        \\): { update: u32[] } {
        \\    return loop({ i: args.old_lvl, update: args.update }, {
        \\        while: s => s.i < args.new_lvl,
        \\        next: s => {
        \\            const i_wide: u64 = s.i
        \\
        \\            s.update[s.i] = 99
        \\            st.total += i_wide
        \\            s.i += 1
        \\        },
        \\        return: s => ({ update: s.update })
        \\    })
        \\}
        \\
        \\function applyUpdate(mut st: State, xs: u32[]): void {
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < xs.length,
        \\        next: s => {
        \\            const val: u64 = xs[s.i]
        \\
        \\            st.total += val
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, "[16]u32 = undefined;") != null);

    try emitAndRun(source,
        \\test "pass-through mut return helper keeps stack array with zero heap allocation" {
        \\    try testing.expectEqual(@as(u64, 136), try gen.executeIn(testing.failing_allocator, .{ .new_lvl = 2 }));
        \\    try testing.expectEqual(@as(u64, 430), try gen.executeIn(testing.failing_allocator, .{ .new_lvl = 5 }));
        \\}
    );
}

test "KIT-6E: loop bounds hoist lifts offset IndexOutOfBounds checks before pure counted loop" {
    const source =
        \\export type Input = { a: f64[], b: f64[], a_off: u64, b_off: u64, dims: u64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ d: 0, acc: 0.0 }, {
        \\        while: s => s.d < in.dims,
        \\        next: s => {
        \\            const diff = in.a[in.a_off + s.d] - in.b[in.b_off + s.d]
        \\
        \\            s.acc += diff * diff
        \\            s.d += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated executeIn:\n{s}\n", .{body});

    const loop_pos = std.mem.indexOf(u8, body, "while (") orelse return error.MissingLoop;
    const oob_pos = std.mem.indexOf(u8, body, "return error.IndexOutOfBounds") orelse return error.MissingHoistedBoundsCheck;

    try testing.expect(oob_pos < loop_pos);
    try testing.expect(std.mem.indexOf(u8, body[loop_pos..], "IndexOutOfBounds") == null);
    try emitAndRun(source,
        \\test "hoisted offset loop checks handle in-bounds, empty, out-of-bounds, and overflow" {
        \\    const a = [_]f64{ 0, 1, 2, 3, 4, 5 };
        \\    const b = [_]f64{ 10, 1, 3, 5, 7 };
        \\
        \\    try testing.expectEqual(@as(f64, 6.0), try gen.executeIn(testing.failing_allocator, .{
        \\        .a = &a,
        \\        .b = &b,
        \\        .a_off = 2,
        \\        .b_off = 1,
        \\        .dims = 4,
        \\    }));
        \\    try testing.expectEqual(@as(f64, 0.0), try gen.executeIn(testing.failing_allocator, .{
        \\        .a = &a,
        \\        .b = &b,
        \\        .a_off = 999,
        \\        .b_off = 999,
        \\        .dims = 0,
        \\    }));
        \\    try testing.expectError(error.IndexOutOfBounds, gen.executeIn(testing.failing_allocator, .{
        \\        .a = &a,
        \\        .b = &b,
        \\        .a_off = 3,
        \\        .b_off = 1,
        \\        .dims = 4,
        \\    }));
        \\    try testing.expectError(error.IndexOutOfBounds, gen.executeIn(testing.failing_allocator, .{
        \\        .a = &a,
        \\        .b = &b,
        \\        .a_off = std.math.maxInt(u64) - 1,
        \\        .b_off = 0,
        \\        .dims = 4,
        \\    }));
        \\}
    );
}

test "KIT-6E: loop bounds hoist deduplicates read+write checks on mut slice loop" {
    const source =
        \\export type Input = { c: f64[], b: f64[], row_off: u64, b_off: u64, cols: u64, k: f64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    const out = copy(in.c)
        \\
        \\    axpy(mut out, {
        \\        b: in.b,
        \\        row_off: in.row_off,
        \\        b_off: in.b_off,
        \\        cols: in.cols,
        \\        k: in.k
        \\    })
        \\
        \\    return loop({ i: 0, total: 0.0 }, {
        \\        while: s => s.i < out.length,
        \\        next: s => {
        \\            s.total += out[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
        \\
        \\function axpy(
        \\    mut c: f64[],
        \\    spec: {
        \\        b: f64[],
        \\        row_off: u64,
        \\        b_off: u64,
        \\        cols: u64,
        \\        k: f64
        \\    }
        \\): void {
        \\    loop({ j: 0 }, {
        \\        while: s => s.j < spec.cols,
        \\        next: s => {
        \\            c[spec.row_off + s.j] = c[spec.row_off + s.j] + spec.k * spec.b[spec.b_off + s.j]
        \\            s.j += 1
        \\        }
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const helper = findHelperContaining(ast.source, "while (") catch |err| {
        std.debug.print("generated Zig:\n{s}\n", .{ast.source});

        return err;
    };

    errdefer std.debug.print("generated axpy:\n{s}\n", .{helper});

    const loop_pos = std.mem.indexOf(u8, helper, "while (") orelse return error.MissingLoop;
    const oob_pos = std.mem.indexOf(u8, helper, "return error.IndexOutOfBounds") orelse return error.MissingHoistedBoundsCheck;

    try testing.expect(oob_pos < loop_pos);
    try testing.expect(std.mem.indexOf(u8, helper[loop_pos..], "IndexOutOfBounds") == null);
    try emitAndRun(source,
        \\test "hoisted mut slice axpy loop computes updated sum and enforces bounds" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const c = [_]f64{ 1.0, 2.0, 3.0, 4.0, 5.0 };
        \\    const b = [_]f64{ 10.0, 20.0, 30.0, 40.0 };
        \\
        \\    try testing.expectEqual(@as(f64, 60.0), try gen.executeIn(arena.allocator(), .{
        \\        .c = &c,
        \\        .b = &b,
        \\        .row_off = 1,
        \\        .b_off = 1,
        \\        .cols = 3,
        \\        .k = 0.5,
        \\    }));
        \\    try testing.expectEqualSlices(f64, &.{ 1.0, 2.0, 3.0, 4.0, 5.0 }, &c);
        \\    try testing.expectEqual(@as(f64, 15.0), try gen.executeIn(arena.allocator(), .{
        \\        .c = &c,
        \\        .b = &b,
        \\        .row_off = 999,
        \\        .b_off = 999,
        \\        .cols = 0,
        \\        .k = 2.0,
        \\    }));
        \\    try testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{
        \\        .c = &c,
        \\        .b = &b,
        \\        .row_off = 3,
        \\        .b_off = 0,
        \\        .cols = 3,
        \\        .k = 1.0,
        \\    }));
        \\    try testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{
        \\        .c = &c,
        \\        .b = &b,
        \\        .row_off = 0,
        \\        .b_off = 2,
        \\        .cols = 3,
        \\        .k = 1.0,
        \\    }));
        \\}
    );
}

test "KIT-6E: loop bounds hoist does not hoist early-exit or conditional-branch accesses" {
    const source =
        \\export type Input = { xs: u64[], off: u64, limit: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, stop: false, acc: 0 }, {
        \\        while: s => s.i < in.limit && !s.stop,
        \\        next: s => {
        \\            const v = in.xs[in.off + s.i]
        \\
        \\            s.acc += v
        \\
        \\            if (s.i == 1) {
        \\                s.stop = true
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated executeIn:\n{s}\n", .{body});

    const loop_pos = std.mem.indexOf(u8, body, "while (") orelse return error.MissingLoop;

    try testing.expect(std.mem.indexOf(u8, body[0..loop_pos], "return error.IndexOutOfBounds") == null);

    try emitAndRun(source,
        \\test "early-exit loop does not trigger out-of-bounds before stopping" {
        \\    const xs = [_]u64{ 10, 20, 30 };
        \\
        \\    try testing.expectEqual(@as(u64, 30), try gen.executeIn(testing.failing_allocator, .{
        \\        .xs = &xs,
        \\        .off = 0,
        \\        .limit = 100,
        \\    }));
        \\}
    );
}

test "KIT-6F: 3-bit aggregate buffer taint enables iteration scratch arena for pure borrowed-string struct sort query loop" {
    const source =
        \\export type Input = { words: string[], freqs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export type Hit = { word: string, freq: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ q: 0, acc: 0 }, {
        \\        while: s => s.q < 50,
        \\        next: s => {
        \\            const hits = queryTop(in, s.q)
        \\
        \\            if (hits.is_not_empty) {
        \\                s.acc += hits[0].freq + hits[0].word.length
        \\            }
        \\
        \\            s.q += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function queryTop(idx: Input, seed: u64): Hit[] {
        \\    const empty_hits: Hit[] = []
        \\
        \\    return loop({ i: 0, hits: empty_hits }, {
        \\        while: s => s.i < idx.words.length,
        \\        next: s => {
        \\            const w = idx.words[s.i]
        \\            const f = idx.freqs[s.i] + ((seed + s.i) % 3)
        \\
        \\            s.hits = s.hits.push({ word: w, freq: f }).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.hits.sort((a, b) => match {
        \\            a.freq > b.freq => -1,
        \\            a.freq < b.freq => 1,
        \\            _ => 0
        \\        }).value
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated executeIn:\n{s}\n", .{body});

    try testing.expect(std.mem.indexOf(u8, body, "zx_iteration_arena") != null);
    try testing.expect(std.mem.indexOf(u8, body, "rewindRetainingCapacity") != null);
    try emitAndRun(source,
        \\test "pure borrowed-string struct sort query loop uses iteration scratch arena" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const words = [_][]const u8{ "a", "beta", "cc" };
        \\    const freqs = [_]u64{ 10, 20, 15 };
        \\
        \\    try testing.expectEqual(@as(u64, 1251), try gen.execute(&arena, .{
        \\        .words = &words,
        \\        .freqs = &freqs,
        \\    }));
        \\}
    );
}

test "KIT-6F: root zx.Arena frees outgrown large slice blocks without hoarding power-of-two large_cache rungs" {
    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_empty: u64[] = []
        \\
        \\    return loop({ i: 0, xs: init_empty }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.xs = s.xs.push(s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs.length
        \\    })
        \\}
    ;

    try emitAndRun(source,
        \\const Tracker = struct {
        \\    child: std.mem.Allocator,
        \\    current_bytes: usize = 0,
        \\    peak_bytes: usize = 0,
        \\
        \\    fn allocator(self: *Tracker) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &vtable };
        \\    }
        \\
        \\    fn recordResize(self: *Tracker, old_len: usize, new_len: usize) void {
        \\        if (new_len >= old_len) {
        \\            self.current_bytes += new_len - old_len;
        \\            if (self.current_bytes > self.peak_bytes) {
        \\                self.peak_bytes = self.current_bytes;
        \\            }
        \\        } else {
        \\            self.current_bytes -= old_len - new_len;
        \\        }
        \\    }
        \\
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *Tracker = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.current_bytes += len;
        \\        if (self.current_bytes > self.peak_bytes) {
        \\            self.peak_bytes = self.current_bytes;
        \\        }
        \\        return ptr;
        \\    }
        \\
        \\    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *Tracker = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;
        \\        self.recordResize(memory.len, new_len);
        \\        return true;
        \\    }
        \\
        \\    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *Tracker = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        \\        self.recordResize(memory.len, new_len);
        \\        return ptr;
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *Tracker = @ptrCast(@alignCast(ctx));
        \\        self.child.rawFree(memory, alignment, ret_addr);
        \\        self.current_bytes -= memory.len;
        \\    }
        \\
        \\    const vtable: std.mem.Allocator.VTable = .{
        \\        .alloc = alloc,
        \\        .resize = resize,
        \\        .remap = remap,
        \\        .free = free,
        \\    };
        \\};
        \\
        \\test "root zx.Arena evicts smaller cached rungs and fits 64B header inside power-of-two slabs" {
        \\    var tracker = Tracker{ .child = testing.allocator };
        \\    {
        \\        var arena = std.heap.ArenaAllocator.init(tracker.allocator());
        \\        defer arena.deinit();
        \\
        \\        const len1 = try gen.execute(&arena, 130_000);
        \\        try testing.expectEqual(@as(u64, 130_000), len1);
        \\        try testing.expect(tracker.peak_bytes < 2_000_000);
        \\    }
        \\    try testing.expectEqual(@as(usize, 0), tracker.current_bytes);
        \\
        \\    tracker.peak_bytes = 0;
        \\    {
        \\        var arena = std.heap.ArenaAllocator.init(tracker.allocator());
        \\        defer arena.deinit();
        \\
        \\        const len2 = try gen.execute(&arena, 140_000);
        \\        try testing.expectEqual(@as(u64, 140_000), len2);
        \\        try testing.expect(tracker.peak_bytes < 3_500_000);
        \\    }
        \\    try testing.expectEqual(@as(usize, 0), tracker.current_bytes);
        \\}
    );
}

test "KIT-6G: element-only mut parameters emit zx_mut_val_ and cloneChunk hoists COW guards across safe mut callees" {
    const source =
        \\export type Pool = { values: u64[], extra: u64[] }
        \\
        \\export type Input = { src: u64, dst: u64, external?: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_vals: u64[] = Array.filled(32, 0)
        \\
        \\    const seeded = loop({ i: 0, vals: init_vals }, {
        \\        while: s => s.i < 32,
        \\        next: s => {
        \\            s.vals[s.i] = s.i + 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.vals
        \\    })
        \\
        \\    scaleInto(mut seeded, 2)
        \\
        \\    const init_extra: u64[] = []
        \\    const vals0: u64[] = in.external.is_not_null ? in.external : seeded
        \\    const pool0: Pool = { values: vals0, extra: init_extra }
        \\
        \\    mut pool = pool0
        \\
        \\    cloneChunk(mut pool, in.src, in.dst)
        \\
        \\    return pool.values[in.dst] + pool.values[in.dst + 15] + pool.extra.length
        \\}
        \\
        \\function scaleInto(mut out: u64[], factor: u64): void {
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < 16,
        \\        next: s => {
        \\            out[s.i] = out[s.i] * factor
        \\            s.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\function grow(mut pool: Pool): void {
        \\    pool.extra = pool.extra.push(1).value
        \\}
        \\
        \\function cloneChunk(mut pool: Pool, src: u64, dst: u64): void {
        \\    grow(pool)
        \\
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < 16,
        \\        next: s => {
        \\            pool.values[dst + s.i] = pool.values[src + s.i]
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const helper = findHelperContaining(ast.source, "input_2") catch |err| {
        std.debug.print("generated Zig:\n{s}\n", .{ast.source});

        return err;
    };

    errdefer std.debug.print("generated cloneChunk:\n{s}\n", .{helper});

    const reserve_pos = std.mem.indexOf(u8, helper, "reserveExclusive") orelse return error.MissingReserve;
    const loop_pos = std.mem.indexOf(u8, helper, "while (") orelse return error.MissingLoop;

    try testing.expect(std.mem.indexOf(u8, ast.source, "= input_0.*;") != null);
    try testing.expect(reserve_pos < loop_pos);
    try testing.expect(std.mem.indexOf(u8, helper[loop_pos..], "reserveExclusive") == null);

    try emitAndRun(source,
        \\test "register-pinned scaleInto and hoisted cloneChunk produce expected copied values" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(u64, 35), try gen.executeIn(arena.allocator(), .{
        \\        .src = 0,
        \\        .dst = 16,
        \\        .external = null,
        \\    }));
        \\}
    );
}

test "KIT-6G: non-escaping no_grow dynamic list literals bind stack array buffers without allocator.dupe" {
    const source =
        \\export type Input = { base: f64, count: u64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, total: 0.0 }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            const x = in.base + s.i.to_f64
        \\            const q: f64[] = [x, x + 1.0, x + 2.0, x + 3.0]
        \\
        \\            s.total += sumSlice(q)
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
        \\
        \\function sumSlice(xs: f64[]): f64 {
        \\    return loop({ i: 0, acc: 0.0 }, {
        \\        while: s => s.i < xs.length,
        \\        next: s => {
        \\            s.acc += xs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated executeIn:\n{s}\n", .{body});

    const has_stack_buf = std.mem.indexOf(u8, body, "[4]f64 = undefined") != null or
        std.mem.indexOf(u8, body, "[4]f64=undefined") != null;

    try testing.expect(has_stack_buf);
    try testing.expect(std.mem.indexOf(u8, body, ".dupe(f64,") == null);

    try emitAndRun(source,
        \\test "non-escaping dynamic list literal sums accurately without dupe" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(f64, 42.0), try gen.executeIn(arena.allocator(), .{
        \\        .base = 1.0,
        \\        .count = 3,
        \\    }));
        \\}
    );
}

test "KIT-6G: counted loops hoist bounds checks on length-invariant loop-state slices and u32 LessEqual bounds" {
    const source =
        \\export type Input = {
        \\    rank: f64[],
        \\    incoming: f64[],
        \\    cnt: u32[],
        \\    n: u64,
        \\    base: f64,
        \\    damp: f64,
        \\    max_class: u32
        \\}
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    const rank0 = copy(in.rank)
        \\    const incoming0 = copy(in.incoming)
        \\    const cnt0 = copy(in.cnt)
        \\
        \\    const updated = loop({ i: 0, rank: rank0, incoming: incoming0 }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            s.rank[s.i] = in.base + in.damp * s.incoming[s.i]
        \\            s.incoming[s.i] = 0.0
        \\            s.i += 1
        \\        },
        \\        return: s => s
        \\    })
        \\
        \\    const zeroed = loop({ b: 0, cnt: cnt0 }, {
        \\        while: s => s.b <= in.max_class,
        \\        next: s => {
        \\            s.cnt[s.b] = 0
        \\            s.b += 1
        \\        },
        \\        return: s => s.cnt
        \\    })
        \\
        \\    const rsum = updated.rank[0] + updated.rank[1] + updated.rank[2]
        \\    const isum = updated.incoming[0] + updated.incoming[1] + updated.incoming[2]
        \\    const csum = zeroed[0].to_f64 + zeroed[1].to_f64 + zeroed[2].to_f64 + zeroed[3].to_f64
        \\
        \\    return rsum + isum + csum
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated executeIn:\n{s}\n", .{body});

    var search_from: usize = 0;
    var checked_loops: usize = 0;

    while (checked_loops < 2) {
        const loop_start = std.mem.indexOfPos(u8, body, search_from, "while (") orelse return error.MissingLoop;
        const open_brace = std.mem.indexOfScalarPos(u8, body, loop_start, '{') orelse return error.MissingLoopBody;
        var depth: usize = 1;
        var pos = open_brace + 1;

        while (pos < body.len and depth > 0) : (pos += 1) {
            if (body[pos] == '{') {
                depth += 1;
            } else if (body[pos] == '}') {
                depth -= 1;
            }
        }

        const loop_body = body[open_brace..pos];

        try testing.expect(std.mem.indexOf(u8, loop_body, "error.IndexOutOfBounds") == null);

        search_from = pos;
        checked_loops += 1;
    }

    try emitAndRun(source,
        \\test "state-slice and u32 LessEqual hoisted loops compute expected results and bounds errors" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const rank = [_]f64{ 1.0, 2.0, 3.0 };
        \\    const incoming = [_]f64{ 4.0, 6.0, 8.0 };
        \\    const cnt = [_]u32{ 5, 7, 9, 11 };
        \\
        \\    try testing.expectEqual(@as(f64, 21.5), try gen.executeIn(arena.allocator(), .{
        \\        .rank = &rank,
        \\        .incoming = &incoming,
        \\        .cnt = &cnt,
        \\        .n = 3,
        \\        .base = 0.5,
        \\        .damp = 0.5,
        \\        .max_class = 2,
        \\    }));
        \\    try testing.expectEqual(@as(f64, 10.5), try gen.executeIn(arena.allocator(), .{
        \\        .rank = &rank,
        \\        .incoming = &incoming,
        \\        .cnt = &cnt,
        \\        .n = 3,
        \\        .base = 0.5,
        \\        .damp = 0.5,
        \\        .max_class = 3,
        \\    }));
        \\    try testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{
        \\        .rank = &rank,
        \\        .incoming = &incoming,
        \\        .cnt = &cnt,
        \\        .n = 3,
        \\        .base = 0.5,
        \\        .damp = 0.5,
        \\        .max_class = 4,
        \\    }));
        \\}
    );
}

test "KIT-6H: multi-step swap loop after conditional push/with reuses slice buffer directly without zx.duplicate" {
    const source =
        \\export type Input = { values: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const hits: u64[] = []
        \\
        \\    const top = loop({ idx: 0, hits }, {
        \\        while: s => s.idx < in.values.length,
        \\        next: s => {
        \\            const val = in.values[s.idx]
        \\            const next = s.hits.length < 4 ? s.hits.push(val).value : s.hits.with(3, val)
        \\            const sorted = loop({ i: next.length - 1, arr: next }, {
        \\                while: r => r.i > 0 && r.arr[r.i] < r.arr[r.i - 1],
        \\                next: r => {
        \\                    const tmp = r.arr[r.i]
        \\                    r.arr[r.i] = r.arr[r.i - 1]
        \\                    r.arr[r.i - 1] = tmp
        \\                    r.i -= 1
        \\                },
        \\                return: r => r.arr
        \\            })
        \\
        \\            s.hits = sorted
        \\            s.idx += 1
        \\        },
        \\        return: s => s.hits
        \\    })
        \\
        \\    return loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < top.length,
        \\        next: s => {
        \\            s.sum += top[s.i] * (s.i + 1)
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);

    const body = try executeInBody(ast.source);

    errdefer std.debug.print("generated executeIn:\n{s}\n", .{body});

    try testing.expect(std.mem.indexOf(u8, body, "zx.duplicate") == null);

    try emitAndRun(source,
        \\test "conditional push/with swap loop maintains sorted top-k buffer in place" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const values = [_]u64{ 40, 10, 30, 20, 5, 15 };
        \\
        \\    try testing.expectEqual(@as(u64, 150), try gen.executeIn(arena.allocator(), .{
        \\        .values = &values,
        \\    }));
        \\}
    );
}

test "KIT-6H: internal mut helpers called exclusively with Array.filled struct fields omit reserveExclusive" {
    const source =
        \\export type Tree = { sum: i64[], lazy: i64[] }
        \\
        \\export type Input = { idx: u64, delta: i64 }
        \\
        \\export type Output = i64
        \\
        \\export default function (in: Input): Output {
        \\    const sum: i64[] = Array.filled(8, 0)
        \\    const lazy: i64[] = Array.filled(8, 0)
        \\    const tree: Tree = { sum, lazy }
        \\
        \\    pushNode(mut tree, in.idx, in.delta)
        \\
        \\    return tree.sum[in.idx * 2] + tree.sum[in.idx * 2 + 1] + tree.lazy[in.idx * 2]
        \\}
        \\
        \\function pushNode(mut t: Tree, idx: u64, v: i64): void {
        \\    applyLeaf(t, idx * 2, v)
        \\    applyLeaf(t, idx * 2 + 1, v)
        \\}
        \\
        \\function applyLeaf(mut t: Tree, idx: u64, v: i64): void {
        \\    t.sum[idx] += v
        \\    t.lazy[idx] = v
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, "zx.reserveExclusive") == null);

    try emitAndRun(source,
        \\test "internal mut helpers on Array.filled struct fields update in place without reserveExclusive" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(i64, 21), try gen.executeIn(arena.allocator(), .{
        \\        .idx = 2,
        \\        .delta = 7,
        \\    }));
        \\}
    );
}

test "KIT-6I: nested loop-state mut container and tuple-destructured append/pop omit zx.reserveExclusive" {
    const source =
        \\export type Pool = { vals: u64[], free: u32[], count: u64 }
        \\
        \\export type Input = { steps: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const pool = makePool(8)
        \\
        \\    return loop({ i: 0, acc: 0, pool }, {
        \\        while: s => s.i < in.steps,
        \\        next: s => {
        \\            const idx = pushSlot(mut s.pool, s.i + 1)
        \\
        \\            bumpSlot(mut s.pool, idx, 10)
        \\            s.acc += s.pool.vals[idx]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc + s.pool.count + s.pool.vals[0]
        \\    })
        \\}
        \\
        \\function makePool(n: u64): Pool {
        \\    const raw: u64[] = Array.filled(n, 0)
        \\
        \\    const step1 = loop({ i: 0, vals: raw }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.vals[s.i] = s.i + 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.vals
        \\    })
        \\
        \\    const step2 = loop({ i: 0, vals: step1 }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.vals[s.i] += 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.vals
        \\    })
        \\
        \\    return { vals: step2, free: [], count: 0 }
        \\}
        \\
        \\function pushSlot(mut pool: Pool, v: u64): u32 {
        \\    if (pool.free.is_not_empty) {
        \\        const [nf, idx] = pool.free.pop()
        \\
        \\        pool.free = nf
        \\
        \\        if (idx.is_not_null) {
        \\            pool.vals[idx] = v
        \\            pool.count += 1
        \\
        \\            return idx
        \\        }
        \\    }
        \\
        \\    const [nv, id] = pool.vals.append(v)
        \\
        \\    pool.vals = nv
        \\    pool.count += 1
        \\
        \\    return id
        \\}
        \\
        \\function bumpSlot(mut pool: Pool, idx: u32, delta: u64): void {
        \\    pool.vals[idx] += delta
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    try testing.expect(std.mem.indexOf(u8, ast.source, "zx.reserveExclusive") == null);

    try emitAndRun(source,
        \\test "nested loop-state mut container updates in place without reserveExclusive" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(u64, 41), try gen.executeIn(arena.allocator(), .{
        \\        .steps = 3,
        \\    }));
        \\}
    );
}

test "KIT-6I: 256-entry exact Array.filled stack-allocates without heap and growing 1-item list seed pre-sizes capacity" {
    const stack_source =
        \\export type Input = { pattern: u8[], query: u8 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = Array.filled(256, 0)
        \\    const one: u64 = 1
        \\
        \\    const peq = loop({ i: 0, table: empty }, {
        \\        while: s => s.i < in.pattern.length,
        \\        next: s => {
        \\            const b: u64 = in.pattern[s.i]
        \\
        \\            s.table[b] = s.table[b] | (one << s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => s.table
        \\    })
        \\
        \\    const q: u64 = in.query
        \\
        \\    return peq[q]
        \\}
    ;

    var ast_a = try compileZx(stack_source);

    defer freeZig(&ast_a);
    errdefer std.debug.print("generated Zig (256-entry):\n{s}\n", .{ast_a.source});

    const has_stack_table = std.mem.indexOf(u8, ast_a.source, "[256]u64 = undefined") != null or
        std.mem.indexOf(u8, ast_a.source, "[256]u64=undefined") != null;

    try testing.expect(has_stack_table);

    try emitAndRun(stack_source,
        \\test "256-entry exact Array.filled runs with failing_allocator" {
        \\    try testing.expectEqual(@as(u64, 5), try gen.executeIn(testing.failing_allocator, .{
        \\        .pattern = "abac",
        \\        .query = 'a',
        \\    }));
        \\}
    );

    const seed_source =
        \\export type Input = { root: u32, left: i32[], right: i32[], vals: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const stack: u32[] = [in.root]
        \\
        \\    return loop({ stack, sum: 0 }, {
        \\        while: s => s.stack.is_not_empty,
        \\        next: s => {
        \\            const [rest, node_opt] = s.stack.pop()
        \\
        \\            s.stack = rest
        \\
        \\            if (node_opt.is_not_null) {
        \\                const node: u64 = node_opt
        \\
        \\                s.sum += in.vals[node]
        \\
        \\                const r = in.right[node]
        \\
        \\                if (r.is_non_negative) {
        \\                    s.stack = s.stack.push(r.try_u32.or_zero).value
        \\                }
        \\
        \\                const l = in.left[node]
        \\
        \\                if (l.is_non_negative) {
        \\                    s.stack = s.stack.push(l.try_u32.or_zero).value
        \\                }
        \\            }
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    ;

    var ast_b = try compileZx(seed_source);

    defer freeZig(&ast_b);

    const body_b = try executeInBody(ast_b.source);

    errdefer std.debug.print("generated executeIn (DFS):\n{s}\n", .{body_b});

    const has_cap16 = std.mem.indexOf(u8, body_b, ".cap = 16") != null or
        std.mem.indexOf(u8, body_b, ".cap=16") != null;

    try testing.expect(has_cap16);
    try testing.expect(std.mem.indexOf(u8, body_b, ".dupe(u32,") == null);

    try emitAndRun(seed_source,
        \\test "growing 1-item list seed pre-sizes capacity and computes DFS sum" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const left = [_]i32{ 1, -1, -1 };
        \\    const right = [_]i32{ 2, -1, -1 };
        \\    const vals = [_]u64{ 10, 20, 30 };
        \\
        \\    try testing.expectEqual(@as(u64, 60), try gen.executeIn(arena.allocator(), .{
        \\        .root = 0,
        \\        .left = &left,
        \\        .right = &right,
        \\        .vals = &vals,
        \\    }));
        \\}
    );
}

test "KIT-6I: multi-capture slice and struct loop unboxes outer bindings without per-iteration fromSlice" {
    const source =
        \\export enum Metric {
        \\    L1,
        \\    L2,
        \\    Cosine
        \\}
        \\
        \\export type Input = {
        \\    metric: Metric,
        \\    a: f64[],
        \\    a_off: u64,
        \\    b: f64[],
        \\    b_off: u64,
        \\    dims: u64
        \\}
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return match in.metric {
        \\        Metric.L2 => l2Dist(in.a, in.b, { a_off: in.a_off, b_off: in.b_off, dims: in.dims }),
        \\        Metric.L1 => l1Dist(in.a, in.b, { a_off: in.a_off, b_off: in.b_off, dims: in.dims }),
        \\        _ => cosineDist(in.a, in.b, { a_off: in.a_off, b_off: in.b_off, dims: in.dims })
        \\    }
        \\}
        \\
        \\function l2Dist(a: f64[], b: f64[], span: { a_off: u64, b_off: u64, dims: u64 }): f64 {
        \\    return loop({ d: 0, acc: 0.0 }, {
        \\        while: s => s.d < span.dims,
        \\        next: s => {
        \\            const diff = a[span.a_off + s.d] - b[span.b_off + s.d]
        \\
        \\            s.acc += diff * diff
        \\            s.d += 1
        \\        },
        \\        return: s => s.acc.sqrt
        \\    })
        \\}
        \\
        \\function l1Dist(a: f64[], b: f64[], span: { a_off: u64, b_off: u64, dims: u64 }): f64 {
        \\    return loop({ d: 0, acc: 0.0 }, {
        \\        while: s => s.d < span.dims,
        \\        next: s => {
        \\            const diff = a[span.a_off + s.d] - b[span.b_off + s.d]
        \\
        \\            s.acc += diff.abs
        \\            s.d += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function cosineDist(
        \\    a: f64[],
        \\    b: f64[],
        \\    span: { a_off: u64, b_off: u64, dims: u64 }
        \\): f64 {
        \\    const sums = loop({
        \\        d: 0,
        \\        dot: 0.0,
        \\        na: 0.0,
        \\        nb: 0.0
        \\    }, {
        \\        while: s => s.d < span.dims,
        \\        next: s => {
        \\            const va = a[span.a_off + s.d]
        \\            const vb = b[span.b_off + s.d]
        \\
        \\            s.dot += va * vb
        \\            s.na += va * va
        \\            s.nb += vb * vb
        \\            s.d += 1
        \\        },
        \\        return: s => ({ dot: s.dot, na: s.na, nb: s.nb })
        \\    })
        \\
        \\    if (sums.na.is_zero || sums.nb.is_zero) {
        \\        return 1.0
        \\    }
        \\
        \\    const denom = sums.na.sqrt * sums.nb.sqrt
        \\
        \\    if (denom.is_zero) {
        \\        return 1.0
        \\    }
        \\
        \\    const raw = sums.dot / denom
        \\    const hi_clamped = raw > 1.0 ? 1.0 : raw
        \\    const clamped = hi_clamped < -1.0 ? -1.0 : hi_clamped
        \\
        \\    return (2.0 * (1.0 - clamped)).sqrt
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    const user = try userCode(ast.source);
    var while_count: usize = 0;
    var search: usize = 0;

    while (std.mem.indexOfPos(u8, user, search, "while (")) |start| {
        const open = std.mem.indexOfScalarPos(u8, user, start, '{') orelse
            return error.MissingWhileBody;

        var depth: usize = 1;
        var cursor: usize = open + 1;

        while (cursor < user.len and depth > 0) : (cursor += 1) {
            if (user[cursor] == '{') {
                depth += 1;
            } else if (user[cursor] == '}') {
                depth -= 1;
            }
        }

        try testing.expect(depth == 0);
        try testing.expect(std.mem.indexOf(u8, user[open..cursor], ".fromSlice(") == null);

        while_count += 1;
        search = cursor;
    }

    try testing.expect(while_count >= 3);

    try emitAndRun(source,
        \\test "multi-capture metric loops compute exact distances without fromSlice" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const a = [_]f64{ 99.0, 0.0, 3.0 };
        \\    const b = [_]f64{ 4.0, 0.0, 77.0 };
        \\
        \\    try testing.expectApproxEqAbs(@as(f64, 5.0), try gen.executeIn(arena.allocator(), .{
        \\        .metric = .L2,
        \\        .a = &a,
        \\        .a_off = 1,
        \\        .b = &b,
        \\        .b_off = 0,
        \\        .dims = 2,
        \\    }), 1e-12);
        \\    try testing.expectApproxEqAbs(@as(f64, 7.0), try gen.executeIn(arena.allocator(), .{
        \\        .metric = .L1,
        \\        .a = &a,
        \\        .a_off = 1,
        \\        .b = &b,
        \\        .b_off = 0,
        \\        .dims = 2,
        \\    }), 1e-12);
        \\    try testing.expectApproxEqAbs(std.math.sqrt(@as(f64, 2.0)), try gen.executeIn(arena.allocator(), .{
        \\        .metric = .Cosine,
        \\        .a = &a,
        \\        .a_off = 1,
        \\        .b = &b,
        \\        .b_off = 0,
        \\        .dims = 2,
        \\    }), 1e-12);
        \\}
    );
}

test "KIT-6N: iteration zx.Arena recycles 8..32 KiB slabs across rewinds without repeated child rawAlloc/rawFree" {
    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ q: 0, acc: 0 }, {
        \\        while: s => s.q < in,
        \\        next: s => {
        \\            s.acc += scratchSum(s.q)
        \\            s.q += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function scratchSum(seed: u64): u64 {
        \\    const buf: u64[] = Array.filled(2048, seed + 1)
        \\
        \\    return buf[0] + buf[2047]
        \\}
    ;

    try emitAndRun(source,
        \\const CountingChild = struct {
        \\    child: std.mem.Allocator,
        \\    alloc_calls: usize = 0,
        \\    current_bytes: usize = 0,
        \\
        \\    fn allocator(self: *CountingChild) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &vtable };
        \\    }
        \\
        \\    fn recordResize(self: *CountingChild, old_len: usize, new_len: usize) void {
        \\        if (new_len >= old_len) {
        \\            self.current_bytes += new_len - old_len;
        \\        } else {
        \\            self.current_bytes -= old_len - new_len;
        \\        }
        \\    }
        \\
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingChild = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.alloc_calls += 1;
        \\        self.current_bytes += len;
        \\        return ptr;
        \\    }
        \\
        \\    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingChild = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;
        \\        self.recordResize(memory.len, new_len);
        \\        return true;
        \\    }
        \\
        \\    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingChild = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        \\        self.recordResize(memory.len, new_len);
        \\        return ptr;
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingChild = @ptrCast(@alignCast(ctx));
        \\        self.child.rawFree(memory, alignment, ret_addr);
        \\        self.current_bytes -= memory.len;
        \\    }
        \\
        \\    const vtable: std.mem.Allocator.VTable = .{
        \\        .alloc = alloc,
        \\        .resize = resize,
        \\        .remap = remap,
        \\        .free = free,
        \\    };
        \\};
        \\
        \\test "iteration zx.Arena recycles 8..32 KiB slabs across rewinds without repeated child rawAlloc/rawFree" {
        \\    var counting = CountingChild{ .child = testing.allocator };
        \\    {
        \\        var arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer arena.deinit();
        \\
        \\        const total = try gen.execute(&arena, 20);
        \\        try testing.expectEqual(@as(u64, 420), total);
        \\        try testing.expect(counting.alloc_calls <= 3);
        \\    }
        \\    try testing.expectEqual(@as(usize, 0), counting.current_bytes);
        \\}
    );
}

test "KIT-6O: single-function multi-branch wide-record metric loops unbox captured input slices without per-iteration fromSlice" {
    const source =
        \\export enum Metric {
        \\    L1,
        \\    L2,
        \\    Cosine
        \\}
        \\
        \\export type Input = {
        \\    metric: Metric,
        \\    a: f64[],
        \\    a_off: u64,
        \\    b: f64[],
        \\    b_off: u64,
        \\    dims: u64
        \\}
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.metric == Metric.L2) {
        \\        const a = in.a
        \\        const b = in.b
        \\        const span = { a_off: in.a_off, b_off: in.b_off, dims: in.dims }
        \\
        \\        return loop({ d: 0, acc: 0.0 }, {
        \\            while: s => s.d < span.dims,
        \\            next: s => {
        \\                const diff = a[span.a_off + s.d] - b[span.b_off + s.d]
        \\
        \\                s.acc += diff * diff
        \\                s.d += 1
        \\            },
        \\            return: s => s.acc.sqrt
        \\        })
        \\    } else if (in.metric == Metric.L1) {
        \\        const a = in.a
        \\        const b = in.b
        \\        const span = { a_off: in.a_off, b_off: in.b_off, dims: in.dims }
        \\
        \\        return loop({ d: 0, acc: 0.0 }, {
        \\            while: s => s.d < span.dims,
        \\            next: s => {
        \\                const diff = a[span.a_off + s.d] - b[span.b_off + s.d]
        \\
        \\                s.acc += diff.abs
        \\                s.d += 1
        \\            },
        \\            return: s => s.acc
        \\        })
        \\    } else {
        \\        const a = in.a
        \\        const b = in.b
        \\        const span = { a_off: in.a_off, b_off: in.b_off, dims: in.dims }
        \\
        \\        const sums = loop({
        \\            d: 0,
        \\            dot: 0.0,
        \\            na: 0.0,
        \\            nb: 0.0
        \\        }, {
        \\            while: s => s.d < span.dims,
        \\            next: s => {
        \\                const va = a[span.a_off + s.d]
        \\                const vb = b[span.b_off + s.d]
        \\
        \\                s.dot += va * vb
        \\                s.na += va * va
        \\                s.nb += vb * vb
        \\                s.d += 1
        \\            },
        \\            return: s => ({ dot: s.dot, na: s.na, nb: s.nb })
        \\        })
        \\
        \\        if (sums.na.is_zero || sums.nb.is_zero) {
        \\            return 1.0
        \\        }
        \\
        \\        const denom = sums.na.sqrt * sums.nb.sqrt
        \\
        \\        if (denom.is_zero) {
        \\            return 1.0
        \\        }
        \\
        \\        const raw = sums.dot / denom
        \\        const hi_clamped = raw > 1.0 ? 1.0 : raw
        \\        const clamped = hi_clamped < -1.0 ? -1.0 : hi_clamped
        \\
        \\        return (2.0 * (1.0 - clamped)).sqrt
        \\    }
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    const user = try userCode(ast.source);
    var while_count: usize = 0;
    var search: usize = 0;

    while (std.mem.indexOfPos(u8, user, search, "while (")) |start| {
        const open = std.mem.indexOfScalarPos(u8, user, start, '{') orelse
            return error.MissingWhileBody;

        var depth: usize = 1;
        var cursor: usize = open + 1;

        while (cursor < user.len and depth > 0) : (cursor += 1) {
            if (user[cursor] == '{') {
                depth += 1;
            } else if (user[cursor] == '}') {
                depth -= 1;
            }
        }

        try testing.expect(depth == 0);
        try testing.expect(std.mem.indexOf(u8, user[open..cursor], ".fromSlice(") == null);

        while_count += 1;
        search = cursor;
    }

    try testing.expect(while_count >= 3);

    try emitAndRun(source,
        \\test "single-function multi-branch metric loops compute exact distances without fromSlice" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const a = [_]f64{ 99.0, 0.0, 3.0 };
        \\    const b = [_]f64{ 4.0, 0.0, 77.0 };
        \\
        \\    try testing.expectApproxEqAbs(@as(f64, 5.0), try gen.executeIn(arena.allocator(), .{
        \\        .metric = .L2,
        \\        .a = &a,
        \\        .a_off = 1,
        \\        .b = &b,
        \\        .b_off = 0,
        \\        .dims = 2,
        \\    }), 1e-12);
        \\    try testing.expectApproxEqAbs(@as(f64, 7.0), try gen.executeIn(arena.allocator(), .{
        \\        .metric = .L1,
        \\        .a = &a,
        \\        .a_off = 1,
        \\        .b = &b,
        \\        .b_off = 0,
        \\        .dims = 2,
        \\    }), 1e-12);
        \\    try testing.expectApproxEqAbs(std.math.sqrt(@as(f64, 2.0)), try gen.executeIn(arena.allocator(), .{
        \\        .metric = .Cosine,
        \\        .a = &a,
        \\        .a_off = 1,
        \\        .b = &b,
        \\        .b_off = 0,
        \\        .dims = 2,
        \\    }), 1e-12);
        \\}
    );
}

test "DX-123: multi-hop tuple reference and deep private helper chain propagate input slice aliases without loop fromSlice" {
    const source =
        \\export type Input = { xs: f64[], ys: f64[], n: u64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return hop1(in.xs, in.ys, in.n)
        \\}
        \\
        \\function hop1(xs: f64[], ys: f64[], n: u64): f64 {
        \\    return hop2(xs, ys, n)
        \\}
        \\
        \\function hop2(xs: f64[], ys: f64[], n: u64): f64 {
        \\    return hop3(xs, ys, n)
        \\}
        \\
        \\function hop3(xs: f64[], ys: f64[], n: u64): f64 {
        \\    return hop4(xs, ys, n)
        \\}
        \\
        \\function hop4(xs: f64[], ys: f64[], n: u64): f64 {
        \\    return hop5(xs, ys, n)
        \\}
        \\
        \\function hop5(xs: f64[], ys: f64[], n: u64): f64 {
        \\    const pair0: [f64[], f64[]] = [xs, ys]
        \\    const pair1 = pair0
        \\    const a = pair1.value
        \\    const b = pair1.part
        \\
        \\    return loop({ i: 0, acc: 0.0 }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.acc += a[s.i] * b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    var ast = try compileZx(source);

    defer freeZig(&ast);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{ast.source});

    const user = try userCode(ast.source);
    var while_count: usize = 0;
    var search: usize = 0;

    while (std.mem.indexOfPos(u8, user, search, "while (")) |start| {
        const open = std.mem.indexOfScalarPos(u8, user, start, '{') orelse
            return error.MissingWhileBody;

        var depth: usize = 1;
        var cursor: usize = open + 1;

        while (cursor < user.len and depth > 0) : (cursor += 1) {
            if (user[cursor] == '{') {
                depth += 1;
            } else if (user[cursor] == '}') {
                depth -= 1;
            }
        }

        try testing.expect(depth == 0);
        try testing.expect(std.mem.indexOf(u8, user[open..cursor], ".fromSlice(") == null);

        while_count += 1;
        search = cursor;
    }

    try testing.expect(while_count >= 1);

    try emitAndRun(source,
        \\test "multi-hop tuple reference and deep helper chain compute exact dot product without fromSlice" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const xs = [_]f64{ 1.0, 2.0, 3.0 };
        \\    const ys = [_]f64{ 4.0, 5.0, 6.0 };
        \\
        \\    try testing.expectApproxEqAbs(@as(f64, 32.0), try gen.executeIn(arena.allocator(), .{
        \\        .xs = &xs,
        \\        .ys = &ys,
        \\        .n = xs.len,
        \\    }), 1e-12);
        \\}
    );
}

test "KIT-6Q: borrowed multi-slice struct propagates through inlined helper scope and const alias without dereference copy" {
    const model_source =
        \\export type WideTree = {
        \\    lows: f64[],
        \\    highs: f64[],
        \\    max_highs: f64[],
        \\    lefts: u32[],
        \\    rights: u32[],
        \\    values: u64[],
        \\    root: u32,
        \\    size: u64
        \\}
    ;

    const stab_source =
        \\import type { WideTree } from "./model"
        \\
        \\export default function stab(tree: WideTree, point: f64): u64[] {
        \\    const alias_tree = tree
        \\    const indices = stabIndices(tree, point)
        \\    const out0: u64[] = Array.withCapacity(indices.length)
        \\
        \\    return loop({ i: 0, out: out0 }, {
        \\        while: s => s.i < indices.length,
        \\        next: s => {
        \\            const idx: u64 = indices[s.i]
        \\
        \\            s.out = s.out.appendAssumeCapacity(alias_tree.values[idx])
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
        \\
        \\function stabIndices(t: WideTree, p: f64): u32[] {
        \\    if (t.root == u32.max || t.size.is_zero) {
        \\        return []
        \\    }
        \\
        \\    const start: u32[] = [t.root]
        \\    const hits0: u32[] = []
        \\
        \\    return loop({ stack: start, hits: hits0 }, {
        \\        while: s => s.stack.is_not_empty,
        \\        next: s => {
        \\            const [rest, popped] = s.stack.pop()
        \\
        \\            s.stack = rest
        \\
        \\            if (popped.is_not_null) {
        \\                const idx: u64 = popped
        \\
        \\                if (p <= t.max_highs[idx]) {
        \\                    if (t.lows[idx] <= p && p <= t.highs[idx]) {
        \\                        s.hits = s.hits.push(popped).value
        \\                    }
        \\
        \\                    const left = t.lefts[idx]
        \\                    const right = t.rights[idx]
        \\
        \\                    if (left != u32.max) {
        \\                        s.stack = s.stack.push(left).value
        \\                    }
        \\
        \\                    if (right != u32.max) {
        \\                        s.stack = s.stack.push(right).value
        \\                    }
        \\                }
        \\            }
        \\        },
        \\        return: s => s.hits
        \\    })
        \\}
    ;

    const main_source =
        \\import stab from "./stab"
        \\
        \\import type { WideTree } from "./model"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const none = u32.max
        \\    const vals0: u64[] = Array.withCapacity(3)
        \\    const values = vals0
        \\        .appendAssumeCapacity(100 + in)
        \\        .appendAssumeCapacity(20)
        \\        .appendAssumeCapacity(3)
        \\
        \\    const tree: WideTree = {
        \\        lows: [4.0, 1.0, 7.0],
        \\        highs: [6.0, 5.5, 10.0],
        \\        max_highs: [10.0, 5.5, 10.0],
        \\        lefts: [1, none, none],
        \\        rights: [2, none, none],
        \\        values,
        \\        root: 0,
        \\        size: 3
        \\    }
        \\
        \\    const matched = stab(tree, 5.0)
        \\
        \\    return loop({ i: 0, total: in }, {
        \\        while: s => s.i < matched.length,
        \\        next: s => {
        \\            s.total += matched[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    var analysis = try compiler.project.analyze(testing.allocator, &.{
        .{ .path = "model.zx", .source = model_source },
        .{ .path = "stab.zx", .source = stab_source },
        .{ .path = "main.zx", .source = main_source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("diagnostic ({s}): {s}\n", .{ @tagName(analysis.value.diagnostic.code), analysis.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const flat = try compiler.zig.emitBundle(testing.allocator, analysis.value.ir);

    defer flat.deinit(testing.allocator);

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    var found_stab = false;

    for (bundle.modules) |mod| {
        const is_stab = std.mem.indexOf(u8, mod.source, "max_highs") != null or
            std.mem.indexOf(u8, mod.source, "lows") != null;

        if (!is_stab) continue;

        found_stab = true;

        errdefer std.debug.print("generated stab module:\n{s}\n", .{mod.source});

        try testing.expect(std.mem.indexOf(u8, mod.source, "&in.@\"0\"") != null);
        try testing.expect(std.mem.indexOf(u8, mod.source, ".*") == null);
    }

    try testing.expect(found_stab);

    const imports =
        \\const std = @import("std");
        \\const testing = std.testing;
        \\const gen = @import("gen.zig");
        \\const abi = @import("zxc_abi");
        \\const zx = abi.zx;
        \\
        \\
    ;

    try runGeneratedLoop(flat.source, flat.types, imports ++
        \\test "stab matches intervals through aliased borrowed tree" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectEqual(@as(u64, 120), try gen.executeIn(arena.allocator(), 0));
        \\}
    );
}

test "DX-134: concat(Array.filled(delta, v)) fuses into capacity growth and tail @memset without temp alloc" {
    const source =
        \\export type Input = { base: u32[], delta: u64 }
        \\
        \\export type Output = { grown: u32[], detached: u32[] }
        \\
        \\export default function (in: Input): Output {
        \\    const seed: u32[] = [1, 2]
        \\
        \\    const grown = loop({ i: 0, arr: seed }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.arr = s.arr.concat(Array.filled(in.delta, 0)).value
        \\            s.arr[s.arr.length - 1] = s.i.trunc_u32 + 10
        \\            s.i += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\
        \\    const detached = copy(in.base).concat(Array.filled(3, 9)).value
        \\
        \\    return { grown, detached }
        \\}
    ;

    const bundle = try emitZxBundle(source);

    defer bundle.deinit(testing.allocator);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    const user = try userCode(bundle.source);
    const while_start = std.mem.indexOf(u8, user, "while (") orelse return error.MissingWhileLoop;
    const open = std.mem.indexOfScalarPos(u8, user, while_start, '{') orelse return error.MissingWhileBody;
    var depth: usize = 1;
    var cursor: usize = open + 1;

    while (cursor < user.len and depth > 0) : (cursor += 1) {
        if (user[cursor] == '{') {
            depth += 1;
        } else if (user[cursor] == '}') {
            depth -= 1;
        }
    }

    try testing.expectEqual(@as(usize, 0), depth);

    const while_body = user[open..cursor];

    try testing.expect(std.mem.indexOf(u8, while_body, "reserveExclusive(") != null);
    try testing.expect(std.mem.indexOf(u8, while_body, "@memset(") != null);
    try testing.expect(std.mem.indexOf(u8, while_body, ".alloc(") == null);

    try emitAndRun(source,
        \\test "fused fill_concat matches expected grown and detached outputs" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const base = [_]u32{ 7, 8 };
        \\    const out = try gen.executeIn(arena.allocator(), .{ .base = &base, .delta = 3 });
        \\
        \\    try testing.expectEqualSlices(u32, &.{ 1, 2, 0, 0, 10, 0, 0, 11 }, out.grown);
        \\    try testing.expectEqualSlices(u32, &.{ 7, 8, 9, 9, 9 }, out.detached);
        \\
        \\    const empty_out = try gen.executeIn(arena.allocator(), .{ .base = &base, .delta = 0 });
        \\
        \\    try testing.expectEqualSlices(u32, &.{ 1, 11 }, empty_out.grown);
        \\    try testing.expectEqualSlices(u32, &.{ 7, 8, 9, 9, 9 }, empty_out.detached);
        \\}
    );
}

test "DX-98: FixedArray.toArray().slice(...).includes(...) compiles and executes under state_active loop" {
    const loop_source =
        \\export type Input = { items: u32[], probe: u32 }
        \\
        \\export type Output = {
        \\    has_probe: bool,
        \\    window: u32[],
        \\    unique: u32[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const buf: FixedArray<u32, 8> = FixedArray.filled(0)
        \\    const seed: u32[] = []
        \\
        \\    return loop({ i: 0, len: 0, buf, unique: seed }, {
        \\        while: s => s.i < in.items.length,
        \\        next: s => {
        \\            const val = in.items[s.i]
        \\
        \\            if (!s.buf.toArray().slice(0, s.len).includes(val)) {
        \\                s.buf[s.len] = val
        \\                s.len += 1
        \\                s.unique = s.unique.push(val).value
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => ({
        \\            has_probe: s.buf.toArray().slice(0, s.len).includes(in.probe),
        \\            window: s.buf.toArray().slice(1, 3),
        \\            unique: s.unique
        \\        })
        \\    })
        \\}
    ;

    try emitAndRun(loop_source,
        \\test "state_active loop FixedArray.toArray().slice().includes() matches" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const items = [_]u32{ 5, 15, 5, 25, 15, 35 };
        \\    const hit = try gen.executeIn(arena.allocator(), .{ .items = &items, .probe = 25 });
        \\
        \\    try testing.expect(hit.has_probe);
        \\    try testing.expectEqualSlices(u32, &.{ 15, 25 }, hit.window);
        \\    try testing.expectEqualSlices(u32, &.{ 5, 15, 25, 35 }, hit.unique);
        \\
        \\    const miss = try gen.executeIn(arena.allocator(), .{ .items = &items, .probe = 99 });
        \\
        \\    try testing.expect(!miss.has_probe);
        \\    try testing.expectEqualSlices(u32, &.{ 15, 25 }, miss.window);
        \\}
    );

    const pure_source =
        \\export type Input = u32
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: FixedArray<u32, 4> = [in, in + 1, in + 2, in + 3]
        \\
        \\    return buf.toArray().slice(1, 3)
        \\}
    ;

    try emitAndRun(pure_source,
        \\test "non-state_active FixedArray.toArray().slice() matches" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), 10);
        \\
        \\    try testing.expectEqualSlices(u32, &.{ 11, 12 }, out);
        \\}
    );
}

test "DX-135: read-only non-escaping FixedArray.toArray().slice().includes() borrows stack slice with zero allocator.dupe" {
    const loop_source =
        \\export type Input = { items: u32[], probe: u32 }
        \\
        \\export type Output = {
        \\    has_probe: bool,
        \\    probe_idx?: u64,
        \\    any_gt_10: bool,
        \\    unique: u32[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const buf: FixedArray<u32, 8> = FixedArray.filled(0)
        \\    const seed: u32[] = []
        \\
        \\    return loop({ i: 0, len: 0, buf, unique: seed }, {
        \\        while: s => s.i < in.items.length,
        \\        next: s => {
        \\            const val = in.items[s.i]
        \\
        \\            if (!s.buf.toArray().slice(0, s.len).includes(val)) {
        \\                s.buf[s.len] = val
        \\                s.len += 1
        \\                s.unique = s.unique.push(val).value
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => ({
        \\            has_probe: s.buf.toArray().slice(0, s.len).includes(in.probe),
        \\            probe_idx: s.buf.toArray().indexOf(in.probe),
        \\            any_gt_10: s.buf.toArray().slice(0, s.len).some(x => x > 10),
        \\            unique: s.unique
        \\        })
        \\    })
        \\}
    ;

    var loop_ast = try compileZx(loop_source);

    defer freeZig(&loop_ast);
    errdefer std.debug.print("generated loop Zig:\n{s}\n", .{loop_ast.source});

    const loop_user = try userCode(loop_ast.source);

    try testing.expect(std.mem.indexOf(u8, loop_user, "allocator.dupe") == null);

    try emitAndRun(loop_source,
        \\test "state_active loop borrows FixedArray slices with zero allocator.dupe" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const items = [_]u32{ 5, 15, 5, 25, 15, 35 };
        \\    const hit = try gen.executeIn(arena.allocator(), .{ .items = &items, .probe = 25 });
        \\
        \\    try testing.expect(hit.has_probe);
        \\    try testing.expectEqual(@as(?u64, 2), hit.probe_idx);
        \\    try testing.expect(hit.any_gt_10);
        \\    try testing.expectEqualSlices(u32, &.{ 5, 15, 25, 35 }, hit.unique);
        \\
        \\    const miss = try gen.executeIn(arena.allocator(), .{ .items = &items, .probe = 99 });
        \\
        \\    try testing.expect(!miss.has_probe);
        \\    try testing.expectEqual(@as(?u64, null), miss.probe_idx);
        \\    try testing.expect(miss.any_gt_10);
        \\}
    );

    const pure_source =
        \\export type Input = u32
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const buf: FixedArray<u32, 4> = [in, in + 1, in + 2, in + 3]
        \\
        \\    return buf.toArray().slice(0, 3).includes(in + 2)
        \\}
    ;

    var pure_ast = try compileZx(pure_source);

    defer freeZig(&pure_ast);
    errdefer std.debug.print("generated pure Zig:\n{s}\n", .{pure_ast.source});

    try testing.expect(std.mem.indexOf(u8, pure_ast.source, "allocator.dupe") == null);

    try emitAndRun(pure_source,
        \\test "pure FixedArray.toArray().slice().includes() runs without allocator.dupe" {
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expect(try gen.executeIn(arena.allocator(), 10));
        \\}
    );

    const escape_source =
        \\export type Input = u32
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: FixedArray<u32, 4> = [in, in + 1, in + 2, in + 3]
        \\
        \\    return buf.toArray().slice(1, 3)
        \\}
    ;

    var escape_ast = try compileZx(escape_source);

    defer freeZig(&escape_ast);
    errdefer std.debug.print("generated escape Zig:\n{s}\n", .{escape_ast.source});

    try testing.expect(std.mem.indexOf(u8, escape_ast.source, "allocator.dupe") != null);
}
