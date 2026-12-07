const std = @import("std");
const facade_scratch = @import("../backends/facade/scratch.zig");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const compiled = frontend.project.compiled;
const artifact = frontend.project.artifact;
const Types = artifact.type_link.Table;
pub const PublicReference = compiled.PublicReference;
pub const Initializer = frontend.project.SourceStoreInitializer;

pub const Input = struct {
    name: []const u8,
    analysis: *const frontend.AnalysisResult,
    initializers: []const Initializer = &.{},
    borrowed_initializers: []const Initializer.Borrowed = &.{},
};

pub const Export = compiled.Export;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    program: ir.Program,
    exports: []const Export,
    entries: []const ir.Program = &.{},
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    store_initializers: []const frontend.project.compiled.StoreInitializer = &.{},
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }

    pub fn publishInitializers(self: *Result, owned: std.mem.Allocator, backing: std.mem.Allocator, sources: []const Initializer.Borrowed) Error!void {
        return self.publishInitializersWith(owned, backing, sources, true);
    }
    pub fn publishInitializersWith(self: *Result, owned: std.mem.Allocator, backing: std.mem.Allocator, sources: []const Initializer.Borrowed, build_entries: bool) Error!void {
        if (sources.len == 0) return;

        var functions: ir.FunctionStorage = .{};
        var registry: compiled.InitializerRegistry = .{ .allocator = backing };

        defer registry.deinit();
        inline for (ir.FunctionStorage.hot_fields) |name| try @field(functions, name).appendSlice(owned, @field(self.program.functions, name));
        try functions.external.appendTable(owned, self.program.functions.external);

        const initializers = try owned.alloc(compiled.StoreInitializer, sources.len);

        for (sources, initializers) |source, *row| {
            row.* = .{ .identity = source.identity, .schema_version = source.schema_version, .function = @fromBackingInt(@intCast(functions.count())) };

            try functions.append(owned, frontend.functionFromProgram(source.program.*));
        }

        const range: compiled.InitializerRegistry.Range = .{ .count = functions.count(), .prefix = functions.count() };

        try registry.merge(owned, self.store_initializers, range, &.{ .local = &functions }, false);
        try registry.merge(owned, initializers, range, &.{ .local = &functions }, false);

        self.program.functions = functions.view();
        self.store_initializers = registry.rows.items;
        self.entries = if (build_entries) try buildEntries(owned, self.program, self.exports) else &.{};
    }

    /// Deep-copies every live field of this result into `owned` so its source arena can be released.
    pub fn compact(self: *Result, owned: std.mem.Allocator, backing: std.mem.Allocator, build_entries: bool) std.mem.Allocator.Error!void {
        _ = backing;

        const Origins = @FieldType(Types, "origins");
        const copied_types = try frontend.type_table.copy(owned, self.program.types);
        const copied_functions = try Copy.functions(owned, self.program.functions);
        const copied_natives = try frontend.native_context.copy(owned, self.program.native_modules);
        const copied_origins = (try Origins.copy(owned, self.nominal_types)).items.view();
        const copied_exports = try Copy.resultExports(owned, self.exports);
        const copied_initializers = try Copy.initializers(owned, self.store_initializers);
        var copied_program = self.program;
        copied_program.file_name = try owned.dupe(u8, self.program.file_name);
        copied_program.types = copied_types;
        copied_program.symbols = try Copy.symbols(owned, self.program.symbols);
        copied_program.expressions = try Copy.expressions(owned, self.program.expressions);
        copied_program.contracts = try Copy.contracts(owned, self.program.contracts);
        copied_program.body = try Copy.controlBody(owned, self.program.body);
        copied_program.exports = try Copy.irExports(owned, self.program.exports);
        copied_program.constant_exports = try Copy.constants(owned, self.program.constant_exports);
        copied_program.functions = copied_functions;
        copied_program.native_modules = copied_natives;
        copied_program.stores = try Copy.stores(owned, self.program.stores);
        self.program = copied_program;
        self.exports = copied_exports;
        self.nominal_types = copied_origins;
        self.store_initializers = copied_initializers;
        self.entries = if (build_entries) try buildEntries(owned, self.program, self.exports) else &.{};
    }
    const Copy = struct {
        fn strings(owned: std.mem.Allocator, values: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
            if (values.len == 0) return &.{};

            const result = try owned.alloc([]const u8, values.len);

            for (values, result) |text, *slot| slot.* = try owned.dupe(u8, text);

            return result;
        }
        fn optionalStrings(owned: std.mem.Allocator, values: []const ?[]const u8) std.mem.Allocator.Error![]const ?[]const u8 {
            const result = try owned.alloc(?[]const u8, values.len);

            for (values, result) |maybe_text, *slot| {
                slot.* = if (maybe_text) |text| try owned.dupe(u8, text) else null;
            }

            return result;
        }
        fn symbols(owned: std.mem.Allocator, src: ir.SymbolTable) std.mem.Allocator.Error!ir.SymbolTable {
            if (src.count() == 0) return .{};

            return .{
                .names = try strings(owned, src.names),
                .ownership = try owned.dupe(ir.SymbolTable.Ownership, src.ownership),
                .span_end = try owned.dupe(u64, src.span_end),
                .span_start = try owned.dupe(u64, src.span_start),
                .types = try owned.dupe(u32, src.types),
            };
        }
        fn expressions(owned: std.mem.Allocator, src: ir.ExpressionTable) std.mem.Allocator.Error!ir.ExpressionTable {
            if (src.count() == 0 and src.extra.len == 0 and src.strings.len == 0) return .{};

            return .{
                .extra = try owned.dupe(u32, src.extra),
                .kinds = try owned.dupe(std.meta.Elem(@TypeOf(src.kinds)), src.kinds),
                .lhs = try owned.dupe(u32, src.lhs),
                .rhs = try owned.dupe(u32, src.rhs),
                .spans = try owned.dupe(u64, src.spans),
                .strings = try strings(owned, src.strings),
                .types = try owned.dupe(u32, src.types),
            };
        }
        fn control(owned: std.mem.Allocator, src: ir.ControlTable) std.mem.Allocator.Error!ir.ControlTable {
            var result: ir.ControlTable = .{};

            inline for (@typeInfo(ir.ControlTable).@"struct".field_names) |name| {
                const slice = @field(src, name);

                if (slice.len != 0) @field(result, name) = try owned.dupe(std.meta.Elem(@TypeOf(slice)), slice);
            }

            return result;
        }
        fn controlBody(owned: std.mem.Allocator, src: ir.ControlBody) std.mem.Allocator.Error!ir.ControlBody {
            if (src.root == null and src.control.statement_kinds.len == 0 and src.control.block_first.len == 0) return .{};

            const ptr = try owned.create(ir.ControlTable);

            ptr.* = try control(owned, src.control.*);

            return .{ .control = ptr, .root = src.root };
        }
        fn contracts(owned: std.mem.Allocator, src: ir.ContractTable) std.mem.Allocator.Error!ir.ContractTable {
            if (src.count() == 0) return .{};

            const copied_symbols = try owned.alloc(ir.SymbolTable, src.symbols.len);

            for (src.symbols, copied_symbols) |row, *slot| slot.* = try symbols(owned, row);

            const copied_expressions = try owned.alloc(ir.ExpressionTable, src.expressions.len);

            for (src.expressions, copied_expressions) |row, *slot| slot.* = try expressions(owned, row);

            return .{
                .expressions = copied_expressions,
                .kinds = try owned.dupe(ir.ContractTable.Kind, src.kinds),
                .predicates = try owned.dupe(u32, src.predicates),
                .span_end = try owned.dupe(u64, src.span_end),
                .span_start = try owned.dupe(u64, src.span_start),
                .symbols = copied_symbols,
            };
        }
        fn stores(owned: std.mem.Allocator, src: ir.StoreTable) std.mem.Allocator.Error!ir.StoreTable {
            if (src.count() == 0) return .{};

            return .{
                .handles = try strings(owned, src.handles),
                .paths = try strings(owned, src.paths),
                .readable = try owned.dupe(bool, src.readable),
                .types = try owned.dupe(u32, src.types),
                .writable = try owned.dupe(bool, src.writable),
            };
        }
        fn externalTable(owned: std.mem.Allocator, src: ir.ExternalTable) std.mem.Allocator.Error!ir.ExternalTable {
            if (src.count() == 0) return .{};

            const inputs = try owned.alloc(?[]const ?[]const u8, src.inputs.len);

            for (src.inputs, inputs) |maybe_names, *slot| {
                slot.* = if (maybe_names) |names| try optionalStrings(owned, names) else null;
            }

            const members_list = try owned.alloc([]const []const u8, src.members.len);

            for (src.members, members_list) |member, *slot| slot.* = try strings(owned, member);

            const errors_list = try owned.alloc(?[]const []const u8, src.errors.len);

            for (src.errors, errors_list) |maybe_errs, *slot| {
                slot.* = if (maybe_errs) |errs| try strings(owned, errs) else null;
            }

            return .{
                .inputs = inputs,
                .modules = try owned.dupe(u32, src.modules),
                .members = members_list,
                .exports = try optionalStrings(owned, src.exports),
                .allocators = try owned.dupe(bool, src.allocators),
                .io = try owned.dupe(bool, src.io),
                .process = try owned.dupe(bool, src.process),
                .tuples = try owned.dupe(bool, src.tuples),
                .fallible = try owned.dupe(bool, src.fallible),
                .errors = errors_list,
                .concurrent = try owned.dupe(bool, src.concurrent),
            };
        }
        fn functions(owned: std.mem.Allocator, src: ir.FunctionTable) std.mem.Allocator.Error!ir.FunctionTable {
            if (src.count() == 0 and src.external.count() == 0) return .{};

            const copied_contracts = try owned.alloc(ir.ContractTable, src.contracts.len);

            for (src.contracts, copied_contracts) |row, *slot| slot.* = try contracts(owned, row);

            const copied_symbols = try owned.alloc(ir.SymbolTable, src.symbols.len);

            for (src.symbols, copied_symbols) |row, *slot| slot.* = try symbols(owned, row);

            const copied_expressions = try owned.alloc(ir.ExpressionTable, src.expressions.len);

            for (src.expressions, copied_expressions) |row, *slot| slot.* = try expressions(owned, row);

            const copied_control = try owned.alloc(ir.ControlTable, src.control.len);

            for (src.control, copied_control) |row, *slot| slot.* = try control(owned, row);

            const copied_stores = try owned.alloc(ir.StoreTable, src.stores.len);

            for (src.stores, copied_stores) |row, *slot| slot.* = try stores(owned, row);

            return .{
                .files = try strings(owned, src.files),
                .input_types = try owned.dupe(u32, src.input_types),
                .output_types = try owned.dupe(u32, src.output_types),
                .ownership = try owned.dupe(ir.SymbolTable.Ownership, src.ownership),
                .store_modes = try owned.dupe(ir.StoreMode, src.store_modes),
                .contracts = copied_contracts,
                .symbols = copied_symbols,
                .expressions = copied_expressions,
                .control = copied_control,
                .roots = try owned.dupe(?u32, src.roots),
                .stores = copied_stores,
                .externals = try owned.dupe(?u32, src.externals),
                .external = try externalTable(owned, src.external),
            };
        }
        fn irExports(owned: std.mem.Allocator, src: []const ir.Export) std.mem.Allocator.Error![]const ir.Export {
            if (src.len == 0) return &.{};

            const result = try owned.alloc(ir.Export, src.len);

            for (src, result) |row, *slot| slot.* = .{ .name = try owned.dupe(u8, row.name), .type_id = row.type_id };

            return result;
        }
        fn constants(owned: std.mem.Allocator, src: []const ir.Constant) std.mem.Allocator.Error![]const ir.Constant {
            if (src.len == 0) return &.{};

            const result = try owned.alloc(ir.Constant, src.len);

            for (src, result) |row, *slot| {
                slot.* = .{
                    .name = try owned.dupe(u8, row.name),
                    .type_id = row.type_id,
                    .value = switch (row.value) {
                        .string => |text| .{ .string = try owned.dupe(u8, text) },
                        else => |value| value,
                    },
                };
            }

            return result;
        }
        fn members(owned: std.mem.Allocator, src: []const frontend.project.FunctionImport) std.mem.Allocator.Error![]const frontend.project.FunctionImport {
            if (src.len == 0) return &.{};

            const result = try owned.alloc(frontend.project.FunctionImport, src.len);

            for (src, result) |row, *slot| {
                slot.* = .{
                    .namespace = if (row.namespace) |ns| try owned.dupe(u8, ns) else null,
                    .name = try owned.dupe(u8, row.name),
                    .id = row.id,
                    .input_type = row.input_type,
                    .output_type = row.output_type,
                    .intrinsic = row.intrinsic,
                };
            }

            return result;
        }
        fn resultExports(owned: std.mem.Allocator, src: []const Export) std.mem.Allocator.Error![]const Export {
            if (src.len == 0) return &.{};

            const result = try owned.alloc(Export, src.len);

            for (src, result) |row, *slot| {
                slot.* = .{
                    .name = try owned.dupe(u8, row.name),
                    .path = try owned.dupe(u8, row.path),
                    .function = row.function,
                    .types = try irExports(owned, row.types),
                    .constants = try constants(owned, row.constants),
                    .members = try members(owned, row.members),
                };
            }

            return result;
        }
        fn initializers(owned: std.mem.Allocator, src: []const compiled.StoreInitializer) std.mem.Allocator.Error![]const compiled.StoreInitializer {
            if (src.len == 0) return &.{};

            const result = try owned.alloc(compiled.StoreInitializer, src.len);

            for (src, result) |row, *slot| {
                slot.* = .{
                    .function = row.function,
                    .identity = try owned.dupe(u8, row.identity),
                    .schema_version = row.schema_version,
                };
            }

            return result;
        }
    };
    pub fn graph(self: *const Result) frontend.project.compiled.Graph {
        return .{ .program = self.program, .exports = self.exports, .nominal_types = self.nominal_types, .store_initializers = self.store_initializers };
    }

    pub fn module(self: *const Result, index: usize) error{InvalidModule}!ir.Program {
        if (index >= self.exports.len) return error.InvalidModule;

        var entry = self.entries[index];

        entry.functions = self.program.functions;

        return entry;
    }
    fn buildEntries(allocator: std.mem.Allocator, base: ir.Program, exports: []const Export) std.mem.Allocator.Error![]const ir.Program {
        const entries = try allocator.alloc(ir.Program, exports.len);

        for (exports, entries) |exported, *slot| {
            slot.* = base;
            slot.file_name = exported.path;
            slot.exports = exported.types;
            slot.constant_exports = exported.constants;

            try applyEntry(allocator, slot, exported.function, false);
        }

        return entries;
    }
    pub fn moduleMetadata(self: *const Result, index: usize) error{InvalidModule}!ir.Program {
        if (index >= self.exports.len) return error.InvalidModule;

        const exported = self.exports[index];
        var result = self.program;
        result.file_name = exported.path;
        result.exports = exported.types;
        result.constant_exports = exported.constants;

        return result;
    }
};

pub fn load(allocator: std.mem.Allocator, input: compiled.Library, selected: []const PublicReference) !Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var functions: ir.FunctionStorage = .{};
    var native_modules: ir.NativeModuleStorage = .{};

    const imported = try compiled.load(arena.allocator(), .{
        .library = input,
        .types = .{},
        .nominal_types = .{},
        .functions = &functions,
        .native_modules = &native_modules,
        .selected = selected,
    });

    const base = program(imported.types, functions.view(), native_modules.view());
    const graph: compiled.Graph = .{ .program = base, .exports = imported.exports, .nominal_types = imported.nominal_types, .store_initializers = imported.store_initializers };

    try compiled.validate(allocator, graph);

    const entries = try Result.buildEntries(arena.allocator(), base, imported.exports);

    return .{
        .arena = arena,
        .program = base,
        .exports = imported.exports,
        .entries = entries,
        .nominal_types = imported.nominal_types,
        .store_initializers = imported.store_initializers,
    };
}

pub fn program(types: ir.TypeTable, functions: ir.FunctionTable, native_modules: ir.NativeModuleTable) ir.Program {
    const unit: ir.TypeId = @fromBackingInt(@as(u32, @backingInt(ir.Scalar.void)));

    return .{ .file_name = "library", .types = types, .input_type = unit, .output_type = unit, .symbols = .{}, .expressions = .{}, .body = .{}, .functions = functions, .native_modules = native_modules, .type_only = true };
}

pub fn applyEntry(allocator: std.mem.Allocator, target: *ir.Program, function: ?ir.FunctionId, initializer: bool) std.mem.Allocator.Error!void {
    const entry = zx.facade.OperationWith(@import("generated_compiler_facade"), "LibraryEntryView", "library_entry_view", .{ .wrap_out = true });
    const EntryInput = entry.ValueInput;
    const source = zx.columns.borrow(@FieldType(EntryInput, "functions"), @as(*const ir.FunctionTable, &target.functions));

    const input: EntryInput = .{
        .functions = source,
        .function_id = if (function) |id| @backingInt(id) else null,
        .initializer = if (initializer) .{ .file = target.file_name, .store_mode = @fromBackingInt(@backingInt(target.store_mode)) } else null,
    };

    const body = (zx.columns.invoke(entry.executeCanonical, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    }) orelse return;

    try frontend.applyFunctionBody(allocator, target, body);
}

pub const Error = Types.Error || artifact.Error || error{ ConflictingInterface, InvalidAnalysis, InvalidIr, DuplicateExport, ConflictingStore, InvalidLibrary, InvalidInitializer, ConflictingInitializer };

pub fn link(allocator: std.mem.Allocator, inputs: []const Input) Error!Result {
    if (inputs.len == 0) return error.InvalidModule;

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var temporary = std.heap.ArenaAllocator.init(allocator);

    defer temporary.deinit();

    const owned = arena.allocator();
    const scratch = temporary.allocator();
    const analyzed = try scratch.alloc(bool, inputs.len);

    for (analyzed, inputs) |*valid, input| valid.* = input.analysis.value == .ir;

    const names = zx.memory.borrowTextColumn("name", inputs);
    const InputVal = @typeInfo(@FieldType(Link.StepInput, "input")).optional.child;

    try Link.checkStatus((try Link.step(scratch, .{ .input = .{ .names = zx.columns.pointer(@FieldType(InputVal, "names"), &names), .analyzed = analyzed }, .entry = null, .publish = null })).status);

    var types = try Types.init(owned);
    var functions: ir.FunctionStorage = .{};
    var native_modules: ir.NativeModuleStorage = .{};
    var initializers: compiled.InitializerRegistry = .{ .allocator = allocator };

    defer initializers.deinit();

    const exports = try owned.alloc(Export, inputs.len);

    for (inputs, exports) |input, *slot| {
        const program_ir = &input.analysis.value.ir;
        var nodes = try artifact.program_link.append(.{ .program = program_ir.*, .nominal_types = input.analysis.nominal_types }, .{ .allocator = owned, .temporary = scratch, .types = &types, .functions = &functions, .native_modules = &native_modules });
        const range = nodes.functions.range;

        try initializers.merge(owned, input.analysis.store_initializers, .{ .first = range.first, .count = range.count, .prefix = range.prefix }, &.{ .local = &functions }, true);
        for (input.initializers) |init| try artifact.source_initializer.publish(&types, scratch, &functions, &initializers, init.borrow(), input.analysis.nominal_types);
        for (input.borrowed_initializers) |init| try artifact.source_initializer.publish(&types, scratch, &functions, &initializers, init, input.analysis.nominal_types);

        slot.* = try Link.publish(owned, scratch, &functions, &nodes, input);
    }

    const base = program(types.items.view(), functions.view(), native_modules.view());
    const graph: compiled.Graph = .{ .program = base, .exports = exports, .nominal_types = types.origins.items.view(), .store_initializers = initializers.rows.items };

    try compiled.validateLinked(allocator, graph);

    const entries = try Result.buildEntries(owned, base, exports);

    return .{
        .arena = arena,
        .program = base,
        .exports = exports,
        .entries = entries,
        .nominal_types = types.origins.items.view(),
        .store_initializers = initializers.rows.items,
    };
}

const Link = struct {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryExportAdmission", "library_export_admission");
    const StepInput = rule.ValueInput;
    const Publish = @typeInfo(@FieldType(StepInput, "publish")).optional.child;
    const member_fields = .{ .names = "name", .intrinsics = "intrinsic", .ids = "id", .inputs = "input_type", .outputs = "output_type" };

    fn step(allocator: std.mem.Allocator, input: rule.ValueInput) Error!rule.ValueOutput {
        return rule.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return @errorCast(err),
        };
    }

    fn checkStatus(status: anytype) Error!void {
        switch (status) {
            .Accepted => {},
            .InvalidName, .InvalidEntry => return error.InvalidModule,
            .Duplicate => return error.DuplicateExport,
            .InvalidAnalysis => return error.InvalidAnalysis,
            .Full => return error.OutOfMemory,
        }
    }
    fn publish(allocator: std.mem.Allocator, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, nodes: *frontend.ArtifactNodes, source: Input) Error!Export {
        const program_ir = &source.analysis.value.ir;
        const type_rows = ir.Export.borrowNames(program_ir.exports);
        const values = frontend.ConstantRows.borrow(program_ir.constant_exports);
        const direct = zx.memory.borrowReadFields(member_fields, source.analysis.public_functions);
        const reexports = zx.memory.borrowListFields(&.{ "reexports", "functions" }, member_fields, source.analysis.modules);
        const paths = zx.memory.borrowTextColumn("path", source.analysis.modules);
        const range = nodes.functions.range;

        const plan = try step(allocator, .{
            .input = null,
            .entry = .{
                .requested = if (source.analysis.entry_function) |id| @backingInt(id) else null,
                .first = range.first,
                .count = range.count,
                .next = functions.count(),
                .type_only = program_ir.type_only,
            },
            .publish = .{
                .rows = zx.columns.pointer(@FieldType(Publish, "rows"), &type_rows),
                .mapping = @ptrCast(nodes.types.mapped),
                .input_type = @backingInt(program_ir.input_type),
                .output_type = @backingInt(program_ir.output_type),
                .type_only = program_ir.type_only,
                .constants = values.view(@FieldType(Publish, "constants")),
                .direct = direct.bind(@FieldType(Publish, "direct")),
                .reexports = reexports.bind(@FieldType(Publish, "reexports")),
                .module_paths = zx.columns.pointer(@FieldType(Publish, "module_paths"), &paths),
                .module_count = source.analysis.modules.len,
                .functions = .{ .first = range.first, .prefix = range.prefix, .count = range.count },
                .row = .{ .name = source.name, .path = program_ir.file_name },
            },
        });

        try checkStatus(plan.status);
        if (plan.append_body) try nodes.appendProgram(functions, program_ir, scratch);

        const result = plan.published.?;

        if (result.status != .Valid) return if (result.status == .ConflictingInterface) error.ConflictingInterface else error.InvalidModule;

        const constants = try allocator.alloc(ir.Constant, result.constants.len);

        for (result.constants, constants) |row, *slot| slot.* = .{ .name = row.name, .type_id = @fromBackingInt(row.value.type_id), .value = frontend.viewConstant(row.value) };

        return .{
            .name = result.name,
            .path = result.path,
            .function = if (plan.function_id) |id| @fromBackingInt(id) else null,
            .types = try zx.columns.bridge([]const ir.Export, allocator, result.exports),
            .constants = constants,
            .members = try frontend.project.FunctionImport.takePublished(allocator, result.members),
        };
    }
};

pub const codec = struct {
    const ExportIndex = compiled.ExportIndex;
    const constants = @import("generated_bootstrap_constants").@"zx.constants";
    const opening = zx.facade.OperationWith(@import("generated_compiler_facade"), "LibraryEnvelopeOpen", "library_envelope_open", .{ .wrap_out = true });
    const sealing = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryEnvelopeSeal", "library_envelope_seal");
    const header = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryEnvelopeHeader", "library_envelope_header");
    const versions_rule = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryEnvelopeVersions", "library_envelope_versions");
    const Versions = struct { ir_version: u32, program: struct { version: u32 } };
    const Payload = struct { ir_version: u32, program: zx.ir.Program, exports: []const Export, nominal_types: @FieldType(Result, "nominal_types"), store_initializers: @FieldType(Result, "store_initializers") = &.{} };
    const CodecError = std.mem.Allocator.Error || error{ InvalidLibrary, IncompatibleLibraryVersion };
    pub const Error = CodecError;
    pub const Indexed = struct { library: Result, names: ExportIndex };

    pub fn encode(allocator: std.mem.Allocator, library: *const Result) CodecError![]u8 {
        try compiled.validate(allocator, library.graph());

        const width = constants.library_envelope_header_width;
        var out = try frontend.artifact_json.write(allocator, payloadOf(library), width);

        errdefer out.deinit();

        const encoded = out.writer.buffered();
        var buffer: [512 + facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const text = sealing.executeIn(scratch.allocator(), encoded[width..]) catch |err| std.debug.panic("library header could not be written: {s}", .{@errorName(err)});

        std.debug.assert(text.len == width);
        @memcpy(encoded[0..width], text);

        return out.toOwnedSlice();
    }
    pub fn writeFile(io: std.Io, file: std.Io.File, allocator: std.mem.Allocator, library: *const Result) !void {
        try compiled.validate(allocator, library.graph());

        const width = constants.library_envelope_header_width;
        var writer = file.writer(io, &.{});

        try writer.seekToUnbuffered(width);

        var buffer: [16 * 1024]u8 = undefined;
        var hashed = writer.interface.hashed(zx.Sha256.init(.{}), &buffer);

        std.json.Stringify.value(payloadOf(library), .{}, &hashed.writer) catch return writer.err.?;
        hashed.writer.flush() catch return writer.err.?;

        const digest = hashed.hasher.finalResult();
        var scratch_buffer: [256 + facade_scratch.compiler]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&scratch_buffer);
        const text = header.executeIn(scratch.allocator(), &digest) catch unreachable;

        std.debug.assert(text.len == width);

        try file.writePositionalAll(io, text, 0);
    }

    fn payloadOf(library: *const Result) Payload {
        return .{ .ir_version = zx.ir_version, .program = library.program, .exports = library.exports, .nominal_types = library.nominal_types, .store_initializers = library.store_initializers };
    }
    pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) CodecError!Result {
        return decodePayload(allocator, bytes, null);
    }
    /// The validated name index is owned by the returned library's arena.
    pub fn decodeIndexed(allocator: std.mem.Allocator, bytes: []const u8) CodecError!Indexed {
        var names: ExportIndex = undefined;

        return .{ .library = try decodePayload(allocator, bytes, &names), .names = names };
    }
    fn decodePayload(allocator: std.mem.Allocator, bytes: []const u8, names: ?*ExportIndex) CodecError!Result {
        var open_buf: [256 + facade_scratch.compiler + facade_scratch.bytes(opening.ValueOutput)]u8 = undefined;
        var open_scratch = std.heap.FixedBufferAllocator.init(&open_buf);
        const open_in: opening.ValueInput = .{ .source = bytes, .ir_version = zx.ir_version };
        const frame = (opening.executeCanonical(open_scratch.allocator(), open_in) catch |err| std.debug.panic("library header could not be checked: {s}", .{@errorName(err)})) orelse return error.InvalidLibrary;
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const memory = arena.allocator();

        if (!frame.current_ir) {
            const versions = frontend.artifact_json.parse(Versions, memory, frame.bytes, @intCast(frame.maximum_depth), .{ .ignore_unknown_fields = true }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidLibrary;
            var ver_buf: [facade_scratch.compiler]u8 = undefined;
            var ver_scratch = std.heap.FixedBufferAllocator.init(&ver_buf);
            const ver_in: versions_rule.ValueInput = .{ .outer = versions.ir_version, .program = versions.program.version, .expected = zx.ir_version };

            if (!(versions_rule.executeCanonical(ver_scratch.allocator(), ver_in) catch unreachable)) return error.IncompatibleLibraryVersion;
        }

        const parsed = frontend.artifact_json.parse(Payload, memory, frame.bytes, @intCast(frame.maximum_depth), .{ .allocate = .alloc_always }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidLibrary;

        if (frame.legacy and parsed.store_initializers.len != 0) return error.InvalidLibrary;

        const graph: compiled.Graph = .{ .program = parsed.program, .exports = parsed.exports, .nominal_types = parsed.nominal_types, .store_initializers = parsed.store_initializers };

        if (names) |index| {
            index.* = try ExportIndex.init(memory, parsed.exports.len);

            try compiled.validateIndexed(allocator, graph, index);
        } else try compiled.validate(allocator, graph);

        const entries = try Result.buildEntries(memory, parsed.program, parsed.exports);

        return .{ .arena = arena, .program = parsed.program, .exports = parsed.exports, .entries = entries, .nominal_types = parsed.nominal_types, .store_initializers = parsed.store_initializers };
    }
};
