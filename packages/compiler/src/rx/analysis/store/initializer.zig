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

const Declarations = @import("../project/declarations.zig");
const entry = @import("generated_rx_compile_store_initializer");
const Request = std.meta.Child(entry.Input);
const Error = std.mem.Allocator.Error;
const StoreState = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

const Frame = struct {
    state: *State,
    store_0: *StoreState,
    snapshot: *std.meta.Child(StoreState),
    pub fn commit(frame: *Frame, pending: anytype) zx.Error!void {
        const effect = pending.store_0 orelse return;
        const state = frame.state;

        switch (effect.step) {
            .Prepare => try state.prepare(@intCast(effect.index.?), false),
            .Evaluate => {
                try state.openField(@intCast(effect.index.?), Declarations.attribute(effect.name.?), Declarations.attribute(effect.value.?));

                frame.snapshot.* = effect.*;
                frame.snapshot.valid = try state.compileField();
                frame.store_0.* = frame.snapshot;
            },
            .Record => try state.recordField(@intCast(effect.index.?), false),
            .Link => {
                frame.snapshot.* = effect.*;
                frame.snapshot.valid = try state.linkField(@intCast(effect.index.?));
                frame.store_0.* = frame.snapshot;
            },
            .Release => state.releaseField(),
            .Resolve => {
                try state.resolveType();

                frame.snapshot.* = effect.*;
                frame.snapshot.source = state.names;
                frame.snapshot.canonical = state.table.?.get(state.output).object.names;
                frame.store_0.* = frame.snapshot;
            },
            .InvalidLink => return state.invalidLink(),
            .Finish => try state.finishObject(effect.positions.?),
            .AnalyzeOwnership => try state.analyzeOwnership(),
            .Verify => try state.verifyProgram(),
        }
    }
};

fn run(state: *State) Error!Value {
    const options = state.options;
    const Fields = std.meta.Child(@FieldType(Request, "fields"));
    const FieldLayout = std.meta.Child(@FieldType(Fields, "layout"));

    var snapshot: std.meta.Child(StoreState) = .{
        .step = .Prepare,
        .index = null,
        .name = null,
        .value = null,
        .positions = null,
        .valid = false,
        .source = &.{},
        .canonical = &.{},
    };

    var store: StoreState = &snapshot;
    var frame: Frame = .{ .state = state, .store_0 = &store, .snapshot = &snapshot };

    const input: Request = .{
        .layout = &.{ .offsets = options.layout.offsets, .next = options.layout.next },
        .fields = &.{
            .pointers = std.mem.sliceAsBytes(options.layout.fields),
            .width = @sizeOf(*const rx.ast.Node),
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
    fragments: []const rx.ast.Node,
    offsets: []const u64,
    fields: []const *const rx.ast.Node,
    expressions: []const []const u8,
    starts: []const u32,
    next: []const ?u32,
    names: []const []const u8,
    ends: []const u64,
    text: []const u8,
    pub fn build(allocator: std.mem.Allocator, store: rx.ast.Node, groups: ?rx.store.Groups) std.mem.Allocator.Error!Self {
        const grouping = groups orelse try rx.store.groupSeed(allocator, store);
        const fragments = store.children[grouping.first..];
        const offsets = grouping.offsets orelse try allocator.dupe(u64, &.{ 0, fragments[0].children.len });
        const count: usize = @intCast(offsets[fragments.len]);
        const fields = try allocator.alloc(*const rx.ast.Node, count);

        const columns: Columns = if (comptime generated)
            try source(allocator, fragments, offsets, fields)
        else
            try @import("layout/seed.zig").plan(allocator, fragments, offsets, fields);

        return .{
            .fragments = fragments,
            .offsets = offsets,
            .fields = fields,
            .expressions = columns.expressions,
            .starts = grouping.starts,
            .next = grouping.next,
            .names = columns.names,
            .ends = columns.ends,
            .text = columns.text,
        };
    }
    pub const Columns = struct {
        expressions: []const []const u8,
        names: []const []const u8,
        ends: []const u64,
        text: []const u8,
    };
    fn source(allocator: std.mem.Allocator, fragments: []const rx.ast.Node, offsets: []const u64, fields: []*const rx.ast.Node) std.mem.Allocator.Error!Columns {
        const rule = @import("generated_rx_store_layout");
        const Input = std.meta.Child(rule.Input);
        const layout = comptime rx.astLayout(std.meta.Child(@FieldType(Input, "layout")));

        const input: Input = .{
            .fragments = std.mem.sliceAsBytes(fragments),
            .offsets = offsets,
            .layout = &layout,
            .resource = @ptrCast(&allocator),
        };

        const planned = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        for (planned.fields, fields) |ref, *slot| {
            slot.* = &fragments[@intCast(ref.object)].children[@intCast(ref.row)];
        }

        return .{ .expressions = planned.expressions, .names = planned.names, .ends = planned.ends, .text = planned.text };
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
        self.evaluation = try self.temporary.alloc(u32, count);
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
        const linked = @import("../program/linking/host.zig").inlineValue(&self.builder, self.field.initial.?.value.ir, false) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return false;
        };

        self.evaluation[position] = @backingInt(linked);

        return true;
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
    pub fn finishObject(self: *Self, positions: []const u32) std.mem.Allocator.Error!void {
        const storage = &self.builder.expressions;
        const count = positions.len;

        try storage.reserveObject(self.builder.allocator, count, count);

        const payload = zx.ir.ExpressionStorage.aggregate_payload.objectHeader(storage, count, count);

        storage.object_field_indices.appendSliceAssumeCapacity(positions);
        storage.object_field_values.appendSliceAssumeCapacity(self.evaluation);
        storage.object_evaluation_values.appendSliceAssumeCapacity(self.evaluation);
        try self.finishProgram(@fromBackingInt(storage.appendHeader(.Object, payload, self.output, span)));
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
