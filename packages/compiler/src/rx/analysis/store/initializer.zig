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

pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options, items: anytype) rx.HostError!Value {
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
        error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
        error.InvalidSource => return .{ .diagnostic = .{ .location = options.location, .issue = try reporter.diagnostic.?.clone(allocator) } },
    };

    return .{ .program = program };
}

fn finish(allocator: std.mem.Allocator, table: *frontend.types, reporter: *zx.Reporter, options: *const Options, fields: frontend.types.Fields, compiled: []const expression.Result, temp: std.mem.Allocator) (zx.Error || error{InternalOverflow})!zx.ir.Program {
    const output = try table.object(fields);
    const Item = std.meta.Elem(@FieldType(entry.ValueInput, "items"));
    const packed_items = try temp.alloc(Item, compiled.len);

    for (compiled, packed_items) |item, *slot| slot.* = program_host.packInlineProgram(Item, &item.value.ir);

    const out = entry.executeCanonical(temp, .{
        .source = fields.names, .canonical = table.get(output).object.names, .items = packed_items,
        .void_type = @backingInt(input_type), .output_type = @backingInt(output), .copy_tag = @backingInt(zx.ir.SymbolTable.Ownership.Copy),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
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

    pub fn resolve(allocator: std.mem.Allocator, temporary: std.mem.Allocator, _: []const u8, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export) rx.HostError!Resolved {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResolveStoreFields", "rx_resolve_store_fields");
        const Req = rule.ValueInput;
        const Aliases = @FieldType(Req, "aliases");
        const rows = zx.ir.Export.borrowNames(aliases);
        const alias_view: Aliases = .{ .group = null, .rows = if (rows.count == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Aliases, "rows")).optional.child, &rows), .row_count = rows.count, .names = &.{}, .ids = &.{} };
        const req: Req = .{ .text = layout.text, .names = layout.names, .ends = layout.ends, .expressions = layout.expressions, .base = zx.ir.TypeTable.borrow(@FieldType(Req, "base"), base), .aliases = alias_view };

        const result = rule.executeCanonical(temporary, req) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (result.diagnostic) |issue| return .{ .diagnostic = try locateDiagnostic(temporary, layout, issue.field, issue.relative, std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse .syntax, issue.message) };

        var types = try frontend.type_table.storage(allocator, base);

        errdefer types.deinit(allocator);

        if (result.publication) |plan| try frontend.type_table.commitPlan(allocator, &types, null, plan);

        return .{ .resolved = .{ .types = types, .fields = @ptrCast(result.ids) } };
    }
    pub fn locateDiagnostic(allocator: std.mem.Allocator, layout: Layout, field: u64, relative: u64, code: @FieldType(zx.Diagnostic, "code"), message: []const u8) std.mem.Allocator.Error!expression.Diagnostic {
        const attribute = Declarations.attribute(layout.attributes[@intCast(field)]).*;
        const location = rx.attributeLocation(attribute, @intCast(relative)) orelse attribute.value_location;

        return .{ .location = location, .issue = .{ .code = code, .span = .{ .start = location.offset, .end = location.offset }, .message = try allocator.dupe(u8, message) } };
    }
};
