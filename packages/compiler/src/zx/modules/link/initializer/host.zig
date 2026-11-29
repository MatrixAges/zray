const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");
const Origins = @import("../../nominal_origins.zig");
const Registry = @import("../../compiled/initializer_registry.zig");
const Initializer = @import("../../project.zig").SourceStoreInitializer;
const Nodes = @import("../../artifact/nodes.zig");
const publication = @import("../source/workflow/host.zig");
const comparison = @import("../../../ir/compare/initializer.zig");
const merge = @import("../../../analysis/semantic/merging/commit.zig");
const plan = @import("generated_source_initializer_prepare");
const StoreState = std.meta.Child(@FieldType(plan.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

const Input = std.meta.Child(plan.Input);
const Program = std.meta.Child(@FieldType(Input, "program"));
const Validation = @import("../../../ir/canonical/validation/input.zig").Storage(Program);
const TypeRegistration = std.meta.Child(@FieldType(Input, "types"));
const Lookup = std.meta.Child(@FieldType(Input, "registry"));
const Registration = publication.InitializerRegistration;
const Error = Types.Error || @import("../../artifact.zig").Error || error{ InvalidInitializer, ConflictingInitializer };

pub fn publish(types: *Types, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, registry: *Registry, initial: Initializer.Borrowed, origins: Origins.Table) Error!void {
    if (comptime !@import("parser_options").generated_parser) {
        return publishSeed(types, scratch, functions, registry, initial, origins);
    }

    var arena = std.heap.ArenaAllocator.init(scratch);

    defer arena.deinit();

    const temporary = arena.allocator();
    var view: merge.Registration = undefined;
    const selected = try prepare(types, temporary, functions.count(), registry, initial, origins, &view);
    var pending = if (selected.publication) |plan_value| try view.output.stage(plan_value) else null;

    errdefer if (pending) |*rows| rows.release();

    switch (selected.status) {
        .Append => {},
        .Compare => {
            const table = functions.view();

            if (!comparison.source(&table, selected.function, initial, selected.mapping.?)) return error.ConflictingInitializer;

            pending.?.publish();

            return;
        },
        .Conflict => return error.ConflictingInitializer,
        .InvalidInitializer => return error.InvalidInitializer,
        .MissingOrigin => return error.MissingNominalOrigin,
        .ConflictingType => return error.ConflictingNominalType,
        .Exhausted => return error.OutOfMemory,
        .Invalid => return error.InvalidModule,
    }

    const nodes: Nodes = .{
        .allocator = types.allocator,
        .types = .{ .mapped = @ptrCast(selected.mapping.?) },
        .functions = .{ .indexed = &.{} },
        .native_modules = .{ .indexed = &.{} },
    };

    try publication.append(&nodes, functions, initial.program, &.{
        .identity = initial.identity,
        .version = initial.schema_version,
        .function = selected.function,
    }, registry);

    pending.?.publish();
}

fn publishSeed(types: *Types, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, registry: *Registry, initial: Initializer.Borrowed, origins: Origins.Table) Error!void {
    const program = initial.program;

    if (program.type_only or program.functions.count() != 0 or program.native_modules.count() != 0 or
        program.stores.count() != 0 or program.contracts.count() != 0) return error.InvalidInitializer;

    if (try @import("../../../ir/validate.zig").validate(scratch, program.*) != null) return error.InvalidInitializer;

    if (program.typeOf(program.input_type) != .scalar or program.typeOf(program.input_type).scalar != .void or
        program.typeOf(program.output_type) != .object) return error.InvalidInitializer;

    const mapping = try types.appendFrom(scratch, program.types, origins, 0);

    const candidate: ir.Function = .{
        .file_name = initial.identity,
        .input_type = program.input_type,
        .output_type = program.output_type,
        .output_ownership = program.output_ownership,
        .symbols = program.symbols,
        .expressions = program.expressions,
        .body = program.body,
    };

    if (registry.find(initial.identity)) |previous| {
        const linked = functions.at(@backingInt(previous.function));

        if (!comparison.matches(&linked, &candidate, previous.schema_version, initial.schema_version, mapping)) return error.ConflictingInitializer;

        return;
    }

    var nodes: Nodes = .{ .allocator = types.allocator, .types = .{ .mapped = mapping }, .functions = .{ .indexed = &.{} }, .native_modules = .{ .indexed = &.{} } };
    const id: ir.FunctionId = @fromBackingInt(@intCast(functions.count()));

    try functions.append(types.allocator, try nodes.function(candidate));
    try registry.merge(types.allocator, &.{.{ .identity = initial.identity, .schema_version = initial.schema_version, .function = id }}, .{ .count = functions.count() }, &.{ .local = functions }, true);
}

fn prepare(types: *Types, temporary: std.mem.Allocator, functions: usize, registry: *Registry, initial: Initializer.Borrowed, origins: Origins.Table, view: *merge.Registration) Error!std.meta.Child(plan.Output) {
    const program = initial.program;
    var validation: Validation = undefined;

    validation.init(program, .{});

    const request: merge.Request = .{
        .allocator = types.allocator,
        .mapping_allocator = temporary,
        .temporary = temporary,
        .source = program.types,
        .origins = origins,
        .items = &types.items,
        .nominal = &types.origins.items,
        .first = 0,
        .checked = true,
        .complete = true,
    };

    view.init(&request);

    const rows = Registry.readRows(registry.rows.items);
    const keys = rows.bind(std.meta.Child(@FieldType(Lookup, "source")));
    var state_value: std.meta.Child(StoreState) = .{ .started = false };
    var state_ptr: StoreState = &state_value;
    var host: StoreHost = .{ .store_0 = &state_ptr };

    const input: Input = .{
        .eligibility = &.{
            .type_only = program.type_only,
            .function_count = program.functions.count(),
            .native_count = program.native_modules.count(),
            .forbid_native = true,
            .store_count = program.stores.count(),
            .contract_count = program.contracts.count(),
        },
        .program = &validation.input,
        .types = &view.bind(TypeRegistration),
        .registry = &.{
            .source = &keys,
            .buckets = registry.buckets,
            .identity = initial.identity,
            .version = initial.schema_version,
            .functions = functions,
        },
    };

    const result = plan.executeIn(temporary, &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow => return if (!state_ptr.started) error.OutOfMemory else error.InvalidModule,
        else => return if (!state_ptr.started) error.InvalidInitializer else error.InvalidModule,
    };

    return result.*;
}
