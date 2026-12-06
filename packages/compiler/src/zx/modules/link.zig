const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const model = @import("artifact.zig");
const Origins = @import("nominal_origins.zig");
const Types = @import("link/types.zig");
const result = model.LinkedProgram;
pub const Error = Types.Error || Binding.Error || error{ MissingModule, CyclicDependency };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    program: ir.Program,
    nominal_types: Origins.Table,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

const Binding = @import("link/artifact/binding/host.zig");

const Frame = struct {
    owned: std.heap.ArenaAllocator,
    temporary: std.heap.ArenaAllocator,
    workspace: std.heap.ArenaAllocator,
    modules: []const model.Module,
    entry: []const u8,
    types: Types = undefined,
    binding: Binding.Window = undefined,
};

const Rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ArtifactLinkExecute", "artifact_link_execute");

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn link(allocator: std.mem.Allocator, modules: []const model.Module, entry: []const u8) Error!Result {
    var frame: Frame = .{
        .owned = .init(allocator),
        .temporary = .init(allocator),
        .workspace = .init(allocator),
        .modules = modules,
        .entry = entry,
    };

    errdefer frame.owned.deinit();
    defer frame.temporary.deinit();
    defer frame.workspace.deinit();

    const program = try execute(&frame);

    return .{ .arena = frame.owned, .program = program, .nominal_types = frame.types.origins.items.view() };
}

fn execute(frame: *Frame) Error!ir.Program {
    const Target = @import("module_record.zig").Target;
    const source_paths = zx.memory.borrowTextColumn("path", frame.modules);
    const Input = Rule.ValueInput;
    const kinds = zx.memory.borrowNestedListColumn(Target.Kind, "dependencies", &.{ "target", "kind" }, frame.modules);
    const dependency_paths = zx.memory.borrowNestedListColumn([]const u8, "dependencies", &.{ "target", "path" }, frame.modules);
    const PathColumns = zx.facade.DerefOne(@FieldType(Input, "path_columns"));
    const Dependencies = zx.facade.DerefOne(@FieldType(Input, "dependencies"));
    const path_columns: PathColumns = .{ .source = zx.columns.pointer(@FieldType(PathColumns, "source"), &source_paths), .count = frame.modules.len };

    const dependencies: Dependencies = .{
        .kinds = zx.columns.pointer(@FieldType(Dependencies, "kinds"), &kinds),
        .paths = zx.columns.pointer(@FieldType(Dependencies, "paths"), &dependency_paths),
        .kind_stride = kinds.stride,
        .source_kind = @backingInt(Target.Kind.source),
    };

    const input: Input = .{
        .path_columns = ptrOrVal(@FieldType(Input, "path_columns"), &path_columns),
        .dependencies = ptrOrVal(@FieldType(Input, "dependencies"), &dependencies),
        .entry = frame.entry,
    };

    const temporary = frame.temporary.allocator();

    const graph = Rule.executeCanonical(temporary, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    switch (graph.status) {
        .Ready => {},
        .Missing => return error.MissingModule,
        .Cycle => return error.CyclicDependency,
        .Invalid => return error.InvalidModule,
    }

    frame.types = try Types.init(frame.owned.allocator());

    const mappings = try temporary.alloc([]const u32, graph.paths.len);

    @memset(mappings, &.{});

    const functions = try temporary.alloc(?u32, graph.paths.len);

    @memset(functions, null);

    for (graph.registration) |row_u64| {
        const row: usize = @intCast(row_u64);

        mappings[row] = @ptrCast(try frame.types.append(temporary, frame.modules[row]));
    }

    frame.binding.init(frame.modules, &frame.workspace, &frame.owned);

    for (graph.registration) |row_u64| {
        const row: usize = @intCast(row_u64);
        const targets = graph.targets[@intCast(graph.offsets[row])..@intCast(graph.offsets[row + 1])];

        functions[row] = try frame.binding.bind(&frame.modules[row], row, graph.entry.? == row, targets, graph, mappings, functions);
    }

    const entry_row: usize = @intCast(graph.entry.?);

    return publish(frame, entry_row, mappings[entry_row]);
}

fn publish(frame: *Frame, row: usize, mapping: []const u32) model.Error!ir.Program {
    const binding = &frame.binding;

    _ = frame.workspace.reset(.free_all);

    return EntryPublication.finish(
        frame.owned.allocator(),
        frame.temporary.allocator(),
        &frame.modules[row],
        binding.entry,
        .{ .types = frame.types.items.view(), .functions = &binding.functions, .native_modules = binding.native_modules.view() },
        @ptrCast(mapping),
    );
}

const EntryPublication = struct {
    const surface_view = @import("artifact/surface.zig");
    const validation = @import("../ir/validate.zig");
    const Retained = @import("link/artifact/binding/host.zig").Retained;
    const destination = model.FunctionPublication.Descriptors;
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "ArtifactProgramPublication", "artifact_program_publication", .{ .wrap_out = true });
    const Input = rule.ValueInput;
    const Store = zx.facade.DerefOne(@FieldType(Input, "store_source"));
    const Empty = zx.facade.DerefOne(@FieldType(Input, "empty"));
    const Entry = @typeInfo(@FieldType(Input, "retained")).optional.child;
    const empty = destination.emptyBody(Empty);

    pub const Target = struct {
        types: ir.TypeTable,
        functions: *ir.FunctionStorage,
        native_modules: ir.NativeModuleTable,
    };
    pub fn finish(allocator: std.mem.Allocator, temporary: std.mem.Allocator, module: *const model.Module, function: ?Retained, state: Target, mapping: []const ir.TypeId) model.Error!ir.Program {
        const source_stores = zx.columns.columns(Store, module.stores);
        var surface: surface_view.Publication(zx.facade.DerefOne(@FieldType(Input, "surface"))) = undefined;

        surface.init(module.exports, module.constant_exports, .{ .mapped = mapping });

        var arena = std.heap.ArenaAllocator.init(temporary);

        defer arena.deinit();

        const scratch = arena.allocator();

        const request: Input = .{
            .store_source = ptrOrVal(@FieldType(Input, "store_source"), &source_stores),
            .surface = ptrOrVal(@FieldType(Input, "surface"), &surface.input),
            .path = module.path,
            .empty = ptrOrVal(@FieldType(Input, "empty"), &empty),
            .retained = if (function) |value| zx.columns.pointer(Entry, if (comptime @typeInfo(@TypeOf(value)) == .pointer) value else &value) else null,
        };

        const outcome = rule.executeCanonical(allocator, request) catch |err| return model.publicationError(err);
        const published = outcome orelse return error.InvalidModule;

        if (published.function_body) |body| {
            try state.functions.reserve(allocator, state.functions.count() + 1);
            try state.functions.publishBody(allocator, body);
        }

        const tables: result.Tables = .{
            .types = state.types,
            .functions = state.functions.view(),
            .native_modules = state.native_modules,
        };

        const declarations = try surface_view.Owned.materialize(allocator, published.surface);
        const linked = try result.fromPublication(allocator, published.path, published, tables, declarations.types, declarations.constants);
        _ = try validation.verifyIn(scratch, &linked, .{}, null) orelse return error.InvalidIr;

        return linked;
    }
};
