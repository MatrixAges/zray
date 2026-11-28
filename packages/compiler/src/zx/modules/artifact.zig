const std = @import("std");
const Analysis = @import("../analysis/analyze.zig");
const model = @import("artifact/model.zig");
pub const Result = model.Result;
pub const Module = model.Module;
pub const Error = model.Error;
pub const type_link = @import("type_link.zig");
pub const program_link = @import("link/program.zig");
pub const source_initializer = @import("link/initializer/host.zig");
pub const function_table = @import("link/function_table.zig");
pub const source_link = @import("link/source.zig");
pub const native_link = @import("link/native.zig");
pub const linker = @import("link.zig");

pub fn extract(allocator: std.mem.Allocator, analysis: *const Analysis.Result, module_index: usize) Error!Result {
    if (analysis.value != .ir) return error.InvalidAnalysis;
    if (module_index >= analysis.modules.len) return error.InvalidModule;
    if (try @import("../ir/validate.zig").validate(allocator, analysis.value.ir) != null) return error.InvalidIr;

    var scratch = @import("zx").Arena.init(allocator);

    defer scratch.deinit();

    return extractValidated(allocator, scratch.allocator(), analysis, analysis.modules[module_index]);
}

const Record = @import("module_record.zig");

/// The caller has validated this exact project IR, including its function and type tables.
pub fn extractValidated(allocator: std.mem.Allocator, scratch: std.mem.Allocator, analysis: *const Analysis.Result, record: Record) Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    if (comptime @import("parser_options").generated_parser) {
        const value = try @import("artifact/prepared/root.zig").extract(arena.allocator(), scratch, analysis, record);

        return .{ .arena = arena, .value = value };
    }

    const constants = @import("../analysis/constants/input.zig").nativeValid;
    const types = analysis.value.ir.types;

    if (!constants(types, record.constant_exports)) return error.InvalidModule;
    if (!constants(types, record.constant_imports)) return error.InvalidModule;

    var builder = try @import("artifact/build.zig").init(arena.allocator(), scratch, analysis);
    const value = try builder.extract(record);

    return .{ .arena = arena, .value = value };
}
