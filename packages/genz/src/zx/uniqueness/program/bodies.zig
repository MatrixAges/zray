const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const Function = @import("../function.zig");
const GrowthRows = @import("../memo.zig").GrowthRows;
const Slots = @import("../slots.zig");
const Summaries = @import("../summaries.zig");
const Digest = @import("../trace.zig").Digest;
const Error = @import("../root.zig").Error;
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
    growth: GrowthRows = .{},
    /// The owner outlives all later visits. Only the visiting thread or its claimed worker builds the facts.
    pub fn facts(self: *Unit, owner: std.mem.Allocator, scratch: *std.heap.ArenaAllocator, view: View, slots: Slots, summaries: *const Summaries) Error!Function.PassesRef {
        return self.factsWithPeak(owner, scratch, view, slots, summaries, null);
    }
    pub fn factsWithPeak(self: *Unit, owner: std.mem.Allocator, scratch: *std.heap.ArenaAllocator, view: View, slots: Slots, summaries: *const Summaries, peak_out: ?*usize) Error!Function.PassesRef {
        if (self.passes) |passes| return passes;

        defer {
            if (peak_out) |out| out.* = scratch.queryCapacity();

            _ = scratch.reset(.{ .retain_with_limit = 128 << 10 });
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
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessBodyVisit", "uniqueness_body_visit");
    const retain_fn = @import("generated_genz_exports").uniqueness_prepare_retain;
    const BodyInput = zx.facade.DerefOne(generated.Input);
    const Input = zx.facade.DerefOptionalField(BodyInput, "prepare");
    pub const Facts = zx.facade.DerefOptionalField(generated.Output, "prepare");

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

        const request: Input = .{
            .source = zx.facade.ref(@FieldType(Input, "source"), &source),
            .symbols = body.symbols.types,
            .counts = slots.counts,
            .output_count = if (body.function != null) slots.counts[@backingInt(body.output_type)] else 0,
            .layout = zx.facade.ref(@FieldType(Input, "layout"), &layout_val),
            .held = summaries.held,
            .text_held = summaries.text_held,
            .written = summaries.written,
            .read = summaries.read,
            .out_held = summaries.out_held,
            .effects = zx.facade.ref(@FieldType(Input, "effects"), &summaries.effects),
        };

        const first = (generated.executeCanonical(mem.allocator(), .{
            .prepare = zx.facade.ref(@FieldType(BodyInput, "prepare"), &request),
            .intake = null,
            .visit = null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow => return error.InternalOverflow,
            else => unreachable,
        }).prepare.?;

        const ptr = try owner.create(Facts);

        ptr.* = retain_fn(owner, &first) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => std.debug.panic("prepare retention failed: {s}", .{@errorName(err)}),
        };

        return ptr;
    }
};
