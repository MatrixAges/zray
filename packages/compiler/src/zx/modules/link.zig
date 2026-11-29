const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("parser_options").generated_parser;
const model = @import("artifact.zig");
const Origins = @import("nominal_origins.zig");
const Types = @import("link/types.zig");
const Builder = @import("link/build.zig");
const seed_graph = @import("link/graph/seed.zig");
const result = @import("link/result/host.zig");
pub const Error = Types.Error || Builder.Error || seed_graph.Error;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    program: ir.Program,
    nominal_types: Origins.Table,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub const Plan = struct {
    registration: []const u64,
    entry: usize,
    dependencies: []const u64,
    paths: []const []const u8 = &.{},
    buckets: []const ?u32 = &.{},
    offsets: []const u64 = &.{},
    targets: []const u64 = &.{},
    pub fn sources(self: Plan, row: usize) []const u64 {
        return self.targets[@intCast(self.offsets[row])..@intCast(self.offsets[row + 1])];
    }
};

const Binding = if (generated) @import("link/artifact/binding/host.zig").Window else void;

const Frame = struct {
    owned: std.heap.ArenaAllocator,
    temporary: std.heap.ArenaAllocator,
    workspace: std.heap.ArenaAllocator,
    modules: []const model.Module,
    entry: []const u8,
    plan: Plan = undefined,
    types: Types = undefined,
    builder: Builder = undefined,
    binding: Binding = undefined,
    program: ir.Program = undefined,
    pub fn commit(frame: *Frame, pending: anytype) Error!void {
        const step = pending.store_0 orelse return;

        switch (step.action) {
            .Register => {
                const ordered = step.graph.?;

                frame.plan = .{
                    .registration = ordered.registration,
                    .entry = @intCast(ordered.entry orelse return error.InvalidModule),
                    .dependencies = ordered.dependencies,
                    .paths = ordered.paths,
                    .buckets = ordered.buckets,
                    .offsets = ordered.offsets,
                    .targets = ordered.targets,
                };

                try registerTypes(frame);

                frame.binding.init(&frame.builder, &frame.workspace, &frame.owned);
            },
            .Bind => try frame.binding.bind(&frame.builder, step.row.?),
            .Publish => frame.program = try publish(frame),
        }
    }
};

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

    const program = if (comptime generated) try execute(&frame) else try seed(&frame);

    return .{ .arena = frame.owned, .program = program, .nominal_types = frame.types.origins.items.view() };
}

fn execute(frame: *Frame) Error!ir.Program {
    const Target = @import("module_record.zig").Target;
    const source_paths = zx.memory.borrowTextColumn("path", frame.modules);
    const generated_entry = @import("generated_artifact_link_execute");
    const Input = std.meta.Child(generated_entry.Input);
    const kinds = zx.memory.borrowNestedListColumn(Target.Kind, "dependencies", &.{ "target", "kind" }, frame.modules);
    const dependency_paths = zx.memory.borrowNestedListColumn([]const u8, "dependencies", &.{ "target", "path" }, frame.modules);

    const input: Input = .{
        .path_columns = &.{ .source = @ptrCast(&source_paths), .count = frame.modules.len },
        .dependencies = &.{
            .kinds = @ptrCast(&kinds),
            .paths = @ptrCast(&dependency_paths),
            .kind_stride = kinds.stride,
            .source_kind = @backingInt(Target.Kind.source),
        },
        .entry = frame.entry,
    };

    const status = generated_entry.executeIn(frame.temporary.allocator(), &input, frame) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ConflictingInterface => return error.ConflictingInterface,
        error.MissingNominalOrigin => return error.MissingNominalOrigin,
        error.ConflictingNominalType => return error.ConflictingNominalType,
        error.InvalidAnalysis => return error.InvalidAnalysis,
        error.InvalidIr => return error.InvalidIr,
        error.MissingModule => return error.MissingModule,
        error.CyclicDependency => return error.CyclicDependency,
        else => return error.InvalidModule,
    };

    return switch (status) {
        .Invalid => error.InvalidModule,
        .Missing => error.MissingModule,
        .Cycle => error.CyclicDependency,
        .Ready => frame.program,
    };
}

fn registerTypes(frame: *Frame) Types.Error!void {
    const owned = frame.owned.allocator();
    const workspace = frame.workspace.allocator();
    const scratch = frame.temporary.allocator();
    const mappings = try scratch.alloc([]const ir.TypeId, frame.modules.len);
    const ids = try scratch.alloc(?ir.FunctionId, frame.modules.len);

    frame.types = try Types.init(owned);

    @memset(ids, null);

    if (comptime generated) {
        try @import("link/registration/host.zig").register(&frame.types, frame.modules, frame.plan.registration, mappings, scratch, &frame.workspace);
    } else {
        for (frame.plan.registration) |row| {
            const index: usize = @intCast(row);

            mappings[index] = try frame.types.appendTemporary(scratch, workspace, &frame.modules[index]);

            if (!frame.workspace.reset(.retain_capacity)) return error.OutOfMemory;
        }
    }

    frame.builder = .{
        .allocator = owned,
        .temporary = workspace,
        .modules = frame.modules,
        .plan = frame.plan,
        .type_mappings = mappings,
        .module_functions = ids,
    };
}

fn publish(frame: *Frame) model.Error!ir.Program {
    const builder = &frame.builder;
    _ = frame.workspace.reset(.free_all);

    const native_modules = builder.native_modules.view();

    return @import("link/result/host.zig").Publication.finish(
        frame.owned.allocator(),
        frame.temporary.allocator(),
        &frame.modules[frame.plan.entry],
        frame.binding.entry,
        .{ .types = &frame.types.items, .functions = &builder.functions, .native_modules = &native_modules },
        builder.type_mappings[frame.plan.entry],
    );
}

fn seed(frame: *Frame) Error!ir.Program {
    const order = try seed_graph.order(frame.temporary.allocator(), frame.modules, frame.entry);

    frame.plan = .{
        .registration = order,
        .entry = @intCast(order[order.len - 1]),
        .dependencies = order[0 .. order.len - 1],
    };

    try registerTypes(frame);

    const builder = &frame.builder;

    for (frame.plan.dependencies) |index| try linkDependencySeed(builder, @intCast(index), &frame.workspace);

    const function = try builder.moduleSeed(frame.plan.entry, true);
    _ = frame.workspace.reset(.free_all);

    const retained = if (function) |*found| found else null;
    const body = if (retained) |value| &value.body else null;
    const recursive = if (retained) |value| value.recursive else null;
    const owned = frame.owned.allocator();

    if (recursive != null) try builder.functions.append(owned, body.?.*);

    const tables: result.Tables = .{
        .types = frame.types.items.view(),
        .functions = builder.functions.view(),
        .native_modules = builder.native_modules.view(),
    };

    const program = try result.materialize(owned, &frame.modules[frame.plan.entry], body, recursive, tables, builder.type_mappings[frame.plan.entry]);

    if (try @import("../ir/validate.zig").validate(frame.temporary.allocator(), program) != null) return error.InvalidIr;

    return program;
}

fn linkDependencySeed(builder: *Builder, index: usize, scratch: *std.heap.ArenaAllocator) Error!void {
    const function = try builder.moduleSeed(index, false);

    if (!scratch.reset(.retain_capacity)) return error.OutOfMemory;
    if (builder.modules[index].stores.count() != 0) return error.InvalidModule;

    if (function) |body| {
        builder.module_functions[index] = @fromBackingInt(@intCast(builder.functions.count()));

        try builder.functions.append(builder.allocator, body.body);
    }
}
