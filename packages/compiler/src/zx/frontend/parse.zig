const std = @import("std");
const zx = @import("zx");

pub const Parsed = struct {
    source: []const u8,
    file_name: []const u8,
    lexed: zx.syntax.Lexed,
    ast: zx.ast.Program,
    /// The generated analyzer borrows the original syntax for the lifetime of this result.
    output: zx.facade.Operation(@import("generated_parser"), "Program", "program").Output,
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
const Mode = enum { native, analysis, header, format };

pub fn parse(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!Result {
    return (try parseWithMode(.native, false, allocator, allocator, null, source, file_name)).native;
}

pub fn parseModule(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!ModuleResult {
    return parseWithMode(.format, false, allocator, allocator, null, source, file_name);
}

pub fn parseAnalysisModule(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!ModuleResult {
    return parseWithMode(.analysis, false, allocator, allocator, null, source, file_name);
}

/// Parses with the generated parser's working memory in `scratch`, which is reset afterwards but keeps its pages, so a
/// thread parsing module after module reuses them instead of mapping and faulting fresh ones.
pub fn parseAnalysisModuleIn(allocator: std.mem.Allocator, scratch: *zx.Arena, source: []const u8, file_name: []const u8) zx.HostError!ModuleResult {
    return parseWithMode(.analysis, false, allocator, allocator, scratch, source, file_name);
}

pub fn parseAnalysisModuleSplit(allocator: std.mem.Allocator, syntax_allocator: std.mem.Allocator, scratch: *zx.Arena, source: []const u8, file_name: []const u8) zx.HostError!ModuleResult {
    return parseWithMode(.analysis, true, allocator, syntax_allocator, scratch, source, file_name);
}

pub fn parseHeaderModuleSplit(allocator: std.mem.Allocator, syntax_allocator: std.mem.Allocator, scratch: *zx.Arena, source: []const u8, file_name: []const u8) zx.HostError!ModuleResult {
    return parseWithMode(.header, true, allocator, syntax_allocator, scratch, source, file_name);
}

const scratch_limit = 512 << 10;

fn parseWithMode(comptime mode: Mode, comptime borrow_source: bool, allocator: std.mem.Allocator, syntax_allocator: std.mem.Allocator, reused: ?*zx.Arena, source: []const u8, file_name: []const u8) zx.HostError!ModuleResult {
    const generated = zx.facade.Operation(@import("generated_parser"), "Program", "program");
    var temporary = zx.Arena.init(Retention.scratch_backing);
    const scratch = reused orelse &temporary;

    defer if (reused != null) scratch.reset(scratch_limit) else temporary.deinit();

    const output = generated.executeValue(scratch.allocator(), .{
        .source = source,
        .omit_tokens = mode == .analysis or mode == .header,
        .omit_comments = mode == .header,
        .omit_bodies = mode == .header,
    }) catch |err| {
        var diag_arena = std.heap.ArenaAllocator.init(allocator);

        errdefer diag_arena.deinit();

        const issue = try Diagnostics.generatedFailure(diag_arena.allocator(), "parser", err);

        return .{ .native = .{ .arena = diag_arena, .value = .{ .diagnostic = issue } } };
    };

    if (output.diagnostic) |issue| {
        var diag_arena = std.heap.ArenaAllocator.init(allocator);

        errdefer diag_arena.deinit();

        const published = try Diagnostics.publish(diag_arena.allocator(), issue);

        return .{ .native = .{ .arena = diag_arena, .value = .{ .diagnostic = published } } };
    }

    if (mode != .native) {
        const extra = if (borrow_source) file_name.len + 16 else source.len + file_name.len + 32;
        var retained = try Retention.retainWithExtra(zx.facade.Operation(@import("generated_parser"), "ProgramRetention", "program_retention"), syntax_allocator, output, extra);

        errdefer retained.arena.deinit();

        const owned_source = if (borrow_source) source else try retained.arena.allocator().dupe(u8, source);
        const owned_name = try retained.arena.allocator().dupe(u8, file_name);

        return .{ .indexed = .{
            .syntax_arena = retained.arena,
            .source = owned_source,
            .file_name = owned_name,
            .output = retained.output,
        } };
    }

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned_name = try arena.allocator().dupe(u8, file_name);
    const owned_source = try arena.allocator().dupe(u8, source);
    const tree = try NativeTree.convert(arena.allocator(), scratch.allocator(), owned_source, output);
    const tokens = try NativeTree.materialize(.{ .allocator = arena.allocator() }, zx.syntax.Lexed, output);
    const retained = try Retention.copyInto(zx.facade.Operation(@import("generated_parser"), "ProgramRetention", "program_retention"), arena.allocator(), output, false);

    return .{ .native = .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = tokens,
        .ast = tree,
        .output = retained,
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
    pub fn generatedFailure(allocator: std.mem.Allocator, comptime stage: []const u8, err: anyerror) zx.HostError!zx.Diagnostic {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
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
        const context = try convertTables(allocator, scratch, source, output);
        const entry = zx.facade.Operation(@import("generated_parser"), "NativeProgramHeader", "native_program_header");
        const Input = entry.ValueInput;

        const header = entry.executeCanonical(scratch, .{
            .source = source,
            .program = zx.columns.pointer(@FieldType(Input, "program"), &output),
        }) catch |err| return Retention.retentionError(err);

        const declarations = try allocator.alloc(zx.ast.Declaration, header.declarations.len);

        for (header.declarations, declarations) |row, *value| {
            const declared_type = if (row.tagged_union) |items| blk: {
                const enumeration = try allocator.create(zx.ast.Type);

                enumeration.* = .{ .tagged_union = try materialize(context, []const zx.ast.EnumVariant, items) };

                break :blk enumeration;
            } else if (row.enumeration) |items| blk: {
                const enumeration = try allocator.create(zx.ast.Type);

                enumeration.* = .{ .enumeration = try materialize(context, []const zx.ast.Name, items) };

                break :blk enumeration;
            } else if (row.capability) blk: {
                const cap_type = try allocator.create(zx.ast.Type);

                cap_type.* = .capability;

                break :blk cap_type;
            } else &context.types[@intCast(row.value)];

            value.* = .{ .name = try materialize(context, zx.ast.Name, row.name), .span = zx.syntax.header.span(row.span), .value = declared_type, .c_extern = row.c_extern, .hook = row.hook };
        }

        const contracts = try materialize(context, []const zx.ast.Contract, header.contracts);
        const private_functions = try materialize(context, []const zx.ast.PrivateFunction, header.private_functions);
        const constants = try allocator.alloc(zx.ast.Constant, header.constants.len);

        for (header.constants, output.constants, constants) |row, tables, *value| {
            const constant = try convertTables(allocator, scratch, source, tables);

            value.* = try materialize(constant, zx.ast.Constant, row);
        }

        return .{
            .imports = try materialize(context, []const zx.ast.Import, header.imports),
            .prefixes = try materialize(context, []const zx.ast.Prefix, header.prefixes),
            .declarations = declarations,
            .constants = constants,
            .contracts = contracts,
            .private_functions = private_functions,
            .generator = header.generator,
            .generator_return_type = if (header.generator_return_type) |index| &context.types[@intCast(index)] else null,
            .default_parameters = try materialize(context, []const zx.ast.PrivateParameter, header.default_parameters),
            .default_return_type = if (header.default_return_type) |index| &context.types[@intCast(index)] else null,
            .function_name = try materialize(context, ?zx.ast.Name, header.function_name),
            .function_start = @intCast(header.function_start),
            .body = if (header.body) |index| context.blocks[@intCast(index)] else null,
        };
    }
    pub fn expression(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, output: anytype) !*const zx.ast.Expression {
        const context = try convertTables(allocator, scratch, source, output);

        return &context.expressions[@intCast(output.result)];
    }

    const Context = struct {
        allocator: std.mem.Allocator,
        types: []zx.ast.Type,
        expressions: []zx.ast.Expression,
        blocks: []zx.ast.Block,
        patterns: []zx.ast.BindingPattern,
    };
    fn convertTables(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, tables: anytype) !Context {
        const IndexedSyntax = @import("module_result.zig").IndexedSyntax;
        const entry = zx.facade.Operation(@import("generated_parser"), "NativeSyntaxTables", "native_syntax_tables");
        const Input = entry.ValueInput;

        const publication = entry.executeCanonical(scratch, .{
            .source = source,
            .types = zx.columns.pointer(@FieldType(Input, "types"), &tables.types),
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &tables.expressions),
            .blocks = zx.columns.pointer(@FieldType(Input, "blocks"), &tables.blocks),
        }) catch |err| return Retention.retentionError(err);

        const view = IndexedSyntax.View(@TypeOf(tables)).init(source, tables);

        const context: Context = .{
            .allocator = allocator,
            .types = try allocator.alloc(zx.ast.Type, publication.types.len),
            .expressions = try allocator.alloc(zx.ast.Expression, tables.expressions.nodes.len),
            .blocks = try allocator.alloc(zx.ast.Block, tables.blocks.blocks.len),
            .patterns = try allocator.alloc(zx.ast.BindingPattern, publication.patterns.len),
        };

        for (context.types, publication.types) |*target, row| target.* = try materialize(context, zx.ast.Type, row);
        for (context.patterns, publication.patterns) |*target, row| target.* = try materialize(context, zx.ast.BindingPattern, row);
        for (context.blocks, publication.blocks) |*target, row| target.* = try materialize(context, zx.ast.Block, row);

        for (context.expressions, tables.expressions.nodes, 0..) |*target, row, index| {
            const node = view.expression(index);

            target.* = .{
                .span = node.span,
                .depth = @intCast(row.depth),
                .condition_list = node.condition_list,
                .expression_list = node.expression_list,
                .condition_terms = node.condition_terms,
                .parenthesized = node.parenthesized,
                .value = try materialize(context, @FieldType(zx.ast.Expression, "value"), node.read()),
            };
        }

        return context;
    }
    pub fn materialize(context: anytype, comptime Target: type, input: anytype) std.mem.Allocator.Error!Target {
        if (Target == @TypeOf(input)) return input;
        if (Target == zx.Span) return zx.syntax.header.span(input);

        if (Target == @FieldType(zx.syntax.Token, "kind")) return switch (input) {
            .Identifier => .identifier,
            .Keyword => .keyword,
            .Number => .number,
            .String => .string,
            .Char => .char,
            .Template => .template,
            .Punctuation => .punctuation,
            .Eof => .eof,
        };

        if (Target == @FieldType(zx.ast.Import, "kind")) return switch (input) {
            .Function => .function,
            .Enumeration => .enumeration,
            .TypeOnly => .type_only,
        };

        if (Target == zx.syntax.ContractKind) return @fromBackingInt(@backingInt(input));
        if (Target == zx.syntax.Operator) return @fromBackingInt(@intCast(@backingInt(input) - @backingInt(@TypeOf(input).Coalesce)));
        if (Target == *const zx.ast.Expression) return &context.expressions[@intCast(if (@TypeOf(input) == u64) input else input.index)];
        if (Target == *const zx.ast.Type) return &context.types[@intCast(if (@TypeOf(input) == u64) input else input.ref.node)];
        if (Target == *const zx.ast.BindingPattern) return &context.patterns[@intCast(if (@TypeOf(input) == u64) input else input.index)];
        if (Target == zx.ast.Block and (@TypeOf(input) == u64 or (@typeInfo(@TypeOf(input)) == .@"struct" and @hasField(@TypeOf(input), "index")))) return context.blocks[@intCast(if (@TypeOf(input) == u64) input else input.index)];

        return switch (@typeInfo(Target)) {
            .optional => |info| if (input) |value| try materialize(context, info.child, value) else null,
            .@"enum" => switch (input) {
                inline else => |value| @field(Target, @tagName(value)),
            },
            .@"union" => if (@typeInfo(@TypeOf(input)) == .@"union") switch (input) {
                inline else => |value, tag| @unionInit(Target, @tagName(tag), try materialize(context, @FieldType(Target, @tagName(tag)), value)),
            } else switch (input.kind) {
                inline else => |tag| value: {
                    const name = @tagName(tag);

                    if (comptime !@hasField(Target, name)) unreachable else {
                        const payload = @field(input, name);
                        const unwrapped = if (@typeInfo(@FieldType(Target, name)) == .optional) payload else payload.?;

                        break :value @unionInit(Target, name, try materialize(context, @FieldType(Target, name), unwrapped));
                    }
                },
            },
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
    pub fn Retained(comptime Syntax: type) type {
        return struct { arena: zx.Arena, output: Syntax };
    }
    pub fn retain(comptime rule: type, allocator: std.mem.Allocator, syntax: anytype) zx.HostError!Retained(@TypeOf(syntax)) {
        return retainWithExtra(rule, allocator, syntax, 0);
    }
    /// Retains `syntax` in a pre-sized arena plus `extra_capacity` bytes for caller-owned trailing slices.
    pub fn retainWithExtra(comptime rule: type, allocator: std.mem.Allocator, syntax: anytype, extra_capacity: usize) zx.HostError!Retained(@TypeOf(syntax)) {
        const Input = rule.ValueInput;
        const Layout = @typeInfo(@FieldType(Input, "layout")).optional.child;
        const Syntax = @TypeOf(syntax);
        const shape = comptime RetentionLayout.of(Layout, Syntax);
        const source = zx.columns.pointer(@FieldType(Input, "syntax"), &syntax);
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const sizing: Input = .{ .syntax = source, .layout = shape, .keep_lexical = true };
        const measure = zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &sizing) catch |err| return retentionError(err);
        var arena = try zx.Arena.initCapacity(allocator, @intCast(measure.capacity + extra_capacity));

        errdefer arena.deinit();

        const output = try copyInto(rule, arena.allocator(), syntax, true);

        return .{ .arena = arena, .output = output };
    }
    pub fn copyInto(comptime rule: type, allocator: std.mem.Allocator, syntax: anytype, keep_lexical: bool) zx.HostError!@TypeOf(syntax) {
        const Input = rule.ValueInput;

        const input: Input = .{
            .syntax = zx.columns.pointer(@FieldType(Input, "syntax"), &syntax),
            .layout = null,
            .keep_lexical = keep_lexical,
        };

        const result = zx.columns.invoke(rule.executeCanonical, allocator, &input) catch |err| return retentionError(err);

        return zx.columns.view(@TypeOf(syntax), result.retained.?);
    }

    /// Scratch backing for generated parser runs. Releasing the arena returns its memory to the heap.
    pub const scratch_backing = std.heap.page_allocator;

    fn retentionError(err: anyerror) zx.HostError {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
    }

    const RetentionLayout = struct {
        fn of(comptime Layout: type, comptime Syntax: type) Layout {
            @setEvalBranchQuota(20_000);

            var result: Layout = undefined;

            inline for (@typeInfo(Layout).@"struct".field_names) |name| {
                const Field = @FieldType(Layout, name);

                if (comptime std.mem.eql(u8, name, "base")) {
                    @field(result, name) = allocation(Syntax) + if (@hasField(Syntax, "function_name"))
                        3 * allocation(@typeInfo(@FieldType(Syntax, "function_name")).optional.child)
                    else
                        0;
                } else if (comptime std.mem.eql(u8, name, "tables")) {
                    @field(result, name) = tables(Field, Syntax);
                } else {
                    @field(result, name) = index(Field, @FieldType(Syntax, name));
                }
            }

            return result;
        }
        fn tables(comptime Layout: type, comptime Syntax: type) Layout {
            var result: Layout = .{
                .base = 0,
                .types = undefined,
                .expressions = undefined,
                .blocks = undefined,
            };

            inline for (.{ "types", "expressions", "blocks" }) |name| {
                const Table = @FieldType(Syntax, name);
                var columns: @FieldType(Layout, name) = undefined;

                inline for (@typeInfo(@TypeOf(columns)).@"struct".field_names) |field| {
                    const Field = @FieldType(@TypeOf(columns), field);

                    @field(columns, field) = index(Field, @FieldType(Table, field));
                }

                @field(result, name) = columns;

                result.base += allocation(Table);
            }

            return result;
        }
        fn index(comptime Layout: type, comptime Slice: type) Layout {
            const Element = std.meta.Elem(Slice);

            return .{ .stride = @sizeOf(Element), .padding = @alignOf(Element) - 1 };
        }
        fn allocation(comptime Value: type) u64 {
            return @sizeOf(Value) + @alignOf(Value) - 1;
        }
    };
};
