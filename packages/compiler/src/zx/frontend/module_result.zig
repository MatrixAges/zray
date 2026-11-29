const std = @import("std");
const zx = @import("zx");
const lint = @import("lint");
const parser = @import("parse.zig");
pub const indexed_enabled = @import("parser_options").generated_parser;
const Header = zx.syntax.header;

pub fn HeaderView(comptime Storage: type) type {
    return struct {
        const Self = @This();
        source: []const u8,
        storage: Storage,
        pub fn importCount(self: Self) usize {
            return self.storage.imports.len;
        }
        pub fn importBindingCount(self: Self) usize {
            return self.storage.import_names.len;
        }
        pub fn importAt(self: Self, index: usize) Header.Import {
            const item = self.storage.imports[index];

            return .{
                .kind = switch (item.kind) {
                    .Function => .function,
                    .Enumeration => .enumeration,
                    .TypeOnly => .type_only,
                },
                .exported = item.exported,
                .wildcard = item.wildcard,
                .path = self.source[@intCast(item.path.start + 1)..@intCast(item.path.end - 1)],
                .span = Header.span(item.span),
            };
        }

        pub fn importNameCount(self: Self, index: usize) usize {
            return @intCast(self.storage.imports[index].count);
        }
        pub fn importNameAt(self: Self, index: usize, name: usize) zx.ast.Name {
            const first: usize = @intCast(self.storage.imports[index].first);

            return self.named(self.storage.import_names[first + name]);
        }
        pub fn importSourceAt(self: Self, index: usize, name: usize) zx.ast.Name {
            const first: usize = @intCast(self.storage.imports[index].first);

            return self.named(self.storage.import_sources[first + name]);
        }
        pub fn declarationCount(self: Self) usize {
            return self.storage.declarations.len;
        }
        pub fn declarationAt(self: Self, index: usize) Header.Declaration {
            const item = self.storage.declarations[index];

            return .{ .name = self.named(item.name), .span = Header.span(item.span) };
        }
        pub fn constantCount(self: Self) usize {
            return self.storage.constants.len;
        }
        pub fn constantAt(self: Self, index: usize) Header.Declaration {
            const item = self.storage.constants[index];

            return .{ .name = self.named(item.name), .span = Header.span(item.span) };
        }
        pub fn functionStart(self: Self) usize {
            return @intCast(self.storage.function_start);
        }
        pub fn functionName(self: Self) ?zx.ast.Name {
            const Value = if (@typeInfo(Storage) == .pointer) @typeInfo(Storage).pointer.child else Storage;

            if (comptime !@hasField(Value, "function_name")) return null;

            return if (self.storage.function_name) |position| self.named(position) else null;
        }

        pub fn hasBody(self: Self) bool {
            return self.storage.body != null;
        }
        fn named(self: Self, position: anytype) zx.ast.Name {
            const span = Header.span(position);

            return .{ .text = self.source[span.start..span.end], .span = span };
        }
    };
}

pub const Indexed = if (indexed_enabled) struct {
    arena: std.heap.ArenaAllocator,
    syntax_arena: zx.Arena,
    source: []const u8,
    file_name: []const u8,
    output: @import("generated_parser").Output,
    pub fn header(self: *const @This()) HeaderView(@import("generated_parser").Output) {
        return .{ .source = self.source, .storage = self.output };
    }
} else void;

pub const Result = union(enum) {
    const Self = @This();

    native: parser.Result,
    indexed: Indexed,
    pub fn queryCapacity(self: *const Self) usize {
        return switch (self.*) {
            .native => |*result| result.arena.queryCapacity(),
            .indexed => |*result| if (indexed_enabled) result.arena.queryCapacity() + result.syntax_arena.queryCapacity() else unreachable,
        };
    }

    pub fn deinit(self: *Self) void {
        switch (self.*) {
            .native => |*result| result.deinit(),
            .indexed => |*result| if (indexed_enabled) {
                result.syntax_arena.deinit();
                result.arena.deinit();
            } else unreachable,
        }

        self.* = undefined;
    }

    pub fn diagnostic(self: *const Self) ?zx.Diagnostic {
        return switch (self.*) {
            .native => |result| if (result.value == .diagnostic) result.value.diagnostic else null,
            .indexed => null,
        };
    }

    /// The source text the result was parsed from; a result keeps its own copy unless parsing failed.
    pub fn text(self: *const Self) ?[]const u8 {
        return switch (self.*) {
            .native => |result| if (result.value == .diagnostic) null else result.value.parsed.source,
            .indexed => |result| if (indexed_enabled) result.source else unreachable,
        };
    }
    /// Where the default function's body block opens, when the module parsed and has one.
    pub fn bodyStart(self: *const Self) ?usize {
        return switch (self.*) {
            .native => |result| if (result.value == .diagnostic) null else if (result.value.parsed.ast.body) |body| body.span.start else null,
            .indexed => |*result| if (indexed_enabled) block: {
                const body = result.output.body orelse break :block null;

                break :block @intCast(result.output.blocks.blocks[@intCast(body)].span.start);
            } else unreachable,
        };
    }

    pub fn metadata(self: *const Self) struct { has_store: bool, function_start: usize } {
        return switch (self.*) {
            .native => |result| .{ .has_store = result.value.parsed.ast.has_store, .function_start = result.value.parsed.ast.function_start },
            .indexed => |result| if (indexed_enabled) .{ .has_store = result.output.has_store, .function_start = @intCast(result.output.function_start) } else unreachable,
        };
    }

    pub fn checkBarrel(self: *const Self) ?zx.Diagnostic {
        return switch (self.*) {
            .native => |result| block: {
                const program = result.value.parsed.ast;

                break :block lint.source.checkBarrel(zx.syntax.header.Native{ .program = program }, program.has_store);
            },
            .indexed => |*result| if (indexed_enabled) lint.source.checkBarrel(result.header(), result.output.has_store) else unreachable,
        };
    }
    pub fn check(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!?zx.Diagnostic {
        if (self.diagnostic()) |issue| return issue;

        return switch (self.*) {
            .native => |result| lint.source.check(allocator, .{
                .source = result.value.parsed.source,
                .comments = result.value.parsed.lexed.comments,
                .program = result.value.parsed.ast,
            }),
            .indexed => |result| if (indexed_enabled) block: {
                const header = result.header();

                if (result.output.body == null and result.output.contracts.len == 0) break :block try lint.source.checkHeader(allocator, result.source, result.output.comments, header);

                var scratch = std.heap.ArenaAllocator.init(allocator);

                defer scratch.deinit();

                const View = IndexedSyntax.View(@TypeOf(result.output));
                const view = try View.init(scratch.allocator(), result.source, result.output);
                const program = view.program();

                break :block try lint.source.checkView(allocator, result.source, result.output.comments, header, program.contracts, program.body);
            } else unreachable,
        };
    }
    pub fn format(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        if (indexed_enabled and self.* == .indexed and self.indexed.output.tokens.len == 0) {
            var parsed = try parser.parseModule(allocator, self.indexed.source, self.indexed.file_name);

            defer parsed.deinit();

            return parsed.format(allocator);
        }

        const structured = try self.structure(allocator);

        defer allocator.free(structured);

        if (std.mem.eql(u8, self.text().?, structured)) return self.formatSpacing(allocator);

        const file_name = switch (self.*) {
            .native => |result| result.value.parsed.file_name,
            .indexed => |result| if (indexed_enabled) result.file_name else unreachable,
        };

        var parsed = try parser.parseModule(allocator, structured, file_name);

        defer parsed.deinit();
        std.debug.assert(parsed.diagnostic() == null);

        return parsed.formatSpacing(allocator);
    }
    fn structure(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const projection = switch (self.*) {
            .native => |result| try Layout.native(arena.allocator(), result.value.parsed),
            .indexed => |result| if (indexed_enabled) try Layout.indexed(arena.allocator(), result.source, result.output) else unreachable,
        };

        return lint.layout.format(allocator, self.text().?, &projection, lint.layout.use_default_width, 0);
    }
    fn formatSpacing(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        return switch (self.*) {
            .native => |result| lint.source.format(allocator, .{
                .source = result.value.parsed.source,
                .comments = result.value.parsed.lexed.comments,
                .program = result.value.parsed.ast,
            }),
            .indexed => |result| if (indexed_enabled) block: {
                var scratch = std.heap.ArenaAllocator.init(allocator);

                defer scratch.deinit();

                const View = IndexedSyntax.View(@TypeOf(result.output));
                const view = try View.init(scratch.allocator(), result.source, result.output);

                break :block try lint.source.formatView(allocator, result.source, result.output.comments, result.header(), view.program().body);
            } else unreachable,
        };
    }
};

pub const Layout = struct {
    const syntax = zx.syntax.borrow;
    const Projection = lint.layout.Projection;

    pub fn native(allocator: std.mem.Allocator, parsed: parser.Parsed) std.mem.Allocator.Error!Projection {
        var result = try Projection.init(allocator, parsed.source, parsed.lexed.tokens, parsed.lexed.comments);

        for (parsed.ast.imports) |item| result.excludeRange(item.span);

        for (parsed.ast.declarations) |item| {
            result.boundary(item.span.start);

            if (item.value.* == .enumeration) result.multilineEnding(item.span.end);
        }

        for (parsed.ast.constants) |item| {
            result.boundary(item.span.start);
            expression(&result, item.value);
        }

        for (parsed.ast.contracts) |item| expression(&result, item.predicate);

        if (parsed.ast.body) |value| {
            result.boundary(parsed.ast.function_start);
            block(&result, value);
        }

        return result;
    }
    pub fn indexed(allocator: std.mem.Allocator, source: []const u8, output: anytype) std.mem.Allocator.Error!Projection {
        var result = try Projection.init(allocator, source, output.tokens, output.comments);
        const layout = try IndexedSyntax.project(allocator, output, true);

        for (layout.marks) |mark| {
            const span = zx.syntax.header.span(mark.span);

            switch (mark.kind) {
                .Import => result.excludeRange(span),
                .Boundary => result.boundary(span.start),
                .Enumeration => result.multilineEnding(span.end),
                .BlockOpen => result.excludeStart(span.start, true),
                .ObjectPattern => result.excludeStart(span.start, false),
                .BlockClose => result.excludeEnding(span.end, true),
                .MatchClose => result.excludeEnding(span.end, false),
                .Condition => result.condition(span),
                .List => result.list(span.start, @intCast(mark.count)),
            }
        }

        return result;
    }
    fn block(result: *Projection, value: anytype) void {
        result.excludeStart(value.span.start, true);

        for (0..value.statements.len) |index| {
            const statement = syntax.item(value.statements, index);

            result.boundary(statement.span.start);

            switch (statement.value) {
                .constant => |item| expression(result, item.value),
                .destructure => |item| {
                    expression(result, item.value);

                    if (item.pattern) |pattern| bindingPattern(result, pattern);
                },
                .result => |item| if (item) |child| expression(result, child),
                .evaluate => |item| expression(result, item),
                .state_update => |item| {
                    expression(result, item.target);
                    expression(result, item.value);
                },
                .store_set => |item| {
                    expression(result, item.target);
                    expression(result, item.value);
                },
                .branch => |item| {
                    expression(result, item.condition);
                    block(result, item.yes);
                    if (item.no) |child| block(result, child);
                },
                .switch_stmt => |item| {
                    result.excludeEnding(statement.span.end, true);
                    expression(result, item.subject);

                    for (0..item.cases.len) |row| {
                        const case = syntax.item(item.cases, row);

                        if (case.value) |child| expression(result, child);

                        block(result, case.body);
                    }
                },
            }
        }
    }

    pub fn expression(result: *Projection, value: anytype) void {
        if (value.condition_list) result.condition(value.span);

        switch (syntax.value(value)) {
            .field => |item| expression(result, item.target),
            .index => |item| {
                result.excludeEnding(value.span.end, true);
                expression(result, item.target);
                expression(result, item.index);
            },
            .capture, .task, .await_task, .cancel_task => |item| expression(result, item),
            .unary => |item| expression(result, item.operand),
            .binary => |item| {
                expression(result, item.left);
                expression(result, item.right);
            },
            .conditional => |item| {
                expression(result, item.condition);
                expression(result, item.yes);
                expression(result, item.no);
            },
            .pipeline => |item| {
                expression(result, item.input);
                expression(result, item.stage);
            },
            .lambda => |item| expression(result, item.body),
            .state_block => |item| block(result, item),
            .list => |items| {
                result.list(value.span.start, items.len);

                for (0..items.len) |index| expression(result, syntax.item(items, index));
            },
            .object => |items| for (0..items.len) |index| expression(result, syntax.item(items, index).value),
            .call => |item| {
                expression(result, item.callee);

                for (0..item.arguments.len) |index| expression(result, syntax.item(item.arguments, index));
            },
            .match_expr => |item| {
                result.excludeEnding(value.span.end, false);

                if (item.subject) |child| expression(result, child);

                for (0..item.arms.len) |index| {
                    const arm = syntax.item(item.arms, index);

                    expression(result, arm.condition);
                    expression(result, arm.result);
                }

                expression(result, item.fallback);
            },
            else => {},
        }
    }

    fn bindingPattern(result: *Projection, pattern: anytype) void {
        if (syntax.bindingKind(pattern) == .object) result.excludeStart(pattern.span.start, false);

        for (0..syntax.bindingCount(pattern)) |index| {
            if (syntax.bindingChild(pattern, index)) |child| bindingPattern(result, child);
        }
    }
};

pub const IndexedSyntax = struct {
    const operator = BinaryOperator;
    const build = @import("generated_syntax_order_build");

    const Order = struct {
        expressions: []const u64 = &.{},
        blocks: []const u64 = &.{},
        statements: []const u64 = &.{},
        patterns: []const u64 = &.{},
        edges: []const u64 = &.{},
    };
    pub fn retainOrder(allocator: std.mem.Allocator, storage: anytype) std.mem.Allocator.Error![]const u64 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var scratch: [2048]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch, arena.allocator());
        const result = try project(fallback.allocator(), storage, false);

        return allocator.dupe(u64, result.words);
    }
    fn project(allocator: std.mem.Allocator, storage: anytype, comptime formatting: bool) std.mem.Allocator.Error!build.Output {
        const Input = std.meta.Child(build.Input);
        const Trees = std.meta.Child(@FieldType(Input, "trees"));
        const HeaderLayout = std.meta.Child(@typeInfo(@FieldType(Input, "header")).optional.child);

        const input: Input = .{
            .trees = &.{
                .expressions = zx.columns.pointer(@FieldType(Trees, "expressions"), storage.expressions),
                .blocks = zx.columns.pointer(@FieldType(Trees, "blocks"), storage.blocks),
            },
            .header = if (formatting) &.{
                .imports = zx.columns.slice(@FieldType(HeaderLayout, "imports"), storage.imports),
                .declarations = zx.columns.slice(@FieldType(HeaderLayout, "declarations"), storage.declarations),
                .constants = zx.columns.slice(@FieldType(HeaderLayout, "constants"), storage.constants),
                .body = storage.body,
                .function_start = storage.function_start,
            } else null,
        };

        return build.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };
    }

    pub fn View(comptime Storage: type) type {
        return struct {
            const Self = @This();
            pub const TypeView = @import("type_views").Indexed(Storage);
            pub const Model = SyntaxModel(Self);
            source: []const u8,
            storage: Storage,
            order: Order,
            types: TypeView,
            pub fn init(allocator: std.mem.Allocator, source: []const u8, storage: Storage) std.mem.Allocator.Error!Self {
                return fromOrder(source, storage, try retainOrder(allocator, storage));
            }
            pub fn fromOrder(source: []const u8, storage: Storage, words: []const u64) Self {
                return .{
                    .source = source,
                    .storage = storage,
                    .order = borrowOrder(storage, words),
                    .types = .{
                        .source = source,
                        .storage = storage,
                    },
                };
            }
            pub fn program(self: *const Self) Model.Program {
                return .{
                    .body = if (self.storage.body) |index| self.block(index) else null,
                    .contracts = .{ .context = self, .first = 0, .len = self.storage.contracts.len },
                    .has_store = self.storage.has_store,
                    .function_name = (HeaderView(Storage){ .source = self.source, .storage = self.storage }).functionName(),
                };
            }
            pub fn expression(self: *const Self, index: u64) Model.Expression {
                const id: usize = @intCast(index);

                return .{ .context = self, .index = id, .span = Header.span(self.storage.expressions.nodes[id].span), .condition_list = self.storage.expressions.nodes[id].condition_list, .condition_terms = @intCast(self.storage.expressions.nodes[id].condition_terms) };
            }
            pub fn block(self: *const Self, index: u64) Model.Block {
                const id: usize = @intCast(index);
                const node = self.storage.blocks.blocks[id];

                return .{
                    .span = Header.span(node.span),
                    .statements = .{ .context = self, .first = if (node.count == 0) 0 else @intCast(self.order.blocks[id]), .len = @intCast(node.count) },
                };
            }
            pub fn typeValue(self: *const Self, index: u64) Model.Type {
                return .{ .view = &self.types, .ref = .{ .node = @intCast(index) } };
            }
            pub fn text(self: *const Self, span: anytype) []const u8 {
                return self.source[@intCast(span.start)..@intCast(span.end)];
            }
            pub fn name(self: *const Self, span: anytype) zx.ast.Name {
                return .{ .text = self.text(span), .span = Header.span(span) };
            }
        };
    }
    fn borrowOrder(storage: anytype, words: []const u64) Order {
        if (words.len == 0) return .{};

        const blocks = storage.expressions.nodes.len;
        const statements = blocks + storage.blocks.blocks.len;
        const patterns = statements + storage.blocks.statements.len;
        const edges = patterns + storage.blocks.names.len;

        return .{
            .expressions = words[0..blocks],
            .blocks = words[blocks..statements],
            .statements = words[statements..patterns],
            .patterns = words[patterns..edges],
            .edges = words[edges..],
        };
    }

    const Kind = enum { arguments, fields, parameters, parts, arms, statements, names, cases, contracts };

    fn SyntaxModel(comptime Context: type) type {
        return struct {
            pub const Type = struct { view: *const Context.TypeView, ref: Context.TypeView.Ref };

            pub const Expression = struct {
                context: *const Context,
                index: usize,
                span: zx.Span,
                condition_list: bool,
                condition_terms: u16,
                pub const Value = union(enum) {
                    number: []const u8,
                    string: []const u8,
                    boolean: bool,
                    null_value,
                    capture: Expression,
                    task: Expression,
                    await_task: Expression,
                    cancel_task: Expression,
                    identifier: zx.ast.Name,
                    field: struct { target: Expression, name: zx.ast.Name },
                    index: struct { target: Expression, index: Expression },
                    list: Sequence(.arguments),
                    call: struct { callee: Expression, arguments: Sequence(.arguments), type_argument: ?Type },
                    lambda: struct { parameters: Sequence(.parameters), body: Expression },
                    state_block: Block,
                    template: Sequence(.parts),
                    unary: struct { operator: enum { negate, not }, operand: Expression },
                    binary: struct { operator: zx.syntax.Operator, left: Expression, right: Expression },
                    pipeline: struct { input: Expression, stage: Expression },
                    conditional: struct { condition: Expression, yes: Expression, no: Expression },
                    match_expr: struct { subject: ?Expression, arms: Sequence(.arms), fallback: Expression },
                    object: Sequence(.fields),
                };
                pub fn read(self: Expression) Value {
                    return readExpression(self);
                }
            };
            pub const BindingPattern = struct {
                context: *const Context,
                index: usize,
                span: zx.Span,
                pub fn kind(self: @This()) std.meta.Tag(@FieldType(zx.ast.BindingPattern, "value")) {
                    return switch (self.context.storage.blocks.names[self.index].kind) {
                        .Name => .name,
                        .Object => .object,
                        .Sequence => .sequence,
                        .Hole => unreachable,
                    };
                }
                pub fn name(self: @This()) zx.ast.Name {
                    return self.context.name(self.context.storage.blocks.names[self.index].span);
                }
                pub fn count(self: @This()) usize {
                    return @intCast(self.context.storage.blocks.names[self.index].count);
                }
                pub fn child(self: @This(), position: usize) ?@This() {
                    const index = self.childIndex(position);
                    const node = self.context.storage.blocks.names[index];

                    if (node.kind == .Hole) return null;

                    return .{ .context = self.context, .index = index, .span = zx.syntax.header.span(node.span) };
                }
                pub fn key(self: @This(), position: usize) zx.ast.Name {
                    return self.context.name(self.context.storage.blocks.names[self.childIndex(position)].key);
                }
                fn childIndex(self: @This(), position: usize) usize {
                    std.debug.assert(position < self.count());

                    return @intCast(self.context.order.edges[@as(usize, @intCast(self.context.order.patterns[self.index])) + position]);
                }
            };

            pub const Block = struct { span: zx.Span, statements: Sequence(.statements) };

            pub const Statement = struct {
                span: zx.Span,
                value: union(enum) {
                    evaluate: Expression,
                    state_update: struct { target: Expression, value: Expression, operator: ?zx.syntax.Operator },
                    constant: struct { name: zx.ast.Name, annotation: ?Type, value: Expression },
                    destructure: struct { names: Sequence(.names), pattern: ?BindingPattern, value: Expression },
                    branch: struct { condition: Expression, yes: Block, no: ?Block },
                    switch_stmt: struct { subject: Expression, cases: Sequence(.cases) },
                    store_set: struct { target: Expression, value: Expression },
                    result: ?Expression,
                },
            };
            pub const Program = struct {
                body: ?Block,
                contracts: Sequence(.contracts),
                has_store: bool,
                function_name: ?zx.ast.Name = null,
            };
            pub fn Sequence(comptime kind: Kind) type {
                return struct {
                    const Self = @This();
                    context: *const Context,
                    first: usize,
                    len: usize,
                    pub const Item = switch (kind) {
                        .arguments => Expression,
                        .parameters, .names => zx.ast.Name,
                        .fields => struct { name: zx.ast.Name, value: Expression, spread: bool },
                        .parts => union(enum) { text: []const u8, expression: Expression },
                        .arms => struct { condition: Expression, result: Expression },
                        .statements => Statement,
                        .cases => struct { value: ?Expression, body: Block, span: zx.Span },
                        .contracts => struct { kind: zx.syntax.ContractKind, predicate: Expression, span: zx.Span },
                    };
                    pub fn at(self: Self, index: usize) Item {
                        std.debug.assert(index < self.len);

                        return readItem(kind, self, index);
                    }
                };
            }
        };
    }

    fn readExpression(reference: anytype) @TypeOf(reference).Value {
        const context = reference.context;
        const node = context.storage.expressions.nodes[reference.index];

        return switch (node.kind) {
            .Number => .{ .number = context.text(node.name) },
            .String => .{ .string = context.text(node.name) },
            .Boolean => .{ .boolean = node.flag },
            .Null => .null_value,
            .Identifier => .{ .identifier = context.name(node.name) },
            .Field => .{ .field = .{ .target = context.expression(node.first), .name = context.name(node.name) } },
            .Index => .{ .index = .{ .target = context.expression(node.first), .index = context.expression(node.second) } },
            .List => .{ .list = expressionSequence(.arguments, reference, node.count) },
            .Call => .{ .call = .{ .callee = context.expression(node.first), .arguments = expressionSequence(.arguments, reference, node.count), .type_argument = if (node.type_argument == 0) null else context.typeValue(node.type_argument - 1) } },
            .Lambda => .{ .lambda = .{ .parameters = expressionSequence(.parameters, reference, node.count), .body = context.expression(node.first) } },
            .Capture => .{ .capture = context.expression(node.first) },
            .Async => .{ .task = context.expression(node.first) },
            .Await => .{ .await_task = context.expression(node.first) },
            .Cancel => .{ .cancel_task = context.expression(node.first) },
            .StateBlock => .{ .state_block = context.block(node.first) },
            .Template => .{ .template = expressionSequence(.parts, reference, node.count) },
            .Unary => .{ .unary = .{ .operator = if (node.flag) .negate else .not, .operand = context.expression(node.first) } },
            .Binary => .{ .binary = .{ .operator = operator.get(node.operator), .left = context.expression(node.first), .right = context.expression(node.second) } },
            .Pipeline => .{ .pipeline = .{ .input = context.expression(node.first), .stage = context.expression(node.second) } },
            .Conditional => .{ .conditional = .{ .condition = context.expression(node.first), .yes = context.expression(node.second), .no = context.expression(node.third) } },
            .Match => .{ .match_expr = .{ .subject = if (node.first == 0) null else context.expression(node.first - 1), .arms = expressionSequence(.arms, reference, node.count), .fallback = context.expression(node.second) } },
            .Object => .{ .object = expressionSequence(.fields, reference, node.count) },
        };
    }

    fn expressionSequence(comptime kind: Kind, reference: anytype, count: u64) @TypeOf(reference.context.*).Model.Sequence(kind) {
        const first = if (count == 0) 0 else reference.context.order.expressions[reference.index];

        return .{ .context = reference.context, .first = @intCast(first), .len = @intCast(count) };
    }
    fn readItem(comptime kind: Kind, sequence: anytype, index: usize) @TypeOf(sequence).Item {
        const context = sequence.context;

        if (kind == .contracts) {
            const edge = context.storage.contracts[sequence.first + index];

            return .{ .kind = if (edge.ensures) .ensures else .requires, .predicate = context.expression(edge.predicate), .span = Header.span(edge.span) };
        }

        const id: usize = @intCast(context.order.edges[sequence.first + index]);

        return switch (kind) {
            .arguments => context.expression(context.storage.expressions.items[id].value),
            .parameters => context.name(context.storage.expressions.parameters[id].name),
            .names => value: {
                const node = context.storage.blocks.names[id];

                break :value if (node.kind == .Hole) .{ .text = "_", .span = Header.span(node.span) } else context.name(node.span);
            },
            .fields => block: {
                const edge = context.storage.expressions.fields[id];

                break :block .{ .name = if (edge.spread) .{ .text = "", .span = Header.span(edge.name) } else context.name(edge.name), .value = context.expression(edge.value), .spread = edge.spread };
            },
            .parts => block: {
                const edge = context.storage.expressions.parts[id];

                break :block if (edge.expression) .{ .expression = context.expression(edge.value) } else .{ .text = context.text(edge.span) };
            },
            .arms => block: {
                const edge = context.storage.expressions.arms[id];

                break :block .{ .condition = context.expression(edge.condition), .result = context.expression(edge.result) };
            },
            .statements => readStatement(context, @intCast(context.storage.blocks.items[id].value)),
            .cases => block: {
                const edge = context.storage.blocks.cases[id];

                break :block .{ .value = if (edge.value == 0) null else context.expression(edge.value - 1), .body = context.block(edge.body), .span = Header.span(edge.span) };
            },
            .contracts => unreachable,
        };
    }

    fn readStatement(context: anytype, index: usize) @TypeOf(context.*).Model.Statement {
        const node = context.storage.blocks.statements[index];

        return .{ .span = zx.syntax.header.span(node.span), .value = switch (node.kind) {
            .Constant => .{ .constant = .{ .name = context.name(node.name), .annotation = if (node.annotation == 0) null else context.typeValue(node.annotation - 1), .value = context.expression(node.first) } },
            .Destructure => .{ .destructure = .{ .names = .{ .context = context, .first = if (node.count == 0) 0 else @intCast(context.order.statements[index]), .len = @intCast(node.count) }, .pattern = if (node.second == 0) null else .{ .context = context, .index = @intCast(node.second - 1), .span = zx.syntax.header.span(context.storage.blocks.names[@intCast(node.second - 1)].span) }, .value = context.expression(node.first) } },
            .Result => .{ .result = if (node.first == 0) null else context.expression(node.first - 1) },
            .Branch => .{ .branch = .{ .condition = context.expression(node.first), .yes = context.block(node.second), .no = if (node.third == 0) null else context.block(node.third - 1) } },
            .Switch => .{ .switch_stmt = .{ .subject = context.expression(node.first), .cases = .{ .context = context, .first = if (node.count == 0) 0 else @intCast(context.order.statements[index]), .len = @intCast(node.count) } } },
            .StoreSet => .{ .store_set = .{ .target = context.expression(node.first), .value = context.expression(node.second) } },
            .Evaluate => .{ .evaluate = context.expression(node.first) },
            .StateUpdate => .{ .state_update = .{ .target = context.expression(node.first), .value = context.expression(node.second), .operator = if (node.operator == .None) null else operator.get(node.operator) } },
        } };
    }
    pub const BinaryOperator = struct {
        pub fn get(value: anytype) zx.syntax.Operator {
            return switch (value) {
                .Coalesce => .coalesce,
                .Add => .add,
                .Subtract => .subtract,
                .Multiply => .multiply,
                .Divide => .divide,
                .Remainder => .remainder,
                .Equal => .equal,
                .NotEqual => .not_equal,
                .Less => .less,
                .LessEqual => .less_equal,
                .Greater => .greater,
                .GreaterEqual => .greater_equal,
                .And => .logical_and,
                .Or => .logical_or,
                .None, .Pipeline => unreachable,
            };
        }
        pub fn fromNative(comptime Target: type, value: zx.syntax.Operator) Target {
            inline for (std.enums.values(Target)) |candidate| {
                if (comptime candidate == .None or candidate == .Pipeline) continue;
                if (value == comptime get(candidate)) return candidate;
            }

            unreachable;
        }
    };
};

const NativeFormatted = struct { text: []u8, first_change: ?zx.Span };
const NativeFormatResult = union(enum) { source: NativeFormatted, diagnostic: zx.Diagnostic };

pub fn formatNative(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!NativeFormatResult {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var layout: NativeLayout = .{
        .allocator = arena.allocator(),
        .source = source,
        .newline = undefined,
    };

    if (comptime @import("parser_options").generated_parser) {
        const parsed = @import("generated_native_syntax").executeIn(layout.allocator, source) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        const issue = parsed.diagnostic;

        if (issue.message.len != 0) return .{ .diagnostic = .{
            .code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable,
            .span = .{ .start = @intCast(issue.start), .end = @intCast(issue.end) },
            .message = try allocator.dupe(u8, issue.message),
            .message_allocator = allocator,
        } };

        layout.newline = parsed.newline;

        for (parsed.spans) |span| try layout.enumeration(zx.syntax.header.span(span));
    } else {
        layout.newline = if (std.mem.indexOf(u8, source, "\r\n") != null) "\r\n" else "\n";

        var reporter: zx.Reporter = .{};

        const parsed = @import("../modules/declarations.zig").parse(layout.allocator, source, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return .{ .diagnostic = try reporter.diagnostic.?.clone(allocator) };
        };

        for (parsed.types) |declaration| {
            if (declaration.value.* == .enumeration) try layout.enumeration(declaration.span);
        }
    }

    return .{ .source = .{
        .text = try lint.spacing.format(allocator, source, layout.edits.items),
        .first_change = if (layout.edits.items.len == 0) null else layout.edits.items[0].span,
    } };
}

const NativeLayout = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    newline: []const u8,
    edits: std.ArrayList(lint.spacing.Edit) = .empty,
    fn enumeration(self: *NativeLayout, span: zx.Span) std.mem.Allocator.Error!void {
        const text = self.source[span.start..span.end];
        var reporter: zx.Reporter = .{};

        const tokens = @import("lexer").lex(self.allocator, text, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            unreachable;
        };

        var projection = try lint.layout.Projection.init(self.allocator, text, tokens.tokens, tokens.comments);

        projection.multilineEnding(text.len);

        const formatted = try lint.layout.formatWithLineEnding(self.allocator, text, &projection, lint.layout.use_default_width, 0, self.newline);

        if (!std.mem.eql(u8, text, formatted)) try self.edits.append(self.allocator, .{ .span = span, .replacement = formatted });
    }
};
