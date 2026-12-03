const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Flow = @import("flow.zig");
const Memo = @import("memo.zig");
const Slots = @import("slots.zig");
const Self = @This();
const analyzing_effects = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessEffects", "uniqueness_effects");
const publication = @import("../construction/publication.zig");
const identity = @import("identity.zig");
const Error = std.mem.Allocator.Error;
pub const Effects = analyzing_effects.Output;

/// What every body analysis of a program reads and none writes: the list slots of each type, and which input slots
/// each function's output can hold and its updates may write in place. They depend only on the types and function
/// bodies, so one basis serves the whole program and every entry body later analyzed against it.
slots: Slots,
flow: Flow,
return_only: []const bool,
effects: Effects,
/// The content of each function body, hashed when `memo` keeps analyses across programs; empty otherwise.
contents: []const [32]u8 = &.{},
/// The digest of the type table, taken with `contents`.
types: [32]u8 = @splat(0),
pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, memo: ?*Memo) Error!Self {
    const kept = if (memo) |value| if (value.persistent) value else null else null;
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "BasisWorkflow", "basis_workflow");
    const Input = std.meta.Child(entry.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const FlowRows = std.meta.Child(@typeInfo(@FieldType(Input, "flow")).optional.child);
    var functions: Functions = undefined;

    inline for (@typeInfo(Functions).@"struct".field_names) |name| {
        @field(functions, name) = zx.columns.slice(@FieldType(Functions, name), @field(program.functions, name));
    }

    const types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "types")), &program.types);
    var input: Input = .{ .persistent = kept != null, .types = &types, .functions = &functions, .flow = null };
    const prepared = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
    const plan = prepared.plan.?;
    const slots = @import("slots.zig").bindGenerated(program.types, plan.slots.*);
    const contents = if (plan.hash) try identity.contents(allocator, &program) else &.{};
    const digest: [32]u8 = if (plan.hash) identity.types(program.types) else @splat(0);
    const flow = try Flow.create(allocator, workspace, program, slots, plan.slots.texts, contents, digest, kept);
    const rows: FlowRows = .{ .held = flow.held, .written = flow.written };
    input.flow = &rows;

    const completed = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
    const effects = completed.effects.?;

    return .{
        .slots = slots,
        .flow = flow,
        .return_only = effects.return_only,
        .effects = zx.columns.view(Effects, effects),
        .contents = contents,
        .types = digest,
    };
}
