const std = @import("std");
const zx = @import("zx");
const project = @import("../../project.zig");
const compiled = project.compiled;
const sources = @import("sources.zig");
const exports = @import("exports.zig");

pub const Bundle = struct { arena: std.heap.ArenaAllocator, program: zx.ir.Program, exports: []const compiled.Export, nominal_types: @FieldType(compiled.Graph, "nominal_types") };

pub fn build(allocator: std.mem.Allocator) !Bundle {
    var arena = std.heap.ArenaAllocator.init(allocator);
    var scratch = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    defer scratch.deinit();

    const owned, const scratch_alloc = .{ arena.allocator(), scratch.allocator() };
    const prepared = try sources.prepare(owned, scratch_alloc);
    var parse_cache = project.ParseCache{ .allocator = scratch_alloc };
    var reporter: zx.Reporter = .{};

    defer parse_cache.deinit();

    const state = switch (try project.openShared(owned, &.{})) { .state => |s| s, .diagnostic => return error.InvalidSource };

    var proj = project.Project{
        .binding_scratch = .init(scratch_alloc), .sig_arena = zx.Arena.init(scratch_alloc),
        .arena = &arena, .scratch_allocator = scratch_alloc, .allocator = owned,
        .sources = prepared.sources, .parse_cache = &parse_cache, .units = prepared.units, .load_states = prepared.load_states,
        .options = .{ .entry = "", .root_dir = ".", .packages = prepared.packages, .package_scopes = prepared.scopes },
        .reporter = &reporter, .types = state.types, .native_modules = state.native_modules, .nominal_origins = state.origins,
    };

    defer proj.deinitScratch();

    if (!try proj.indexUnits()) return error.InvalidModule;

    proj.options.source_index = &proj.unit_indices;

    for (prepared.root_paths) |path| try project.Loading.Walk.run(&proj, proj.find(path).?, .body);

    const exp_rows = try exports.build(owned, &proj, prepared.root_paths);
    const unit_t: zx.ir.TypeId = @fromBackingInt(@as(u32, @backingInt(zx.ir.Scalar.void)));
    const base: zx.ir.Program = .{ .file_name = "library", .types = proj.types.view(), .input_type = unit_t, .output_type = unit_t, .symbols = .{}, .expressions = .{}, .body = .{}, .functions = proj.functions.view(), .native_modules = proj.native_modules.view(), .type_only = true };

    try compiled.validateLinked(scratch_alloc, .{ .program = base, .exports = exp_rows, .nominal_types = proj.nominal_origins.items.view() });

    return .{ .arena = arena, .program = base, .exports = exp_rows, .nominal_types = proj.nominal_origins.items.view() };
}
