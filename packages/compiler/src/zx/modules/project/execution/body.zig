const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const project_api = @import("../../project.zig");
const ModuleRecord = @import("../../module_record.zig");
const Project = project_api.Project;
const LoadFrame = project_api.LoadFrame;
const Unit = project_api.Unit;
const Inputs = @import("../../module_input.zig");
const indexed = @import("../../parse_cache.zig").indexed_enabled;
const publication = @import("../publication/host.zig");
const function_rows = @import("../../artifact.zig").FunctionPublication;
const exports = @import("../../public_exports.zig");
const restore = @import("../../semantic_cache/restore.zig");
const cache_entries = @import("../../semantic_cache/entries.zig");
const errorSet = @import("../../project.zig").executionError;
const generated = @import("parser_options").generated_parser;
const entry = if (generated) @import("generated_project_execute_body") else void;
const EffectSlot = if (generated) bodyEffectSlot() else "";
const StoreState = if (generated) std.meta.Child(@FieldType(entry.zx_pending, EffectSlot)) else void;

fn bodyEffectSlot() []const u8 {
    inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |name| {
        const State = std.meta.Child(std.meta.Child(@FieldType(entry.zx_pending, name)));

        if (@hasField(State, "step")) return name;
    }

    unreachable;
}

const Body = struct {
    project: *Project,
    frame: *LoadFrame,
    unit: *Unit,
    entry: bool,
    first_type: usize,
    declared: bool,
    check_ownership: bool,
    cached: ?*const cache_entries.Entry = null,
    restored: ?restore.Restored = null,
    program: ir.Program = undefined,
    installation: if (generated) @import("body.zig").Installation else void = undefined,
    exports: if (generated) @import("body.zig").ExportView else void = undefined,
};

const StoreHost = struct {
    body: *Body,
    snapshot: if (generated) *std.meta.Child(StoreState) else void,
    store_0: if (std.mem.eql(u8, EffectSlot, "store_0")) *StoreState else void = undefined,
    store_1: if (std.mem.eql(u8, EffectSlot, "store_1")) *StoreState else void = undefined,
    store_2: if (std.mem.eql(u8, EffectSlot, "store_2")) *StoreState else void = undefined,
    pub fn commit(host: *StoreHost, pending: anytype) zx.Error!void {
        const body = host.body;

        if (@field(pending, EffectSlot)) |effect| switch (effect.step) {
            .HashContext => {
                const project = body.project;
                _ = try project.cache_context.compute(project.allocator, if (effect.root.?) project.options.context else null);
            },
            .Restore => {
                if (try restoreBody(body, body.cached.?)) host.publishPlan(effect);
            },
            .RecordReuse => body.project.semantic_cache.?.reused += 1,
            .RecordAnalysis => body.project.semantic_cache.?.analyzed += 1,
            .Analyze => {
                try analyzeParsed(body);

                host.publishPlan(effect);
            },
            .Materialize => try body.installation.ownFunction(body.project.allocator, &body.program),
            .CheckOwnership => try checkOwnership(body, effect.count.?, effect.id),
            .BindExports => body.exports.bind(&body.program, body.frame, if (effect.id) |id| @fromBackingInt(id) else null),
            .ReserveCache => try body.project.cache_records.ensureTotalCapacityPrecise(body.project.arena.child_allocator, @intCast(effect.count.?)),
            .ReserveRecord => try body.project.modules.ensureTotalCapacityPrecise(body.project.allocator, @intCast(effect.count.?)),
        };

        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |name| {
            if (comptime !std.mem.eql(u8, name, EffectSlot)) {
                if (@field(pending, name)) |row| {
                    if (comptime function_rows.pendingType(@TypeOf(row))) {
                        try function_rows.commit(&body.project.functions, body.project.allocator, row);
                    } else {
                        try body.exports.commit(body.project.allocator, row);
                    }
                }
            }
        }
    }
    fn publishPlan(host: *StoreHost, effect: StoreState) void {
        const body = host.body;
        const restored_function = if (body.restored) |value| value.recursive else null;
        host.snapshot.* = effect.*;
        host.snapshot.type_only = body.program.type_only;
        host.snapshot.restored = body.restored != null;
        host.snapshot.restored_function = if (restored_function) |id| @backingInt(id) else null;
        host.snapshot.linked_count = body.project.functions.count();
        host.snapshot.calls = body.program.expressions.call_functions;
    }
};

pub fn run(project: *Project, frame: *LoadFrame, input: anytype) zx.Error!void {
    const unit = &project.units[frame.index];

    var body: Body = .{
        .project = project,
        .frame = frame,
        .unit = unit,
        .entry = std.mem.eql(u8, unit.path, project.options.entry),
        .first_type = project.types.count(),
        .declared = input.header().functionName() != null,
        .check_ownership = !@TypeOf(input).completes_ownership,
    };

    if (comptime generated) {
        var arena = std.heap.ArenaAllocator.init(project.arena.child_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        body.exports.bound = false;

        errdefer body.exports.release(project.allocator);
        body.installation.bind(project);

        const cache = project.semantic_cache;
        const Input = std.meta.Child(entry.Input);
        const Cache = std.meta.Child(std.meta.Child(@FieldType(Input, "cache")));
        const Lookup = std.meta.Child(@FieldType(Cache, "lookup"));
        const Candidate = std.meta.Child(std.meta.Child(@FieldType(Lookup, "candidate")));
        body.cached = if (cache) |store| store.entries.get(unit.path) else null;
        const candidate = if (body.cached) |stored| stored.digestView(Candidate) else null;

        const request: Input = .{
            .cache = if (cache != null) &.{
                .root = body.entry,
                .dependency_ready = project.cache_context.dependency_ready,
                .lookup = &.{
                    .candidate = if (candidate) |*value| value else null,
                    .source = &frame.parsed.digest,
                    .context = if (body.entry) &project.cache_context.root else &project.cache_context.dependency,
                },
            } else null,
            .options = &.{
                .entry = body.entry,
                .declared = body.declared,
                .check_ownership = body.check_ownership,
                .cache = cache != null,
            },
            .exports = &body.exports.input,
            .installation = &body.installation.input,
        };

        var response: std.meta.Child(StoreState) = .{
            .step = .Analyze,
            .root = null,
            .count = null,
            .id = null,
            .type_only = false,
            .restored = false,
            .restored_function = null,
            .linked_count = 0,
            .calls = &.{},
        };

        var slot: StoreState = &response;
        var host: StoreHost = .{ .body = &body, .snapshot = &response };

        @field(host, EffectSlot) = &slot;

        const outcome = entry.executeIn(scratch.allocator(), &request, &host) catch |err| return switch (@as(anyerror, err)) {
            error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => errorSet(err),
        };

        if (outcome.record) |pending| {
            publishRecord(&body, pending);

            if (pending.retain_entry) retainEntry(&body);
        }

        if (outcome.cache_record) |index| project.cache_records.appendAssumeCapacity(@intCast(index));
        if (outcome.duplicate) |name| return exports.reportDuplicate(project.allocator, project.reporter, name);
        if (outcome.cache_root) |root| project.cache_root = @intCast(root);

        return;
    }

    return seed(&body, input);
}

fn seed(body: *Body, input: anytype) zx.Error!void {
    const project = body.project;
    var restored = false;

    if (project.semantic_cache) |cache| {
        const context = &project.cache_context;

        const digest = if (!body.entry and context.dependency_ready)
            &context.dependency

        else
            try context.compute(project.allocator, if (body.entry) project.options.context else null);

        if (cache_entries.find(&cache.entries, body.unit.path, &body.frame.parsed.digest, digest)) |candidate| {
            restored = try restoreBody(body, candidate);
        }

        if (restored) cache.reused += 1 else cache.analyzed += 1;
    }

    if (!restored) try analyze(body, input);

    const plan = try publication.module(&body.program, .{
        .entry = body.entry,
        .declared = body.declared,
        .linked = project.functions.count(),
        .restored = if (body.restored) |*value| value else null,
        .check_ownership = body.check_ownership,
        .cache = project.semantic_cache != null,
    });

    body.unit.function = plan.id;

    if (plan.append) try project.functions.append(project.allocator, @import("../../function_body.zig").value(body.program));
    if (plan.ownership_count) |count| try checkOwnership(body, count, if (plan.id) |id| @backingInt(id) else null);
    try publishSeedExports(body);

    if (plan.publish_artifact) {
        const index = project.modules.items.len;

        try project.cache_records.append(project.arena.child_allocator, index);
        if (body.entry) project.cache_root = index;
    }

    try project.modules.append(project.allocator, record(body, plan.body, plan.own_function));
    if (body.entry) retainEntry(body);
}

fn restoreBody(self: *Body, cached: *const cache_entries.Entry) std.mem.Allocator.Error!bool {
    const project = self.project;
    const frame = self.frame;
    const path = self.unit.path;

    self.restored = try restore.restore(cached, .{
        .allocator = project.allocator,
        .backing = project.arena.child_allocator,
        .payloads = project.restored_payloads.?,
        .types = &project.types,
        .origins = &project.nominal_origins,
        .functions = &project.functions,
        .verified = &project.verified,
        .native_modules = project.native_modules.view(),
        .aliases = frame.aliases.items,
        .imports = frame.imports.items,
        .members = frame.export_functions.items,
        .constant_imports = frame.constant_imports.items,
        .dependencies = frame.dependencies.items,
        .path = path,
    });

    if (self.restored) |*value| {
        self.program = value.program;

        return true;
    }

    return false;
}

fn analyzeParsed(body: *Body) zx.Error!void {
    try switch (body.frame.parsed.result.*) {
        .native => |result| analyze(body, Inputs.Native{ .value = result.value.parsed }),
        .indexed => |*result| if (indexed) analyze(body, Inputs.Indexed{ .value = result }) else unreachable,
    };
}

fn analyze(body: *Body, input: anytype) zx.Error!void {
    const project = body.project;
    const frame = body.frame;
    const path = body.unit.path;
    const context = @import("../../../analysis/analyzer/host/root.zig").Context;

    var analyzer: context = .{
        .allocator = project.allocator,
        .reporter = project.reporter,
        .mode = .project,
        .base_types = project.types.view(),
        .base_origins = project.nominal_origins.items.view(),
        .native_modules = project.native_modules.view(),
        .types = &project.types,
        .aliases = frame.aliases.items,
        .origins = &project.nominal_origins,
        .origin = .{ .source = path },
        .function_imports = frame.imports.items,
        .constant_imports = frame.constant_imports.items,
        .functions = project.functions.view(),
        .store_bindings = if (body.entry) project.options.context.stores else &.{},
        .store_type_count = project.options.context.types.count(),
    };

    body.program = try input.analyze(&analyzer, path);
}

fn checkOwnership(body: *Body, count: u64, id: ?u32) zx.Error!void {
    const project = body.project;
    const program = &body.program;
    program.functions = project.functions.view().prefix(@intCast(count));
    program.output_ownership = try @import("../../../ownership/check.zig").analyze(project.allocator, program.*, project.reporter);

    if (id) |index| project.functions.ownership.items[index] = switch (program.output_ownership) {
        .copy => .Copy,
        .borrowed => .Borrowed,
        .owned => .Owned,
    };
}

fn publishSeedExports(body: *Body) zx.Error!void {
    const project = body.project;
    const frame = body.frame;
    const program = &body.program;
    const unit = body.unit;
    const own: ?project_api.FunctionImport = if (unit.function) |id| .{ .name = "", .id = id, .input_type = program.input_type, .output_type = program.output_type } else null;
    unit.exports = try exports.merge(ir.Export, project.allocator, program.exports, frame.export_aliases.items);
    unit.constants = try exports.merge(ir.Constant, project.allocator, program.constant_exports, frame.export_constants.items);
    unit.members = try exports.prepend(project_api.FunctionImport, project.allocator, own, frame.export_functions.items);

    if (frame.export_aliases.items.len + frame.export_constants.items.len + frame.export_functions.items.len != 0) {
        unit.function = try exports.bodyEntry(project.allocator, project.arena.child_allocator, unit.function, unit.exports, unit.constants, unit.members, project.reporter);
    }
}

fn publishRecord(body: *Body, pending: anytype) void {
    const unit = body.unit;

    unit.exports = body.exports.types.result();
    unit.constants = body.exports.constants.result();
    unit.members = body.exports.members.result();
    unit.function = if (pending.entry) |id| @fromBackingInt(id) else null;

    const kind: @FieldType(ModuleRecord, "body") = switch (pending.publication) {
        .Entry => .entry,
        .Dependency => if (pending.function_id) |id| .{ .function = @fromBackingInt(id) } else .types,
        .Types => .types,
    };

    const recursive: ?ir.FunctionId = if (pending.recursive) |id| @fromBackingInt(id) else null;

    body.project.modules.appendAssumeCapacity(record(body, kind, recursive));
}

inline fn record(body: *const Body, kind: @FieldType(ModuleRecord, "body"), recursive: ?ir.FunctionId) ModuleRecord {
    const frame = body.frame;
    const program = &body.program;

    return .{
        .path = body.unit.path,
        .source_digest = frame.parsed.digest,
        .type_range = .{ .start = body.first_type, .end = program.types.count() },
        .exports = program.exports,
        .constant_exports = program.constant_exports,
        .reexports = .{ .types = frame.export_aliases.items, .constants = frame.export_constants.items, .functions = frame.export_functions.items },
        .constant_imports = frame.constant_imports.items,
        .imports = frame.dependencies.items,
        .type_imports = frame.aliases.items,
        .function_imports = frame.imports.items,
        .body = kind,
        .own_function = recursive,
    };
}

fn retainEntry(body: *Body) void {
    const program = &body.program;
    program.types = .{};
    program.functions = .{};
    body.project.entry_program = program.*;
}

pub const Installation = struct {
    const Input = std.meta.Child(@FieldType(std.meta.Child(entry.Input), "installation"));
    const Function = std.meta.Child(@FieldType(Input, "function"));
    const Rows = std.meta.Child(@FieldType(Input, "records"));
    const Self = @This();
    function: Function,
    record_rows: Rows,
    cache_rows: Rows,
    input: Input,
    pub fn bind(self: *Self, project: *Project) void {
        self.record_rows = capacity(project.modules);
        self.cache_rows = capacity(project.cache_records);

        self.input = .{
            .function = &self.function,
            .records = &self.record_rows,
            .cache = &self.cache_rows,
        };
    }

    pub fn ownFunction(self: *Self, allocator: std.mem.Allocator, program: *const ir.Program) std.mem.Allocator.Error!void {
        const owned = try ir.FunctionStorage.ownDescriptors(allocator, @import("../../function_body.zig").value(program.*));

        self.function = .{
            .files = program.file_name,
            .input_types = @backingInt(program.input_type),
            .output_types = @backingInt(program.output_type),
            .ownership = @fromBackingInt(@intCast(@backingInt(program.output_ownership))),
            .store_modes = @fromBackingInt(@intCast(@backingInt(program.store_mode))),
            .contracts = zx.columns.pointer(@FieldType(Function, "contracts"), owned.contracts),
            .symbols = zx.columns.pointer(@FieldType(Function, "symbols"), owned.symbols),
            .expressions = zx.columns.pointer(@FieldType(Function, "expressions"), owned.expressions),
            .control = zx.columns.pointer(@FieldType(Function, "control"), program.body.control),
            .roots = if (program.body.root) |id| @backingInt(id) else null,
            .stores = zx.columns.pointer(@FieldType(Function, "stores"), owned.stores.?),
        };
    }

    fn capacity(list: anytype) Rows {
        const Row = std.meta.Elem(@TypeOf(list.items));

        return .{
            .current = list.capacity,
            .used = list.items.len,
            .additional = 1,
            .base = @max(1, std.atomic.cache_line / @sizeOf(Row)),
        };
    }
};

pub const ExportView = struct {
    const rows = @import("../../public_exports.zig");
    const FunctionImport = @import("../../function_import.zig");
    const project = @import("../../project.zig");
    const rule = @import("generated_project_execute_body");
    const Request = std.meta.Child(rule.Input);
    const Input = std.meta.Child(@FieldType(Request, "exports"));
    const Exports = std.meta.Child(@FieldType(Input, "exports"));
    const member_fields = .{ .name = "name", .id = "id" };
    const Self = @This();

    types: rows.Rows(ir.Export, std.meta.Child(@FieldType(Exports, "types")), rows.name_fields),
    constants: rows.Rows(ir.Constant, std.meta.Child(@FieldType(Exports, "constants")), rows.name_fields),
    members: rows.Rows(FunctionImport, std.meta.Child(@FieldType(Input, "members")), member_fields),
    own: FunctionImport,
    type_rows: std.meta.Child(@FieldType(Exports, "types")),
    constant_rows: std.meta.Child(@FieldType(Exports, "constants")),
    member_rows: std.meta.Child(@FieldType(Input, "members")),
    exports: Exports,
    input: Input,
    bound: bool,
    pub fn bind(self: *Self, program: *const ir.Program, frame: *const project.LoadFrame, function_id: ?ir.FunctionId) void {
        self.type_rows = self.types.borrow(program.exports, frame.export_aliases.items, false);
        self.constant_rows = self.constants.borrow(program.constant_exports, frame.export_constants.items, false);

        const own: []const FunctionImport = if (function_id) |id| block: {
            self.own = .{ .name = "", .id = id, .input_type = program.input_type, .output_type = program.output_type };

            break :block @as(*const [1]FunctionImport, @ptrCast(&self.own));
        } else &.{};

        self.member_rows = self.members.borrow(own, frame.export_functions.items, function_id != null);
        self.exports = .{ .types = &self.type_rows, .constants = &self.constant_rows };

        self.input = .{
            .exports = &self.exports,
            .members = &self.member_rows,
            .ids = @ptrCast(self.members.column("id")),
            .entry = if (function_id) |id| @backingInt(id) else null,
        };

        self.bound = true;
    }

    pub fn commit(self: *Self, allocator: std.mem.Allocator, row: anytype) std.mem.Allocator.Error!void {
        switch (row.kind) {
            .Types => try self.types.publish(allocator, row.count),
            .Constants => try self.constants.publish(allocator, row.count),
            .Members => try self.members.publish(allocator, row.count),
        }
    }

    pub fn release(self: *const Self, allocator: std.mem.Allocator) void {
        if (!self.bound) return;

        allocator.free(self.types.allocated);
        allocator.free(self.constants.allocated);
        allocator.free(self.members.allocated);
    }
};
