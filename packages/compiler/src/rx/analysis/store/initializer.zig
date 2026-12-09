const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const expression = @import("../expression.zig");
const Declarations = @import("../project/prepare.zig").Declarations;
const program_host = @import("../program.zig");
pub const Value = union(enum) { program: zx.ir.Program, diagnostic: expression.Diagnostic };

pub const Options = struct {
    owner: []const u8,
    location: rx.ast.Location,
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
    var fields = try frontend.types.Fields.init(allocator, items.len);
    var compiled = try std.ArrayList(expression.Result).initCapacity(temp, items.len);

    defer {
        for (compiled.items) |*item| item.deinit();

        compiled.deinit(temp);
    }

    for (items, 0..) |item, position| {
        const name_attr, const value_attr, const type_id = .{ Declarations.attribute(item.name), Declarations.attribute(item.value), options.field_types[@intCast(item.index)] };
        var parsed = try expression.Attribute.parseBorrowed(backing, value_attr.*, options.owner);

        defer parsed.deinit();

        var initial = try expression.compileParsed(backing, &parsed, value_attr.*, .{
            .types = options.types.view(), .borrow_types = true, .type_storage = options.types, .type_allocator = allocator,
            .native_modules = options.native_modules, .alias_columns = options.aliases, .expected = type_id, .scratch_backing = backing,
        }, false);

        if (initial.value == .diagnostic) {
            var issue = initial.value.diagnostic;

            issue.issue = try issue.issue.clone(allocator);

            initial.deinit();

            return .{ .diagnostic = issue };
        }

        fields.set(position, try allocator.dupe(u8, name_attr.value), type_id);
        compiled.appendAssumeCapacity(initial);
    }

    var reporter: zx.Reporter = .{};
    var table: frontend.types = .{ .allocator = allocator, .reporter = &reporter, .declarations = &.{}, .items = options.types.* };
    defer options.types.* = table.items;

    const program = finish(allocator, &table, &reporter, &options, fields, compiled.items, temp) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSource => return .{ .diagnostic = .{ .location = options.location, .issue = try reporter.diagnostic.?.clone(allocator) } },
    };

    return .{ .program = program };
}

fn finish(allocator: std.mem.Allocator, table: *frontend.types, reporter: *zx.Reporter, options: *const Options, fields: frontend.types.Fields, compiled: []const expression.Result, temp: std.mem.Allocator) zx.Error!zx.ir.Program {
    const output = try table.object(fields);
    const Item = std.meta.Elem(@FieldType(entry.ValueInput, "items"));
    const packed_items = try temp.alloc(Item, compiled.len);

    for (compiled, packed_items) |item, *slot| slot.* = program_host.packInlineProgram(Item, &item.value.ir);

    const out = entry.executeCanonical(temp, .{
        .source = fields.names, .canonical = table.get(output).object.names, .items = packed_items,
        .void_type = @backingInt(input_type), .output_type = @backingInt(output), .copy_tag = @backingInt(zx.ir.SymbolTable.Ownership.Copy),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (out.message) |message| return reporter.fail(.contract, span, message);

    const rows, const out_builder = .{ out.rows.?, out.builder.? };
    var symbols: zx.ir.SymbolStorage, var expressions: zx.ir.ExpressionStorage = .{ .{}, .{} };

    errdefer { zx.columns.storage.deinit(&symbols, allocator); expressions.deinit(allocator); }

    try program_host.materializeSymbols(allocator, out_builder.sym_text, out_builder.sym_loc, &symbols);
    try program_host.materializeExpressions(allocator, out_builder.exprs, out_builder.tail, &expressions);
    try expressions.reserveObject(allocator, rows.rhs, rows.evaluation_count);

    expressions.extra.appendSliceAssumeCapacity(rows.extra_words);

    _ = expressions.appendHeader(@fromBackingInt(@backingInt(rows.kind)), rows.lhs, rows.rhs, @fromBackingInt(rows.type_id), span);

    var program: zx.ir.Program = .{
        .file_name = options.owner, .types = table.items.view(), .native_modules = options.native_modules,
        .symbols = zx.columns.storage.items(zx.ir.SymbolTable, &symbols), .expressions = expressions.view(),
        .input_type = input_type, .output_type = output, .body = try zx.ir.ControlBody.fromValues(allocator, &.{.{ .result = @fromBackingInt(rows.root) }}),
    };

    program.output_ownership = try frontend.analyzeOwnership(allocator, program, reporter);

    if (try frontend.validateIr(allocator, program)) |issue| return reporter.fail(issue.code, issue.span, issue.message);

    return program;
}

const prepare = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPrepareStoreDefinition", "rx_prepare_store_definition");
const Layout = @FieldType(prepare.ValueOutput, "layout");

pub const FieldTypes = struct {
    pub const Resolved = union(enum) { resolved: struct { types: zx.ir.TypeStorage, fields: []const zx.ir.TypeId }, diagnostic: expression.Diagnostic };

    pub fn resolve(allocator: std.mem.Allocator, temporary: std.mem.Allocator, owner: []const u8, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export) std.mem.Allocator.Error!Resolved {
        var parsed = try frontend.parseModule(temporary, layout.text, owner);

        defer parsed.deinit();

        if (parsed.diagnostic()) |issue| return .{ .diagnostic = try mapped(temporary, layout, issue) };

        const indexed = parsed.indexed;
        const admission = @import("../project/contracts.zig").validateIndexed(indexed.source, indexed.output, layout.names, layout.ends);

        if (!admission.valid) return .{ .diagnostic = try mapped(temporary, layout, .{ .code = .syntax, .span = span, .message = "Field.type must contain exactly one ZX type expression" }) };

        var types = try frontend.type_table.storage(allocator, base);
        const fields = try temporary.alloc(zx.ir.TypeId, layout.fields.len);
        var scratch = std.heap.ArenaAllocator.init(temporary);

        defer scratch.deinit();

        if (try frontend.type_batch.resolve(&scratch, .{ .allocator = allocator, .target = &types, .ids = fields, .aliases = aliases, .store = .{ .mismatch = admission.mismatch, .ends = layout.ends, .expressions = layout.expressions } }, indexed.source, indexed.output)) |issue| {
            return .{ .diagnostic = try mapped(temporary, layout, issue) };
        }

        return .{ .resolved = .{ .types = types, .fields = fields } };
    }
    pub fn mapped(allocator: std.mem.Allocator, layout: Layout, issue: zx.Diagnostic) std.mem.Allocator.Error!expression.Diagnostic {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxStoreTypeDiagnostic", "rx_store_type_diagnostic");
        const input: rule.ValueInput = .{ .ends = layout.ends, .expressions = layout.expressions, .offset = issue.span.start };
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const position = zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable;
        const attribute = Declarations.attribute(layout.attributes[@intCast(position.field)]).*;
        const location = rx.attributeLocation(attribute, @intCast(position.relative)) orelse attribute.value_location;

        return .{ .location = location, .issue = .{ .code = issue.code, .span = .{ .start = location.offset, .end = location.offset }, .message = try allocator.dupe(u8, issue.message) } };
    }
};
