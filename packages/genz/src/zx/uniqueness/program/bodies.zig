const std = @import("std");
const ir = @import("zx").ir;
const Function = @import("../function.zig");
const Growth = @import("../row_output.zig").Growth;
const Memo = @import("../memo.zig");
const Order = @import("../order/seed.zig");
const Sites = @import("../sites/seed.zig");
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

    @memset(units, Unit.init(allocator));

    return .{ .program = program, .callees = callees, .identities = identities, .units = units };
}

pub fn state(self: *const Self, summaries: *const Summaries, index: usize) Memo.State {
    const digest = if (self.identities.len != 0) self.identities[index] else @as(Digest, @splat(0));

    return .{ .identity = digest, .index = index, .input = input(summaries, index), .callees = self.callees[index], .growth = &self.units[index].growth };
}

pub fn analyze(self: *const Self, allocator: std.mem.Allocator, lasting: std.mem.Allocator, slots: Slots, summaries: *Summaries, index: usize, growth: ?*Growth.Store, record_reads: bool) Error!Function {
    return self.units[index].analyze(allocator, lasting, View.at(self.program, index), slots, summaries, growth, record_reads);
}

fn input(summaries: *const Summaries, index: usize) []const @import("../summaries.zig").Level {
    return if (index < summaries.input.len) summaries.input[index] else &.{};
}

pub const Unit = struct {
    passes: ?Function.PassesRef = null,
    growth: Growth.Store,
    pub fn init(allocator: std.mem.Allocator) Unit {
        return .{ .growth = Growth.init(allocator) };
    }

    pub fn analyze(self: *Unit, allocator: std.mem.Allocator, lasting: std.mem.Allocator, view: View, slots: Slots, summaries: *Summaries, growth: ?*Growth.Store, record_reads: bool) Error!Function {
        const unit: Function.Unit = .{
            .symbols = view.symbols,
            .expressions = view.expressions,
            .function = view.function,
            .input = if (view.function) |index| input(summaries, index) else &.{},
            .growth = growth orelse &self.growth,
        };

        const passes = try self.facts(lasting, allocator, view, slots, summaries);

        return Function.initialize(allocator, unit, passes, slots, summaries, record_reads);
    }
    /// The owner outlives all later visits. Only the visiting thread or its claimed worker builds the facts.
    pub fn facts(self: *Unit, owner: std.mem.Allocator, workspace: std.mem.Allocator, view: View, slots: Slots, summaries: *const Summaries) Error!Function.PassesRef {
        if (self.passes) |passes| return passes;

        const passes = if (@import("genz_options").generated_analysis)
            try Prepared.build(owner, workspace, view, slots, summaries)
        else seed: {
            const kept = try owner.create(Function.Passes);

            kept.order = try Order.create(owner, view.symbols.*, view.expressions.*, view.control.block());
            kept.sites = try Sites.create(owner, &kept.order, slots, view.symbols.*, view.expressions.*, summaries);
            kept.operations = try Function.collectOperations(owner, &kept.order, view.expressions.*);
            kept.rows = try Function.readRows(owner, view.expressions.*);

            break :seed kept;
        };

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
            .symbols = functions.symbols[index],
            .expressions = functions.expressions[index],
            .control = functions.controlAt(index),
            .input_type = @fromBackingInt(functions.input_types[index]),
            .output_type = @fromBackingInt(functions.output_types[index]),
            .function = index,
        };
    }
};

pub const Prepared = struct {
    const zx = @import("zx");
    const generated = @import("generated_uniqueness_function_prepare");
    const Input = std.meta.Child(generated.Input);
    pub const Facts = std.meta.Child(generated.Output);

    pub fn build(owner: std.mem.Allocator, workspace: std.mem.Allocator, body: View, slots: Slots, summaries: *const Summaries) std.mem.Allocator.Error!*const Facts {
        var scratch = std.heap.ArenaAllocator.init(workspace);

        defer scratch.deinit();

        const Source = std.meta.Child(@FieldType(Input, "source"));
        const block = body.control.block();

        const source: Source = .{
            .expressions = zx.columns.pointer(@FieldType(Source, "expressions"), body.expressions),
            .control = zx.columns.pointer(@FieldType(Source, "control"), block.control),
            .symbols = body.symbols.count(),
            .first = @intCast(block.first),
            .count = @intCast(block.len),
        };

        const request: Input = .{
            .source = &source,
            .symbols = body.symbols.types,
            .counts = slots.counts,
            .layout = &.{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) },
            .held = summaries.held,
            .written = summaries.written,
            .effects = summaries.effects,
        };

        const built = generated.executeIn(scratch.allocator(), &request) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return retainFacts(owner, built);
    }
    fn retainFacts(owner: std.mem.Allocator, built: *const Facts) std.mem.Allocator.Error!*const Facts {
        const owned = try owner.create(Facts);

        owned.* = try retainStruct(Facts, owner, built.*);

        return owned;
    }
    fn retainStruct(comptime T: type, owner: std.mem.Allocator, value: T) std.mem.Allocator.Error!T {
        var result: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            @field(result, name) = try retainValue(@FieldType(T, name), owner, @field(value, name));
        }

        return result;
    }

    fn retainValue(comptime T: type, owner: std.mem.Allocator, value: T) std.mem.Allocator.Error!T {
        return switch (@typeInfo(T)) {
            .pointer => |ptr| switch (ptr.size) {
                .slice => {
                    if (value.len == 0) return &.{};

                    if (comptime containsPointers(ptr.child)) {
                        const items = try owner.alloc(ptr.child, value.len);

                        for (items, value) |*dst, item| dst.* = try retainValue(ptr.child, owner, item);

                        return items;
                    }

                    return try owner.dupe(ptr.child, value);
                },
                .one => {
                    const copy = try owner.create(ptr.child);
                    copy.* = try retainValue(ptr.child, owner, value.*);

                    return copy;
                },
                else => @compileError("unsupported pointer size"),
            },
            .optional => |opt| if (value) |inner| try retainValue(opt.child, owner, inner) else null,
            .@"struct" => try retainStruct(T, owner, value),
            else => value,
        };
    }

    fn containsPointers(comptime T: type) bool {
        return switch (@typeInfo(T)) {
            .pointer => true,
            .optional => |opt| containsPointers(opt.child),
            .@"struct" => |st| blk: {
                for (st.field_names) |name| {
                    if (containsPointers(@FieldType(T, name))) break :blk true;
                }

                break :blk false;
            },
            else => false,
        };
    }
};
