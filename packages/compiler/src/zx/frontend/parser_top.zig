const std = @import("std");
const zx = @import("zx");
const Parser = @import("parser.zig");
const ast = zx.ast;
const grammar = @import("combinators.zig");
const Header = struct { name: ?ast.Name, has_store: bool, contracts: []const ast.Contract };
const Exports = struct { imports: []const ast.Import, declarations: []const ast.Declaration, constants: []const ast.Constant };
const Function = grammar.sequence(.{ grammar.token("export"), grammar.token("default"), grammar.required(grammar.token("function"), "expected function"), grammar.reference(Header, header), grammar.reference(ast.Block, Parser.block) });

pub fn parse(parser: *Parser) zx.Error!ast.Program {
    const prefix = try exports(parser);
    const function = try grammar.run(grammar.optional(Function), parser, "expected a ZX file");

    if (parser.current().kind != .eof) return parser.reporter.fail(.contract, parser.current().span, "imports and types must precede the single default function");
    if (function) |value| return .{ .imports = prefix.imports, .declarations = prefix.declarations, .constants = prefix.constants, .function_name = value[3].name, .function_start = value[0].span.start, .body = value[4], .has_store = value[3].has_store, .contracts = value[3].contracts };

    var reexports = false;

    for (prefix.imports) |item| reexports = reexports or item.exported;
    if (prefix.declarations.len == 0 and prefix.constants.len == 0 and !reexports) return parser.reporter.fail(.contract, parser.current().span, "a pure type file must export at least one type or enum");

    return .{ .imports = prefix.imports, .declarations = prefix.declarations, .constants = prefix.constants, .function_start = parser.source.len, .body = null };
}

fn exports(parser: *Parser) zx.Error!Exports {
    var imports: std.ArrayList(ast.Import) = .empty;
    var declarations: std.ArrayList(ast.Declaration) = .empty;
    var constants: std.ArrayList(ast.Constant) = .empty;

    while (parser.index + 1 < parser.tokens.len) {
        if (parser.at("import")) {
            try imports.append(parser.allocator, try importDeclaration(parser));

            continue;
        }

        if (!parser.at("export")) break;

        const kind = parser.tokens[parser.index + 1].text(parser.source);
        const type_reexport = std.mem.eql(u8, kind, "type") and parser.index + 2 < parser.tokens.len and (std.mem.eql(u8, parser.tokens[parser.index + 2].text(parser.source), "{") or std.mem.eql(u8, parser.tokens[parser.index + 2].text(parser.source), "*"));

        if (type_reexport or std.mem.eql(u8, kind, "{") or std.mem.eql(u8, kind, "*")) {
            try imports.append(parser.allocator, try importDeclaration(parser));
        } else if (std.mem.eql(u8, kind, "type") or std.mem.eql(u8, kind, "enum")) {
            try declarations.append(parser.allocator, try grammar.run(@import("parser_declarations.zig").Declaration, parser, "expected a type or enum declaration"));
        } else if (std.mem.eql(u8, kind, "const")) {
            try constants.append(parser.allocator, try exportedConstant(parser));
        } else break;
    }

    return .{ .imports = try imports.toOwnedSlice(parser.allocator), .declarations = try declarations.toOwnedSlice(parser.allocator), .constants = try constants.toOwnedSlice(parser.allocator) };
}

fn header(parser: *Parser) zx.Error!Header {
    const name = if (parser.current().kind == .identifier) try parser.name() else null;

    try parser.expect("(");
    try parser.expect("in");
    try parser.expect(":");
    try parser.expect("Input");

    var has_store = false;

    if (parser.take(",") and !parser.at(")")) {
        try parser.expect("{");
        try parser.expect("$store");
        try parser.expect("}");

        has_store = true;
        _ = parser.take(",");
    }

    try parser.expect(")");
    try parser.expect(":");
    try parser.expect("Output");

    return .{ .name = name, .has_store = has_store, .contracts = try functionContracts(parser) };
}

fn exportedConstant(parser: *Parser) zx.Error!zx.ast.Constant {
    const start = parser.current().span.start;

    try parser.expect("export");
    try parser.expect("const");

    const name = try parser.name();

    try parser.expect(":");

    const annotation = try parser.typeNode();

    try parser.expect("=");

    const value = try parser.expression(0);

    try parser.endStatement();

    return .{ .name = name, .annotation = annotation, .value = value, .span = parser.range(start) };
}

fn functionContracts(parser: *Parser) zx.Error![]const zx.ast.Contract {
    var contracts: std.ArrayList(zx.ast.Contract) = .empty;
    var has_ensures = false;

    while (parser.at("requires") or parser.at("ensures")) {
        const start = parser.current().span.start;

        const kind: zx.syntax.ContractKind = if (parser.take("requires")) .requires else blk: {
            try parser.expect("ensures");

            break :blk .ensures;
        };

        if (kind == .requires and has_ensures) return parser.reporter.fail(.contract, parser.current().span, "requires clauses must precede ensures clauses");

        has_ensures = has_ensures or kind == .ensures;

        try parser.expect("(");

        const predicate = try parser.expression(0);

        try parser.expect(")");
        try contracts.append(parser.allocator, .{ .kind = kind, .predicate = predicate, .span = parser.range(start) });
    }

    return contracts.toOwnedSlice(parser.allocator);
}

fn importDeclaration(parser: *Parser) zx.Error!ast.Import {
    const start = parser.current().span.start;
    const exported = parser.take("export");

    if (!exported) try parser.expect("import");

    const type_only = parser.take("type");
    const wildcard = exported and parser.take("*");
    const named = wildcard or parser.take("{");
    var names: std.ArrayList(ast.Name) = .empty;
    var sources: std.ArrayList(ast.Name) = .empty;

    if (!wildcard) {
        while (true) {
            if (named and parser.take("}")) break;

            const source = if (named and parser.at("default")) value: {
                const token = parser.current();
                parser.index += 1;

                break :value ast.Name{ .text = token.text(parser.source), .span = token.span };
            } else try parser.name();

            const name = if (named and parser.take("as")) (if (exported) try binding(parser) else try parser.name()) else source;

            if (!exported and std.mem.eql(u8, name.text, "default")) return parser.reporter.fail(.syntax, name.span, "default imports in braces require an alias");
            try names.append(parser.allocator, name);
            try sources.append(parser.allocator, source);
            if (!named) break;
            if (parser.take("}")) break;
            try parser.expect(",");
        }
    }

    if (!wildcard and names.items.len == 0) return parser.reporter.fail(.syntax, parser.current().span, "an import must bind at least one name");
    if (type_only and !named) return parser.reporter.fail(.syntax, parser.current().span, "type imports require named bindings");
    if (exported and !named) return parser.reporter.fail(.syntax, parser.current().span, "re-exports require named bindings or *");
    try parser.expect("from");

    const token = parser.current();

    if (token.kind != .string) return parser.reporter.fail(.syntax, token.span, "import path must be a string literal");

    parser.index += 1;

    const text = token.text(parser.source);
    const path = try @import("string_literal.zig").decode(parser.allocator, text[1 .. text.len - 1]);

    try parser.endStatement();

    return .{ .kind = if (type_only) .type_only else if (named) .enumeration else .function, .names = try names.toOwnedSlice(parser.allocator), .source_names = try sources.toOwnedSlice(parser.allocator), .exported = exported, .wildcard = wildcard, .path = path, .span = parser.range(start) };
}

fn binding(parser: *Parser) zx.Error!ast.Name {
    if (!parser.at("default")) return parser.name();

    const token = parser.current();

    parser.index += 1;

    return .{ .text = token.text(parser.source), .span = token.span };
}
