const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Memo = @import("memo.zig");
const Slots = @import("slots.zig");
const Self = @This();
const publication = @import("../construction/publication.zig");
const Error = @import("root.zig").Error;
const retaining = @import("generated_genz_exports").uniqueness_retain_flow;
const Retention = zx.facade.DerefOne(@typeInfo(@TypeOf(retaining)).@"fn".param_types[1].?);
pub const Effects = zx.facade.DerefOne(@typeInfo(@typeInfo(@TypeOf(@import("generated_genz_exports").uniqueness_effects)).@"fn".return_type.?).error_union.payload);
pub const Flow = struct { held: []const []const bool, text_held: []const []const bool, written: []const []const bool, read: []const []const bool, out_held: []const []const u32 };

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
    _ = workspace;

    const kept = if (memo) |value| if (value.persistent) value else null else null;
    const contents = if (kept != null) try bodyHashes(allocator, &program, null, null, &.{}) else &.{};
    const digest: [32]u8 = if (kept != null) hashTypes(program.types) else @splat(0);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "BasisWorkflow", "basis_workflow");
    const Input = zx.facade.DerefOne(entry.Input);
    const Functions = zx.facade.DerefField(Input, "functions");
    const FunctionsExtField = @FieldType(Functions, "external");
    const MemoView = zx.facade.DerefOptionalField(Input, "memo");
    var functions: Functions = undefined;
    var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

    ir.FunctionTable.bind(Functions, &functions, &functions_ext, &program.functions);

    var memo_view: MemoView = undefined;

    if (kept) |cache| {
        const table = &cache.flowed;
        memo_view = .{ .keys = std.mem.sliceAsBytes(table.keys.items), .buckets = table.buckets, .limit = table.limit, .rows = try zx.columns.pointers(@FieldType(MemoView, "rows"), scratch, table.values.items), .types = &digest, .contents = std.mem.sliceAsBytes(contents), .little_endian = @import("builtin").cpu.arch.endian() == .little };
    }

    const types = zx.columns.borrow(zx.facade.DerefField(Input, "types"), &program.types);
    const symbols = zx.columns.slice(@FieldType(Input, "symbols"), program.functions.symbols);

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
            const pub_req: Retention = .{ .tables = null, .slots = null, .effects = null, .publication = zx.facade.ref(@FieldType(Retention, "publication"), &pub_val) };
            const pub_ret = retaining(cache.arena.allocator(), &pub_req) catch |err| return publication.failure(err);

            if (batch.reserved) |reserve| try table.installCapacity(cache.arena.child_allocator, reserve.limit, reserve.buckets);
            for (pub_ret.writes) |record| table.install(record.key[0..@sizeOf(Memo.Digest)].*, zx.columns.view(Memo.Flowed, record.rows), record.slot);

            cache.changed = true;
        }

        for (out.flow.keep) |row| table.values.items[row].used = true;
    }

    const Tables = zx.facade.DerefOptionalField(Retention, "tables");
    const tables = zx.columns.view(Tables, zx.facade.val(out.flow));

    const ret_req: Retention = .{
        .tables = zx.facade.ref(@FieldType(Retention, "tables"), &tables),
        .slots = zx.columns.pointer(@typeInfo(@FieldType(Retention, "slots")).optional.child, out.slots),
        .effects = zx.columns.pointer(@typeInfo(@FieldType(Retention, "effects")).optional.child, out.effects),
        .publication = null,
    };

    const retained = retaining(allocator, &ret_req) catch |err| return publication.failure(err);
    const flow_ret = retained.tables.?;
    const eff_ret = retained.effects.?;

    return .{
        .slots = Slots.bindGenerated(program.types, zx.facade.val(retained.slots.?)),
        .flow = .{ .held = flow_ret.held, .text_held = flow_ret.text_held, .written = flow_ret.written, .read = flow_ret.read, .out_held = flow_ret.out_held },
        .return_only = eff_ret.return_only,
        .effects = zx.columns.view(Effects, eff_ret),
        .contents = contents,
        .types = digest,
    };
}

fn hashTypes(value: ir.TypeTable) [32]u8 {
    const entry = @import("generated_genz_exports").uniqueness_types_hash;
    const Input = zx.facade.DerefOne(@typeInfo(@TypeOf(entry)).@"fn".param_types[1].?);
    const Types = zx.facade.DerefField(Input, "types");
    var arena = std.heap.ArenaAllocator.init(if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.smp_allocator);

    defer arena.deinit();

    const borrowed = ir.TypeTable.borrow(Types, value);

    return (zx.columns.invoke(entry, arena.allocator(), &Input{ .types = zx.facade.ref(@FieldType(Input, "types"), &borrowed) }) catch unreachable)[0..32].*;
}

pub fn bodyHashes(allocator: std.mem.Allocator, program_view: *const ir.Program, memo_active: ?[]const bool, shared: ?*const [32]u8, known: []const [32]u8) Error![]const [32]u8 {
    const entry = @import("generated_genz_exports").uniqueness_content_hash;
    const Input = zx.facade.DerefOne(@typeInfo(@TypeOf(entry)).@"fn".param_types[1].?);
    const Program = zx.facade.DerefField(Input, "program");
    const Entry = zx.facade.DerefField(Program, "entry");
    const MemoView = zx.facade.DerefOptionalField(Input, "memo");
    const count = if (memo_active) |a| a.len else program_view.functions.count();
    const result = try allocator.alloc([32]u8, count);
    const functions = zx.columns.borrow(zx.facade.DerefField(Program, "functions"), &program_view.functions);
    const entry_val: Entry = .{ .expressions = zx.columns.pointer(@FieldType(Entry, "expressions"), &program_view.expressions), .symbols = zx.columns.pointer(@FieldType(Entry, "symbols"), &program_view.symbols), .control = zx.columns.pointer(@FieldType(Entry, "control"), program_view.body.control), .input_type = @backingInt(program_view.input_type), .output_type = @backingInt(program_view.output_type), .root = if (program_view.body.root) |r| @backingInt(r) else null };
    const p_view: Program = .{ .functions = zx.facade.ref(@FieldType(Program, "functions"), &functions), .entry = zx.facade.ref(@FieldType(Program, "entry"), &entry_val) };
    const retained: MemoView = if (memo_active) |a| .{ .active = a, .shared = shared.?, .known = std.mem.sliceAsBytes(known) } else undefined;

    const Work = struct {
        prog: *const Program,
        memo_val: ?*const MemoView,
        out: [][32]u8,
        next: std.atomic.Value(usize) = .init(0),
        fn run(w: *@This(), _: usize) void {
            var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

            defer scratch.deinit();

            while (true) {
                const i = w.next.fetchAdd(1, .monotonic);

                if (i >= w.out.len) break;

                _ = scratch.reset(.{ .retain_with_limit = 256 << 10 });
                w.out[i] = (zx.columns.invoke(entry, scratch.allocator(), &Input{ .program = zx.facade.ref(@FieldType(Input, "program"), w.prog), .index = i, .memo = if (w.memo_val) |m| zx.facade.ref(@FieldType(Input, "memo"), m) else null }) catch unreachable)[0..32].*;
            }
        }
    };

    var work: Work = .{ .prog = &p_view, .memo_val = if (memo_active != null) &retained else null, .out = result };

    zx.parallel.spread(Work, &work, Work.run, count);

    return result;
}
