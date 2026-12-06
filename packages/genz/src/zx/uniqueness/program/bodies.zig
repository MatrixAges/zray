const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const Function = @import("../function.zig");
const Growth = @import("../row_output.zig").Growth;
const Slots = @import("../slots.zig");
const Summaries = @import("../summaries.zig");
const Digest = @import("../trace.zig").Digest;
const Error = std.mem.Allocator.Error;
const Self = @This();

program: *const ir.Program,
callees: []const []const u32,
identities: []const Digest,
units: []Unit,
pub fn init(allocator: std.mem.Allocator, program: *const ir.Program, callees: []const []const u32, identities: []const Digest) Error!Self {
    const units = try allocator.alloc(Unit, callees.len);

    @memset(units, .{});

    return .{ .program = program, .callees = callees, .identities = identities, .units = units };
}

pub const Unit = struct {
    passes: ?Function.PassesRef = null,
    growth: Growth.Rows = .{},
    /// The owner outlives all later visits. Only the visiting thread or its claimed worker builds the facts.
    pub fn facts(self: *Unit, owner: std.mem.Allocator, scratch: *std.heap.ArenaAllocator, view: View, slots: Slots, summaries: *const Summaries) Error!Function.PassesRef {
        if (self.passes) |passes| return passes;

        defer {
            _ = scratch.reset(.{ .retain_with_limit = 512 << 10 });
        }

        const passes = try Prepared.build(owner, scratch.allocator(), view, slots, summaries);

        self.passes = passes;

        return passes;
    }
};

pub const View = struct {
    symbols: *const ir.SymbolTable,
    expressions: *const ir.ExpressionTable,
    control: ir.ControlBody,
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    function: ?usize,
    pub fn at(program: *const ir.Program, index: usize) View {
        if (index == program.functions.count()) return .{
            .symbols = &program.symbols,
            .expressions = &program.expressions,
            .control = program.body,
            .input_type = program.input_type,
            .output_type = program.output_type,
            .function = null,
        };

        const functions = &program.functions;

        return .{
            .symbols = &functions.symbols[index],
            .expressions = &functions.expressions[index],
            .control = functions.controlAt(index),
            .input_type = @fromBackingInt(functions.input_types[index]),
            .output_type = @fromBackingInt(functions.output_types[index]),
            .function = index,
        };
    }
};

pub const Prepared = struct {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessFunctionPrepare", "uniqueness_function_prepare");
    const Input = zx.facade.DerefOne(generated.Input);
    pub const Facts = zx.facade.DerefOne(generated.Output);

    pub fn build(owner: std.mem.Allocator, scratch: std.mem.Allocator, body: View, slots: Slots, summaries: *const Summaries) Error!*const Facts {
        var buf: [8192]u8 = undefined;
        var mem = std.heap.BufferFirstAllocator.init(&buf, scratch);
        const Source = zx.facade.DerefField(Input, "source");
        const Layout = zx.facade.DerefField(Input, "layout");
        const block = body.control.block();

        const source: Source = .{
            .expressions = zx.columns.pointer(@FieldType(Source, "expressions"), body.expressions),
            .control = zx.columns.pointer(@FieldType(Source, "control"), block.control),
            .symbols = body.symbols.count(),
            .first = @intCast(block.first),
            .count = @intCast(block.len),
        };

        const layout_val: Layout = .{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };

        var request: Input = .{
            .source = zx.facade.ref(@FieldType(Input, "source"), &source),
            .symbols = body.symbols.types,
            .counts = slots.counts,
            .layout = zx.facade.ref(@FieldType(Input, "layout"), &layout_val),
            .held = summaries.held,
            .written = summaries.written,
            .effects = zx.facade.ref(@FieldType(Input, "effects"), &summaries.effects),
            .retained = null,
        };

        const first = try execute(mem.allocator(), request);

        request.retained = zx.facade.ref(@FieldType(Input, "retained"), &first);

        const final = try execute(owner, request);
        const ptr = try owner.create(Facts);
        ptr.* = final;

        return ptr;
    }
    fn execute(allocator: std.mem.Allocator, request: Input) Error!Facts {
        return generated.executeCanonical(allocator, request) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    }
};
