const std = @import("std");
const zx = @import("zx");
const Parser = @import("parser.zig");
const lex = @import("lexer").lex;
const indexed_enabled = @import("parser_options").generated_parser;

pub const Parsed = struct {
    source: []const u8,
    file_name: []const u8,
    lexed: zx.syntax.Lexed,
    ast: zx.ast.Program,
    /// The generated analyzer borrows the original syntax for the lifetime of this result.
    output: if (indexed_enabled) @import("generated_parser").Output else void,
    pub fn header(self: Parsed) zx.syntax.header.Native {
        return .{ .program = self.ast };
    }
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

    if (indexed_enabled) {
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
            const retained = try Retention.retain(@import("generated_program_retention"), allocator, output);

            return .{ .indexed = .{
                .arena = arena,
                .syntax_arena = retained.arena,
                .source = owned_source,
                .file_name = owned_name,
                .output = retained.output,
            } };
        }

        const tree = try NativeTree.convert(arena.allocator(), scratch.allocator(), owned_source, output);
        const tokens = try NativeTree.lexed(arena.allocator(), output);
        const retained = try Retention.copyInto(@import("generated_program_retention"), arena.allocator(), output, false);

        return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{
            .source = owned_source,
            .file_name = owned_name,
            .lexed = tokens,
            .ast = tree,
            .output = retained,
        } } } };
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

    return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = lexed,
        .ast = tree,
        .output = {},
    } } } };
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
    pub fn convert(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, output: anytype) !zx.ast.Program {
        const program = output;
        const context = try convertTables(allocator, scratch, source, program);
        const header = @import("module_result.zig").HeaderView(@TypeOf(program)){ .source = source, .storage = program };
        const imports = try allocator.alloc(zx.ast.Import, program.imports.len);

        for (imports, 0..) |*value, index| {
            const item = header.importAt(index);
            const count = header.importNameCount(index);
            const names = try allocator.alloc(zx.ast.Name, count);
            const sources = try allocator.alloc(zx.ast.Name, count);

            for (names, sources, 0..) |*name, *original, row| {
                name.* = header.importNameAt(index, row);
                original.* = header.importSourceAt(index, row);
            }

            value.* = .{
                .exported = item.exported,
                .wildcard = item.wildcard,
                .source_names = sources,
                .kind = item.kind,
                .names = names,
                .path = item.path,
                .span = item.span,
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
            const constant = try convertTables(allocator, scratch, source, item);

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
    pub fn expression(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, output: anytype) !*const zx.ast.Expression {
        const context = try convertTables(allocator, scratch, source, output);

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
    fn convertTables(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, tables: anytype) !Context.Tables(@TypeOf(tables)) {
        const context = try Context.init(allocator, source, tables);
        const view = try @import("module_result.zig").IndexedSyntax.View(@TypeOf(tables)).init(scratch, source, tables);

        try fillTypes(context);
        try BlockAdapter.fillPatterns(context);

        for (context.blocks, 0..) |*target, index| {
            const block = view.block(index);
            const statements = try allocator.alloc(zx.ast.Statement, block.statements.len);

            for (statements, 0..) |*slot, position| slot.* = try materialize(context, zx.ast.Statement, block.statements.at(position));

            target.* = .{ .span = block.span, .statements = statements };
        }

        for (context.expressions, tables.expressions.nodes, 0..) |*target, row, index| {
            const node = view.expression(index);

            target.* = .{
                .span = node.span,
                .depth = @intCast(row.depth),
                .condition_list = node.condition_list,
                .condition_terms = node.condition_terms,
                .value = try materialize(context, @FieldType(zx.ast.Expression, "value"), node.read()),
            };
        }

        return context;
    }
    fn materialize(context: anytype, comptime Target: type, input: anytype) std.mem.Allocator.Error!Target {
        if (Target == @TypeOf(input)) return input;
        if (Target == *const zx.ast.Expression) return &context.expressions[input.index];
        if (Target == *const zx.ast.Type) return &context.types[input.ref.node];
        if (Target == *const zx.ast.BindingPattern) return &context.patterns[input.index];
        if (Target == zx.ast.Block) return context.blocks[input.index];

        return switch (@typeInfo(Target)) {
            .optional => |info| if (input) |value| try materialize(context, info.child, value) else null,
            .@"enum" => switch (input) { inline else => |value| @field(Target, @tagName(value)) },
            .@"union" => switch (input) { inline else => |value, tag| @unionInit(Target, @tagName(tag), try materialize(context, @FieldType(Target, @tagName(tag)), value)) },
            .@"struct" => value: {
                var result: Target = undefined;

                inline for (@typeInfo(Target).@"struct".field_names) |field| {
                    @field(result, field) = try materialize(context, @FieldType(Target, field), @field(input, field));
                }

                break :value result;
            },
            .pointer => |info| values: {
                const items = try context.allocator.alloc(info.child, input.len);

                for (items, 0..) |*slot, index| slot.* = try materialize(context, info.child, input.at(index));

                break :values items;
            },
            else => unreachable,
        };
    }

    const BlockAdapter = struct {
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
        const Layout = std.meta.Child(@typeInfo(@FieldType(Input, "layout")).optional.child);
        const shape = comptime RetentionLayout.of(Layout, std.meta.Child(@TypeOf(syntax)));
        const source = zx.columns.pointer(@FieldType(Input, "syntax"), syntax);
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const sizing: Input = .{ .syntax = source, .layout = &shape, .keep_lexical = true };
        const measure = zx.columns.invoke(rule.executeValue, empty.allocator(), &sizing) catch |err| return retentionError(err);
        var arena = try zx.Arena.initCapacity(allocator, @intCast(measure.capacity));

        errdefer arena.deinit();

        const output = try copyInto(rule, arena.allocator(), syntax, true);

        return .{ .arena = arena, .output = output };
    }
    pub fn copyInto(comptime rule: type, allocator: std.mem.Allocator, syntax: anytype, keep_lexical: bool) std.mem.Allocator.Error!@TypeOf(syntax) {
        const Input = std.meta.Child(rule.Input);

        const input: Input = .{
            .syntax = zx.columns.pointer(@FieldType(Input, "syntax"), syntax),
            .layout = null,
            .keep_lexical = keep_lexical,
        };

        const result = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| return retentionError(err);
        const Syntax = std.meta.Child(@TypeOf(syntax));
        const output = try allocator.create(Syntax);
        output.* = zx.columns.view(Syntax, result.retained.?);

        return output;
    }

    /// Scratch backing for generated parser runs. Releasing the arena returns its memory to the heap.
    pub const scratch_backing = std.heap.smp_allocator;

    fn retentionError(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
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
