const std = @import("std");
const zx = @import("zx");
const Conditions = @import("../root.zig").Conditions;
const expression = @import("expression.zig");
const Session = @import("../root.zig").ContractExecution;
const walk = @import("generated_walk_symbolic_block");
const Request = std.meta.Child(walk.Input);
const Input = std.meta.Child(@typeInfo(@FieldType(Request, "block")).optional.child);
const Contracts = std.meta.Child(@typeInfo(@FieldType(Request, "contracts")).optional.child);
pub const ContractMode = @FieldType(Contracts, "mode");
const Scope = std.meta.Child(@FieldType(Input, "scope"));
const Store = std.meta.Child(@FieldType(walk.zx_pending, "store_0"));
const Exchange = std.meta.Child(Store);
const Result = std.meta.Child(@FieldType(Exchange, "result"));

const Bindings = struct {
    slots: []expression.Binding,
    values: []std.meta.Child(expression.BoundValue),
    fn bind(self: Bindings, symbol: u32, value: expression.Value) void {
        const descriptor = &self.values[symbol];

        descriptor.* = (expression.Evaluation{ .value = value }).descriptor(@TypeOf(descriptor.*));
        self.slots[symbol] = descriptor;
    }
};

const Block = struct {
    scope: *const Scope,
    evaluator: expression.Evaluator,
    bindings: Bindings,
};

const Host = struct {
    conditions: *Conditions,
    block: ?*Block,
    temporary: std.mem.Allocator,
    store_0: *Store,
    pub fn commit(host: *Host, pending: anytype) zx.Error!void {
        const operation = pending.store_0 orelse return;
        const request = operation.request.?;
        const allocator = host.temporary;
        const exchange = try allocator.create(Exchange);
        const result = try allocator.create(Result);

        result.* = operation.result.*;

        switch (request.step) {
            .Evaluate => {
                const evaluator = &host.block.?.evaluator;

                evaluator.environment = zx.columns.slice(expression.Environment, operation.bindings);

                const value: expression.Evaluation = if (request.row) |id|
                    try evaluator.evaluate(@fromBackingInt(id))
                else
                    .{ .value = .{} };

                result.value = try value.view(@TypeOf(result.value), allocator);
            },
            .Clause => {
                const conditions = host.conditions;
                const clause = conditions.program.contracts.at(request.row.?);
                const output = if (request.value) |value| expression.Evaluation.fromView(value).value else null;
                const evaluated = try conditions.evaluateContract(clause, output);
                result.safe = evaluated.safe;
                result.term = evaluated.value.scalar.?;
            },
            .Boolean => result.term = try host.conditions.boolean(request.term.?),
            .Bind => {
                if (request.row) |symbol| {
                    const value = expression.Evaluation.fromView(request.value.?).value;

                    host.block.?.bindings.bind(symbol, value);
                }
            },
            .Child, .Return => {
                const path = request.path.?;
                const input: Session.Path = .{ .path = path.path, .violations = path.violations };

                const next = if (request.step == .Child)
                    try host.child(request.row.?, &input)
                else
                    try host.publish(&input, expression.Evaluation.fromView(request.value.?).value);

                const published = try allocator.create(std.meta.Child(@TypeOf(result.path)));
                published.* = .{ .path = next.path, .violations = next.violations };
                result.path = published;
            },
        }

        exchange.* = .{
            .bindings = operation.bindings,
            .request = null,
            .result = result,
        };

        host.store_0.* = exchange;
    }
    fn child(host: *Host, row: u32, path: *const Session.Path) zx.Error!Session.Path {
        const block = host.block.?;
        const control = block.evaluator.program.body.control;

        return within(
            host.conditions,
            block.scope,
            block.bindings,
            control.block_first[row],
            control.block_count[row],
            path,
        );
    }
    fn publish(host: *Host, path: *const Session.Path, value: expression.Value) zx.Error!Session.Path {
        const conditions = host.conditions;
        const checked = try Session.apply(conditions, .Returned, path, value);

        try conditions.returns.append(conditions.allocator, .{ .path = path.path, .value = value });

        return checked;
    }
};

pub fn execute(conditions: *Conditions, statements: zx.ir.Block, path: []const u8) zx.Error![]const u8 {
    if (statements.len == 0) return path;

    const table: *const zx.ir.ControlTable = statements.control;
    const control = zx.columns.borrow(std.meta.Child(@FieldType(Scope, "control")), table);
    const layout = expression.Value.layout(std.meta.Child(@FieldType(Scope, "layout")));

    const scope: Scope = .{
        .control = &control,
        .layout = &layout,
        .expression_payloads = conditions.program.expressions.payloads,
        .call_arguments = conditions.program.expressions.call_arguments,
    };

    const checkpoint = conditions.scratch.checkpoint();

    defer conditions.scratch.rewindRetainingCapacity(checkpoint);

    const allocator = conditions.scratch.allocator();
    const count = conditions.program.symbols.count();
    const slots = try allocator.alloc(expression.Binding, count);
    const values = try allocator.alloc(std.meta.Child(expression.BoundValue), count);
    const bindings: Bindings = .{ .slots = slots, .values = values };

    @memset(slots, null);
    bindings.bind(0, conditions.input);

    const outcome = try within(conditions, &scope, bindings, statements.first, statements.len, &.{
        .path = path,
        .violations = conditions.violations,
    });

    conditions.violations = outcome.violations;

    return outcome.path;
}

fn within(conditions: *Conditions, scope: *const Scope, bindings: Bindings, first: usize, count: usize, path: *const Session.Path) zx.Error!Session.Path {
    if (count == 0) return path.*;

    const checkpoint = conditions.scratch.checkpoint();

    defer conditions.scratch.rewindRetainingCapacity(checkpoint);

    const input: Input = .{
        .scope = scope,
        .path = path.path,
        .violations = path.violations,
        .first = first,
        .count = count,
    };

    var block: Block = .{
        .scope = scope,
        .bindings = bindings,
        .evaluator = .{
            .allocator = conditions.allocator,
            .scratch = conditions.scratch,
            .program = conditions.program,
            .environment = &.{},
            .graph = conditions.graph.?,
            .reporter = conditions.reporter,
            .call_depth = conditions.call_depth,
        },
    };

    if (try run(conditions, &block, .{ .block = &input, .contracts = null }, path)) |continuation| return continuation;

    return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, "verification does not yet model this statement");
}

pub fn applyContracts(conditions: *Conditions, mode: ContractMode, path: *const Session.Path, value: ?expression.Value) zx.Error!Session.Path {
    const kinds = conditions.program.contracts.kinds;

    if (kinds.len == 0) return path.*;

    const output = if (value) |symbolic| (expression.Evaluation{ .value = symbolic }).descriptor(std.meta.Child(@typeInfo(@FieldType(Contracts, "output")).optional.child)) else undefined;

    const input: Contracts = .{
        .output = if (value != null) &output else null,
        .kinds = zx.columns.slice(@FieldType(Contracts, "kinds"), kinds),
        .path = path.path,
        .violations = path.violations,
        .mode = mode,
    };

    return (try run(conditions, null, .{ .block = null, .contracts = &input }, path)).?;
}

fn run(conditions: *Conditions, block: ?*Block, input: Request, path: *const Session.Path) zx.Error!?Session.Path {
    var effects = zx.Arena.initSmall(conditions.scratch.child);
    var buffer: [2048]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

    defer effects.deinit();

    const bindings: expression.Environment = if (block) |frame| frame.bindings.slots else &.{};

    var store: Store = &.{
        .bindings = zx.columns.slice(@FieldType(Exchange, "bindings"), bindings),
        .request = null,
        .result = &.{
            .value = &.{ .text = null, .fields = &.{}, .safe = "true" },
            .path = &.{ .path = path.path, .violations = path.violations },
            .term = "",
            .safe = "true",
        },
    };

    var host: Host = .{
        .conditions = conditions,
        .block = block,
        .temporary = temporary.allocator(),
        .store_0 = &store,
    };

    const continuation = walk.executeIn(conditions.allocator, &input, &host) catch |err| return Session.failure(err);

    return if (continuation) |next| .{ .path = next.path, .violations = next.violations } else null;
}
