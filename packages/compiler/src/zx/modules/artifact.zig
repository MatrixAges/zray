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

    return extractValidated(allocator, allocator, analysis, analysis.modules[module_index]);
}

const Record = @import("module_record.zig");
pub const TypeBuilder = @import("artifact/type_builder.zig").Builder;

/// The caller has validated this exact project IR, including its function and type tables.
pub fn extractValidated(allocator: std.mem.Allocator, _: std.mem.Allocator, analysis: *const Analysis.Result, record: Record) Error!Result {
    return extractForCache(allocator, analysis, record, null);
}

pub fn extractForCache(allocator: std.mem.Allocator, analysis: *const Analysis.Result, record: Record, compiled_context: ?[32]u8) Error!Result {
    return extractWithBuilder(allocator, analysis, record, compiled_context, null);
}

pub fn extractWithBuilder(allocator: std.mem.Allocator, analysis: *const Analysis.Result, record: Record, compiled_context: ?[32]u8, builder: ?*TypeBuilder) Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();

    var isolated = if (builder) |b| try b.isolate(owned, analysis, record) else blk: {
        var local = try TypeBuilder.init(owned, analysis);

        break :blk try local.isolate(owned, analysis, record);
    };

    const iso_analysis = if (isolated) |*iso| &iso.analysis else analysis;
    const iso_record = if (isolated) |iso| iso.record else record;
    const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ArtifactExtract", "artifact_extract");
    const Input = std.meta.Child(rule.Input);
    const Prep = std.meta.Child(@FieldType(Input, "preparation"));
    const Source = std.meta.Child(@FieldType(Prep, "source"));
    const Views = std.meta.Child(@FieldType(Input, "materialization"));
    const Surface = std.meta.Child(@FieldType(Views, "surface"));
    const surface = @import("artifact/surface.zig");
    const Origins = @import("nominal_origins.zig").Table;
    const Binding = @import("function_import.zig");
    const program = &iso_analysis.value.ir;
    const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "table")), program.types);
    const origins = Origins.borrow(std.meta.Child(@FieldType(Prep, "origins")), iso_analysis.nominal_types);
    var exported: surface.Publication(std.meta.Child(@FieldType(Surface, "exported"))) = undefined;
    var imported: surface.Publication(std.meta.Child(@FieldType(Surface, "imported"))) = undefined;
    var imports: Record.ArtifactRows(std.meta.Child(@FieldType(Views, "dependencies"))) = undefined;
    const function_imports = Binding.borrowColumns(iso_record.function_imports);
    const members = Binding.borrowColumns(iso_record.reexports.functions);

    exported.init(iso_record.exports, iso_record.constant_exports, .{ .mapped = &.{} });
    imported.init(iso_record.type_imports, iso_record.constant_imports, .{ .mapped = &.{} });
    imports.bind(iso_record.imports);

    const body: std.meta.Child(@FieldType(Source, "entry")) = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .root = if (program.body.root) |id| @backingInt(id) else null,
        .ownership = @fromBackingInt(@intCast(@backingInt(program.output_ownership))),
        .store_mode = @fromBackingInt(@intCast(@backingInt(program.store_mode))),
        .symbols = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Source, "entry")), "symbols"), &program.symbols),
        .expressions = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Source, "entry")), "expressions"), &program.expressions),
        .contracts = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Source, "entry")), "contracts"), &program.contracts),
        .stores = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Source, "entry")), "stores"), &program.stores),
        .control = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Source, "entry")), "control"), program.body.control),
    };

    const request: Input = .{
        .preparation = &.{
            .source = &.{ .file_name = program.file_name, .type_only = program.type_only, .table = &table, .functions = &zx.columns.view(std.meta.Child(@FieldType(Source, "functions")), program.functions), .modules = zx.columns.pointer(@FieldType(Source, "modules"), &program.native_modules), .entry = &body },
            .body = &.{ .kind = switch (iso_record.body) {
                .types => .Types,
                .entry => .Entry,
                .function => .Function,
            }, .function_id = if (iso_record.body == .function) @backingInt(iso_record.body.function) else null, .own_function = if (iso_record.own_function) |id| @backingInt(id) else null },
            .start = iso_record.type_range.start,
            .end = iso_record.type_range.end,
            .origins = &origins,
            .origin_names = iso_analysis.nominal_types.names,
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
        },
        .materialization = &.{ .surface = &.{ .exported = &exported.input, .imported = &imported.input, .function_imports = &function_imports.bind(std.meta.Child(@FieldType(Surface, "function_imports"))), .members = &members.bind(std.meta.Child(@FieldType(Surface, "members"))) }, .path = iso_record.path, .dependencies = &imports.input, .allow_compiled = compiled_context != null },
        .max_offset = std.math.maxInt(usize),
    };

    const result = rule.executeIn(owned, &request) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidModule;
    const published = result.artifact orelse return if (result.status == .MissingOrigin) error.MissingNominalOrigin else error.InvalidModule;
    var value = try surface.Owned.artifact(owned, iso_record.source_digest, published);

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

        inline for (@typeInfo(ir.FunctionStorage).@"struct".field_names) |field| {
            const column = &@field(target, field);

            column.items = column.allocatedSlice()[0..length];
        }
    }
    pub const Descriptors = struct {
        pub fn function(value: anytype) ir.Function {
            return .{
                .file_name = value.file,
                .input_type = @fromBackingInt(value.ports.input),
                .output_type = @fromBackingInt(value.ports.output),
                .output_ownership = @fromBackingInt(@intCast(@backingInt(value.ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .symbols = zx.columns.view(ir.SymbolTable, value.symbols),
                .expressions = zx.columns.view(ir.ExpressionTable, value.expressions),
                .contracts = zx.columns.view(ir.ContractTable, value.contracts),
                .body = control(value.root, value.control),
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
        pub fn control(root: ?u32, table: anytype) ir.ControlBody {
            return if (table) |borrowed|
                .{ .control = zx.columns.pointer(*const ir.ControlTable, borrowed), .root = if (root) |id| @fromBackingInt(id) else null }

            else
                .{};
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
                .contracts = zx.columns.pointer(@FieldType(Body, "contracts"), &ir.FunctionStorage.empty_contracts),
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
        const input: std.meta.Child(depth.Input) = .{ .source = bytes, .maximum = maximum_depth };
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        if (!(zx.columns.invoke(depth.executeIn, scratch.allocator(), &input) catch unreachable)) return error.JsonDepthExceeded;

        var resolved = options;
        resolved.max_value_len = bytes.len;

        return std.json.parseFromSliceLeaky(T, allocator, bytes, resolved);
    }
    pub fn write(allocator: std.mem.Allocator, payload: anytype, header_size: usize) std.mem.Allocator.Error!std.Io.Writer.Allocating {
        var out: std.Io.Writer.Allocating = .init(allocator);

        errdefer out.deinit();

        try writeInto(&out, payload, header_size);

        return out;
    }
    pub fn writeInto(out: *std.Io.Writer.Allocating, payload: anytype, header_size: usize) std.mem.Allocator.Error!void {
        out.clearRetainingCapacity();

        const header = out.writer.writableSlice(header_size) catch return error.OutOfMemory;

        @memset(header, 0);
        std.json.Stringify.value(payload, .{}, &out.writer) catch return error.OutOfMemory;
    }
};

pub const LinkedProgram = struct {
    pub const Tables = struct {
        types: ir.TypeTable,
        functions: ir.FunctionTable,
        native_modules: ir.NativeModuleTable,
    };
    pub fn fromPublication(path: []const u8, published: anytype, tables: Tables, exports: []const ir.Export, constants: []const ir.Constant) ir.Program {
        const body = published.body;

        const function: ir.Function = .{
            .file_name = path,
            .input_type = @fromBackingInt(published.ports.input_type),
            .output_type = @fromBackingInt(published.ports.output_type),
            .output_ownership = @fromBackingInt(@intCast(@backingInt(published.ports.ownership))),
            .store_mode = @fromBackingInt(@intCast(@backingInt(published.ports.store_mode))),
            .symbols = zx.columns.view(ir.SymbolTable, body.symbols),
            .expressions = zx.columns.view(ir.ExpressionTable, body.expressions),
            .body = .{
                .control = zx.columns.pointer(*const ir.ControlTable, body.control),
                .root = if (body.root) |id| @fromBackingInt(id) else null,
            },
            .contracts = zx.columns.view(ir.ContractTable, body.contracts),
        };

        return assemble(path, tables, exports, constants, zx.columns.view(ir.StoreTable, published.stores), function, published.type_only);
    }
    fn assemble(path: []const u8, tables: Tables, exports: []const ir.Export, constants: []const ir.Constant, stores: ir.StoreTable, function: ir.Function, type_only: bool) ir.Program {
        return .{
            .file_name = path,
            .types = tables.types,
            .input_type = function.input_type,
            .output_type = function.output_type,
            .output_ownership = function.output_ownership,
            .symbols = function.symbols,
            .expressions = function.expressions,
            .body = function.body,
            .contracts = function.contracts,
            .exports = exports,
            .constant_exports = constants,
            .functions = tables.functions,
            .native_modules = tables.native_modules,
            .stores = stores,
            .store_mode = function.store_mode,
            .type_only = type_only,
        };
    }
};
