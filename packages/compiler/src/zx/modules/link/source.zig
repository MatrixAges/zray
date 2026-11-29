const std = @import("std");
const ir = @import("zx").ir;
const program_link = @import("program.zig");
const Origins = @import("../nominal_origins.zig");
const Nodes = @import("../artifact/nodes.zig");
const Initializer = @import("../compiled.zig").StoreInitializer;
const function_body = @import("../function_body.zig");
const generated = @import("parser_options").generated_parser;
const table = @import("function_table.zig");
const checks = @import("../../ir/validate.zig");

pub const Input = struct {
    program: ir.Program,
    /// Newly analyzed functions with absolute IDs following the borrowed base.
    function_suffix: ?ir.FunctionTable = null,
    nominal_types: Origins.Table,
    store_initializers: []const Initializer = &.{},
    members: []const @import("../function_import.zig") = &.{},
    /// The declaration rows and their text already live in the result or retained signature arena.
    owned_declarations: bool = false,
    type_suffix: ?ir.TypeTable = null,
};

pub const Surface = struct {
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant = &.{},
    store_initializers: []const Initializer,
    members: []const @import("../function_import.zig") = &.{},
};

pub const Output = struct {
    surface: *Surface,
    function: *?u32,
};

pub const Loaded = struct {
    surface: Surface,
    function: ?u32,
    pub fn destination(self: *Loaded) Output {
        return .{ .surface = &self.surface, .function = &self.function };
    }
};

pub const Body = struct {
    input: *const Input,
    destination: program_link.Destination,
    output: Output,
    prefix: usize,
    verified: usize,
    shared_initializers: []const Initializer,
    pub fn link(self: *const Body, replace_prefix: bool, type_prefix: ?usize, values: []const Initializer) std.mem.Allocator.Error!?usize {
        appendBody(self, replace_prefix, type_prefix, values) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return null;
        };

        return self.destination.functions.count();
    }
};

fn appendBody(body: *const Body, replace_prefix: bool, type_prefix: ?usize, values: []const Initializer) program_link.Error!void {
    const input = body.input;
    const destination = body.destination;
    const program = &input.program;
    const shared = destination.functions.view();
    const base = shared.prefix(body.prefix);
    const functions = if (replace_prefix) base else program.functions;
    var scratch = std.heap.ArenaAllocator.init(destination.temporary);

    defer scratch.deinit();

    const extension = try table.extend(functions, base, if (input.function_suffix) |*suffix| suffix else null, .{
        .functions = destination.functions,
        .natives = destination.native_modules,
        .source_natives = program.native_modules,
        .type_count = destination.types.items.count(),
        .base_types = type_prefix,
    });

    const tail = extension.tail;
    const temporary = scratch.allocator();

    if (comptime checks.internal) {
        var checked = program.*;

        checked.functions = if (input.function_suffix != null) try table.join(temporary, base, tail) else functions;

        if (try checks.validateExtending(temporary, checked, shared.prefix(body.verified)) != null) return error.InvalidIr;
    }

    var workspace = destination;

    workspace.temporary = temporary;

    var nodes = try program_link.appendAnalyzed(program, input.nominal_types, &workspace, &.{
        .types = extension.types,
        .base = base.count(),
        .total = @intCast(extension.total),
        .tail = &tail,
        .type_suffix = input.type_suffix,
    });

    try finish(body, &nodes, &tail, extension.types, values);
}

fn finish(body: *const Body, nodes: *Nodes, tail: *const ir.FunctionTable, type_prefix: usize, values: []const Initializer) program_link.Error!void {
    const input = body.input;
    const output = body.output;
    const program = &input.program;
    const functions = body.destination.functions;

    if (comptime generated) {
        try @import("source/surface/host.zig").publish(body, nodes, tail, type_prefix, values);
    } else {
        const own = function_body.ownTail(program.*, tail.*, body.prefix);
        const entry = try publishSeedEntry(program, functions, nodes, own);
        const result = output.surface;

        result.exports, result.constant_exports = try publishSeedDeclarations(nodes, program);
        result.store_initializers = try SeedInitializers.link(nodes, values, body.shared_initializers);
        const surface = try SeedMembers.link(nodes, input.members, entry);
        result.members = surface.members;
        output.function.* = if (surface.entry) |id| @backingInt(id) else null;

        if (surface.entry) |id| {
            const row = @backingInt(id);

            result.input_type = @fromBackingInt(functions.input_types.items[row]);
            result.output_type = @fromBackingInt(functions.output_types.items[row]);
        } else {
            result.input_type = try nodes.types.include(program.input_type);
            result.output_type = try nodes.types.include(program.output_type);
        }
    }
}

fn publishSeedEntry(program: *const ir.Program, storage: *ir.FunctionStorage, nodes: *Nodes, own: ?ir.FunctionId) program_link.Error!?ir.FunctionId {
    if (own) |id| return try nodes.functionId(id);
    if (program.type_only) return null;

    const id: ir.FunctionId = @fromBackingInt(@intCast(storage.count()));

    try storage.append(nodes.allocator, try nodes.function(function_body.value(program.*)));

    return id;
}

fn publishSeedDeclarations(nodes: *Nodes, program: *const ir.Program) program_link.Error!struct { []const ir.Export, []const ir.Constant } {
    const allocator = nodes.allocator;
    const aliases = try allocator.alloc(ir.Export, program.exports.len);

    for (program.exports, aliases) |source, *exported| {
        exported.* = .{ .name = try allocator.dupe(u8, source.name), .type_id = try nodes.types.include(source.type_id) };
    }

    return .{ aliases, try nodes.constants(program.constant_exports) };
}

const SeedInitializers = struct {
    const Error = @import("../artifact.zig").Error;

    pub fn link(nodes: *Nodes, values: []const Initializer, shared: []const Initializer) Error![]const Initializer {
        if (values.len == 0) return &.{};

        const borrowed = if (nodes.functions == .range) reuse(values, shared, nodes.functions.range.prefix) else 0;

        if (borrowed == values.len) return shared[0..borrowed];

        const initializers = try nodes.allocator.alloc(Initializer, values.len);

        @memcpy(initializers[0..borrowed], shared[0..borrowed]);

        for (values[borrowed..], initializers[borrowed..]) |source, *initializer| {
            initializer.* = .{
                .identity = try nodes.allocator.dupe(u8, source.identity),
                .schema_version = source.schema_version,
                .function = try nodes.functionId(source.function),
            };
        }

        return initializers;
    }
    fn reuse(values: []const Initializer, shared: []const Initializer, prefix: u32) usize {
        const count = @min(values.len, shared.len);

        if (count == 0) return 0;

        const same_rows = values.ptr == shared.ptr;

        for (values[0..count], shared[0..count], 0..) |source, owned, index| {
            if (@backingInt(source.function) >= prefix or (!same_rows and !std.meta.eql(source, owned))) return index;
        }

        return count;
    }
};

const SeedMembers = struct {
    const Binding = @import("../function_import.zig");
    const Error = @import("program.zig").Error;
    const Result = struct { members: []const Binding, entry: ?ir.FunctionId };
    const Member = struct { binding: Binding, entry: bool };

    pub fn link(nodes: *Nodes, source: []const Binding, entry: ?ir.FunctionId) Error!Result {
        if (source.len == 0) return .{ .members = &.{}, .entry = entry };

        var members: std.ArrayList(Binding) = .empty;
        var function = entry;

        for (source) |item| {
            const member = try seed(nodes, item);

            if (member.entry) {
                if (function != null) return error.InvalidModule;

                function = member.binding.id;
            } else try members.append(nodes.allocator, member.binding);
        }

        return .{ .members = members.items, .entry = function };
    }
    fn seed(nodes: *Nodes, item: Binding) Error!Member {
        var member = item;

        member.id = if (item.id) |id| try nodes.functionId(id) else null;
        member.input_type = if (item.input_type) |id| try nodes.types.include(id) else null;
        member.output_type = if (item.output_type) |id| try nodes.types.include(id) else null;
        member.name = try nodes.allocator.dupe(u8, item.name);
        member.namespace = null;

        return .{ .binding = member, .entry = member.name.len == 0 and member.intrinsic == null };
    }
};

pub const Initializers = struct {
    const Types = @import("types.zig");
    const Registry = @import("../compiled/initializer_registry.zig");
    const SourceInitializer = @import("../project.zig").SourceStoreInitializer;
    const publication = @import("source/workflow/host.zig");
    const comparison = @import("../../ir/compare/initializer.zig");
    const merge = @import("../../analysis/semantic/merging/commit.zig");
    const TypeTail = @import("../../analysis/semantic/merging/publication/view.zig");
    const plan = @import("generated_source_initializer_prepare");
    const StoreState = std.meta.Child(@FieldType(plan.zx_pending, "store_0"));
    const Request = std.meta.Child(plan.Input);
    const Program = std.meta.Child(@FieldType(Request, "program"));
    const Validation = @import("../../ir/canonical/validation/input.zig").Storage(Program);
    const TypeRegistration = std.meta.Child(@FieldType(Request, "types"));
    const Lookup = std.meta.Child(@FieldType(Request, "registry"));
    const Error = Types.Error || @import("../artifact.zig").Error || error{ InvalidInitializer, ConflictingInitializer };

    const Host = struct {
        store_0: *StoreState,
        types: *const TypeTail,
        allocator: std.mem.Allocator,
        functions: *ir.FunctionStorage,
        registry: *Registry,
        initial: SourceInitializer.Borrowed,
        pending: ?TypeTail.Pending = null,
        snapshot: std.meta.Child(StoreState) = undefined,
        pub fn commit(self: *Host, pending: plan.zx_pending) Error!void {
            const effect = pending.store_0 orelse return;

            self.snapshot = effect.*;

            switch (effect.step) {
                .Validate, .Begin => {},
                .Stage => self.pending = try self.types.stage(effect.plan.?.publication.?),
                .Compare => {
                    const selected = effect.plan.?;
                    const functions = self.functions.view();
                    self.snapshot.equal = comparison.source(&functions, selected.function, self.initial, selected.mapping.?);
                },
                .Append => {
                    const selected = effect.plan.?;

                    const nodes: Nodes = .{
                        .allocator = self.allocator,
                        .types = .{ .mapped = @ptrCast(selected.mapping.?) },
                        .functions = .{ .indexed = &.{} },
                        .native_modules = .{ .indexed = &.{} },
                    };

                    try publication.append(&nodes, self.functions, self.initial.program, &.{
                        .identity = self.initial.identity,
                        .version = self.initial.schema_version,
                        .function = selected.function,
                    }, self.registry);
                },
                .Publish => {
                    self.pending.?.publish();

                    self.pending = null;
                },
            }

            self.store_0.* = &self.snapshot;
        }
    };
    pub fn publish(types: *Types, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, registry: *Registry, initial: SourceInitializer.Borrowed, origins: Origins.Table) Error!void {
        if (comptime !generated) return publishSeed(types, scratch, functions, registry, initial, origins);

        var arena = std.heap.ArenaAllocator.init(scratch);

        defer arena.deinit();

        const temporary = arena.allocator();
        var view: merge.Registration = undefined;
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
        var state_ptr: StoreState = &.{ .step = .Validate, .plan = null, .equal = null };

        var host: Host = .{
            .store_0 = &state_ptr,
            .types = &view.output,
            .allocator = types.allocator,
            .functions = functions,
            .registry = registry,
            .initial = initial,
        };

        errdefer if (host.pending) |*pending| pending.release();

        const input: Request = .{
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
                .functions = functions.count(),
            },
        };

        const result = plan.executeIn(temporary, &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow => return if (state_ptr.step == .Validate) error.OutOfMemory else error.InvalidModule,
            else => return if (state_ptr.step == .Validate) error.InvalidInitializer else error.InvalidModule,
        };

        return switch (result.status) {
            .Append, .Compare => {},
            .Conflict => error.ConflictingInitializer,
            .InvalidInitializer => error.InvalidInitializer,
            .MissingOrigin => error.MissingNominalOrigin,
            .ConflictingType => error.ConflictingNominalType,
            .Exhausted => error.OutOfMemory,
            .Invalid => error.InvalidModule,
        };
    }
    fn publishSeed(types: *Types, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, registry: *Registry, initial: SourceInitializer.Borrowed, origins: Origins.Table) Error!void {
        const program = initial.program;

        if (program.type_only or program.functions.count() != 0 or program.native_modules.count() != 0 or
            program.stores.count() != 0 or program.contracts.count() != 0) return error.InvalidInitializer;

        if (try @import("../../ir/validate.zig").validate(scratch, program.*) != null) return error.InvalidInitializer;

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
};
