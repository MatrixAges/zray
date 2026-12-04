const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const expression = @import("../expression.zig");
const Declarations = @import("../project/prepare.zig").Declarations;
const Builder = @import("../program.zig").Builder;
pub const Value = union(enum) { program: zx.ir.Program, diagnostic: expression.Diagnostic };

pub const Options = struct {
    owner: []const u8,
    layout: Layout,
    first: u32,
    field_types: []const zx.ir.TypeId,
    types: *zx.ir.TypeStorage,
    native_modules: zx.ir.NativeModuleTable,
    aliases: frontend.expressions.BindingColumns,
};

const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCompileStoreInitializer", "rx_compile_store_initializer");
const span: zx.Span = .{ .start = 0, .end = 0 };
const input_type = frontend.types.scalarId(.void);

pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options, items: anytype) std.mem.Allocator.Error!Value {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    var buffer: [4096]u8 = undefined;
    var local = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());
    const temp = local.allocator();
    var builder: Builder = .{ .allocator = allocator, .types = options.types.view(), .native_modules = options.native_modules };

    defer builder.linking_scratch.deinit();

    var fields = try frontend.types.Fields.init(allocator, items.len);

    _ = try builder.symbol("in", input_type, span);
    const evaluation = try temp.alloc(u32, items.len);
    var invalid_link = false;

    for (items, 0..) |item, position| {
        const name_attr = Declarations.attribute(item.name);
        const value_attr = Declarations.attribute(item.value);
        const type_id = options.field_types[@intCast(item.index)];
        var parsed = try expression.Attribute.parseBorrowed(backing, value_attr.*, options.owner);

        defer parsed.deinit();

        var initial = try expression.compileParsed(backing, &parsed, value_attr.*, .{
            .types = options.types.view(), .borrow_types = true, .type_storage = options.types, .type_allocator = allocator,
            .native_modules = options.native_modules, .alias_columns = options.aliases, .expected = type_id, .scratch_backing = backing,
        }, false);

        defer initial.deinit();

        if (initial.value == .diagnostic) {
            var issue = initial.value.diagnostic;
            issue.issue = try issue.issue.clone(allocator);

            return .{ .diagnostic = issue };
        }

        fields.set(position, try allocator.dupe(u8, name_attr.value), type_id);

        if (!invalid_link) {
            const linked = @import("../program.zig").inlineValue(&builder, initial.value.ir, false) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                invalid_link = true;

                continue;
            };

            evaluation[position] = @backingInt(linked);
        }
    }

    var reporter: zx.Reporter = .{};
    var table: frontend.types = .{ .allocator = allocator, .reporter = &reporter, .declarations = &.{}, .items = options.types.* };
    defer options.types.* = table.items;

    const program = finish(&builder, &table, &reporter, &options, fields, evaluation, invalid_link, temp) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSource => return .{ .diagnostic = .{ .location = options.layout.fragments[options.first].location, .issue = try reporter.diagnostic.?.clone(allocator) } },
    };

    return .{ .program = program };
}

fn finish(builder: *Builder, table: *frontend.types, reporter: *zx.Reporter, options: *const Options, fields: frontend.types.Fields, evaluation: []const u32, invalid_link: bool, temp: std.mem.Allocator) zx.Error!zx.ir.Program {
    const output = try table.object(fields);

    if (invalid_link) return reporter.fail(.contract, span, "Store initializer expression cannot be linked");

    const storage = &builder.expressions;

    const rows = entry.executeIn(temp, &.{
        .source = fields.names,
        .canonical = table.get(output).object.names,
        .target = &.{ .expression = storage.count(), .extra = storage.extra.items.len, .type_id = @backingInt(output) },
        .evaluation = evaluation,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    try storage.reserveObject(builder.allocator, rows.indices.len, rows.values.len);

    storage.extra.appendAssumeCapacity(rows.evaluation_count);
    storage.extra.appendSliceAssumeCapacity(rows.indices);
    storage.extra.appendSliceAssumeCapacity(rows.values);
    storage.extra.appendSliceAssumeCapacity(rows.values);

    _ = storage.appendHeader(@fromBackingInt(@backingInt(rows.kind)), rows.lhs, rows.rhs, @fromBackingInt(rows.type_id), span);

    var program: zx.ir.Program = .{
        .file_name = options.owner,
        .types = table.items.view(),
        .native_modules = options.native_modules,
        .symbols = builder.symbols.view(),
        .expressions = builder.expressions.view(),
        .input_type = input_type,
        .output_type = output,
        .body = try zx.ir.ControlBody.fromValues(builder.allocator, &.{.{ .result = @fromBackingInt(rows.root) }}),
    };

    program.output_ownership = try frontend.analyzeOwnership(builder.allocator, program, reporter);

    if (try frontend.validateIr(builder.allocator, program)) |issue| return reporter.fail(issue.code, issue.span, issue.message);

    return program;
}

pub const Layout = struct {
    fragments: []const rx.ast.Node,
    fields: []const []const u8,
    expressions: []const []const u8,
    names: []const []const u8,
    ends: []const u64,
    text: []const u8,
    pub const Grouped = struct {
        fragments: []const rx.ast.Node,
        offsets: []const u64,
        starts: []const u32,
        next: []const ?u32,
    };
    pub const Columns = struct {
        fields: []const []const u8,
        expressions: []const []const u8,
        names: []const []const u8,
        ends: []const u64,
        text: []const u8,
    };
    pub fn group(allocator: std.mem.Allocator, store: rx.ast.Node, grouping: rx.store.Groups) std.mem.Allocator.Error!Grouped {
        const fragments = store.children[grouping.first..];

        return .{ .fragments = fragments, .offsets = grouping.offsets orelse try allocator.dupe(u64, &.{ 0, fragments[0].children.len }), .starts = grouping.starts, .next = grouping.next };
    }

    pub fn fromColumns(grouped: Grouped, columns: Columns) Layout {
        return .{ .fragments = grouped.fragments, .fields = columns.fields, .expressions = columns.expressions, .names = columns.names, .ends = columns.ends, .text = columns.text };
    }
    pub fn field(self: Layout, index: usize) *const rx.ast.Node {
        return @ptrCast(@alignCast(self.fields[index].ptr));
    }
};

pub const FieldTypes = struct {
    const target = @import("../call/target.zig");
    pub const Resolved = union(enum) { resolved: struct { types: zx.ir.TypeStorage, fields: []const zx.ir.TypeId }, diagnostic: expression.Diagnostic };

    pub fn resolve(allocator: std.mem.Allocator, temporary: std.mem.Allocator, owner: []const u8, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export) std.mem.Allocator.Error!Resolved {
        var parsed = try frontend.parseModule(temporary, layout.text, owner);

        defer parsed.deinit();

        if (parsed.diagnostic()) |issue| return .{ .diagnostic = try mapped(temporary, layout, issue) };

        const indexed = parsed.indexed;
        const admission = @import("../project/contracts.zig").validateIndexed(indexed.source, indexed.output, layout.names, layout.ends);

        if (!admission.valid) {
            const offset = @as(usize, @intCast(layout.ends[0])) - 1 - layout.expressions[0].len;

            return .{ .diagnostic = try mapped(temporary, layout, .{ .code = .syntax, .span = .{ .start = offset, .end = offset }, .message = "Field.type must contain exactly one ZX type expression" }) };
        }

        var types = try frontend.type_table.storage(allocator, base);
        const fields = try temporary.alloc(zx.ir.TypeId, layout.fields.len);
        var scratch = std.heap.ArenaAllocator.init(temporary);

        defer scratch.deinit();

        if (try frontend.type_batch.resolve(&scratch, .{ .allocator = allocator, .target = &types, .ids = fields, .aliases = aliases, .store = .{ .mismatch = admission.mismatch, .ends = layout.ends, .expressions = layout.expressions } }, indexed.source, indexed.output)) |issue| {
            return .{ .diagnostic = try mapped(temporary, layout, issue) };
        }

        return .{ .resolved = .{ .types = types, .fields = fields } };
    }
    fn mapped(allocator: std.mem.Allocator, layout: Layout, issue: zx.Diagnostic) std.mem.Allocator.Error!expression.Diagnostic {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxStoreTypeDiagnostic", "rx_store_type_diagnostic");
        const input: std.meta.Child(rule.Input) = .{ .ends = layout.ends, .expressions = layout.expressions, .offset = issue.span.start };
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const position = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;
        const attribute = target.attribute(layout.field(@intCast(position.field)).*, "type");
        const location = rx.attributeLocation(attribute, @intCast(position.relative)) orelse attribute.value_location;

        return .{ .location = location, .issue = .{ .code = issue.code, .span = .{ .start = location.offset, .end = location.offset }, .message = try allocator.dupe(u8, issue.message) } };
    }
    pub fn contextDiagnostic(allocator: std.mem.Allocator, layout: Layout, message: []const u8) std.mem.Allocator.Error!expression.Diagnostic {
        return mapped(allocator, layout, .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = message });
    }
};
