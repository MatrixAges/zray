const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const ContractExecution = @import("../root.zig").ContractExecution;
const rule = @import("generated_walk_symbolic_expression");
const Input = std.meta.Child(rule.Input);
pub const Columns = std.meta.Child(@FieldType(Input, "columns"));
pub const Types = std.meta.Child(@FieldType(Input, "types"));
pub const Environment = @FieldType(Input, "environment");
pub const Binding = std.meta.Elem(Environment);
pub const BoundValue = @typeInfo(Binding).optional.child;
const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
const Exchange = std.meta.Child(Store);
const Result = std.meta.Child(@FieldType(Exchange, "result"));

const Host = struct {
    evaluator: *Evaluator,
    target: ir.TypeId,
    span: zx.Span,
    temporary: std.mem.Allocator,
    store_0: *Store,
    pub fn commit(host: *Host, pending: anytype) zx.Error!void {
        const operation = pending.store_0 orelse return;
        const request = operation.request.?;
        const evaluator = host.evaluator;
        const allocator = host.temporary;
        const exchange = try allocator.create(Exchange);
        const result = try allocator.create(Result);
        result.* = operation.result.*;
        result.key = null;

        switch (request.step) {
            .Evaluate => {
                const value = try evaluator.evaluate(@fromBackingInt(request.row.?));

                result.value = try value.view(@TypeOf(result.value), allocator);
            },
            .Bind => result.text = try evaluator.boolean(request.text.?, host.span),
            .Select => {
                const yes = Evaluation.fromView(request.yes.?);
                const no = Evaluation.fromView(request.no.?);
                const selected = try evaluator.graph.select(evaluator.program, host.target, request.text.?, yes.value, no.value, host.span);
                result.value = try (Evaluation{ .value = selected }).view(@TypeOf(result.value), allocator);
            },
            .Retain => {
                const value = try evaluator.retainAt(host.target, host.span, .{
                    .value = Evaluation.fromView(request.value.?).value,
                    .safe = request.text.?,
                });

                result.value = try value.view(@TypeOf(result.value), allocator);
            },
            .DescribeCall => {
                const target = request.row.?;
                const function = evaluator.program.functions.at(target);
                const description = try allocator.create(std.meta.Child(@TypeOf(result.description)));

                description.* = .{
                    .calls = function.expressions.call_functions,
                    .target = target,
                    .stores = function.stores.count(),
                    .external = function.external != null,
                    .depth = evaluator.call_depth,
                };

                result.description = description;
            },
            .FindCall => switch (try evaluator.graph.calls.lookup(evaluator.allocator, request.probe.?)) {
                .hit => |value| result.value = try value.view(@TypeOf(result.value), allocator),
                .miss => |key| {
                    const stored = try allocator.create(std.meta.Child(@typeInfo(@TypeOf(result.key)).optional.child));
                    stored.* = .{ .target = key.target, .start = key.start, .length = key.length, .digest = key.digest };
                    result.key = stored;
                },
            },
            .ExecuteCall => {
                const value = try executeCallee(evaluator, request.row.?, Evaluation.fromView(request.value.?).value);

                result.value = try value.view(@TypeOf(result.value), allocator);
            },
            .PublishCall => {
                const key = request.key.?;

                try evaluator.graph.calls.publish(evaluator.allocator, .{
                    .target = key.target,
                    .start = @intCast(key.start),
                    .length = @intCast(key.length),
                    .digest = key.digest,
                }, Evaluation.fromView(request.value.?));
            },
        }

        exchange.* = .{ .request = null, .result = result };
        host.store_0.* = exchange;
    }
};

pub fn execute(evaluator: *Evaluator, id: ir.ExprId, target: ir.TypeId, span: zx.Span) zx.Error!Evaluation {
    const depth = evaluator.depth;
    evaluator.depth += 1;
    defer evaluator.depth = depth;

    if (evaluator.columns == null) {
        const expressions: *const ir.ExpressionTable = &evaluator.program.expressions;

        evaluator.columns = zx.columns.borrow(Columns, expressions);
    }

    if (evaluator.types == null) {
        const types: *const zx.ir.TypeTable = &evaluator.program.types;

        evaluator.types = zx.columns.borrow(Types, types);
    }

    const layout = Value.layout(std.meta.Child(@FieldType(Input, "layout")));

    const input: Input = .{
        .columns = &evaluator.columns.?,
        .types = &evaluator.types.?,
        .id = @backingInt(id),
        .depth = depth,
        .environment = evaluator.environment,
        .layout = &layout,
    };

    var effects = zx.Arena.initSmall(evaluator.scratch.child);
    var buffer: [2048]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

    defer effects.deinit();

    var store: Store = &.{
        .request = null,
        .result = &.{
            .text = "",
            .value = &.{ .text = null, .fields = &.{}, .safe = "true" },
            .key = null,
            .description = &.{ .target = 0, .calls = &.{}, .stores = 0, .external = false, .depth = 0 },
        },
    };

    var host: Host = .{
        .evaluator = evaluator,
        .target = target,
        .span = span,
        .temporary = temporary.allocator(),
        .store_0 = &store,
    };

    const outcome = rule.executeIn(evaluator.allocator, &input, &host) catch |err| return ContractExecution.failure(err);

    if (outcome.diagnostic) |message| return evaluator.reporter.fail(.unsupported, span, message);
    if (outcome.contract) |message| return evaluator.reporter.fail(.contract, span, message);

    if (outcome.fields) |rows| {
        const fields = try evaluator.allocator.alloc(Value, rows.len);

        for (rows) |field| fields[field.index] = Value.borrow(field.text, field.fields);

        return .{ .value = .{ .fields = fields }, .safe = outcome.safe orelse "true" };
    }

    if (outcome.value) |source| {
        var evaluated = Evaluation.fromView(source);

        if (outcome.safe) |safe| evaluated.safe = safe;

        return evaluated;
    }

    return .{ .value = .{ .scalar = outcome.scalar }, .safe = outcome.safe orelse "true" };
}

pub const Value = struct {
    scalar: ?[]const u8 = null,
    fields: []const Value = &.{},
    pub fn borrow(scalar: ?[]const u8, fields: []const u8) Value {
        if (fields.len == 0) return .{ .scalar = scalar };

        const bytes: []align(@alignOf(Value)) const u8 = @alignCast(fields);

        return .{ .scalar = scalar, .fields = std.mem.bytesAsSlice(Value, bytes) };
    }

    pub fn layout(comptime Layout: type) Layout {
        return .{
            .width = @sizeOf(Value),
            .text = @offsetOf(Value, "scalar"),
            .children = @offsetOf(Value, "fields"),
        };
    }
};

pub const Evaluation = struct {
    value: Value,
    safe: []const u8 = "true",
    pub fn fromView(source: anytype) Evaluation {
        return .{ .value = Value.borrow(source.text, source.fields), .safe = source.safe };
    }
    pub fn view(self: Evaluation, comptime View: type, allocator: std.mem.Allocator) std.mem.Allocator.Error!View {
        const result = try allocator.create(std.meta.Child(View));
        result.* = self.descriptor(std.meta.Child(View));

        return result;
    }

    pub fn descriptor(self: Evaluation, comptime View: type) View {
        return .{ .safe = self.safe, .text = self.value.scalar, .fields = std.mem.sliceAsBytes(self.value.fields) };
    }
};

/// A width of zero denotes an SMT Bool. Enumeration members share their bit-vector sort.
pub fn symbolicWidth(target: ir.Type) ?u16 {
    const numeric = @import("generated_verification_numeric");

    const input: std.meta.Child(numeric.Input) = switch (target) {
        .scalar => |scalar| .{ .scalar = @backingInt(scalar), .members = null },
        .enumeration => |enumeration| .{ .scalar = null, .members = enumeration.members.len },
        else => return null,
    };

    var scratch = std.heap.FixedBufferAllocator.init(&.{});

    return numeric.executeIn(scratch.allocator(), &input) catch unreachable;
}

pub const Evaluator = struct {
    const Self = @This();
    allocator: std.mem.Allocator,
    scratch: *zx.Arena,
    program: ir.Program,
    environment: Environment,
    reporter: *zx.Reporter,
    graph: *Graph,
    cache: std.AutoHashMapUnmanaged(ir.ExprId, Evaluation) = .empty,
    columns: ?Columns = null,
    types: ?Types = null,
    depth: usize = 0,
    call_depth: usize = 0,
    pub fn evaluate(self: *Self, id: ir.ExprId) zx.Error!Evaluation {
        if (self.cache.get(id)) |result| return result;

        const table = &self.program.expressions;
        const row = @backingInt(id);
        const target: ir.TypeId = @fromBackingInt(table.types[row]);
        const span: zx.Span = .{ .start = @intCast(table.span_start[row]), .end = @intCast(table.span_end[row]) };

        try self.graph.step(span);

        const result = try self.retainAt(target, span, try execute(self, id, target, span));

        try self.cache.put(self.scratch.allocator(), id, result);

        return result;
    }
    pub fn retainAt(self: *Self, target: ir.TypeId, span: zx.Span, result: Evaluation) zx.Error!Evaluation {
        return .{
            .value = try self.graph.retain(self.program, target, result.value, span),
            .safe = try self.boolean(result.safe, span),
        };
    }

    pub fn boolean(self: *Self, value: []const u8, span: zx.Span) zx.Error![]const u8 {
        return self.graph.bind(value, 0, .{ .file_name = self.program.file_name, .span = span });
    }
};

fn executeCallee(evaluator: *Evaluator, target: u32, argument: Value) zx.Error!Evaluation {
    const function = evaluator.program.functions.at(target);
    var program = evaluator.program;
    program.input_type = function.input_type;
    program.output_type = function.output_type;
    program.symbols = function.symbols;
    program.expressions = function.expressions;
    program.body = function.body;
    program.contracts = function.contracts;
    program.stores = .{};
    program.file_name = function.file_name;

    var conditions = @import("../root.zig").Conditions{
        .allocator = evaluator.allocator,
        .scratch = evaluator.scratch,
        .program = program,
        .reporter = evaluator.reporter,
        .input = argument,
        .graph = evaluator.graph,
        .call_depth = evaluator.call_depth + 1,
    };

    return conditions.call();
}

pub const Graph = struct {
    const failure = ContractExecution.failure;
    const registration = @import("generated_bind_symbolic_definition");
    const selection = @import("generated_select_symbolic_value");
    const Self = @This();
    const limits = @import("generated_verification_graph_constants").@"zx.constants";
    pub const Origin = struct { file_name: []const u8, span: zx.Span };
    pub const Definition = struct { name: []const u8, expression: []const u8, width: u16, origin: Origin };
    pub const Definitions = std.MultiArrayList(Definition);

    allocator: std.mem.Allocator,
    reporter: *zx.Reporter,
    definitions: Definitions = .empty,
    index: []u64 = &.{},
    calls: CallCache = .{},
    steps: usize = 0,
    pub fn step(self: *Self, span: zx.Span) zx.Error!void {
        if (self.steps >= limits.max_steps) return self.reporter.fail(.unsupported, span, limits.step_limit_message);

        self.steps += 1;
    }

    pub fn bind(self: *Self, expression: []const u8, width: u16, origin: Origin) zx.Error![]const u8 {
        const rows = self.definitions.slice();

        const input: std.meta.Child(registration.Input) = .{
            .expression = expression,
            .lookup = &.{
                .keys = rows.items(.expression),
                .key = expression,
                .widths = rows.items(.width),
                .width = width,
                .buckets = @ptrCast(&self.index),
                .capacity = self.index.len,
            },
            .origin = &.{
                .count = rows.len,
                .file = origin.file_name,
                .previous = if (rows.len == 0) null else rows.items(.origin)[rows.len - 1].file_name,
            },
            .names = rows.items(.name),
        };

        const plan = registration.executeIn(self.allocator, &input) catch |err| return failure(err);

        if (plan.failure) |rejected| {
            if (rejected.message) |message| return self.reporter.fail(.unsupported, origin.span, message);

            return error.InvalidSource;
        }

        if (plan.definition) |definition| {
            try self.definitions.ensureUnusedCapacity(self.allocator, 1);

            const owned_buckets = if (definition.resized) try self.allocator.dupe(u64, definition.buckets) else null;

            self.definitions.appendAssumeCapacity(.{
                .name = definition.name,
                .expression = expression,
                .width = width,
                .origin = .{ .file_name = definition.file, .span = origin.span },
            });

            if (owned_buckets) |next| {
                self.allocator.free(self.index);

                self.index = next;
            } else {
                self.index[@intCast(definition.slot)] = definition.value;
            }
        }

        return plan.name.?;
    }
    /// Every composite is assembled from evaluations whose scalar leaves are already bound.
    pub fn retain(self: *Self, program: zx.ir.Program, type_id: zx.ir.TypeId, input: Value, span: zx.Span) zx.Error!Value {
        const text = input.scalar orelse return input;
        const width = symbolicWidth(program.typeOf(type_id)) orelse return self.reporter.fail(.unsupported, span, "symbolic graph requires boolean, enum or fixed-width integer values");

        return .{ .scalar = try self.bind(text, width, .{ .file_name = program.file_name, .span = span }) };
    }
    pub fn select(self: *Self, program: zx.ir.Program, type_id: zx.ir.TypeId, condition: []const u8, yes: Value, no: Value, span: zx.Span) zx.Error!Value {
        const Request = std.meta.Child(selection.Input);
        const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Request, "types")), program.types);
        const layout = Value.layout(std.meta.Child(@FieldType(Request, "layout")));
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const allocator = scratch.allocator();

        const input: Request = .{
            .types = &types,
            .type_id = @backingInt(type_id),
            .condition = condition,
            .yes = std.mem.asBytes(&yes),
            .no = std.mem.asBytes(&no),
            .layout = &layout,
            .destination = null,
            .steps = null,
        };

        const plan = zx.columns.invoke(selection.executeIn, allocator, &input) catch |err| return failure(err);
        const targets = try allocator.alloc([]Value, plan.steps.len);
        var result: Value = undefined;

        for (plan.steps, targets) |operation, *destination| {
            const place = operation.destination;
            const target = if (place.parent) |parent| &targets[@intCast(parent)][@intCast(place.member)] else &result;
            destination.* = &.{};

            target.* = switch (operation.action) {
                .Text => text: {
                    const term = if (operation.transient.?) try self.allocator.dupe(u8, operation.text.?) else operation.text.?;

                    break :text try self.retain(program, @fromBackingInt(operation.type_id), .{ .scalar = term }, span);
                },
                .Reuse => @as(*const Value, @ptrCast(@alignCast(operation.source.?.ptr))).*,
                .Allocate => fields: {
                    const items = try self.allocator.alloc(Value, @intCast(operation.count));

                    destination.* = items;

                    break :fields .{ .fields = items };
                },
            };
        }

        if (!plan.valid) return error.InvalidSource;

        return result;
    }
    fn Lookup(comptime Key: type) type {
        return union(enum) { hit: Evaluation, miss: Key };
    }
    fn equalTerms(left_target: u32, left_terms: []const []const u8, right_target: u32, right_terms: []const []const u8) bool {
        const equal = @import("generated_verification_call_equal");

        const input: std.meta.Child(equal.Input) = .{
            .left = &.{ .target = left_target, .terms = left_terms },
            .right = &.{ .target = right_target, .terms = right_terms },
        };

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(equal.executeValue, empty.allocator(), &input) catch unreachable;
    }
    const CallCache = struct {
        const Source = @This();
        const Allocator = std.mem.Allocator;
        pub const Key = struct { target: u32, start: usize, length: usize, digest: u64 };

        const Context = struct {
            leaves: []const []const u8,
            pub fn hash(_: Context, key: Key) u64 {
                return key.digest;
            }
            pub fn eql(self: Context, left: Key, right: Key) bool {
                return equalTerms(left.target, self.leaves[left.start..][0..left.length], right.target, self.leaves[right.start..][0..right.length]);
            }
        };
        const ProbeKey = struct { target: u32, terms: []const []const u8, digest: u64 };

        const ProbeContext = struct {
            leaves: []const []const u8,
            pub fn hash(_: ProbeContext, key: ProbeKey) u64 {
                return key.digest;
            }
            pub fn eql(self: ProbeContext, probe: ProbeKey, stored: Key) bool {
                return equalTerms(probe.target, probe.terms, stored.target, self.leaves[stored.start..][0..stored.length]);
            }
        };
        rows: std.HashMapUnmanaged(Key, Evaluation, Context, std.hash_map.default_max_load_percentage) = .empty,
        leaves: std.ArrayList([]const u8) = .empty,
        pub fn lookup(self: *Source, allocator: Allocator, key: anytype) Allocator.Error!Lookup(Key) {
            if (self.rows.getAdapted(
                Source.ProbeKey{ .target = key.target, .terms = key.terms, .digest = key.digest },
                Source.ProbeContext{ .leaves = self.leaves.items },
            )) |value| {
                return .{ .hit = value };
            }

            // Offsets survive pool growth while a nested call evaluates this miss.
            const start = self.leaves.items.len;

            try self.leaves.appendSlice(allocator, key.terms);

            return .{ .miss = .{ .target = key.target, .start = start, .length = key.terms.len, .digest = key.digest } };
        }
        pub fn publish(self: *Source, allocator: Allocator, key: Key, result: Evaluation) Allocator.Error!void {
            try self.rows.putContext(allocator, key, result, .{ .leaves = self.leaves.items });
        }
    };
};
