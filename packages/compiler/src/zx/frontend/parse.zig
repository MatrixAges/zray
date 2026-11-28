const std = @import("std");
const zx = @import("zx");
const Parser = @import("parser.zig");
const lex = @import("lexer").lex;

pub const Parsed = struct {
    source: []const u8,
    file_name: []const u8,
    lexed: zx.syntax.Lexed,
    ast: zx.ast.Program,
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { parsed: Parsed, diagnostic: zx.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub const ModuleResult = @import("module_result.zig").Result;
const Mode = enum { native, analysis, format };

pub fn parse(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!Result {
    var scratch = zx.Arena.init(Retention.scratch_backing);

    defer scratch.deinit();

    const result = try parseWithMode(.native, allocator, &scratch, source, file_name);

    return result.native;
}

pub fn parseModule(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!ModuleResult {
    var scratch = zx.Arena.init(Retention.scratch_backing);

    defer scratch.deinit();

    return parseWithMode(.format, allocator, &scratch, source, file_name);
}

pub fn parseAnalysisModule(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!ModuleResult {
    var scratch = zx.Arena.init(Retention.scratch_backing);

    defer scratch.deinit();

    return parseAnalysisModuleIn(allocator, &scratch, source, file_name);
}

/// Parses with the generated parser's working memory in `scratch`, which is reset afterwards but keeps its pages, so a
/// thread parsing module after module reuses them instead of mapping and faulting fresh ones.
pub fn parseAnalysisModuleIn(allocator: std.mem.Allocator, scratch: *zx.Arena, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!ModuleResult {
    return parseWithMode(.analysis, allocator, scratch, source, file_name);
}

const scratch_limit = 16 << 20;

fn parseWithMode(comptime mode: Mode, allocator: std.mem.Allocator, scratch: *zx.Arena, source: []const u8, file_name: []const u8) std.mem.Allocator.Error!ModuleResult {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var reporter: zx.Reporter = .{};
    const owned_source = try arena.allocator().dupe(u8, source);
    const owned_name = try arena.allocator().dupe(u8, file_name);

    if (@import("parser_options").generated_parser) {
        const generated = @import("generated_parser");

        defer scratch.reset(scratch_limit);

        const output = generated.executeIn(scratch.allocator(), &.{
            .source = owned_source,
            .omit_tokens = mode == .analysis,
            .omit_comments = false,
        }) catch |err| {
            const issue = try Diagnostics.generatedFailure(arena.allocator(), "parser", err);

            return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = issue } } };
        };

        if (output.diagnostic) |issue| {
            const published = try Diagnostics.publish(arena.allocator(), issue);

            return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = published } } };
        }

        if (mode != .native) {
            const retained = try Retention.retain(@import("generated_program_retention_size"), allocator, output);

            return .{ .indexed = .{
                .arena = arena,
                .syntax_arena = retained.arena,
                .source = owned_source,
                .file_name = owned_name,
                .output = retained.output,
            } };
        }

        const tree = try NativeTree.convert(arena.allocator(), owned_source, output);
        const tokens = try NativeTree.lexed(arena.allocator(), output);

        return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{ .source = owned_source, .file_name = owned_name, .lexed = tokens, .ast = tree } } } };
    }

    const lexed = lex(arena.allocator(), owned_source, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } } };
    };

    var parser = Parser{ .allocator = arena.allocator(), .source = owned_source, .tokens = lexed.tokens, .reporter = &reporter };

    const tree = parser.program() catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } } };
    };

    return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{ .source = owned_source, .file_name = owned_name, .lexed = lexed, .ast = tree } } } };
}

pub const Diagnostics = struct {
    pub fn publish(allocator: std.mem.Allocator, issue: anytype) std.mem.Allocator.Error!zx.Diagnostic {
        return .{
            .code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable,
            .span = .{ .start = @intCast(issue.start), .end = @intCast(issue.end) },
            .message = try allocator.dupe(u8, issue.message),
        };
    }
    pub fn report(allocator: std.mem.Allocator, reporter: *zx.Reporter, issue: anytype) zx.Error {
        const saved = try publish(allocator, issue);

        return reporter.fail(saved.code, saved.span, saved.message);
    }
    pub fn generatedFailure(allocator: std.mem.Allocator, comptime stage: []const u8, err: anyerror) std.mem.Allocator.Error!zx.Diagnostic {
        return switch (err) {
            error.OutOfMemory, error.Overflow => error.OutOfMemory,
            else => .{
                .code = .contract,
                .span = .{ .start = 0, .end = 0 },
                .message = try std.fmt.allocPrint(allocator, "internal compiler error: generated " ++ stage ++ " failed with {s}", .{@errorName(err)}),
            },
        };
    }
};

pub const NativeTree = struct {
    pub fn convert(allocator: std.mem.Allocator, source: []const u8, output: anytype) !zx.ast.Program {
        const program = output;
        const context = try convertTables(allocator, source, program);
        const header = @import("syntax/header.zig").View(@TypeOf(program)){ .source = source, .storage = program };
        const imports = try allocator.alloc(zx.ast.Import, program.imports.len);

        for (program.imports, imports) |item, *value| {
            const names = try allocator.alloc(zx.ast.Name, @intCast(item.count));

            for (names, program.import_names[@intCast(item.first)..][0..names.len]) |*name, position| name.* = context.name(position);

            const sources = try allocator.alloc(zx.ast.Name, names.len);

            for (sources, program.import_sources[@intCast(item.first)..][0..sources.len]) |*name, position| name.* = context.name(position);

            value.* = .{
                .exported = item.exported,
                .wildcard = item.wildcard,
                .source_names = sources,
                .kind = switch (item.kind) {
                    .Function => .function,
                    .Enumeration => .enumeration,
                    .TypeOnly => .type_only,
                },
                .names = names,
                .path = source[@intCast(item.path.start + 1)..@intCast(item.path.end - 1)],
                .span = Context.span(item.span),
            };
        }

        const declarations = try allocator.alloc(zx.ast.Declaration, program.declarations.len);

        for (program.declarations, declarations) |item, *value| {
            const declared_type = if (item.enumeration) blk: {
                const names = try allocator.alloc(zx.ast.Name, @intCast(item.count));

                for (names, program.members[@intCast(item.first)..][0..names.len]) |*name, position| name.* = context.name(position);

                const enumeration = try allocator.create(zx.ast.Type);

                enumeration.* = .{ .enumeration = names };

                break :blk enumeration;
            } else context.typeValue(item.value);

            value.* = .{ .name = context.name(item.name), .span = Context.span(item.span), .value = declared_type };
        }

        const contracts = try allocator.alloc(zx.ast.Contract, program.contracts.len);
        const constants = try allocator.alloc(zx.ast.Constant, program.constants.len);

        for (program.constants, constants) |item, *value| {
            const constant = try convertTables(allocator, source, item);

            value.* = .{
                .name = constant.name(item.name),
                .annotation = constant.typeValue(item.annotation),
                .value = constant.expression(item.value),
                .span = Context.span(item.span),
            };
        }

        for (program.contracts, contracts) |item, *value| value.* = .{
            .kind = if (item.ensures) .ensures else .requires,
            .predicate = context.expression(item.predicate),
            .span = Context.span(item.span),
        };

        return .{
            .imports = imports,
            .declarations = declarations,
            .constants = constants,
            .contracts = contracts,
            .has_store = program.has_store,
            .function_name = header.functionName(),
            .function_start = @intCast(program.function_start),
            .body = if (program.body) |index| context.block(index) else null,
        };
    }
    pub fn lexed(allocator: std.mem.Allocator, input: anytype) !zx.syntax.Lexed {
        const tokens = try allocator.alloc(zx.syntax.Token, input.tokens.len);
        const comments = try allocator.alloc(zx.Span, input.comments.len);

        for (input.tokens, tokens) |token, *item| item.* = .{
            .kind = switch (token.kind) {
                .Identifier => .identifier,
                .Keyword => .keyword,
                .Number => .number,
                .String => .string,
                .Template => .template,
                .Punctuation => .punctuation,
                .Eof => .eof,
            },
            .span = Context.span(token.span),
        };

        for (input.comments, comments) |span, *item| item.* = Context.span(span);

        return .{ .tokens = tokens, .comments = comments };
    }
    pub fn expression(allocator: std.mem.Allocator, source: []const u8, output: anytype) !*const zx.ast.Expression {
        const context = try convertTables(allocator, source, output);

        return context.expression(output.result);
    }
    pub const Context = struct {
        fn init(allocator: std.mem.Allocator, source: []const u8, tables: anytype) !Tables(@TypeOf(tables)) {
            return .{
                .allocator = allocator,
                .source = source,
                .tables = tables,
                .types = try allocator.alloc(zx.ast.Type, tables.types.nodes.len),
                .expressions = try allocator.alloc(zx.ast.Expression, tables.expressions.nodes.len),
                .blocks = try allocator.alloc(zx.ast.Block, tables.blocks.blocks.len),
                .patterns = try allocator.alloc(zx.ast.BindingPattern, tables.blocks.names.len),
            };
        }
        fn Tables(comptime Storage: type) type {
            return struct {
                allocator: std.mem.Allocator,
                source: []const u8,
                tables: Storage,
                types: []zx.ast.Type,
                expressions: []zx.ast.Expression,
                blocks: []zx.ast.Block,
                patterns: []zx.ast.BindingPattern,
                pub fn text(self: @This(), value: anytype) []const u8 {
                    return self.source[@intCast(value.start)..@intCast(value.end)];
                }
                pub fn name(self: @This(), value: anytype) zx.ast.Name {
                    return .{ .text = self.text(value), .span = span(value) };
                }
                pub fn expression(self: @This(), index: u64) *const zx.ast.Expression {
                    return &self.expressions[@intCast(index)];
                }
                pub fn typeValue(self: @This(), index: u64) *const zx.ast.Type {
                    return &self.types[@intCast(index)];
                }
                pub fn block(self: @This(), index: u64) zx.ast.Block {
                    return self.blocks[@intCast(index)];
                }
            };
        }
        pub fn span(value: anytype) zx.Span {
            return .{ .start = @intCast(value.start), .end = @intCast(value.end) };
        }

        pub const operator = @import("module_result.zig").IndexedSyntax.BinaryOperator.get;
    };
    fn fillTypes(context: anytype) !void {
        const tree = context.tables.types;
        const order = context.tables.type_order;
        const fields_start = tree.nodes.len;
        const items_start = fields_start + tree.fields.len;

        for (tree.nodes, context.types, order[0..fields_start]) |node, *value, first| {
            value.* = switch (node.kind) {
                .Named => .{ .named = context.name(node.name) },
                .Optional => .{ .optional = context.typeValue(node.child) },
                .List => .{ .list = context.typeValue(node.child) },
                .Application => .{ .application = .{ .name = context.name(node.name), .argument = context.typeValue(node.child) } },
                .Intersection => .{ .intersection = .{ .left = context.typeValue(node.child), .right = context.typeValue(node.head), .span = .{ .start = @intCast(node.name.start), .end = @intCast(node.name.end) } } },
                .Selection => blk: {
                    const keys = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
                    var head = first;

                    for (keys) |*key| {
                        const index: usize = @intCast(head - 1);
                        const edge = tree.items[index];
                        key.* = context.name(tree.nodes[@intCast(edge.value)].name);
                        head = order[items_start + index];
                    }

                    break :blk .{ .selection = .{ .name = context.name(node.name), .base = context.typeValue(node.child), .keys = keys } };
                },
                .Group => unreachable,
                .Object => blk: {
                    const fields = try context.allocator.alloc(zx.ast.TypeField, @intCast(node.count));
                    var head = first;

                    for (fields) |*field| {
                        const index: usize = @intCast(head - 1);
                        const edge = tree.fields[index];
                        field.* = .{ .name = context.name(edge.name), .value = context.typeValue(edge.value) };
                        head = order[fields_start + index];
                    }

                    break :blk .{ .object = fields };
                },
                .Tuple => blk: {
                    const items = try context.allocator.alloc(*const zx.ast.Type, @intCast(node.count));
                    var head = first;

                    for (items) |*item| {
                        const index: usize = @intCast(head - 1);
                        const edge = tree.items[index];
                        item.* = context.typeValue(edge.value);
                        head = order[items_start + index];
                    }

                    break :blk .{ .tuple = items };
                },
            };
        }
    }
    fn convertTables(allocator: std.mem.Allocator, source: []const u8, tables: anytype) !Context.Tables(@TypeOf(tables)) {
        const context = try Context.init(allocator, source, tables);

        try fillTypes(context);
        try BlockAdapter.fill(context);
        try ExpressionAdapter.fill(context);

        return context;
    }
    const ExpressionAdapter = struct {
        pub fn fill(context: anytype) !void {
            const tree = context.tables.expressions;

            for (tree.nodes, context.expressions) |node, *value| {
                value.* = .{ .span = Context.span(node.span), .depth = @intCast(node.depth), .condition_list = node.condition_list, .condition_terms = @intCast(node.condition_terms), .value = switch (node.kind) {
                    .Number => .{ .number = context.text(node.name) },
                    .String => .{ .string = context.text(node.name) },
                    .Boolean => .{ .boolean = node.flag },
                    .Null => .null_value,
                    .Identifier => .{ .identifier = context.name(node.name) },
                    .Field => .{ .field = .{ .target = context.expression(node.first), .name = context.name(node.name) } },
                    .Index => .{ .index = .{ .target = context.expression(node.first), .index = context.expression(node.second) } },
                    .List => .{ .list = try arguments(context, node) },
                    .Call => .{ .call = .{ .callee = context.expression(node.first), .arguments = try arguments(context, node), .type_argument = if (node.type_argument == 0) null else context.typeValue(node.type_argument - 1) } },
                    .Lambda => .{ .lambda = .{ .parameters = try parameters(context, node), .body = context.expression(node.first) } },
                    .Capture => .{ .capture = context.expression(node.first) },
                    .Async => .{ .task = context.expression(node.first) },
                    .Await => .{ .await_task = context.expression(node.first) },
                    .Cancel => .{ .cancel_task = context.expression(node.first) },
                    .StateBlock => .{ .state_block = context.block(node.first) },
                    .Template => .{ .template = try parts(context, node) },
                    .Unary => .{ .unary = .{ .operator = if (node.flag) .negate else .not, .operand = context.expression(node.first) } },
                    .Binary => .{ .binary = .{ .operator = Context.operator(node.operator), .left = context.expression(node.first), .right = context.expression(node.second) } },
                    .Pipeline => .{ .pipeline = .{ .input = context.expression(node.first), .stage = context.expression(node.second) } },
                    .Conditional => .{ .conditional = .{ .condition = context.expression(node.first), .yes = context.expression(node.second), .no = context.expression(node.third) } },
                    .Match => .{ .match_expr = .{ .subject = if (node.first == 0) null else context.expression(node.first - 1), .arms = try arms(context, node), .fallback = context.expression(node.second) } },
                    .Object => .{ .object = try fields(context, node) },
                } };
            }
        }
        fn arguments(context: anytype, node: anytype) ![]*const zx.ast.Expression {
            const values = try context.allocator.alloc(*const zx.ast.Expression, @intCast(node.count));
            var head = node.head;
            var remaining = values.len;

            while (remaining != 0) {
                remaining -= 1;
                const edge = context.tables.expressions.items[@intCast(head - 1)];
                values[remaining] = context.expression(edge.value);
                head = edge.previous;
            }

            return values;
        }
        fn parameters(context: anytype, node: anytype) ![]zx.ast.Name {
            const values = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
            var head = node.head;
            var remaining = values.len;

            while (remaining != 0) {
                remaining -= 1;
                const edge = context.tables.expressions.parameters[@intCast(head - 1)];
                values[remaining] = context.name(edge.name);
                head = edge.previous;
            }

            return values;
        }
        fn parts(context: anytype, node: anytype) ![]zx.ast.TemplatePart {
            const values = try context.allocator.alloc(zx.ast.TemplatePart, @intCast(node.count));
            var head = node.head;
            var remaining = values.len;

            while (remaining != 0) {
                remaining -= 1;
                const edge = context.tables.expressions.parts[@intCast(head - 1)];
                values[remaining] = if (edge.expression) .{ .expression = context.expression(edge.value) } else .{ .text = context.text(edge.span) };
                head = edge.previous;
            }

            return values;
        }
        fn arms(context: anytype, node: anytype) ![]zx.ast.MatchArm {
            const values = try context.allocator.alloc(zx.ast.MatchArm, @intCast(node.count));
            var head = node.head;
            var remaining = values.len;

            while (remaining != 0) {
                remaining -= 1;
                const edge = context.tables.expressions.arms[@intCast(head - 1)];
                values[remaining] = .{ .condition = context.expression(edge.condition), .result = context.expression(edge.result) };
                head = edge.previous;
            }

            return values;
        }
        fn fields(context: anytype, node: anytype) ![]zx.ast.Field {
            const values = try context.allocator.alloc(zx.ast.Field, @intCast(node.count));
            var head = node.head;
            var remaining = values.len;

            while (remaining != 0) {
                remaining -= 1;
                const edge = context.tables.expressions.fields[@intCast(head - 1)];
                values[remaining] = .{ .name = if (edge.spread) .{ .text = "", .span = Context.span(edge.name) } else context.name(edge.name), .value = context.expression(edge.value), .spread = edge.spread };
                head = edge.previous;
            }

            return values;
        }
    };
    const BlockAdapter = struct {
        pub fn fill(context: anytype) !void {
            const tree = context.tables.blocks;

            try fillPatterns(context);

            for (tree.blocks, context.blocks) |node, *value| {
                const statements = try context.allocator.alloc(zx.ast.Statement, @intCast(node.count));
                var head = node.head;
                var remaining = statements.len;

                while (remaining != 0) {
                    remaining -= 1;
                    const edge = tree.items[@intCast(head - 1)];
                    statements[remaining] = try statement(context, edge.value);
                    head = edge.previous;
                }

                value.* = .{ .span = Context.span(node.span), .statements = statements };
            }
        }
        fn statement(context: anytype, index: u64) !zx.ast.Statement {
            const tree = context.tables.blocks;
            const node = tree.statements[@intCast(index)];

            return .{ .span = Context.span(node.span), .value = switch (node.kind) {
                .Constant => .{ .constant = .{ .name = context.name(node.name), .annotation = if (node.annotation == 0) null else context.typeValue(node.annotation - 1), .value = context.expression(node.first) } },
                .Destructure => blk: {
                    const names = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
                    var head = node.head;
                    var remaining = names.len;

                    while (remaining != 0) {
                        remaining -= 1;
                        const edge = tree.names[@intCast(head - 1)];

                        names[remaining] = if (edge.kind == .Hole)
                            .{ .text = "_", .span = Context.span(if (node.second == 0) edge.span else tree.names[@intCast(node.second - 1)].span) }

                        else
                            context.name(edge.span);

                        head = edge.previous;
                    }

                    break :blk .{ .destructure = .{ .names = names, .pattern = if (node.second == 0) null else &context.patterns[@intCast(node.second - 1)], .value = context.expression(node.first) } };
                },
                .Result => .{ .result = if (node.first == 0) null else context.expression(node.first - 1) },
                .Branch => .{ .branch = .{ .condition = context.expression(node.first), .yes = context.block(node.second), .no = if (node.third == 0) null else context.block(node.third - 1) } },
                .Switch => blk: {
                    const cases = try context.allocator.alloc(zx.ast.SwitchCase, @intCast(node.count));
                    var head = node.head;
                    var remaining = cases.len;

                    while (remaining != 0) {
                        remaining -= 1;
                        const edge = tree.cases[@intCast(head - 1)];
                        cases[remaining] = .{ .value = if (edge.value == 0) null else context.expression(edge.value - 1), .body = context.block(edge.body), .span = Context.span(edge.span) };
                        head = edge.previous;
                    }

                    break :blk .{ .switch_stmt = .{ .subject = context.expression(node.first), .cases = cases } };
                },
                .StoreSet => .{ .store_set = .{ .target = context.expression(node.first), .value = context.expression(node.second) } },
                .Evaluate => .{ .evaluate = context.expression(node.first) },
                .StateUpdate => .{ .state_update = .{ .target = context.expression(node.first), .value = context.expression(node.second), .operator = if (node.operator == .None) null else Context.operator(node.operator) } },
            } };
        }
        fn fillPatterns(context: anytype) !void {
            const nodes = context.tables.blocks.names;

            for (nodes, context.patterns) |node, *target| {
                target.* = .{ .span = Context.span(node.span), .value = switch (node.kind) {
                    .Name => .{ .name = context.name(node.span) },
                    .Hole => .{ .name = .{ .text = "_", .span = Context.span(node.span) } },
                    .Object => value: {
                        const fields = try context.allocator.alloc(zx.ast.BindingField, @intCast(node.count));
                        var remaining = fields.len;
                        var head = node.head;

                        while (remaining != 0) {
                            remaining -= 1;
                            const index: usize = @intCast(head - 1);
                            const child = nodes[index];
                            fields[remaining] = .{ .key = context.name(child.key), .pattern = &context.patterns[index] };
                            head = child.previous;
                        }

                        break :value .{ .object = fields };
                    },
                    .Sequence => value: {
                        const items = try context.allocator.alloc(?*const zx.ast.BindingPattern, @intCast(node.count));
                        var remaining = items.len;
                        var head = node.head;

                        while (remaining != 0) {
                            remaining -= 1;
                            const index: usize = @intCast(head - 1);
                            const child = nodes[index];
                            items[remaining] = if (child.kind == .Hole) null else &context.patterns[index];
                            head = child.previous;
                        }

                        break :value .{ .sequence = items };
                    },
                } };
            }
        }
    };
};

pub const Retention = struct {
    pub fn retain(comptime rule: type, allocator: std.mem.Allocator, syntax: anytype) std.mem.Allocator.Error!struct { arena: zx.Arena, output: @TypeOf(syntax) } {
        const Input = std.meta.Child(rule.Input);
        const Layout = std.meta.Child(@FieldType(Input, "layout"));
        const shape = comptime RetentionLayout.of(Layout, std.meta.Child(@TypeOf(syntax)));
        const input: Input = .{ .syntax = syntax, .layout = &shape };
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const capacity = rule.executeIn(empty.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        var arena = try zx.Arena.initCapacity(allocator, @intCast(capacity));

        errdefer arena.deinit();

        const output = try retainSyntax(arena.allocator(), syntax);

        std.debug.assert(arena.queryCapacity() == capacity);

        return .{ .arena = arena, .output = output };
    }

    /// Scratch backing for generated parser runs. Releasing the arena returns its memory to the heap.
    pub const scratch_backing = std.heap.smp_allocator;
    const Error = std.mem.Allocator.Error;

    fn retainSyntax(allocator: std.mem.Allocator, input: anytype) Error!@TypeOf(input) {
        std.debug.assert(input.diagnostic == null);

        const Syntax = std.meta.Child(@TypeOf(input));
        const output = try allocator.create(Syntax);

        output.* = input.*;

        try retainTables(allocator, output);
        try retainIndices(allocator, output, .{ "tokens", "comments" });

        if (@hasField(Syntax, "constants")) {
            if (input.function_name) |name| output.function_name = try cloneOne(allocator, name);

            try retainIndices(allocator, output, .{
                "imports", "import_names", "import_sources", "declarations", "members", "contracts",
            });

            output.constants = try retainConstants(allocator, input.constants);
        }

        return output;
    }
    fn retainTables(allocator: std.mem.Allocator, syntax: anytype) Error!void {
        inline for (.{ "types", "expressions", "blocks" }) |name| {
            const source = @field(syntax.*, name);
            const Table = std.meta.Child(@TypeOf(source));
            const target = try allocator.create(Table);
            target.* = source.*;

            try retainIndices(allocator, target, @typeInfo(Table).@"struct".field_names);

            @field(syntax.*, name) = target;
        }

        syntax.type_order = try retainRowSlice(allocator, syntax.type_order);
    }

    fn retainIndices(allocator: std.mem.Allocator, target: anytype, comptime fields: anytype) Error!void {
        inline for (fields) |name| {
            @field(target.*, name) = try retainRowSlice(allocator, @field(target.*, name));
        }
    }

    fn retainConstants(allocator: std.mem.Allocator, source: anytype) Error!@TypeOf(source) {
        if (source.len == 0) return &.{};

        const Element = std.meta.Child(@TypeOf(source));
        const Constant = std.meta.Child(Element);
        const pointers = try allocator.alloc(Element, source.len);
        const storage = try allocator.alloc(Constant, source.len);

        for (source, pointers, storage) |item, *pointer, *constant| {
            constant.* = item.*;
            constant.name = try cloneOne(allocator, item.name);
            constant.span = try cloneOne(allocator, item.span);

            try retainTables(allocator, constant);

            pointer.* = constant;
        }

        return pointers;
    }
    fn retainRowSlice(allocator: std.mem.Allocator, list: anytype) Error!@TypeOf(list) {
        if (list.len == 0) return &.{};

        const Element = std.meta.Child(@TypeOf(list));

        if (comptime @typeInfo(Element) != .pointer) return allocator.dupe(Element, list);

        const Row = std.meta.Child(Element);
        const pointers = try allocator.alloc(Element, list.len);
        const storage = try allocator.alloc(Row, list.len);

        for (list, pointers, storage) |source, *pointer, *row| {
            row.* = source.*;
            pointer.* = row;
        }

        inline for (@typeInfo(Row).@"struct".field_names) |field_name| {
            const Field = @FieldType(Row, field_name);

            comptime assertFlatOrSinglePointer(Field);

            if (comptime @typeInfo(Field) == .pointer) {
                const Sub = std.meta.Child(Field);

                comptime assertPlainValue(Sub);

                const nested = try allocator.alloc(Sub, list.len);

                for (storage, nested) |*row, *copy| {
                    copy.* = @field(row.*, field_name).*;

                    @field(row.*, field_name) = copy;
                }
            }
        }

        return pointers;
    }

    fn cloneOne(allocator: std.mem.Allocator, pointer: anytype) Error!@TypeOf(pointer) {
        const copy = try allocator.create(std.meta.Child(@TypeOf(pointer)));

        copy.* = pointer.*;

        return copy;
    }

    fn assertFlatOrSinglePointer(comptime Field: type) void {
        switch (@typeInfo(Field)) {
            .pointer => |info| {
                if (info.size != .one) @compileError("retained row field cannot be a slice or many-pointer");
            },
            .optional => |info| {
                if (@typeInfo(info.child) == .pointer) @compileError("retained row field cannot be an optional pointer");
            },
            else => {},
        }
    }

    fn assertPlainValue(comptime Value: type) void {
        inline for (@typeInfo(Value).@"struct".field_names) |field_name| {
            switch (@typeInfo(@FieldType(Value, field_name))) {
                .pointer, .optional => @compileError("retained sub-row cannot contain pointers or optionals"),
                else => {},
            }
        }
    }

    const RetentionLayout = struct {
        fn of(comptime Layout: type, comptime Syntax: type) Layout {
            @setEvalBranchQuota(20_000);

            var result: Layout = undefined;

            inline for (@typeInfo(Layout).@"struct".field_names) |name| {
                @field(result, name) = if (comptime std.mem.eql(u8, name, "base"))
                    allocation(Syntax) + if (@hasField(Syntax, "function_name"))
                        allocation(std.meta.Child(std.meta.Child(@FieldType(Syntax, "function_name"))))

                    else
                        0

                else if (comptime std.mem.eql(u8, name, "tables"))
                    &tables(std.meta.Child(@FieldType(Layout, name)), Syntax)
                else if (comptime std.mem.eql(u8, name, "constants"))
                    &constantIndex(std.meta.Child(@FieldType(Layout, name)), @FieldType(Syntax, name))
                else
                    &index(std.meta.Child(@FieldType(Layout, name)), @FieldType(Syntax, name));
            }

            return result;
        }
        fn tables(comptime Layout: type, comptime Syntax: type) Layout {
            var result: Layout = undefined;
            var base: u64 = 0;

            result.order = &index(std.meta.Child(@FieldType(Layout, "order")), @FieldType(Syntax, "type_order"));

            inline for (.{ "types", "expressions", "blocks" }) |name| {
                const Table = std.meta.Child(@FieldType(Syntax, name));

                @field(result, name) = &columns(std.meta.Child(@FieldType(Layout, name)), Table);

                base += allocation(Table);
            }

            result.base = base;

            return result;
        }
        fn columns(comptime Layout: type, comptime Table: type) Layout {
            var result: Layout = undefined;

            inline for (@typeInfo(Layout).@"struct".field_names) |name| {
                const Item = std.meta.Child(@FieldType(Layout, name));
                const Slice = @FieldType(Table, name);

                @field(result, name) = &index(Item, Slice);
            }

            return result;
        }
        fn constantIndex(comptime Layout: type, comptime Slice: type) Layout {
            const Element = std.meta.Child(Slice);
            const Constant = std.meta.Child(Element);
            const Span = std.meta.Child(@FieldType(Constant, "span"));

            return .{
                .stride = @sizeOf(Element) + @sizeOf(Constant) + 2 * allocation(Span),
                .padding = (@alignOf(Element) - 1) + (@alignOf(Constant) - 1),
            };
        }
        fn index(comptime Layout: type, comptime Slice: type) Layout {
            const Element = std.meta.Child(Slice);
            var stride: u64 = @sizeOf(Element);
            var padding: u64 = @alignOf(Element) - 1;

            if (comptime @typeInfo(Element) == .pointer) {
                const Row = std.meta.Child(Element);

                stride += @sizeOf(Row);
                padding += @alignOf(Row) - 1;

                inline for (@typeInfo(Row).@"struct".field_names) |field_name| {
                    const Field = @FieldType(Row, field_name);

                    if (comptime @typeInfo(Field) == .pointer) {
                        const Sub = std.meta.Child(Field);
                        stride += @sizeOf(Sub);
                        padding += @alignOf(Sub) - 1;
                    }
                }
            }

            return .{ .stride = stride, .padding = padding };
        }
        fn allocation(comptime Value: type) u64 {
            return @sizeOf(Value) + @alignOf(Value) - 1;
        }
    };
};
