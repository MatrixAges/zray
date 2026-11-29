const std = @import("std");
const zx = @import("zx");
pub const node = @import("node/root.zig");
pub const catalog = @import("catalog.zig");
pub const resources = @import("resources.zig");
pub const library = @import("library/root.zig");
pub const Output = struct { types: zx.ir.TypeTable, id: zx.ir.TypeId };

pub fn gateway(allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    const entry = @import("generated_gateway_host");
    const input: std.meta.Child(entry.Input) = .{};

    return @import("../render.zig").generatedChunks(allocator, entry, &input);
}

pub fn cli(allocator: std.mem.Allocator, stateful: bool, output: Output) std.mem.Allocator.Error![]u8 {
    return renderProgram(allocator, @import("generated_cli_host"), stateful, output);
}

pub fn wasm(allocator: std.mem.Allocator, stateful: bool, output: Output) std.mem.Allocator.Error![]u8 {
    return renderProgram(allocator, @import("generated_wasm_host"), stateful, output);
}

fn renderProgram(allocator: std.mem.Allocator, comptime entry: type, stateful: bool, output: Output) std.mem.Allocator.Error![]u8 {
    const Input = std.meta.Child(entry.Input);
    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), output.types);

    const input: Input = .{
        .stateful = stateful,
        .types = &types,
        .output_type = @backingInt(output.id),
    };

    return @import("../render.zig").generatedChunks(allocator, entry, &input);
}

pub const BootstrapEntries = struct {
    member: []const u8,
    value_entry: bool,
    state_entry: bool,
    allocator_entry: bool,
    pending_entry: bool = false,
    constant_only: bool,
};

pub fn reexports(allocator: std.mem.Allocator, module: []const u8, member: []const u8, names: []const []const u8) std.mem.Allocator.Error![]u8 {
    const entry = @import("generated_host_reexports");
    const input: std.meta.Child(entry.Input) = .{ .module = module, .member = member, .names = names };

    return render(allocator, allocator, entry, &input);
}

pub fn bootstrapReexports(allocator: std.mem.Allocator, workspace: std.mem.Allocator, entries: BootstrapEntries) std.mem.Allocator.Error![]u8 {
    if (comptime !@import("genz_options").generated_analysis) return @import("bindings_seed.zig").bootstrapReexports(allocator, workspace, entries);

    const entry = @import("generated_host_bootstrap_reexports");

    const input: std.meta.Child(entry.Input) = .{
        .member = entries.member,
        .value_entry = entries.value_entry,
        .state_entry = entries.state_entry,
        .allocator_entry = entries.allocator_entry,
        .pending_entry = entries.pending_entry,
        .constant_only = entries.constant_only,
    };

    return render(allocator, workspace, entry, &input);
}

pub fn result(allocator: std.mem.Allocator, emit: bool) std.mem.Allocator.Error![]u8 {
    const entry = @import("generated_host_result");
    const input: std.meta.Child(entry.Input) = .{ .emit = emit };

    return render(allocator, allocator, entry, &input);
}

pub fn cAdapter(allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    const entry = @import("generated_host_c_adapter");
    const input: std.meta.Child(entry.Input) = .{};

    return render(allocator, allocator, entry, &input);
}

fn render(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime entry: type, input: anytype) std.mem.Allocator.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    const scratch = arena.allocator();
    const output = zx.columns.invoke(entry.executeValue, scratch, input) catch |err| return failure(err);

    if (!output.valid) return error.OutOfMemory;

    return @import("../render.zig").Generated.render(allocator, scratch, std.meta.Child(entry.Output), output);
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid host binding AST"),
    };
}
