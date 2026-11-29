const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const compiled = frontend.project.compiled;
pub const codec = @import("codec.zig");
pub const PublicReference = compiled.PublicReference;
pub const link = @import("link.zig").link;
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
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    store_initializers: []const frontend.project.compiled.StoreInitializer = &.{},
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }

    pub fn graph(self: *const Result) frontend.project.compiled.Graph {
        return .{
            .program = self.program,
            .exports = self.exports,
            .nominal_types = self.nominal_types,
            .store_initializers = self.store_initializers,
        };
    }

    pub fn module(self: *const Result, index: usize) error{InvalidModule}!ir.Program {
        if (index >= self.exports.len) return error.InvalidModule;

        const exported = self.exports[index];
        var result = self.program;
        result.file_name = exported.path;
        result.exports = exported.types;
        result.constant_exports = exported.constants;

        applyEntry(&result, exported.function, false);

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

    const result: Result = .{
        .arena = arena,
        .program = program(imported.types, functions.view(), native_modules.view()),
        .exports = imported.exports,
        .nominal_types = imported.nominal_types,
        .store_initializers = imported.store_initializers,
    };

    try compiled.validate(allocator, result.graph());

    return result;
}

pub fn program(types: ir.TypeTable, functions: ir.FunctionTable, native_modules: ir.NativeModuleTable) ir.Program {
    const unit: ir.TypeId = @fromBackingInt(@as(u32, @backingInt(ir.Scalar.void)));

    return .{
        .file_name = "library",
        .types = types,
        .input_type = unit,
        .output_type = unit,
        .symbols = .{},
        .expressions = .{},
        .body = .{},
        .functions = functions,
        .native_modules = native_modules,
        .type_only = true,
    };
}

const empty_entry_stores: ir.StoreTable = .{};

pub fn applyEntry(target: *ir.Program, function: ?ir.FunctionId, initializer: bool) void {
    if (comptime !@import("parser_options").generated_parser) {
        const id = function orelse return;
        const body = target.functions.at(@backingInt(id));
        target.type_only = false;
        target.input_type = body.input_type;
        target.output_type = body.output_type;
        target.output_ownership = body.output_ownership;
        target.symbols = body.symbols;
        target.expressions = body.expressions;
        target.body = body.body;
        target.contracts = body.contracts;

        if (initializer) {
            target.stores = .{};
        } else {
            target.file_name = body.file_name;
            target.store_mode = body.store_mode;
            target.stores = body.stores;
        }

        return;
    }

    const entry = @import("generated_library_entry_view");
    const columns = zx.columns;
    const EntryInput = std.meta.Child(entry.Input);
    const Functions = std.meta.Child(@FieldType(EntryInput, "functions"));
    const EntryInitializer = std.meta.Child(@typeInfo(@FieldType(EntryInput, "initializer")).optional.child);
    const functions: *const ir.FunctionTable = &target.functions;
    const source = columns.borrow(Functions, functions);

    const init: EntryInitializer = .{
        .file = target.file_name,
        .store_mode = @fromBackingInt(@backingInt(target.store_mode)),
        .empty_stores = columns.pointer(@FieldType(EntryInitializer, "empty_stores"), &empty_entry_stores),
    };

    const input: EntryInput = .{
        .functions = &source,
        .function_id = if (function) |id| @backingInt(id) else null,
        .initializer = if (initializer) &init else null,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const body = (columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable) orelse return;

    frontend.applyFunctionBody(@ptrCast(target), &.{
        .files = body.file,
        .input_types = body.input_type,
        .output_types = body.output_type,
        .ownership = body.ownership,
        .store_modes = body.store_mode,
        .contracts = body.contracts,
        .symbols = body.symbols,
        .expressions = body.expressions,
        .control = body.control,
        .roots = body.root,
        .stores = body.stores,
    });
}
