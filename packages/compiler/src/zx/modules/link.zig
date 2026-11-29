const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("parser_options").generated_parser;
const model = @import("artifact.zig");
const Origins = @import("nominal_origins.zig");
const Types = @import("link/types.zig");
const Builder = @import("link/build.zig");
const seed_graph = @import("link/graph/seed.zig");
const result = model.LinkedProgram;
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
};

const Rule = if (generated) @import("generated_artifact_link_execute") else void;

fn stateType(comptime slot: []const u8) type {
    return std.meta.Child(@FieldType(Rule.zx_pending, slot));
}

fn slotWith(comptime marker: []const u8) []const u8 {
    inline for (@typeInfo(Rule.zx_pending).@"struct".field_names) |slot| {
        if (@hasField(std.meta.Child(stateType(slot)), marker)) return slot;
    }

    @compileError("missing artifact link store for " ++ marker);
}

const stage_slot = if (generated) slotWith("action") else "";
const rows_slot = if (generated) slotWith("mapping") else "";

const Host = struct {
    const Stage = stateType(stage_slot);
    const Rows = stateType(rows_slot);
    const Registration = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(Stage), "registration")));
    const Source = std.meta.Child(std.meta.Child(@FieldType(Registration, "modules")));
    const Base = std.meta.Child(@FieldType(std.meta.Child(Rows), "base"));
    const TypeTable = std.meta.Child(@FieldType(Base, "types"));
    const Nominals = std.meta.Child(@FieldType(Base, "origins"));
    const Publication = @import("../analysis/semantic/merging/publication/view.zig");
    frame: *Frame,
    stage: std.meta.Child(Stage),
    registration: Registration = undefined,
    target: Publication = undefined,
    rows: std.meta.Child(Rows) = undefined,
    base: Base = undefined,
    types: TypeTable = undefined,
    origins: Nominals = undefined,
    store_0: *stateType("store_0"),
    store_1: *stateType("store_1"),
    pub fn commit(self: *Host, pending: Rule.zx_pending) Error!void {
        const frame = self.frame;

        if (@field(pending, stage_slot)) |step| switch (step.action) {
            .Register => try self.open(step),
            .Bind => try frame.binding.bind(&frame.builder, step.row.?),
            .Publish => frame.program = try publish(frame),
        };

        if (@field(pending, rows_slot)) |row| {
            const allocator = frame.temporary.allocator();
            const mapping = try allocator.dupe(u32, row.mapping);

            errdefer allocator.free(mapping);

            try self.target.commit(row.publication.?);

            frame.builder.type_mappings[row.row] = @ptrCast(mapping);

            self.refresh();
        }
    }
    fn open(self: *Host, step: Stage) Error!void {
        const frame = self.frame;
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

        try initBuilder(frame);

        const allocator = frame.owned.allocator();
        const scratch = frame.temporary.allocator();
        const SourceRow = struct { value: Source, types: TypeTable, origins: Nominals };
        const rows = try scratch.alloc(SourceRow, frame.modules.len);
        const sources = try scratch.alloc(*const Source, rows.len);

        for (frame.modules, rows, sources) |module, *row, *source| {
            row.types = ir.TypeTable.borrow(TypeTable, module.types);
            row.origins = Origins.Table.borrow(Nominals, module.nominal_types);
            row.value = .{ .types = &row.types, .origins = &row.origins, .names = module.nominal_types.names };
            source.* = &row.value;
        }

        self.target.init(.{
            .allocator = allocator,
            .payload = allocator,
            .types = &frame.types.items,
            .origins = &frame.types.origins.items,
        });

        const Limits = std.meta.Child(@FieldType(Registration, "limits"));
        const limits: *Limits = try scratch.create(Limits);
        limits.* = .{ .maximum_count = std.math.maxInt(u32), .scalar_count = std.enums.values(ir.Scalar).len };

        self.registration = .{
            .modules = sources,
            .limits = limits,
            .publication = zx.columns.pointer(@FieldType(Registration, "publication"), @as(*const Publication.Target, &self.target.target)),
        };

        self.refresh();

        self.stage = step.*;
        self.stage.registration = &self.registration;

        @field(self, stage_slot).* = &self.stage;
        frame.binding.init(&frame.builder, &frame.workspace, &frame.owned);
    }

    fn refresh(self: *Host) void {
        const types = &self.frame.types;

        self.types = ir.TypeTable.borrow(TypeTable, types.items.view());
        self.origins = Origins.Table.borrow(Nominals, types.origins.items.view());
        self.base = .{ .types = &self.types, .origins = &self.origins };
        self.rows = .{ .row = 0, .mapping = &.{}, .publication = null, .base = &self.base };

        @field(self, rows_slot).* = &self.rows;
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
    const Input = std.meta.Child(Rule.Input);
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

    var host: Host = .{
        .frame = frame,
        .stage = .{ .action = .Register, .graph = null, .row = null, .registration = null },
        .store_0 = undefined,
        .store_1 = undefined,
    };

    var stage_state: Host.Stage = &host.stage;
    var rows_state: Host.Rows = &host.rows;

    @field(host, stage_slot) = &stage_state;
    @field(host, rows_slot) = &rows_state;

    const status = Rule.executeIn(frame.temporary.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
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

    if (status.registration) |failure| return switch (failure) {
        .MissingOrigin => error.MissingNominalOrigin,
        .Conflict => error.ConflictingNominalType,
        .Invalid => error.InvalidModule,
        .Ready => unreachable,
    };

    return switch (status.graph) {
        .Invalid => error.InvalidModule,
        .Missing => error.MissingModule,
        .Cycle => error.CyclicDependency,
        .Ready => frame.program,
    };
}

fn initBuilder(frame: *Frame) Types.Error!void {
    const owned = frame.owned.allocator();
    const workspace = frame.workspace.allocator();
    const scratch = frame.temporary.allocator();
    const mappings = try scratch.alloc([]const ir.TypeId, frame.modules.len);
    const ids = try scratch.alloc(?ir.FunctionId, frame.modules.len);

    frame.types = try Types.init(owned);

    @memset(ids, null);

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

    return EntryPublication.finish(
        frame.owned.allocator(),
        frame.temporary.allocator(),
        &frame.modules[frame.plan.entry],
        frame.binding.entry,
        .{ .types = frame.types.items.view(), .functions = &builder.functions, .native_modules = builder.native_modules.view() },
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

    try initBuilder(frame);

    const scratch = frame.temporary.allocator();
    const workspace = frame.workspace.allocator();

    for (frame.plan.registration) |row| {
        const index: usize = @intCast(row);

        frame.builder.type_mappings[index] = try frame.types.appendTemporary(scratch, workspace, &frame.modules[index]);

        if (!frame.workspace.reset(.retain_capacity)) return error.OutOfMemory;
    }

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

    var program = try result.assembleSeed(owned, &frame.modules[frame.plan.entry], body, tables, builder.type_mappings[frame.plan.entry]);

    if (recursive) |id| try @import("function_body.zig").entry(owned, &program, id);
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

const EntryPublication = struct {
    const Surface = @import("artifact/surface.zig").Publication;
    const validation = @import("../ir/validate.zig");
    const Retained = @import("link/artifact/binding/host.zig").Retained;
    const destination = model.FunctionPublication.Descriptors;
    const rule = @import("generated_artifact_program_publication");
    const Input = std.meta.Child(rule.Input);
    const Store = std.meta.Child(@FieldType(Input, "store_source"));
    const Destination = std.meta.Child(@FieldType(Input, "destination"));
    const Empty = std.meta.Child(@FieldType(Input, "empty"));
    const Entry = @typeInfo(@FieldType(Input, "retained")).optional.child;
    const empty = destination.emptyBody(Empty);

    pub const Target = struct {
        types: ir.TypeTable,
        functions: *ir.FunctionStorage,
        native_modules: ir.NativeModuleTable,
    };
    pub fn finish(allocator: std.mem.Allocator, temporary: std.mem.Allocator, module: *const model.Module, function: ?Retained, state: Target, mapping: []const ir.TypeId) model.Error!ir.Program {
        const source_stores = zx.columns.columns(Store, module.stores);
        var surface: Surface(std.meta.Child(@FieldType(Input, "surface"))) = undefined;

        surface.init(module.exports, module.constant_exports, .{ .mapped = mapping });
        errdefer surface.release(allocator);

        const target: Destination = .{ .current = state.functions.count() };
        var arena = std.heap.ArenaAllocator.init(temporary);

        defer arena.deinit();

        const scratch = arena.allocator();

        const request: Input = .{
            .store_source = &source_stores,
            .surface = &surface.input,
            .path = module.path,
            .destination = &target,
            .empty = &empty,
            .retained = if (function) |value| zx.columns.pointer(Entry, value) else null,
        };

        var host = surface.host(allocator, state.functions, allocator);
        const outcome = rule.executeIn(allocator, &request, &host) catch |err| return model.publicationError(err);
        const published = outcome orelse return error.InvalidModule;

        const tables: result.Tables = .{
            .types = state.types,
            .functions = state.functions.view(),
            .native_modules = state.native_modules,
        };

        const linked = result.fromPublication(published.path, published, tables, surface.exports(), surface.constants());

        _ = try validation.verifyIn(scratch, &linked, .{}, null) orelse return error.InvalidIr;

        return linked;
    }
};
