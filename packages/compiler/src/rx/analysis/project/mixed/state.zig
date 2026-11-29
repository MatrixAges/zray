const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const Module = @import("../../module.zig");
const Source = frontend.project.artifact.source_link;
const ir = @import("zx").ir;
const target = @import("../../call/target.zig");
const SourceGraph = @import("../source_graph.zig").Graph;
const columns = @import("../history/columns.zig");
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

    const opening: Opening = .{ .state = &self, .types = &types };

    if (comptime generated) {
        const rule = @import("generated_rx_open_mixed_state");
        const Command = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

        const Host = struct {
            opening: *const Opening,
            store_0: *Command,
            pub fn commit(host: *@This(), pending: rule.zx_pending) Error!void {
                const command = pending.store_0 orelse return;
                const state = host.opening;

                switch (command.step) {
                    .Types => try state.installTypes(),
                    .Natives => try state.installNatives(),
                    .Results => try state.openResults(),
                    .Origins => try state.installOrigins(),
                    .Signatures => try state.installSignatures(command.signatures.?),
                }
            }
        };

        const initial: std.meta.Child(Command) = .{ .step = .Types, .signatures = null };
        var command: Command = &initial;
        var host: Host = .{ .opening = &opening, .store_0 = &command };
        var temporary = std.heap.ArenaAllocator.init(backing);

        defer temporary.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, temporary.allocator());
        const count = @typeInfo(ir.FunctionStorage).@"struct".field_names.len;
        const lengths: [count]u64 = @splat(signatures.functions.count());

        rule.executeIn(scratch.allocator(), &.{ .lengths = &lengths }, &host) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => error.OutOfMemory,
            error.InvalidSourceGraph => error.InvalidSourceGraph,
            else => unreachable,
        };
    } else {
        try opening.installTypes();
        try opening.installNatives();
        try opening.openResults();
        try opening.installOrigins();
        try opening.installSignaturesSeed();
    }

    return self;
}

const Opening = struct {
    state: *Self,
    types: *const ir.TypeTable,
    fn installTypes(self: *const Opening) std.mem.Allocator.Error!void {
        self.state.types.items = try frontend.type_table.storage(self.state.allocator, self.types.*);
    }
    fn installNatives(self: *const Opening) std.mem.Allocator.Error!void {
        self.state.native_modules = try frontend.native_context.storage(self.state.allocator, self.state.options.context.native_modules);
    }

    fn openResults(self: *const Opening) std.mem.Allocator.Error!void {
        self.state.finished = try Finished.init(self.state.allocator, self.state.graph.modules.len);
    }

    fn installOrigins(self: *const Opening) Error!void {
        const state = self.state;

        state.types.origins.seed(state.types.items.view(), state.options.context.nominal_types) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return error.InvalidSourceGraph;
        };
    }
    fn installSignatures(self: *const Opening, ranges: anytype) std.mem.Allocator.Error!void {
        if (ranges.len == 0) return;

        const state = self.state;
        const count = @typeInfo(ir.FunctionStorage).@"struct".field_names.len;
        var transfers: [count]@import("zx").memory.column_transfer.Column = undefined;

        columns.bindTransfers(&transfers, &state.functions, state.signatures.functions);

        for (ranges) |range| {
            _ = try transfers[@intCast(range.column)].reserve(state.allocator, @intCast(range.count));
        }

        for (ranges) |range| {
            transfers[@intCast(range.column)].appendBorrowed(0, @intCast(range.count));
        }
    }
    fn installSignaturesSeed(self: *const Opening) std.mem.Allocator.Error!void {
        // The signature descriptors already belong to the result or retained history.
        const state = self.state;
        const lengths = columns.Lengths(ir.FunctionStorage);
        const functions = state.signatures.functions;

        try columns.transplantSeed(state.allocator, .{.{
            .storage = &state.functions,
            .source = functions,
            .start = @as(lengths, @splat(0)),
            .end = @as(lengths, @splat(functions.count())),
        }});
    }
};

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
    pub fn retain(self: Rows, earlier: Rows, index: usize) void {
        const present = earlier.present[index];

        if (present) {
            self.surfaces[index] = earlier.surfaces[index];
            self.functions[index] = earlier.functions[index];
        }

        self.present[index] = present;
    }
};
