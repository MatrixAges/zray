const std = @import("std");
const Analysis = @import("../analysis/analyze.zig");
pub const type_link = TypeLink;
pub const program_link = @import("link/program.zig");
pub const source_initializer = source_link.Initializers;
pub const function_table = @import("link/function_table.zig");
pub const source_link = @import("link/source.zig");
pub const linker = @import("link.zig");

pub fn extract(allocator: std.mem.Allocator, analysis: *const Analysis.Result, module_index: usize) Error!Result {
    if (analysis.value != .ir) return error.InvalidAnalysis;
    if (module_index >= analysis.modules.len) return error.InvalidModule;
    if (try @import("../ir/validate.zig").validate(allocator, analysis.value.ir) != null) return error.InvalidIr;

    return extractWithOriginIndex(allocator, analysis, analysis.modules[module_index], null, null);
}

const Record = @import("module_record.zig");
pub const OriginIndex = struct { head: []const u32, next: []const u32 };

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn buildOriginIndex(allocator: std.mem.Allocator, analysis: *const Analysis.Result) std.mem.Allocator.Error!OriginIndex {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeBuilderInit", "type_builder_init");
    const input: rule.ValueInput = .{ .type_count = analysis.value.ir.types.count(), .origin_ids = analysis.nominal_types.ids };
    const index = zx.columns.invoke(rule.executeCanonical, allocator, &input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;

    return .{ .head = index.head, .next = index.next };
}

pub fn extractWithOriginIndex(allocator: std.mem.Allocator, analysis: *const Analysis.Result, record: Record, compiled_context: ?[32]u8, origin_index: ?OriginIndex) Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ArtifactExtract", "artifact_extract");
    const Input = rule.ValueInput;
    const Prep = zx.facade.DerefOne(@FieldType(Input, "preparation"));
    const Source = zx.facade.DerefOne(@FieldType(Prep, "source"));
    const Entry = zx.facade.DerefOne(@FieldType(Source, "entry"));
    const PrepBody = zx.facade.DerefOne(@FieldType(Prep, "body"));
    const Views = zx.facade.DerefOne(@FieldType(Input, "materialization"));
    const Surface = zx.facade.DerefOne(@FieldType(Views, "surface"));
    const surface = @import("artifact/surface.zig");
    const Origins = @import("nominal_origins.zig").Table;
    const Binding = @import("function_import.zig");
    const program = &analysis.value.ir;
    const table = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Source, "table")), program.types);
    const origins = Origins.borrow(zx.facade.DerefOne(@FieldType(Prep, "origins")), analysis.nominal_types);
    var exported: surface.Publication(zx.facade.DerefOne(@FieldType(Surface, "exported"))) = undefined;
    var imported: surface.Publication(zx.facade.DerefOne(@FieldType(Surface, "imported"))) = undefined;
    var imports: Record.ArtifactRows(zx.facade.DerefOne(@FieldType(Views, "dependencies"))) = undefined;
    const function_imports = Binding.borrowColumns(record.function_imports);
    const members = Binding.borrowColumns(record.reexports.functions);

    exported.init(record.exports, record.constant_exports, .{ .mapped = &.{} });
    imported.init(record.type_imports, record.constant_imports, .{ .mapped = &.{} });
    imports.bind(record.imports);

    const body: Entry = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .root = if (program.body.root) |id| @backingInt(id) else null,
        .ownership = @fromBackingInt(@intCast(@backingInt(program.output_ownership))),
        .store_mode = @fromBackingInt(@intCast(@backingInt(program.store_mode))),
        .symbols = zx.columns.pointer(@FieldType(Entry, "symbols"), &program.symbols),
        .expressions = zx.columns.pointer(@FieldType(Entry, "expressions"), &program.expressions),
        .contracts = try zx.columns.viewAlloc(@FieldType(Entry, "contracts"), owned, &program.contracts, true),
        .stores = zx.columns.pointer(@FieldType(Entry, "stores"), &program.stores),
        .control = zx.columns.pointer(@FieldType(Entry, "control"), program.body.control),
    };

    const cached_origins: zx.facade.DerefOne(@typeInfo(@FieldType(Prep, "origin_index")).optional.child) = if (origin_index) |idx| .{ .head = idx.head, .next = idx.next } else undefined;
    const SourceFunctions = zx.facade.DerefOne(@FieldType(Source, "functions"));
    const SourceExternal = zx.facade.DerefOne(@FieldType(SourceFunctions, "external"));
    var source_functions: SourceFunctions = undefined;
    var source_external: SourceExternal = undefined;

    try ir.FunctionTable.bindAlloc(SourceFunctions, owned, &source_functions, &source_external, &program.functions);

    const source_view: Source = .{
        .file_name = program.file_name,
        .type_only = program.type_only,
        .table = ptrOrVal(@FieldType(Source, "table"), &table),
        .functions = ptrOrVal(@FieldType(Source, "functions"), &source_functions),
        .modules = zx.columns.pointer(@FieldType(Source, "modules"), &program.native_modules),
        .entry = ptrOrVal(@FieldType(Source, "entry"), &body),
    };

    const prep_body: PrepBody = .{
        .kind = switch (record.body) {
            .types => .Types,
            .entry => .Entry,
            .function => .Function,
        },
        .function_id = if (record.body == .function) @backingInt(record.body.function) else null,
        .own_function = if (record.own_function) |id| @backingInt(id) else null,
    };

    const prep_view: Prep = .{
        .source = ptrOrVal(@FieldType(Prep, "source"), &source_view),
        .body = ptrOrVal(@FieldType(Prep, "body"), &prep_body),
        .start = record.type_range.start,
        .end = record.type_range.end,
        .origin_index = if (origin_index != null) ptrOrVal(@typeInfo(@FieldType(Prep, "origin_index")).optional.child, &cached_origins) else null,
        .origins = ptrOrVal(@FieldType(Prep, "origins"), &origins),
        .origin_names = analysis.nominal_types.names,
        .scalar_count = std.enums.values(ir.Scalar).len,
        .maximum_count = std.math.maxInt(u32),
    };

    const function_imports_view = function_imports.bind(zx.facade.DerefOne(@FieldType(Surface, "function_imports")));
    const members_view = members.bind(zx.facade.DerefOne(@FieldType(Surface, "members")));

    const surface_view: Surface = .{
        .exported = ptrOrVal(@FieldType(Surface, "exported"), &exported.input),
        .imported = ptrOrVal(@FieldType(Surface, "imported"), &imported.input),
        .function_imports = ptrOrVal(@FieldType(Surface, "function_imports"), &function_imports_view),
        .function_import_ports = null,
        .members = ptrOrVal(@FieldType(Surface, "members"), &members_view),
        .member_ports = null,
    };

    const mat_view: Views = .{
        .surface = ptrOrVal(@FieldType(Views, "surface"), &surface_view),
        .path = record.path,
        .dependencies = ptrOrVal(@FieldType(Views, "dependencies"), &imports.input),
        .allow_compiled = compiled_context != null,
    };

    const request: Input = .{
        .preparation = ptrOrVal(@FieldType(Input, "preparation"), &prep_view),
        .materialization = ptrOrVal(@FieldType(Input, "materialization"), &mat_view),
        .max_offset = std.math.maxInt(usize),
    };

    const result = rule.executeCanonical(owned, request) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidModule;
    const published = result.artifact orelse return if (result.status == .MissingOrigin) error.MissingNominalOrigin else error.InvalidModule;
    var value = try surface.Owned.artifact(owned, record.source_digest, published);

    value.compiled_context_digest = compiled_context;

    return .{ .arena = arena, .value = value };
}

const zx = @import("zx");
const ir = zx.ir;
pub const Error = std.mem.Allocator.Error || error{ InvalidAnalysis, InvalidModule, InvalidIr, MissingNominalOrigin };

pub fn publicationError(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => error.InvalidModule,
    };
}

pub const Module = struct {
    path: []const u8,
    source_digest: [32]u8,
    // The library-qualified cache key, checked after lookup by the base context.
    compiled_context_digest: ?[32]u8 = null,
    dependencies: []const @import("module_record.zig").Import,
    types: ir.TypeTable,
    nominal_types: @import("nominal_origins.zig").Table,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant = &.{},
    constant_imports: []const ir.Constant = &.{},
    type_imports: []const ir.Export,
    function_imports: []const @import("function_import.zig"),
    members: []const @import("function_import.zig") = &.{},
    functions: ir.SignatureTable,
    native_modules: ir.NativeModuleTable,
    /// The body owns the local FunctionId immediately after the imported signatures.
    function: ?ir.Function,
    stores: ir.StoreTable,
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Module,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub const TypeLink = struct {
    pub const Table = @import("link/types.zig");
    const Types = Table;
    const Origins = @import("nominal_origins.zig");
    pub const Error = Types.Error;

    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        types: ir.TypeTable,
        nominal_types: Origins.Table,
        mappings: []const []const ir.TypeId,
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
    pub fn merge(allocator: std.mem.Allocator, modules: []const Module) TypeLink.Error!TypeLink.Result {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var temporary = std.heap.ArenaAllocator.init(allocator);

        defer temporary.deinit();

        var types = try Types.init(arena.allocator());
        const mappings = try arena.allocator().alloc([]const ir.TypeId, modules.len);

        for (modules, mappings, 0..) |module, *mapping, index| {
            mapping.* = try types.append(temporary.allocator(), module);

            if (index + 1 < modules.len and !temporary.reset(.retain_capacity)) return error.OutOfMemory;
        }

        return .{ .arena = arena, .types = types.items.view(), .nominal_types = types.origins.items.view(), .mappings = mappings };
    }
};

pub const FunctionPublication = struct {
    pub fn publishLengths(target: *ir.FunctionStorage, visible: ?u64) void {
        const length: usize = @intCast(visible orelse return);

        inline for (ir.FunctionStorage.hot_fields) |field| {
            const column = &@field(target, field);

            column.items = column.allocatedSlice()[0..length];
        }
    }
    pub const Descriptors = struct {
        pub fn function(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!ir.Function {
            const body: ir.ControlBody = if (value.control) |borrowed| .{
                .control = if (comptime @typeInfo(@TypeOf(borrowed)) == .pointer)
                    zx.columns.pointer(*const ir.ControlTable, borrowed)
                else blk: {
                    const ptr = try allocator.create(ir.ControlTable);
                    ptr.* = zx.columns.columns(ir.ControlTable, borrowed);

                    break :blk ptr;
                },
                .root = if (value.root) |id| @fromBackingInt(id) else null,
            } else .{};

            return .{
                .file_name = value.file,
                .input_type = @fromBackingInt(value.ports.input),
                .output_type = @fromBackingInt(value.ports.output),
                .output_ownership = @fromBackingInt(@intCast(@backingInt(value.ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .symbols = zx.columns.view(ir.SymbolTable, value.symbols),
                .expressions = zx.columns.view(ir.ExpressionTable, value.expressions),
                .contracts = try zx.columns.viewAlloc(ir.ContractTable, allocator, value.contracts, false),
                .body = body,
                .stores = if (value.store_table) |table| zx.columns.view(ir.StoreTable, table) else .{},
                .external = if (value.external) |native| .{
                    .module = @fromBackingInt(value.ports.native_module.?),
                    .input = if (native.parameters) |parameters| .{ .names = parameters } else null,
                    .member = native.members,
                    .export_name = native.export_name,
                    .errors = native.errors,
                    .allocator_argument = value.allocator_argument,
                    .io_argument = value.io_argument,
                    .process_argument = value.process_argument,
                    .expand_tuple = value.expand_tuple,
                    .fallible = value.fallible,
                    .concurrent = value.concurrent,
                } else null,
            };
        }
        pub fn borrowExternal(comptime Input: type, value: ir.External) Input {
            return .{
                .members = value.member,
                .errors = value.errors,
                .export_name = value.export_name,
                .parameters = if (value.input) |native| native.names else null,
            };
        }

        pub fn identity(comptime Shape: type, value: ir.FunctionView) Shape {
            return .{
                .file = value.signature.file_name,
                .input_type = @backingInt(value.signature.input_type),
                .output_type = @backingInt(value.signature.output_type),
                .ownership = @backingInt(value.signature.output_ownership),
                .store_mode = @backingInt(value.store_mode),
                .root = if (value.body.root) |id| @backingInt(id) else null,
                .control = std.mem.asBytes(value.body.control),
                .stores = sliceDescriptors(value.stores),
                .symbols = sliceDescriptors(value.symbols),
                .expressions = sliceDescriptors(value.expressions),
                .contracts = sliceDescriptors(value.contracts),
            };
        }
        fn sliceDescriptors(table: anytype) []const []const u8 {
            const Table = std.meta.Child(@TypeOf(table));
            const fields = @typeInfo(Table).@"struct".field_names;

            comptime {
                if (@sizeOf(Table) != fields.len * @sizeOf([]const u8)) @compileError("Expected contiguous slice descriptors");

                for (fields) |name| {
                    const Slice = @FieldType(Table, name);

                    if (@typeInfo(Slice).pointer.size != .slice or @alignOf(Slice) != @alignOf([]const u8)) {
                        @compileError("Expected a table of slice descriptors");
                    }
                }
            }

            const descriptors: *const [fields.len][]const u8 = @ptrCast(table);

            return descriptors;
        }
        pub fn emptyBody(comptime Body: type) Body {
            return .{
                .symbols = zx.columns.pointer(@FieldType(Body, "symbols"), &ir.FunctionStorage.empty_symbols),
                .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), &ir.FunctionStorage.empty_expressions),
                .contracts = if (comptime @typeInfo(@FieldType(Body, "contracts")) == .pointer) zx.columns.pointer(@FieldType(Body, "contracts"), &ir.FunctionStorage.empty_contracts) else zx.columns.zeroInit(@FieldType(Body, "contracts"), .{}),
                .control = zx.columns.pointer(@FieldType(Body, "control"), (ir.ControlBody{}).control),
                .stores = zx.columns.pointer(@FieldType(Body, "stores"), &ir.FunctionStorage.empty_stores),
            };
        }
    };
};

pub const Json = struct {
    const Parser = std.json.Scanner;
    pub const DepthError = error{JsonDepthExceeded};

    pub fn parse(comptime T: type, allocator: std.mem.Allocator, bytes: []const u8, maximum_depth: usize, options: std.json.ParseOptions) (std.json.ParseError(Parser) || DepthError)!T {
        const depth = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ArtifactJsonDepth", "artifact_json_depth");
        const input: depth.ValueInput = .{ .source = bytes, .maximum = maximum_depth };
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        if (!(zx.columns.invoke(depth.executeCanonical, scratch.allocator(), &input) catch unreachable)) return error.JsonDepthExceeded;

        var resolved = options;
        resolved.max_value_len = bytes.len;

        return std.json.parseFromSliceLeaky(T, allocator, bytes, resolved);
    }
    pub fn write(allocator: std.mem.Allocator, payload: anytype, header_size: usize) std.mem.Allocator.Error!std.Io.Writer.Allocating {
        var out: std.Io.Writer.Allocating = .init(allocator);

        errdefer out.deinit();

        const header = out.writer.writableSlice(header_size) catch return error.OutOfMemory;

        @memset(header, 0);
        std.json.Stringify.value(payload, .{}, &out.writer) catch return error.OutOfMemory;

        return out;
    }
};

pub const LinkedProgram = struct {
    pub const Tables = struct {
        types: ir.TypeTable,
        functions: ir.FunctionTable,
        native_modules: ir.NativeModuleTable,
    };
    pub fn fromPublication(allocator: std.mem.Allocator, path: []const u8, published: anytype, tables: Tables, exports: []const ir.Export, constants: []const ir.Constant) std.mem.Allocator.Error!ir.Program {
        const body = published.body;

        const control: *const ir.ControlTable = if (comptime @typeInfo(@TypeOf(body.control)) == .pointer)
            zx.columns.pointer(*const ir.ControlTable, body.control)

        else blk: {
            const ptr = try allocator.create(ir.ControlTable);

            ptr.* = zx.columns.columns(ir.ControlTable, body.control);

            break :blk ptr;
        };

        return .{
            .file_name = path,
            .types = tables.types,
            .input_type = @fromBackingInt(published.ports.input_type),
            .output_type = @fromBackingInt(published.ports.output_type),
            .output_ownership = @fromBackingInt(@intCast(@backingInt(published.ports.ownership))),
            .symbols = zx.columns.view(ir.SymbolTable, body.symbols),
            .expressions = zx.columns.view(ir.ExpressionTable, body.expressions),
            .body = .{
                .control = control,
                .root = if (body.root) |id| @fromBackingInt(id) else null,
            },
            .contracts = try zx.columns.viewAlloc(ir.ContractTable, allocator, body.contracts, false),
            .exports = exports,
            .constant_exports = constants,
            .functions = tables.functions,
            .native_modules = tables.native_modules,
            .stores = zx.columns.view(ir.StoreTable, published.stores),
            .store_mode = @fromBackingInt(@intCast(@backingInt(published.ports.store_mode))),
            .type_only = published.type_only,
        };
    }
};
