const std = @import("std");
const zx = @import("zx");
const Header = zx.syntax.header;
const operator = BinaryOperator;

const Order = struct {
    expressions: []const u64 = &.{},
    blocks: []const u64 = &.{},
    statements: []const u64 = &.{},
    patterns: []const u64 = &.{},
    edges: []const u64 = &.{},
};

pub fn retainOrder(allocator: std.mem.Allocator, storage: anytype) std.mem.Allocator.Error![]const u64 {
    const build = @import("generated_syntax_order_build");
    const Trees = std.meta.Child(build.Input);

    const trees: Trees = .{
        .expressions = zx.columns.pointer(@FieldType(Trees, "expressions"), storage.expressions),
        .blocks = zx.columns.pointer(@FieldType(Trees, "blocks"), storage.blocks),
    };

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch: [2048]u8 = undefined;
    var fallback = std.heap.BufferFirstAllocator.init(&scratch, arena.allocator());

    const words = zx.columns.invoke(build.executeValue, fallback.allocator(), &trees) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return allocator.dupe(u64, words);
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
                .function_name = (@import("header.zig").View(Storage){ .source = self.source, .storage = self.storage }).functionName(),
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
