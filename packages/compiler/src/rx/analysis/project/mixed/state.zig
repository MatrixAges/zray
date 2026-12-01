const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const Module = @import("../../module.zig");
const Source = frontend.project.artifact.source_link;
const ir = @import("zx").ir;
const target = @import("../../call/target.zig");
const SourceGraph = @import("../source_graph.zig").Graph;
const Types = frontend.project.artifact.type_link.Table;
const Self = @This();
const generated = @import("rx_options").generated_graph;
pub const Error = std.mem.Allocator.Error || error{InvalidSourceGraph};

allocator: std.mem.Allocator,
scratch: std.heap.ArenaAllocator,
options: frontend.project.Options,
graph: SourceGraph,
signatures: frontend.project.signature_project.Data,
types: Types,
functions: ir.FunctionStorage = .{},
verified: usize = 0,
native_modules: ir.NativeModuleStorage = .{},
initializers: std.ArrayList(frontend.project.compiled.StoreInitializer) = .empty,
libraries: frontend.project.compiled.imports.Cache = .empty,
finished: Finished,
signature_indices: []const i64,
owner: usize = 0,
issue: ?target.Diagnostic = null,
pub fn init(allocator: std.mem.Allocator, backing: std.mem.Allocator, graph: SourceGraph, signatures: frontend.project.signature_project.Data, signature_indices: []const i64, types: ir.TypeTable, options: frontend.project.Options) Error!Self {
    var self = Self{
        .allocator = allocator,
        .scratch = std.heap.ArenaAllocator.init(backing),
        .options = options,
        .graph = graph,
        .signatures = signatures,
        .types = .{ .allocator = allocator, .items = .{}, .origins = .{ .allocator = allocator } },
        .finished = .{},
        .libraries = .{ .inherited = signatures.libraries },
        .signature_indices = signature_indices,
    };

    try self.initializers.appendSlice(allocator, signatures.store_initializers);

    if (comptime generated) {
        const rule = @import("generated_rx_open_mixed_state");
        const zx = @import("zx");
        const Origins = @TypeOf(self.types.origins);
        const Input = std.meta.Child(rule.Input);
        const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "table")), types);
        const natives = zx.columns.columns(std.meta.Child(@FieldType(Input, "modules")), options.context.native_modules);
        const origins = Origins.Table.borrow(std.meta.Child(@FieldType(Input, "origins")), options.context.nominal_types);

        const snapshot = (rule.executeIn(allocator, &.{
            .table = &table,
            .modules = &natives,
            .origins = &origins,
            .names = options.context.nominal_types.names,
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        }) orelse return error.InvalidSourceGraph;

        self.types.items = zx.columns.storage.adopt(ir.TypeStorage, snapshot.types);
        self.native_modules = zx.columns.storage.adopt(ir.NativeModuleStorage, snapshot.modules);
        self.types.origins.items = zx.columns.storage.adopt(Origins.Storage, snapshot.origins);
    } else {
        self.types.items = try frontend.type_table.storage(allocator, types);
        self.native_modules = try frontend.native_context.storage(allocator, options.context.native_modules);

        self.types.origins.seed(self.types.items.view(), options.context.nominal_types) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return error.InvalidSourceGraph;
        };
    }

    self.finished = try Finished.init(allocator, graph.modules.len);

    const functions = signatures.functions;

    try self.functions.reserve(allocator, functions.count());

    inline for (@typeInfo(ir.FunctionStorage).@"struct".field_names) |name| {
        @field(self.functions, name).appendSliceAssumeCapacity(@field(functions, name));
    }

    return self;
}

pub fn destination(self: *Self) frontend.project.artifact.program_link.Destination {
    return .{ .allocator = self.allocator, .temporary = self.scratch.allocator(), .types = &self.types, .functions = &self.functions, .native_modules = &self.native_modules };
}

pub fn verifiedFunctions(self: *const Self) ir.FunctionTable {
    return self.functions.view().prefix(self.verified);
}

pub fn signature(self: *const Self, index: usize) ?frontend.project.signature_project.Module {
    const row = @import("../signatures.zig").SignatureIndex.indexAt(self.signature_indices, index) orelse return null;

    return self.signatures.modules[row];
}

pub fn fail(self: *Self, location: rx.ast.Location, message: []const u8) Error {
    self.issue = .{ .path = self.graph.modules.items(.path)[self.owner], .location = location, .code = "module", .message = try self.allocator.dupe(u8, message) };

    return error.InvalidSourceGraph;
}

pub fn openEntry(state: *Self, output: *Module.Contract) Entry {
    const index = state.graph.entry;
    state.owner = index;

    return .{ .state = state, .output = output, .table = state.functions.view(), .loaded = state.finished.get(index) };
}

pub const Entry = struct {
    state: *Self,
    output: *Module.Contract,
    table: ir.FunctionTable,
    loaded: ?*const Source.Surface,
    pub fn installSeed(frame: *const Entry, exports: bool) Error!void {
        if (frame.loaded == null) return frame.reject("entry source module was not compiled");

        const table = frame.table;
        const count = table.count();
        const id = frame.state.finished.function(frame.state.owner) orelse return frame.installType(count);
        const row = @backingInt(id);

        if (row >= count) return frame.reject("resolved function is outside the shared function table");

        const source_is_rx = frame.state.graph.sources.at(frame.state.owner) == .rx;
        const members = frame.loaded.?.members.len != 0;
        const visible = if (source_is_rx and !exports and !members) row else count;
        const entry = if (row < visible and table.native_modules[row] == null) id else null;

        try frame.installFunction(id, visible, entry);
    }
    pub fn installType(self: *const Entry, visible: usize) void {
        const state = self.state;
        const loaded = self.loaded.?;

        var program: ir.Program = .{
            .file_name = state.graph.modules.items(.path)[state.owner],
            .types = state.types.items.view(),
            .input_type = loaded.input_type,
            .output_type = loaded.output_type,
            .symbols = .{},
            .expressions = .{},
            .body = .{},
            .functions = self.table.prefix(visible),
            .native_modules = state.native_modules.view(),
            .type_only = true,
        };

        self.install(&program, null);
    }
    pub fn installFunction(self: *const Entry, id: ir.FunctionId, visible: usize, entry: ?ir.FunctionId) std.mem.Allocator.Error!void {
        const state = self.state;

        var program = try programView(
            state.allocator,
            self.table.get(id),
            id,
            self.table.prefix(visible),
            state.types.items.view(),
            state.native_modules.view(),
        );

        self.install(&program, entry);
    }
    fn install(self: *const Entry, program: *ir.Program, entry: ?ir.FunctionId) void {
        const state = self.state;
        const loaded = self.loaded.?;

        program.exports = loaded.exports;
        program.constant_exports = loaded.constant_exports;

        self.output.* = .{
            .program = program.*,
            .types = program.types,
            .native_modules = program.native_modules,
            .nominal_types = state.types.origins.items.view(),
            .input_type = program.input_type,
            .output_type = program.output_type,
            .entry_function = entry,
            .public_functions = loaded.members,
            .store_initializers = state.initializers.items,
            .calls = &.{},
            .result = null,
        };
    }
    pub fn reject(self: *const Entry, message: []const u8) Error {
        return self.state.fail(.{ .offset = 0, .line = 1, .column = 1 }, message);
    }
};

pub fn historySurfaces(comptime Target: type, current: *const Finished, previous: *const Finished, row: usize, sides: *[2]std.meta.Child(@FieldType(Target, "left"))) ?Target {
    const left = current.get(row) orelse return null;
    const right = previous.get(row) orelse return null;
    const Surface = @TypeOf(left.*);
    const Layout = std.meta.Child(@FieldType(Target, "layout"));
    const Export = std.meta.Elem(@FieldType(Surface, "exports"));
    const Constant = std.meta.Elem(@FieldType(Surface, "constant_exports"));
    const Initializer = std.meta.Elem(@FieldType(Surface, "store_initializers"));
    const Member = std.meta.Elem(@FieldType(Surface, "members"));
    const Initializers = std.meta.Child(@FieldType(Target, "initializers"));

    sides.* = .{
        .{ .bytes = std.mem.asBytes(left), .function = current.functions[row] },
        .{ .bytes = std.mem.asBytes(right), .function = previous.functions[row] },
    };

    return .{
        .left = &sides[0],
        .right = &sides[1],
        .layout = &comptime Layout{
            .input_type = @offsetOf(Surface, "input_type"), .output_type = @offsetOf(Surface, "output_type"),
            .exports = &.{ .offset = @offsetOf(Surface, "exports"), .width = @sizeOf(Export), .id = @offsetOf(Export, "type_id"), .name = @offsetOf(Export, "name") },
            .constants = &.{ .offset = @offsetOf(Surface, "constant_exports"), .width = @sizeOf(Constant), .type_id = @offsetOf(Constant, "type_id"), .name = @offsetOf(Constant, "name"), .value = @offsetOf(Constant, "value") },
            .initializers = &.{ .offset = @offsetOf(Surface, "store_initializers"), .width = @sizeOf(Initializer) },
            .members = &.{
                .offset = @offsetOf(Surface, "members"),
                .width = @sizeOf(Member),
                .namespace = @offsetOf(Member, "namespace"),
                .name = @offsetOf(Member, "name"),
                .id = @offsetOf(Member, "id"),
                .input_type = @offsetOf(Member, "input_type"),
                .output_type = @offsetOf(Member, "output_type"),
                .intrinsic = @offsetOf(Member, "intrinsic"),
            },
        },
        .initializers = &comptime Initializers{
            .stride = @sizeOf(Initializer),
            .identity_offset = @offsetOf(Initializer, "identity"),
            .function_id = @offsetOf(Initializer, "function"),
            .schema_version = @offsetOf(Initializer, "schema_version"),
            .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
        },
    };
}

pub fn programView(allocator: std.mem.Allocator, function: ir.Function, id: ir.FunctionId, functions: ir.FunctionTable, types: ir.TypeTable, native_modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.Program {
    var program = ir.Program{
        .file_name = function.file_name,
        .types = types,
        .input_type = function.input_type,
        .output_type = function.output_type,
        .output_ownership = function.output_ownership,
        .symbols = function.symbols,
        .expressions = function.expressions,
        .body = function.body,
        .contracts = function.contracts,
        .stores = function.stores,
        .store_mode = function.store_mode,
        .functions = functions,
        .native_modules = native_modules,
    };

    if (function.external != null) try @import("frontend").writeExternalEntry(allocator, &program, id);

    return program;
}

const Compiled = frontend.project.compiled;
const Edge = @import("../source_graph/model.zig").Edge;

pub fn loadLibrary(state: *@This(), external: Compiled.Target, location: rx.ast.Location, source: []const u8) Error!Compiled.Export {
    const exported = Compiled.imports.load(state.allocator, &state.options, external, .{
        .types = &state.types.items,
        .origins = &state.types.origins,
        .functions = &state.functions,
        .native_modules = &state.native_modules,
    }, &state.libraries, &state.initializers) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return state.fail(Edge.locatePosition(location, source), Compiled.imports.message(err));
    };

    return exported.*;
}

pub const Finished = struct {
    const Rows = @This();
    const Surface = Source.Surface;
    pub const Destination = struct { value: Source.Output, present: ?*bool = null };
    const Row = struct { surface: Surface, function: ?u32, present: bool };

    surfaces: []Surface = &.{},
    functions: []?u32 = &.{},
    present: []bool = &.{},
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Rows {
        var storage: std.MultiArrayList(Row) = .empty;

        try storage.setCapacity(allocator, count);

        storage.len = count;

        const slice = storage.slice();
        const present = slice.items(.present);

        @memset(present, false);

        return .{ .surfaces = slice.items(.surface), .functions = slice.items(.function), .present = present };
    }

    pub fn get(self: Rows, index: usize) ?*const Surface {
        return if (self.present[index]) self.getAssumePresent(index) else null;
    }
    pub fn getAssumePresent(self: Rows, index: usize) *const Surface {
        std.debug.assert(self.present[index]);

        return &self.surfaces[index];
    }
    pub fn function(self: Rows, index: usize) ?ir.FunctionId {
        return if (self.functions[index]) |id| @fromBackingInt(id) else null;
    }
    pub fn namedFunction(self: Rows, index: usize, name: []const u8) ?ir.FunctionId {
        if (!self.present[index]) return null;

        return @import("../../call.zig").named.memberId(self.surfaces[index].members, name);
    }

    pub fn destination(self: Rows, index: usize) Destination {
        return .{
            .value = .{ .surface = &self.surfaces[index], .function = &self.functions[index] },
            .present = &self.present[index],
        };
    }
};
