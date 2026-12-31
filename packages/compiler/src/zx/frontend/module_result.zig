const std = @import("std");
const zx = @import("zx");
const ProgramRule = zx.facade.Operation(@import("generated_parser"), "Program", "program");
const parser = @import("parse.zig");
const Header = zx.syntax.header;
const inspection = zx.facade.Operation(@import("generated_parser"), "ProgramInspection", "program_inspection");
const InspectionInput = inspection.ValueInput;

const Inspection = struct {
    body_start: ?u64,
    exported: ?bool,
    function_start: ?u64,
    kind: ?u8,
    prefix_count: ?u64,
    private_function_count: ?u64,
    span: ?zx.Span,
    text: ?[]const u8,
    wildcard: ?bool,
};

fn inspect(source: []const u8, storage: anytype, query: @FieldType(InspectionInput, "query"), row: usize, binding: usize) Inspection {
    const input: InspectionInput = .{
        .source = source,
        .program = zx.columns.pointer(@FieldType(InspectionInput, "program"), &storage),
        .query = query,
        .row = row,
        .binding = binding,
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = inspection.executeCanonical(scratch.allocator(), input) catch unreachable;

    return .{
        .body_start = result.body_start,
        .exported = result.exported,
        .function_start = result.function_start,
        .kind = result.kind,
        .prefix_count = result.prefix_count,
        .private_function_count = result.private_function_count,
        .span = if (result.span) |span| Header.span(span) else null,
        .text = result.text,
        .wildcard = result.wildcard,
    };
}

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
            const item = inspect(self.source, self.storage, .Import, index, 0);

            return .{
                .kind = @fromBackingInt(@intCast(item.kind.?)),
                .exported = item.exported.?,
                .wildcard = item.wildcard.?,
                .path = item.text.?,
                .span = item.span.?,
            };
        }

        pub fn importNameCount(self: Self, index: usize) usize {
            return @intCast(self.storage.imports[index].count);
        }
        pub fn importNameAt(self: Self, index: usize, name: usize) zx.ast.Name {
            return self.inspectName(.LocalBinding, index, name).?;
        }
        pub fn importSourceAt(self: Self, index: usize, name: usize) zx.ast.Name {
            return self.inspectName(.SourceBinding, index, name).?;
        }
        pub fn prefixCount(self: Self) usize {
            return self.storage.prefixes.len;
        }
        pub fn prefixAt(self: Self, index: usize) zx.ast.Prefix {
            const name_res = inspect(self.source, self.storage, .PrefixName, index, 0);
            const path_res = inspect(self.source, self.storage, .PrefixPath, index, 0);

            return .{
                .name = .{ .text = name_res.text.?, .span = name_res.span.? },
                .path = path_res.text.?,
                .span = path_res.span.?,
            };
        }

        pub fn functionName(self: Self) ?zx.ast.Name {
            return self.inspectName(.FunctionName, 0, 0);
        }
        fn inspectName(self: Self, query: @FieldType(InspectionInput, "query"), row: usize, binding: usize) ?zx.ast.Name {
            const name = inspect(self.source, self.storage, query, row, binding);

            return if (name.text) |text| .{ .text = text, .span = name.span.? } else null;
        }
    };
}

pub const Indexed = struct {
    syntax_arena: zx.Arena,
    source: []const u8,
    file_name: []const u8,
    output: ProgramRule.Output,
    pub fn header(self: *const @This()) HeaderView(ProgramRule.Output) {
        return .{ .source = self.source, .storage = self.output };
    }
};

pub const Result = union(enum) {
    const Self = @This();

    native: parser.Result,
    indexed: Indexed,
    pub fn queryCapacity(self: *const Self) usize {
        return switch (self.*) {
            .native => |*result| result.arena.queryCapacity(),
            .indexed => |*result| result.syntax_arena.queryCapacity(),
        };
    }

    pub fn deinit(self: *Self) void {
        switch (self.*) {
            .native => |*result| result.deinit(),
            .indexed => |*result| result.syntax_arena.deinit(),
        }

        self.* = undefined;
    }

    pub fn releaseSyntax(self: *Self) void {
        if (self.* == .indexed) {
            self.indexed.syntax_arena.deinit();

            self.indexed.syntax_arena = zx.Arena.init(std.heap.page_allocator);
        }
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
            .indexed => |result| result.source,
        };
    }
    /// Where the default function's body block opens, when the module parsed and has one.
    pub fn bodyStart(self: *const Self) ?usize {
        if (self.diagnostic() != null) return null;

        const body = inspect(self.text().?, self.syntax(), .Outline, 0, 0).body_start;

        return if (body) |start| @intCast(start) else null;
    }
    pub fn privateFunctionCount(self: *const Self) usize {
        if (self.diagnostic() != null) return 0;

        return @intCast(inspect(self.text().?, self.syntax(), .Outline, 0, 0).private_function_count orelse 0);
    }
    pub fn checkBarrel(self: *const Self) ?zx.Diagnostic {
        const outline = inspect(self.text().?, self.syntax(), .Outline, 0, 0);
        const message = outline.text orelse return null;

        return .{
            .code = .style,
            .span = outline.span.?,
            .message = message,
        };
    }
    pub fn check(self: *const Self, allocator: std.mem.Allocator) zx.HostError!?zx.Diagnostic {
        return self.checkFiltered(allocator, false);
    }
    pub fn checkStyle(self: *const Self, allocator: std.mem.Allocator) zx.HostError!?zx.Diagnostic {
        return self.checkFiltered(allocator, true);
    }
    pub fn checkAll(self: *const Self, allocator: std.mem.Allocator) zx.HostError![]zx.Diagnostic {
        if (self.diagnostic()) |issue| {
            const res = try allocator.alloc(zx.Diagnostic, 1);

            errdefer allocator.free(res);

            res[0] = try issue.clone(allocator);

            return res;
        }

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const doc = try self.document(arena.allocator(), true);

        if (doc.findings) |items| {
            if (items.len != 0) {
                const res = try allocator.alloc(zx.Diagnostic, items.len);
                var cloned: usize = 0;

                errdefer {
                    for (res[0..cloned]) |diag| diag.deinit();

                    allocator.free(res);
                }

                for (items, 0..) |item, i| {
                    res[i] = try parser.Diagnostics.borrow(item).clone(allocator);
                    cloned += 1;
                }

                return res;
            }
        }

        if (doc.finding) |finding| {
            const res = try allocator.alloc(zx.Diagnostic, 1);

            errdefer allocator.free(res);

            res[0] = try parser.Diagnostics.borrow(finding).clone(allocator);

            return res;
        }

        return &.{};
    }
    fn checkFiltered(self: *const Self, allocator: std.mem.Allocator, ignore_spacing: bool) zx.HostError!?zx.Diagnostic {
        if (self.diagnostic()) |issue| return try issue.clone(allocator);

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const finding = (try self.document(arena.allocator(), true)).finding orelse return null;

        if (ignore_spacing and std.mem.eql(u8, finding.code, "spacing")) return null;

        return try parser.Diagnostics.borrow(finding).clone(allocator);
    }
    pub fn format(self: *const Self, allocator: std.mem.Allocator) zx.HostError![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const output = try self.document(arena.allocator(), false);

        return allocator.dupe(u8, output.formatted.?);
    }

    const document_rule = zx.facade.Operation(@import("generated_parser"), "SyntaxDocument", "syntax_document");

    pub fn programOutput(self: *const Self) ProgramRule.Output {
        return self.syntax();
    }
    pub noinline fn fromProgram(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8, raw: anytype) Self {
        return .{ .indexed = .{
            .syntax_arena = zx.Arena.init(allocator),
            .source = source,
            .file_name = file_name,
            .output = zx.columns.view(ProgramRule.Output, raw.*),
        } };
    }

    fn syntax(self: *const Self) ProgramRule.Output {
        return if (self.* == .native) self.native.value.parsed.output else self.indexed.output;
    }
    fn document(self: *const Self, allocator: std.mem.Allocator, check_source: bool) zx.HostError!document_rule.ValueOutput {
        const Input = document_rule.ValueInput;
        const syn = self.syntax();

        return document_rule.executeCanonical(allocator, .{
            .source = self.text().?,
            .program = zx.columns.pointer(@FieldType(Input, "program"), &syn),
            .check = check_source,
        }) catch |err| return IndexedSyntax.generationError(err);
    }
};

pub const IndexedSyntax = struct {
    const operator = BinaryOperator;

    fn generationError(err: anyerror) zx.HostError {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
    }
    pub fn View(comptime Storage: type) type {
        return struct {
            const Self = @This();
            pub const TypeView = struct {
                pub const Ref = union(enum) { node: usize, enumeration: usize };
                source: []const u8,
                storage: Storage,
            };

            pub const Model = SyntaxModel(Self);

            source: []const u8,
            storage: Storage,
            types: TypeView,
            pub fn init(source: []const u8, storage: Storage) Self {
                return .{
                    .source = source,
                    .storage = storage,
                    .types = .{
                        .source = source,
                        .storage = storage,
                    },
                };
            }
            pub fn expression(self: *const Self, index: u64) Model.Expression {
                const id: usize = @intCast(index);
                const node = &self.storage.expressions.nodes[id];

                return .{
                    .context = self,
                    .index = id,
                    .span = Header.span(node.span),
                    .condition_list = node.condition_list,
                    .expression_list = node.expression_list,
                    .condition_terms = @intCast(node.condition_terms),
                    .parenthesized = node.parenthesized,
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

    const Kind = enum { arguments, fields, parameters, parts, arms, map };

    fn SyntaxModel(comptime Context: type) type {
        return struct {
            pub const Type = struct { view: *const Context.TypeView, ref: Context.TypeView.Ref };

            pub const Expression = struct {
                context: *const Context,
                index: usize,
                span: zx.Span,
                condition_list: bool,
                expression_list: bool,
                condition_terms: u16,
                parenthesized: bool,
                pub const Value = union(enum) {
                    number: []const u8,
                    string: []const u8,
                    char: []const u8,
                    boolean: bool,
                    null_value,
                    capture: Expression,
                    propagate: Expression,
                    task: Expression,
                    await_task: Expression,
                    cancel_task: Expression,
                    yield_value: Expression,
                    yield_all: Expression,
                    throw_value: Expression,
                    mut_arg: Expression,
                    identifier: zx.ast.Name,
                    field: struct { target: Expression, name: zx.ast.Name },
                    index: struct { target: Expression, index: Expression },
                    range: struct { start: Expression, end: Expression },
                    list: Sequence(.arguments),
                    call: struct { callee: Expression, arguments: Sequence(.arguments), type_argument: ?Type },
                    lambda: struct { parameters: Sequence(.parameters), body: Expression },
                    state_block: Block,
                    template: Sequence(.parts),
                    unary: struct { operator: enum { negate, not }, operand: Expression },
                    binary: struct { operator: zx.syntax.Operator, left: Expression, right: Expression },
                    pipeline: struct { input: Expression, stage: Expression },
                    conditional: struct { condition: Expression, yes: Expression, no: Expression },
                    match_expr: struct { subject: ?Expression, arms: Sequence(.arms), fallback: Expression, has_fallback: bool },
                    object: Sequence(.fields),
                    map: Sequence(.map),
                };
                pub fn read(self: Expression) Value {
                    const context = self.context;
                    const node = context.storage.expressions.nodes[self.index];

                    return readProjection(zx.facade.Operation(@import("generated_parser"), "SyntaxExpressionProjection", "syntax_expression_projection"), Value, context, node, node.head);
                }
            };
            pub const Block = struct { index: usize };

            pub fn Sequence(comptime kind: Kind) type {
                return struct {
                    const Self = @This();
                    context: *const Context,
                    first: usize,
                    len: usize,
                    pub const Item = switch (kind) {
                        .arguments => Expression,
                        .parameters => zx.ast.Name,
                        .fields => struct { name: zx.ast.Name, value: Expression, spread: bool },
                        .parts => union(enum) { text: []const u8, expression: Expression },
                        .arms => struct { condition: Expression, result: Expression },
                        .map => struct { key: Expression, value: Expression },
                    };
                    pub fn at(self: Self, index: usize) Item {
                        std.debug.assert(index < self.len);

                        return readItem(kind, self, index);
                    }
                };
            }
        };
    }

    fn readProjection(comptime rule: type, comptime Value: type, context: anytype, node: anytype, first: u64) Value {
        const Input = rule.ValueInput;
        const input: Input = .{ .source = context.source, .node = zx.columns.pointer(@FieldType(Input, "node"), &node) };
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const projection = rule.executeCanonical(scratch.allocator(), input) catch unreachable;
        const slot = .{ .first = first, .count = node.count, .name = node.name, .text = projection.text };

        return switch (projection.kind) {
            inline else => |kind| value: {
                const name = @tagName(kind);
                const Target = @FieldType(Value, name);
                const payload = if (@hasField(@TypeOf(projection), name)) @field(projection, name) else {};
                const data = if (@typeInfo(@TypeOf(payload)) == .optional and @typeInfo(Target) != .optional) payload.? else payload;

                break :value @unionInit(Value, name, attach(context, Target, data, slot));
            },
        };
    }

    fn attach(context: anytype, comptime Target: type, data: anytype, slot: anytype) Target {
        const Model = @TypeOf(context.*).Model;

        if (Target == void) return {};
        if (Target == @TypeOf(data)) return data;
        if (Target == []const u8) return slot.text.?;
        if (Target == zx.ast.Name) return .{ .text = slot.text.?, .span = Header.span(slot.name) };
        if (Target == Model.Expression) return context.expression(data);
        if (Target == Model.Block) return .{ .index = @intCast(data) };
        if (Target == Model.Type) return context.typeValue(data);
        if (Target == zx.syntax.Operator) return operator.get(data);
        if (@typeInfo(Target) == .@"enum") return if (data) .negate else .not;
        if (@typeInfo(Target) == .optional) return if (data) |value| attach(context, std.meta.Child(Target), value, slot) else null;

        if (@hasDecl(Target, "Item")) return .{
            .context = context,
            .first = if (slot.count == 0) 0 else @intCast(slot.first),
            .len = @intCast(slot.count),
        };

        var value: Target = undefined;

        inline for (@typeInfo(Target).@"struct".field_names) |name| {
            const Field = @FieldType(Target, name);

            @field(value, name) = attach(context, Field, if (@hasField(@TypeOf(data), name)) @field(data, name) else {}, slot);
        }

        return value;
    }
    fn readItem(comptime kind: Kind, sequence: anytype, index: usize) @TypeOf(sequence).Item {
        const context = sequence.context;

        if (kind == .map) {
            const key_id: usize = @intCast(context.storage.expressions.extra_data[sequence.first + index * 2]);
            const value_id: usize = @intCast(context.storage.expressions.extra_data[sequence.first + index * 2 + 1]);

            return .{ .key = context.expression(key_id), .value = context.expression(value_id) };
        }

        const id: usize = @intCast(context.storage.expressions.extra_data[sequence.first + index]);

        return switch (kind) {
            .arguments => context.expression(id),
            .parameters => context.name(context.storage.expressions.parameters[id].name),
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
            .map => unreachable,
        };
    }
    pub const BinaryOperator = struct {
        pub fn get(value: anytype) zx.syntax.Operator {
            return @fromBackingInt(@intCast(@backingInt(value) - @backingInt(@TypeOf(value).Coalesce)));
        }
    };
};

const NativeFormatted = struct { text: []u8, first_change: ?zx.Span };
const NativeFormatResult = union(enum) { source: NativeFormatted, diagnostic: zx.Diagnostic };

pub fn formatNative(allocator: std.mem.Allocator, source: []const u8) zx.HostError!NativeFormatResult {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const parsed = zx.facade.Operation(@import("generated_frontend_modules_facade"), "NativeSyntax", "native_syntax").executeCanonical(arena.allocator(), source) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (parsed.diagnostic) |issue| {
        var diagnostic = try parser.Diagnostics.publish(allocator, issue);

        diagnostic.message_allocator = allocator;

        return .{ .diagnostic = diagnostic };
    }

    return .{ .source = .{
        .text = try std.mem.concat(allocator, u8, parsed.parts),
        .first_change = if (parsed.first_change) |span| zx.syntax.header.span(span) else null,
    } };
}
