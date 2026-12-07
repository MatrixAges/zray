const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

/// The types every list slot derives from.
pub fn types(value: ir.TypeTable) [32]u8 {
    const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessTypesIdentity", "uniqueness_types_identity");
    const Input = zx.facade.DerefOne(entry.Input);
    const Types = zx.facade.DerefField(Input, "types");
    const borrowed = ir.TypeTable.borrow(Types, value);

    return generatedDigest(entry, .{ .types = zx.facade.ref(@FieldType(Input, "types"), &borrowed) });
}

const Hashing = struct {
    const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessContentIdentity", "uniqueness_content_identity");
    const Input = zx.facade.DerefOne(entry.Input);
    const Program = zx.facade.DerefField(Input, "program");
    const Functions = zx.facade.DerefField(Program, "functions");

    program: *const ir.Program,
    borrowed_functions: Functions,
    mode: Mode,
    result: [][32]u8,
    next: std.atomic.Value(usize) = .init(0),
    const Mode = union(enum) {
        contents,
        memo: MemoRows,
    };

    const MemoRows = struct {
        active: []const bool,
        shared: *const [32]u8,
        known: []const [32]u8,
    };
    fn collect(allocator: std.mem.Allocator, program_view: *const ir.Program, mode: Mode, count: usize) std.mem.Allocator.Error![]const [32]u8 {
        const borrowed_functions = zx.columns.borrow(Functions, &program_view.functions);
        var work: Hashing = .{ .program = program_view, .borrowed_functions = borrowed_functions, .mode = mode, .result = try allocator.alloc([32]u8, count) };

        @import("zx").parallel.spread(Hashing, &work, run, count);

        return work.result;
    }
    fn run(self: *Hashing, _: usize) void {
        const Entry = zx.facade.DerefField(Program, "entry");
        const value = self.program;

        const entry_val: Entry = .{
            .expressions = zx.columns.pointer(@FieldType(Entry, "expressions"), &value.expressions),
            .symbols = zx.columns.pointer(@FieldType(Entry, "symbols"), &value.symbols),
            .control = zx.columns.pointer(@FieldType(Entry, "control"), value.body.control),
            .input_type = @backingInt(value.input_type),
            .output_type = @backingInt(value.output_type),
            .root = if (value.body.root) |root| @backingInt(root) else null,
        };

        const program_view: Program = .{
            .functions = zx.facade.ref(@FieldType(Program, "functions"), &self.borrowed_functions),
            .entry = zx.facade.ref(@FieldType(Program, "entry"), &entry_val),
        };

        const memo = if (self.mode == .memo) &self.mode.memo else null;
        const Retained = zx.facade.DerefOptionalField(Input, "memo");
        const retained: Retained = if (memo) |rows| .{ .active = rows.active, .shared = rows.shared, .known = std.mem.sliceAsBytes(rows.known) } else undefined;
        var backing = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer backing.deinit();

        while (self.claim()) |row| {
            self.result[row] = generatedDigestWith(entry, &backing, .{
                .program = zx.facade.ref(@FieldType(Input, "program"), &program_view),
                .index = row,
                .memo = if (memo != null) zx.facade.ref(@FieldType(Input, "memo"), &retained) else null,
            });
        }
    }

    fn claim(self: *Hashing) ?usize {
        const row = self.next.fetchAdd(1, .monotonic);

        return if (row < self.result.len) row else null;
    }
};

/// External functions have no body fingerprint.
pub fn contents(allocator: std.mem.Allocator, value: *const ir.Program) std.mem.Allocator.Error![]const [32]u8 {
    return Hashing.collect(allocator, value, .contents, value.functions.count());
}

pub fn bodies(allocator: std.mem.Allocator, program_view: *const ir.Program, active: []const bool, shared: *const [32]u8, known: []const [32]u8) std.mem.Allocator.Error![]const [32]u8 {
    return Hashing.collect(allocator, program_view, .{ .memo = .{ .active = active, .shared = shared, .known = known } }, active.len);
}

fn generatedDigest(comptime entry: type, input: entry.ValueInput) [32]u8 {
    var backing = std.heap.ArenaAllocator.init(if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.smp_allocator);

    defer backing.deinit();

    return generatedDigestWith(entry, &backing, input);
}

fn generatedDigestWith(comptime entry: type, backing: *std.heap.ArenaAllocator, input: entry.ValueInput) [32]u8 {
    var pending: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&pending, backing.allocator());
    const digest = entry.executeCanonical(scratch.allocator(), input) catch |err| std.debug.panic("ownership identity failed: {s}", .{@errorName(err)});

    std.debug.assert(digest.len == 32);

    const out = digest[0..32].*;
    _ = backing.reset(.{ .retain_with_limit = 64 << 10 });

    return out;
}
