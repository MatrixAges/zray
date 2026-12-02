const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const expression = @import("../expression.zig");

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

pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Value {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    var state = State.init(allocator, backing, scratch.allocator(), &options);

    defer state.deinit();

    if (comptime @import("rx_options").generated_graph) return run(&state);

    return @import("initializer/seed.zig").run(&state);
}

const Declarations = @import("../project/prepare.zig").Declarations;
const entry = @import("generated_rx_compile_store_initializer");
const Request = std.meta.Child(entry.Input);
const Error = std.mem.Allocator.Error;
const StoreState = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const ObjectTarget = std.meta.Child(@FieldType(std.meta.Child(StoreState), "target"));

const Frame = struct {
    state: *State,
    store_0: *StoreState,
    snapshot: *std.meta.Child(StoreState),
    target: *ObjectTarget,
    pub fn commit(frame: *Frame, pending: anytype) zx.Error!void {
        const effect = pending.store_0 orelse return;
        const state = frame.state;

        switch (effect.step) {
            .Prepare => try state.prepare(@intCast(effect.index.?), false),
            .Compile => {
                try state.openField(@intCast(effect.index.?), Declarations.attribute(effect.name.?), Declarations.attribute(effect.value.?));

                frame.snapshot.* = effect.*;
                frame.snapshot.valid = try state.compileField();
                frame.store_0.* = frame.snapshot;
            },
            .PublishField => {
                defer state.releaseField();

                try state.recordField(@intCast(effect.position.?), false);

                frame.snapshot.* = effect.*;
                frame.snapshot.valid = true;
                frame.snapshot.expression = if (effect.link.?) try state.linkExpression() else null;
                frame.store_0.* = frame.snapshot;
            },
            .Resolve => {
                try state.resolveType();

                frame.snapshot.* = effect.*;
                frame.snapshot.source = state.names;
                frame.snapshot.canonical = state.table.?.get(state.output).object.names;
                const storage = &state.builder.expressions;

                frame.target.* = .{
                    .expression = storage.count(),
                    .object = storage.object_first.items.len,
                    .fields = storage.object_field_indices.items.len,
                    .evaluation = storage.object_evaluation_values.items.len,
                    .type_id = @backingInt(state.output),
                };

                frame.snapshot.target = frame.target;
                frame.store_0.* = frame.snapshot;
            },
            .InvalidLink => return state.invalidLink(),
            .Finish => try state.finishObject(effect.object_rows.?),
            .AnalyzeOwnership => try state.analyzeOwnership(),
            .Verify => try state.verifyProgram(),
        }
    }
};

fn run(state: *State) Error!Value {
    const options = state.options;
    const Fields = std.meta.Child(@FieldType(Request, "fields"));
    const FieldLayout = std.meta.Child(@FieldType(Fields, "layout"));
    const Execution = @import("../project.zig").execution;
    var target: ObjectTarget = .{ .expression = 0, .object = 0, .fields = 0, .evaluation = 0, .type_id = 0 };

    var snapshot = Execution.snapshot(std.meta.Child(StoreState), .{
        .step = .Prepare,
        .valid = false,
        .source = @as([]const []const u8, &.{}),
        .canonical = @as([]const []const u8, &.{}),
        .target = &target,
    });

    var store: StoreState = &snapshot;
    var frame: Frame = .{ .state = state, .store_0 = &store, .snapshot = &snapshot, .target = &target };

    const input: Request = .{
        .layout = &.{ .offsets = options.layout.offsets, .next = options.layout.next },
        .fields = &.{
            .nodes = options.layout.fields,
            .layout = &comptime rx.astLayout(FieldLayout),
        },
        .first = options.first,
    };

    var buffer: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, state.temporary);

    entry.executeIn(scratch.allocator(), &input, &frame) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        error.InvalidSource => return .{ .diagnostic = try state.report() },
        else => unreachable,
    };

    return if (state.diagnostic) |issue| .{ .diagnostic = issue } else .{ .program = state.program };
}

pub const Layout = struct {
    const generated = @import("rx_options").generated_graph;
    const Self = @This();
    const Field = if (generated) []const u8 else *const rx.ast.Node;

    fragments: []const rx.ast.Node,
    offsets: []const u64,
    fields: []const Field,
    expressions: []const []const u8,
    starts: []const u32,
    next: []const ?u32,
    names: []const []const u8,
    ends: []const u64,
    text: []const u8,
    pub const Grouped = struct {
        fragments: []const rx.ast.Node,
        offsets: []const u64,
        starts: []const u32,
        next: []const ?u32,
    };

    pub fn group(allocator: std.mem.Allocator, store: rx.ast.Node, groups: ?rx.store.Groups) std.mem.Allocator.Error!Grouped {
        const grouping = groups orelse try rx.store.groupSeed(allocator, store);
        const fragments = store.children[grouping.first..];

        return .{
            .fragments = fragments,
            .offsets = grouping.offsets orelse try allocator.dupe(u64, &.{ 0, fragments[0].children.len }),
            .starts = grouping.starts,
            .next = grouping.next,
        };
    }

    pub fn fromColumns(grouped: Grouped, columns: Columns) Self {
        return .{
            .fragments = grouped.fragments,
            .offsets = grouped.offsets,
            .fields = columns.fields,
            .expressions = columns.expressions,
            .starts = grouped.starts,
            .next = grouped.next,
            .names = columns.names,
            .ends = columns.ends,
            .text = columns.text,
        };
    }
    pub const Columns = struct {
        fields: []const Field,
        expressions: []const []const u8,
        names: []const []const u8,
        ends: []const u64,
        text: []const u8,
    };
    pub fn field(self: Self, index: usize) *const rx.ast.Node {
        if (comptime generated) return @ptrCast(@alignCast(self.fields[index].ptr));

        return self.fields[index];
    }
    pub fn typeStart(self: Self, index: usize) usize {
        return self.typeEnd(index) - self.expressions[index].len;
    }

    pub fn typeEnd(self: Self, index: usize) usize {
        return @as(usize, @intCast(self.ends[index])) - 1;
    }

    pub fn nameStart(self: Self, index: usize) usize {
        const base: usize = if (index == 0) 0 else @intCast(self.ends[index - 1]);

        return base + "export type ".len;
    }
};

pub const State = struct {
    const Builder = @import("../program.zig").Builder;
    const Self = @This();
    pub const span: zx.Span = .{ .start = 0, .end = 0 };

    const input_type = frontend.types.scalarId(.void);

    const Field = struct {
        name: *const rx.ast.Attribute = undefined,
        value: *const rx.ast.Attribute = undefined,
        type_id: zx.ir.TypeId = undefined,
        parsed: ?frontend.ExpressionInput.Result = null,
        initial: ?expression.Result = null,
    };
    options: *const Options,
    backing: std.mem.Allocator,
    temporary: std.mem.Allocator,
    builder: Builder,
    fields: frontend.types.Fields = undefined,
    names: [][]const u8 = undefined,
    evaluation: []u32 = undefined,
    field: Field = .{},
    table: ?frontend.types = null,
    reporter: zx.Reporter = .{},
    output: zx.ir.TypeId = undefined,
    program: zx.ir.Program = undefined,
    diagnostic: ?expression.Diagnostic = null,
    pub fn init(allocator: std.mem.Allocator, backing: std.mem.Allocator, temporary: std.mem.Allocator, options: *const Options) Self {
        return .{
            .options = options,
            .backing = backing,
            .temporary = temporary,
            .builder = .{ .allocator = allocator, .types = options.types.view(), .native_modules = options.native_modules },
        };
    }

    pub fn deinit(self: *Self) void {
        self.releaseField();
        self.builder.linking_scratch.deinit();

        if (self.table) |*table| self.options.types.* = table.items;
    }

    pub fn prepare(self: *Self, count: usize, comptime seed: bool) std.mem.Allocator.Error!void {
        self.fields = try frontend.types.Fields.init(self.builder.allocator, count);
        // The native constructor sorts its input in place.
        self.names = if (seed) try self.temporary.alloc([]const u8, count) else self.fields.names;

        if (seed) self.evaluation = try self.temporary.alloc(u32, count);

        _ = try self.builder.symbol("in", input_type, span);
    }

    pub fn openField(self: *Self, row: usize, name: *const rx.ast.Attribute, value: *const rx.ast.Attribute) std.mem.Allocator.Error!void {
        self.field.name = name;
        self.field.value = value;
        self.field.type_id = self.options.field_types[row];
        self.field.parsed = try @import("../expression.zig").Attribute.parseBorrowed(self.backing, value.*, self.options.owner);
    }

    pub fn compileField(self: *Self) std.mem.Allocator.Error!bool {
        const options = self.options;
        const field = &self.field;

        field.initial = try expression.compileParsed(self.backing, &field.parsed.?, field.value.*, .{
            .types = options.types.view(),
            .borrow_types = true,
            .type_storage = options.types,
            .type_allocator = self.builder.allocator,
            .native_modules = options.native_modules,
            .alias_columns = options.aliases,
            .expected = field.type_id,
            .scratch_backing = self.backing,
        }, false);

        if (field.initial.?.value == .diagnostic) {
            var issue = field.initial.?.value.diagnostic;
            issue.issue = try issue.issue.clone(self.builder.allocator);
            self.diagnostic = issue;

            return false;
        }

        return true;
    }
    pub fn recordField(self: *Self, position: usize, comptime seed: bool) std.mem.Allocator.Error!void {
        const name = try self.builder.allocator.dupe(u8, self.field.name.value);

        if (seed) self.names[position] = name;

        self.fields.set(position, name, self.field.type_id);
    }

    pub fn linkField(self: *Self, position: usize) std.mem.Allocator.Error!bool {
        self.evaluation[position] = (try self.linkExpression()) orelse return false;

        return true;
    }
    fn linkExpression(self: *Self) std.mem.Allocator.Error!?u32 {
        const linked = @import("../program.zig").inlineValue(&self.builder, self.field.initial.?.value.ir, false) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return null;
        };

        return @backingInt(linked);
    }
    pub fn releaseField(self: *Self) void {
        if (self.field.initial) |*initial| initial.deinit();
        if (self.field.parsed) |*parsed| parsed.deinit();

        self.field.initial = null;
        self.field.parsed = null;
    }

    pub fn resolveType(self: *Self) zx.Error!void {
        self.table = .{
            .allocator = self.builder.allocator,
            .reporter = &self.reporter,
            .declarations = &.{},
            .items = self.options.types.*,
        };

        self.output = try self.table.?.object(self.fields);
    }

    pub fn invalidLink(self: *Self) zx.Error {
        return self.reporter.fail(.contract, span, "Store initializer expression cannot be linked");
    }
    fn finishObject(self: *Self, rows: anytype) std.mem.Allocator.Error!void {
        const storage = &self.builder.expressions;

        try storage.reserveObject(self.builder.allocator, rows.object_count, rows.object_evaluation_count);

        inline for (.{ "object_first", "object_count", "object_evaluation_first", "object_evaluation_count" }) |name| {
            @field(storage, name).appendAssumeCapacity(@field(rows, name));
        }

        storage.object_field_indices.appendSliceAssumeCapacity(rows.indices);
        storage.object_field_values.appendSliceAssumeCapacity(rows.values);
        storage.object_evaluation_values.appendSliceAssumeCapacity(rows.values);

        _ = storage.appendHeader(@fromBackingInt(@backingInt(rows.kind)), rows.payload, @fromBackingInt(rows.type_id), span);

        try self.finishProgram(@fromBackingInt(rows.root));
    }
    pub fn finishProgram(self: *Self, root: zx.ir.ExprId) std.mem.Allocator.Error!void {
        self.program = .{
            .file_name = self.options.owner,
            .types = self.table.?.items.view(),
            .native_modules = self.options.native_modules,
            .symbols = self.builder.symbols.view(),
            .expressions = self.builder.expressions.view(),
            .input_type = input_type,
            .output_type = self.output,
            .body = try zx.ir.ControlBody.fromValues(self.builder.allocator, &.{.{ .result = root }}),
        };
    }

    pub fn analyzeOwnership(self: *Self) zx.Error!void {
        self.program.output_ownership = try frontend.analyzeOwnership(self.builder.allocator, self.program, &self.reporter);
    }

    pub fn verifyProgram(self: *Self) zx.Error!void {
        if (try frontend.validateIr(self.builder.allocator, self.program)) |issue| return self.reporter.fail(issue.code, issue.span, issue.message);
    }

    pub fn report(self: *const Self) std.mem.Allocator.Error!expression.Diagnostic {
        return .{
            .location = self.options.layout.fragments[self.options.first].location,
            .issue = try self.reporter.diagnostic.?.clone(self.builder.allocator),
        };
    }
};

pub const FieldTypes = struct {
    const generated = @import("rx_options").generated_graph;
    const target = @import("../call/target.zig");
    const Diagnostic = @import("../expression.zig").Diagnostic;
    pub const Resolved = union(enum) { resolved: struct { types: zx.ir.TypeStorage, fields: []const zx.ir.TypeId }, diagnostic: Diagnostic };

    pub fn resolve(allocator: std.mem.Allocator, temporary: std.mem.Allocator, owner: []const u8, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export) std.mem.Allocator.Error!Resolved {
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
                    const admission = @import("../project/contracts.zig").validateIndexed(indexed.source, output, layout.names, layout.ends);

                    if (!admission.valid) break :indexed invalid(temporary, layout);

                    break :indexed resolveIndexed(allocator, temporary, layout, base, aliases, indexed.source, output, admission.mismatch);
                }

                if (output.imports.len != 0 or output.constants.len != 0 or output.body != null or output.contracts.len != 0 or output.has_store) break :indexed invalid(temporary, layout);

                break :indexed resolveDeclarations(allocator, temporary, layout, base, aliases, frontend.type_views.Indexed(@TypeOf(output)){ .source = indexed.source, .storage = output });
            } else unreachable,
        };
    }
    fn resolveIndexed(allocator: std.mem.Allocator, temporary: std.mem.Allocator, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export, text: []const u8, output: anytype, mismatch: ?usize) std.mem.Allocator.Error!Resolved {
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
    fn resolveDeclarations(allocator: std.mem.Allocator, temporary: std.mem.Allocator, layout: Layout, base: zx.ir.TypeTable, aliases: []const zx.ir.Export, view: anytype) std.mem.Allocator.Error!Resolved {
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
    fn invalid(allocator: std.mem.Allocator, layout: Layout) std.mem.Allocator.Error!Resolved {
        const offset = layout.typeStart(0);

        return .{ .diagnostic = try mapped(allocator, layout, .{ .code = .syntax, .span = .{ .start = offset, .end = offset }, .message = "Field.type must contain exactly one ZX type expression" }) };
    }
    fn mapped(allocator: std.mem.Allocator, layout: Layout, issue: zx.Diagnostic) std.mem.Allocator.Error!Diagnostic {
        const position = if (comptime generated) locate(layout, issue.span.start) else seedLocation(layout, issue.span.start);
        const attribute = target.attribute(layout.field(position.field).*, "type");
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
