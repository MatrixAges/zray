const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Memo = @import("memo.zig");
const Slots = @import("slots.zig");
const Retain = @import("row_output.zig").Retain;
const Self = @This();
const publication = @import("../construction/publication.zig");
const identity = @import("identity.zig");
const Error = std.mem.Allocator.Error;
const retaining = @import("generated_genz_exports").uniqueness_retain_flow;
const Retention = zx.facade.DerefOne(@typeInfo(@TypeOf(retaining)).@"fn".param_types[1].?);
pub const Effects = zx.facade.DerefOne(@typeInfo(@typeInfo(@TypeOf(@import("generated_genz_exports").uniqueness_effects)).@"fn".return_type.?).error_union.payload);
pub const Flow = struct { held: []const []const bool, text_held: []const []const bool, written: []const []const bool };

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
    const contents = if (kept != null) try identity.contents(allocator, &program) else &.{};
    const digest: [32]u8 = if (kept != null) identity.types(program.types) else @splat(0);
    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    const scratch = arena.allocator();
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "BasisWorkflow", "basis_workflow");
    const Input = zx.facade.DerefOne(entry.Input);
    const Functions = zx.facade.DerefField(Input, "functions");
    const FunctionsExtField = @FieldType(Functions, "external");
    const MemoView = zx.facade.DerefOptionalField(Input, "memo");
    var functions: Functions = undefined;
    var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

    try ir.FunctionTable.bindAlloc(Functions, scratch, &functions, &functions_ext, &program.functions);

    var memo_view: MemoView = undefined;

    if (kept) |cache| {
        const table = &cache.flowed;
        memo_view = .{ .keys = std.mem.sliceAsBytes(table.keys.items), .buckets = table.buckets, .limit = table.limit, .rows = try zx.columns.pointers(@FieldType(MemoView, "rows"), scratch, table.values.items), .types = &digest, .contents = std.mem.sliceAsBytes(contents), .little_endian = @import("builtin").cpu.arch.endian() == .little };
    }

    const types = zx.columns.borrow(zx.facade.DerefField(Input, "types"), &program.types);

    const symbols = if (comptime @typeInfo(std.meta.Elem(@FieldType(Input, "symbols"))) == .pointer)
        zx.columns.slice(@FieldType(Input, "symbols"), program.functions.symbols)

    else
        try zx.columns.pointers(@FieldType(Input, "symbols"), scratch, program.functions.symbols);

    const out = entry.executeCanonical(scratch, .{
        .types = zx.facade.ref(@FieldType(Input, "types"), &types),
        .functions = zx.facade.ref(@FieldType(Input, "functions"), &functions),
        .symbols = symbols,
        .memo = if (kept != null) zx.facade.ref(@FieldType(Input, "memo"), &memo_view) else null,
    }) catch |err| return publication.failure(err);

    if (kept) |cache| {
        const table = &cache.flowed;

        if (out.flow.publication) |batch| {
            const Publication = zx.facade.DerefOptionalField(Retention, "publication");
            const pub_val = zx.columns.view(Publication, &.{ .records = out.flow.publish, .placements = batch.placements });
            const pub_ret = try Retain.retain(retaining, cache.arena.allocator(), Retention{ .tables = null, .slots = null, .effects = null, .publication = zx.facade.ref(@FieldType(Retention, "publication"), &pub_val) });

            if (batch.reserved) |reserve| try table.installCapacity(cache.arena.child_allocator, reserve.limit, reserve.buckets);
            for (pub_ret.writes) |record| table.install(record.key[0..@sizeOf(Memo.Digest)].*, zx.columns.view(Memo.Flowed, record.rows), record.slot);

            cache.changed = true;
        }

        for (out.flow.keep) |row| table.values.items[row].used = true;
    }

    const Tables = zx.facade.DerefOptionalField(Retention, "tables");
    const tables = zx.columns.view(Tables, zx.facade.val(out.flow));

    const retained = try Retain.retain(retaining, allocator, Retention{
        .tables = zx.facade.ref(@FieldType(Retention, "tables"), &tables),
        .slots = zx.columns.pointer(@typeInfo(@FieldType(Retention, "slots")).optional.child, out.slots),
        .effects = zx.columns.pointer(@typeInfo(@FieldType(Retention, "effects")).optional.child, out.effects),
        .publication = null,
    });

    const flow_ret = retained.tables.?;
    const eff_ret = retained.effects.?;

    return .{
        .slots = Slots.bindGenerated(program.types, zx.facade.val(retained.slots.?)),
        .flow = .{ .held = flow_ret.held, .text_held = flow_ret.text_held, .written = flow_ret.written },
        .return_only = eff_ret.return_only,
        .effects = zx.columns.view(Effects, eff_ret),
        .contents = contents,
        .types = digest,
    };
}
