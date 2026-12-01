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
        const tokens = try NativeTree.materialize(.{ .allocator = arena.allocator() }, zx.syntax.Lexed, output);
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
    pub fn borrow(issue: anytype) zx.Diagnostic {
        return .{
            .code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable,
            .span = .{ .start = @intCast(issue.start), .end = @intCast(issue.end) },
            .message = issue.message,
        };
    }
    pub fn publish(allocator: std.mem.Allocator, issue: anytype) std.mem.Allocator.Error!zx.Diagnostic {
        var diagnostic = borrow(issue);

        diagnostic.message = try allocator.dupe(u8, diagnostic.message);

        return diagnostic;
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
        const entry = @import("generated_native_program_header");
        const Input = std.meta.Child(entry.Input);

        const header = entry.executeIn(scratch, &.{
            .source = source,
            .imports = zx.columns.slice(@FieldType(Input, "imports"), program.imports),
            .import_names = zx.columns.slice(@FieldType(Input, "import_names"), program.import_names),
            .import_sources = zx.columns.slice(@FieldType(Input, "import_sources"), program.import_sources),
            .declarations = zx.columns.slice(@FieldType(Input, "declarations"), program.declarations),
            .members = zx.columns.slice(@FieldType(Input, "members"), program.members),
            .function_name = if (program.function_name) |name| zx.columns.pointer(@typeInfo(@FieldType(Input, "function_name")).optional.child, name) else null,
        }) catch |err| return Retention.retentionError(err);

        const declarations = try allocator.alloc(zx.ast.Declaration, header.declarations.len);

        for (header.declarations, declarations) |row, *value| {
            const declared_type = if (row.enumeration) |names| blk: {
                const enumeration = try allocator.create(zx.ast.Type);

                enumeration.* = .{ .enumeration = try materialize(context, []const zx.ast.Name, names) };

                break :blk enumeration;
            } else context.typeValue(row.value);

            value.* = .{ .name = try materialize(context, zx.ast.Name, row.name), .span = Context.span(row.span), .value = declared_type };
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
            .imports = try materialize(context, []const zx.ast.Import, header.imports),
            .declarations = declarations,
            .constants = constants,
            .contracts = contracts,
            .has_store = program.has_store,
            .function_name = try materialize(context, ?zx.ast.Name, header.function_name),
            .function_start = @intCast(program.function_start),
            .body = if (program.body) |index| context.block(index) else null,
        };
    }
    pub fn expression(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, output: anytype) !*const zx.ast.Expression {
        const context = try convertTables(allocator, scratch, source, output);

        return context.expression(output.result);
    }
    const Context = struct {
        allocator: std.mem.Allocator,
        source: []const u8,
        types: []zx.ast.Type,
        expressions: []zx.ast.Expression,
        blocks: []zx.ast.Block,
        patterns: []zx.ast.BindingPattern,
        fn name(self: Context, value: anytype) zx.ast.Name {
            const position = span(value);

            return .{ .text = self.source[position.start..position.end], .span = position };
        }
        fn expression(self: Context, index: u64) *const zx.ast.Expression {
            return &self.expressions[@intCast(index)];
        }
        fn typeValue(self: Context, index: u64) *const zx.ast.Type {
            return &self.types[@intCast(index)];
        }
        fn block(self: Context, index: u64) zx.ast.Block {
            return self.blocks[@intCast(index)];
        }
        fn span(value: anytype) zx.Span {
            return zx.syntax.header.span(value);
        }
    };
    fn convertTables(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, tables: anytype) !Context {
        const IndexedSyntax = @import("module_result.zig").IndexedSyntax;
        const entry = @import("generated_native_syntax_tables");
        const Input = std.meta.Child(entry.Input);

        const publication = entry.executeIn(scratch, &.{
            .source = source,
            .types = zx.columns.pointer(@FieldType(Input, "types"), tables.types),
            .type_order = tables.type_order,
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), tables.expressions),
            .blocks = zx.columns.pointer(@FieldType(Input, "blocks"), tables.blocks),
        }) catch |err| return Retention.retentionError(err);

        const view = IndexedSyntax.View(@TypeOf(tables)).fromOrder(source, tables, zx.columns.view(IndexedSyntax.Order, publication.order));

        const context: Context = .{
            .allocator = allocator,
            .source = source,
            .types = try allocator.alloc(zx.ast.Type, publication.types.len),
            .expressions = try allocator.alloc(zx.ast.Expression, tables.expressions.nodes.len),
            .blocks = try allocator.alloc(zx.ast.Block, tables.blocks.blocks.len),
            .patterns = try allocator.alloc(zx.ast.BindingPattern, publication.patterns.len),
        };

        for (context.types, publication.types) |*target, row| {
            target.* = switch (row.kind) {
                .Named => .{ .named = try materialize(context, zx.ast.Name, row.name) },
                .Optional => .{ .optional = context.typeValue(row.child) },
                .List => .{ .list = context.typeValue(row.child) },
                .Application => .{ .application = .{ .name = try materialize(context, zx.ast.Name, row.name), .argument = context.typeValue(row.child) } },
                .Intersection => .{ .intersection = .{ .left = context.typeValue(row.child), .right = context.typeValue(row.right), .span = Context.span(row.name.span) } },
                .Selection => .{ .selection = .{ .name = try materialize(context, zx.ast.Name, row.name), .base = context.typeValue(row.child), .keys = try materialize(context, []const zx.ast.Name, row.keys) } },
                .Object => .{ .object = try materialize(context, []const zx.ast.TypeField, row.fields) },
                .Tuple => .{ .tuple = try materialize(context, []const *const zx.ast.Type, row.items) },
                .Group => unreachable,
            };
        }

        for (context.patterns, publication.patterns) |*target, row| {
            const span = Context.span(row.span);

            target.* = .{ .span = span, .value = switch (row.kind) {
                .Name, .Hole => .{ .name = .{ .text = row.name, .span = span } },
                .Object => .{ .object = try materialize(context, []const zx.ast.BindingField, row.fields) },
                .Sequence => .{ .sequence = try materialize(context, []const ?*const zx.ast.BindingPattern, row.items) },
            } };
        }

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
    pub fn materialize(context: anytype, comptime Target: type, input: anytype) std.mem.Allocator.Error!Target {
        if (Target == @TypeOf(input)) return input;
        if (Target == zx.Span) return Context.span(input);

        if (Target == @FieldType(zx.syntax.Token, "kind")) return switch (input) {
            .Identifier => .identifier,
            .Keyword => .keyword,
            .Number => .number,
            .String => .string,
            .Template => .template,
            .Punctuation => .punctuation,
            .Eof => .eof,
        };

        if (Target == @FieldType(zx.ast.Import, "kind")) return switch (input) {
            .Function => .function,
            .Enumeration => .enumeration,
            .TypeOnly => .type_only,
        };

        if (Target == *const zx.ast.Expression) return &context.expressions[input.index];

        if (Target == *const zx.ast.Type) {
            const index: u64 = if (@TypeOf(input) == u64) input else input.ref.node;

            return context.typeValue(index);
        }

        if (Target == *const zx.ast.BindingPattern) {
            const index = if (@TypeOf(input) == u64) input else input.index;

            return &context.patterns[@intCast(index)];
        }

        if (Target == zx.ast.Block) return context.blocks[input.index];

        return switch (@typeInfo(Target)) {
            .optional => |info| if (input) |value| try materialize(context, info.child, value) else null,
            .@"enum" => switch (input) { inline else => |value| @field(Target, @tagName(value)) },
            .@"union" => switch (input) { inline else => |value, tag| @unionInit(Target, @tagName(tag), try materialize(context, @FieldType(Target, @tagName(tag)), value)) },
            .@"struct" => value: {
                const values = if (@typeInfo(@TypeOf(input)) == .pointer) input.* else input;
                var result: Target = undefined;

                inline for (@typeInfo(Target).@"struct".field_names) |field| {
                    @field(result, field) = try materialize(context, @FieldType(Target, field), @field(values, field));
                }

                break :value result;
            },
            .pointer => |info| values: {
                const items = try context.allocator.alloc(info.child, input.len);

                if (comptime @typeInfo(@TypeOf(input)) == .pointer) {
                    for (items, input) |*slot, item| slot.* = try materialize(context, info.child, item);
                } else {
                    for (items, 0..) |*slot, index| slot.* = try materialize(context, info.child, input.at(index));
                }

                break :values items;
            },
            else => unreachable,
        };
    }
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
                const Field = @FieldType(Layout, name);

                @field(result, name) = if (comptime std.mem.eql(u8, name, "base"))
                    allocation(Syntax) + if (@hasField(Syntax, "function_name"))
                        2 * allocation(std.meta.Child(@typeInfo(@FieldType(Syntax, "function_name")).optional.child))
                    else
                        0

                else if (comptime std.mem.eql(u8, name, "tables"))
                    &tables(std.meta.Child(Field), Syntax)
                else
                    &index(std.meta.Child(Field), @FieldType(Syntax, name), std.mem.eql(u8, name, "constants"));
            }

            return result;
        }
        fn tables(comptime Layout: type, comptime Syntax: type) Layout {
            var result: Layout = .{
                .base = 0,
                .order = &index(std.meta.Child(@FieldType(Layout, "order")), @FieldType(Syntax, "type_order"), false),
                .types = undefined,
                .expressions = undefined,
                .blocks = undefined,
            };

            inline for (.{ "types", "expressions", "blocks" }) |name| {
                const Table = std.meta.Child(@FieldType(Syntax, name));
                var columns: std.meta.Child(@FieldType(Layout, name)) = undefined;

                inline for (@typeInfo(@TypeOf(columns)).@"struct".field_names) |field| {
                    @field(columns, field) = &index(std.meta.Child(@FieldType(@TypeOf(columns), field)), @FieldType(Table, field), false);
                }

                const layout = columns;

                @field(result, name) = &layout;

                result.base += allocation(Table);
            }

            return result;
        }
        fn index(comptime Layout: type, comptime Slice: type, comptime constant: bool) Layout {
            const Element = std.meta.Elem(Slice);
            var result: Layout = .{ .stride = @sizeOf(Element), .padding = @alignOf(Element) - 1 };

            if (comptime @typeInfo(Element) == .pointer) {
                const Row = std.meta.Child(Element);
                result.stride += @sizeOf(Row);
                result.padding += @alignOf(Row) - 1;

                inline for (@typeInfo(Row).@"struct".field_names) |name| {
                    const Field = @FieldType(Row, name);

                    if (comptime @typeInfo(Field) == .pointer and @typeInfo(Field).pointer.size == .one and
                        (!constant or std.mem.eql(u8, name, "span") or std.mem.eql(u8, name, "name")))
                    {
                        result.stride += allocation(std.meta.Child(Field));
                    }
                }
            }

            return result;
        }
        fn allocation(comptime Value: type) u64 {
            return @sizeOf(Value) + @alignOf(Value) - 1;
        }
    };
};
