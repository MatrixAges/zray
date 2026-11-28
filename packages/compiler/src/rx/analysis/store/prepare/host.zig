const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Store = @import("../../store.zig");
const Layout = @import("../initializer.zig").Layout;
const Error = std.mem.Allocator.Error || error{InvalidSource};
const generated = @import("rx_options").generated_graph;

pub const Frame = struct {
    allocator: std.mem.Allocator,
    temporary: std.mem.Allocator,
    backing: std.mem.Allocator,
    options: *const Store.Options,
    path: []const u8,
    name: []const u8,
    version: u32,
    groups: ?rx.store.Groups,
    value_imports: ?frontend.expressions.BindingColumns,
    layout: Layout = undefined,
    types: zx.ir.TypeStorage = undefined,
    field_types: []const zx.ir.TypeId = undefined,
    values: frontend.expressions.BindingColumns = undefined,
    natives: zx.ir.NativeModuleTable = undefined,
    objects: []Store.Object = undefined,
    complete: zx.ir.TypeTable = undefined,
    result: Store.Value = undefined,
    fn diagnostic(self: *Frame, issue: @import("../../expression.zig").Diagnostic) Error {
        self.result = try Store.failure(self.allocator, self.path, issue.location, @tagName(issue.issue.code), issue.issue.message);

        return error.InvalidSource;
    }
};

pub fn run(frame: *Frame) std.mem.Allocator.Error!Store.Value {
    if (comptime generated) {
        const rule = @import("generated_rx_prepare_store_definition");
        const Input = std.meta.Child(rule.Input);
        const Shared = std.meta.Child(@FieldType(Input, "shared"));
        const options = frame.options;
        const table = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Shared, "table")), options.types);
        const origins = @TypeOf(options.nominal_types).borrow(std.meta.Child(@FieldType(Shared, "origins")), options.nominal_types);
        const aliases = zx.memory.borrowNamedRows("type_id", options.aliases);
        var arena = std.heap.ArenaAllocator.init(frame.backing);

        defer arena.deinit();

        const State = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

        var snapshot: std.meta.Child(State) = .{
            .step = .CollectLayout,
            .message = null,
            .row = null,
            .count = null,
        };

        var store: State = &snapshot;

        const Host = struct {
            frame: *Frame,
            store_0: *State,
            snapshot: *std.meta.Child(State),
            pub fn commit(self: *@This(), pending: anytype) Error!void {
                const effect = pending.store_0 orelse return;
                const work = self.frame;

                switch (effect.step) {
                    .CollectLayout => try collectLayout(work),
                    .RejectContext => return rejectContext(work, effect.message.?),
                    .ResolveTypes => try resolveTypes(work),
                    .ReserveObjects => {
                        self.snapshot.* = effect.*;
                        self.snapshot.count = try reserveObjects(work);
                        self.store_0.* = self.snapshot;
                    },
                    .CompileObject => try compileObject(work, effect.row.?),
                    .FreezeTypes => work.complete = work.types.view(),
                    .Publish => try publish(work),
                }
            }
        };

        var host: Host = .{ .frame = frame, .store_0 = &store, .snapshot = &snapshot };

        rule.executeIn(arena.allocator(), &.{
            .shared = &.{
                .table = &table,
                .modules = zx.columns.pointer(@FieldType(Shared, "modules"), &options.native_modules),
                .origins = &origins,
                .names = options.nominal_types.names,
                .scalar_count = std.enums.values(zx.ir.Scalar).len,
                .maximum_count = std.math.maxInt(u32),
            },
            .aliases = &.{ .aliases = @ptrCast(&aliases), .length = aliases.len, .type_count = options.types.count() },
        }, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSource => return frame.result,
            else => unreachable,
        };
    } else seed(frame) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSource => return frame.result,
    };

    return frame.result;
}

fn collectLayout(frame: *Frame) std.mem.Allocator.Error!void {
    frame.layout = try Layout.build(frame.temporary, frame.options.node, frame.groups);
}

fn rejectContext(frame: *Frame, message: []const u8) Error!void {
    return frame.diagnostic(try Types.contextDiagnostic(frame.temporary, frame.layout, message));
}

fn resolveTypes(frame: *Frame) Error!void {
    const result = try Types.resolve(frame.allocator, frame.temporary, frame.path, frame.layout, frame.options.types, frame.options.aliases);

    if (result == .diagnostic) return frame.diagnostic(result.diagnostic);

    frame.types = result.resolved.types;
    frame.field_types = result.resolved.fields;
}

fn reserveObjects(frame: *Frame) std.mem.Allocator.Error!u64 {
    frame.values = frame.value_imports orelse try @import("../../project/type_imports.zig").values(frame.temporary, frame.types.view(), frame.options.aliases);
    frame.natives = try frontend.native_context.copy(frame.allocator, frame.options.native_modules);
    frame.objects = try frame.allocator.alloc(Store.Object, frame.layout.starts.len);

    return frame.objects.len;
}

fn compileObject(frame: *Frame, row: u64) Error!void {
    const first = frame.layout.starts[@intCast(row)];

    const initialized = try @import("../initializer.zig").compile(frame.allocator, frame.backing, .{
        .owner = frame.path,
        .layout = frame.layout,
        .first = first,
        .field_types = frame.field_types,
        .types = &frame.types,
        .native_modules = frame.natives,
        .aliases = frame.values,
    });

    if (initialized == .diagnostic) return frame.diagnostic(initialized.diagnostic);

    const name = @import("../../call/target.zig").attribute(frame.layout.fragments[first], "name").value;

    frame.objects[@intCast(row)] = .{
        .name = try frame.allocator.dupe(u8, name),
        .identity = try objectIdentity(frame.allocator, frame.path, name),
        .initial = initialized.program,
    };
}

fn publish(frame: *Frame) std.mem.Allocator.Error!void {
    for (frame.objects) |*object| {
        object.initial.types = frame.complete;
    }

    frame.result = .{ .definition = .{
        .source_path = frame.path,
        .name = try frame.allocator.dupe(u8, frame.name),
        .version = frame.version,
        .types = frame.complete,
        .objects = frame.objects,
    } };
}

fn seed(frame: *Frame) Error!void {
    const options = frame.options;
    const types = options.types;

    try collectLayout(frame);

    if (types.count() != 0 and !frontend.validateTypes(types)) return rejectContext(frame, "invalid shared Store type table");
    if (!frontend.native_context.valid(types, options.native_modules)) return rejectContext(frame, "invalid shared native module table");
    if (!try frontend.validateNominalTypes(types, options.nominal_types)) return rejectContext(frame, "invalid shared nominal type table");

    for (options.aliases) |alias| {
        if (@backingInt(alias.type_id) >= types.count()) return rejectContext(frame, "Store type alias is missing from the shared type table");
    }

    try resolveTypes(frame);

    const count = try reserveObjects(frame);

    for (0..count) |row| try compileObject(frame, row);

    frame.complete = frame.types.view();

    try publish(frame);
}

fn objectIdentity(allocator: std.mem.Allocator, scope: []const u8, object: []const u8) std.mem.Allocator.Error![]const u8 {
    if (comptime !@import("rx_options").generated_graph) {
        return std.fmt.allocPrint(allocator, "$store.{s}:{s}", .{ scope, object });
    }

    const rule = @import("generated_rx_store_slot_name");
    const input: std.meta.Child(rule.Input) = .{ .scope = scope, .object = object, .identity = true };

    return zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };
}

const Types = struct {
    const target = @import("../../call/target.zig");
    const Diagnostic = @import("../../expression.zig").Diagnostic;
    pub const Value = union(enum) { resolved: struct { types: zx.ir.TypeStorage, fields: []const zx.ir.TypeId }, diagnostic: Diagnostic };

    pub fn resolve(allocator: std.mem.Allocator, temporary: std.mem.Allocator, owner: []const u8, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export) std.mem.Allocator.Error!Value {
        var parsed = try frontend.parseModule(temporary, layout.text, owner);

        defer parsed.deinit();

        if (parsed.diagnostic()) |issue| return .{ .diagnostic = try mapped(temporary, layout, issue) };

        return switch (parsed) {
            .native => |native| native: {
                const program = native.value.parsed.ast;

                if (program.imports.len != 0 or program.constants.len != 0 or program.body != null or program.contracts.len != 0 or program.has_store) break :native invalid(temporary, layout);

                break :native resolveDeclarations(allocator, temporary, layout, base, aliases, frontend.type_views.Native{ .items = program.declarations });
            },
            .indexed => |indexed| if (comptime @TypeOf(indexed) != void) indexed: {
                const output = indexed.output;

                if (comptime generated) {
                    const admission = @import("../../project/contracts.zig").validateIndexed(indexed.source, output, layout.names, layout.ends);

                    if (!admission.valid) break :indexed invalid(temporary, layout);

                    break :indexed resolveIndexed(allocator, temporary, layout, base, aliases, indexed.source, output, admission.mismatch);
                }

                if (output.imports.len != 0 or output.constants.len != 0 or output.body != null or output.contracts.len != 0 or output.has_store) break :indexed invalid(temporary, layout);

                break :indexed resolveDeclarations(allocator, temporary, layout, base, aliases, frontend.type_views.Indexed(@TypeOf(output)){ .source = indexed.source, .storage = output });
            } else unreachable,
        };
    }
    fn resolveIndexed(allocator: std.mem.Allocator, temporary: std.mem.Allocator, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export, text: []const u8, output: anytype, mismatch: ?usize) std.mem.Allocator.Error!Value {
        var types = try frontend.type_table.storage(allocator, base);
        const fields = try temporary.alloc(zx.ir.TypeId, layout.fields.len);
        var scratch = std.heap.ArenaAllocator.init(temporary);

        defer scratch.deinit();

        const request: frontend.type_batch.Request = .{
            .allocator = allocator,
            .target = &types,
            .ids = fields,
            .aliases = aliases,
            .store = .{ .mismatch = mismatch, .ends = layout.ends, .expressions = layout.expressions },
        };

        if (try frontend.type_batch.resolve(&scratch, request, text, output)) |issue| {
            return .{ .diagnostic = try mapped(temporary, layout, issue) };
        }

        return .{ .resolved = .{ .types = types, .fields = fields } };
    }
    fn resolveDeclarations(allocator: std.mem.Allocator, temporary: std.mem.Allocator, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export, view: anytype) std.mem.Allocator.Error!Value {
        if (view.declarations().count() != layout.fields.len) return invalid(temporary, layout);

        const storage = if (comptime @hasField(@TypeOf(view), "storage")) .{ .types = view.storage.types, .type_order = view.storage.type_order } else .{};
        const resolving = if (comptime @hasField(@TypeOf(view), "storage")) frontend.type_views.Indexed(@TypeOf(storage)){ .source = view.source, .storage = storage } else frontend.type_views.Native{ .items = &.{} };
        var reporter: zx.Reporter = .{};
        var types = frontend.types{ .allocator = allocator, .reporter = &reporter, .declarations = &.{}, .aliases = aliases, .items = try frontend.type_table.storage(allocator, base) };

        types.initialize() catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return .{ .diagnostic = try mapped(temporary, layout, reporter.diagnostic.?) };
        };

        const fields = try temporary.alloc(zx.ir.TypeId, layout.fields.len);
        var declarations = view.declarations().iterator();

        for (fields, 0..) |*field, index| {
            const declaration = declarations.next().?;

            if (declaration.name.span.start != layout.nameStart(index) or !std.mem.eql(u8, declaration.name.text, layout.names[index])) return invalid(temporary, layout);

            const id = types.resolveView(resolving, declaration.value) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return .{ .diagnostic = try mapped(temporary, layout, reporter.diagnostic.?) };
            };

            if (id == frontend.types.scalarId(.void)) {
                const offset = layout.typeStart(index);

                return .{ .diagnostic = try mapped(temporary, layout, .{ .code = .type_mismatch, .span = .{ .start = offset, .end = offset }, .message = "Store fields cannot have void type" }) };
            }

            field.* = id;
        }

        return .{ .resolved = .{ .types = types.items, .fields = fields } };
    }
    fn invalid(allocator: std.mem.Allocator, layout: Layout) std.mem.Allocator.Error!Value {
        const offset = layout.typeStart(0);

        return .{ .diagnostic = try mapped(allocator, layout, .{ .code = .syntax, .span = .{ .start = offset, .end = offset }, .message = "Field.type must contain exactly one ZX type expression" }) };
    }
    fn mapped(allocator: std.mem.Allocator, layout: Layout, issue: zx.Diagnostic) std.mem.Allocator.Error!Diagnostic {
        const position = if (comptime generated) locate(layout, issue.span.start) else seedLocation(layout, issue.span.start);
        const attribute = target.attribute(layout.fields[position.field].*, "type");
        const location = rx.attributeLocation(attribute, position.relative) orelse attribute.value_location;

        return .{ .location = location, .issue = .{ .code = issue.code, .span = .{ .start = location.offset, .end = location.offset }, .message = try allocator.dupe(u8, issue.message) } };
    }

    const Location = struct { field: usize, relative: usize };

    fn locate(layout: Layout, offset: usize) Location {
        const rule = @import("generated_rx_store_type_diagnostic");
        const input: std.meta.Child(rule.Input) = .{ .ends = layout.ends, .expressions = layout.expressions, .offset = offset };
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const position = zx.columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;

        return .{ .field = @intCast(position.field), .relative = @intCast(position.relative) };
    }
    fn seedLocation(layout: Layout, offset: usize) Location {
        var low: usize = 0;
        var high = layout.fields.len;

        while (low < high) {
            const middle = low + (high - low) / 2;

            if (layout.typeStart(middle) <= offset) low = middle + 1 else high = middle;
        }

        const field = low -| 1;

        return .{ .field = field, .relative = @min(offset -| layout.typeStart(field), layout.expressions[field].len) };
    }
    pub fn contextDiagnostic(allocator: std.mem.Allocator, layout: Layout, message: []const u8) std.mem.Allocator.Error!Diagnostic {
        return mapped(allocator, layout, .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = message });
    }
};
