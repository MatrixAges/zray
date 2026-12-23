const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const target = @import("call/target.zig");

pub const Options = struct {
    owner: []const u8,
    module: rx.ast.Node,
    sources: []const frontend.project.Source,
    stores: []const rx.ModuleSource = &.{},
    project: frontend.project.Options = .{ .entry = "" },
};

pub const Call = struct {
    function_id: ?zx.ir.FunctionId = null,
    store_initializers: @FieldType(frontend.AnalysisResult, "store_initializers") = &.{},
    getters: []const @import("store.zig").Binding = &.{},
    callee: zx.ir.Program,
    callee_suffix: ?*const zx.ir.FunctionTable = null,
    argument: zx.ir.Program,
    input_omitted: bool = false,
    loop: ?Loop = null,
    out: ?[]const u8,
    pub const Loop = union(enum) {
        field: u32,
        predicate: *const zx.ir.Program,
    };
};

pub const Contract = struct {
    entry_function: ?zx.ir.FunctionId = null,
    public_functions: []const frontend.project.FunctionImport = &.{},
    exports: []const frontend.project.compiled.Export = &.{},
    store_initializers: @FieldType(frontend.AnalysisResult, "store_initializers") = &.{},
    store_definitions: []const @import("store.zig").Definition = &.{},
    local_refs: []const @import("app_state.zig").StateRef = &.{},
    local_states: []const @import("store.zig").Object = &.{},
    provider_bindings: []const @import("frontend").project.test_tier.ProviderBinding = &.{},
    program: zx.ir.Program,
    function_suffix: zx.ir.FunctionTable = .{},
    types: zx.ir.TypeTable,
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    input_type: zx.ir.TypeId,
    output_type: zx.ir.TypeId,
    calls: []const Call,
    result: ?zx.ir.Program,
    native_modules: zx.ir.NativeModuleTable,
    analyzed_rx_modules: usize = 0,
};

pub const Value = union(enum) { contract: Contract, diagnostic: target.Diagnostic };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub const Binding = frontend.expressions.Binding;
pub const Bindings = frontend.expressions.BindingColumns;

pub fn infer(allocator: std.mem.Allocator, options: Options) rx.HostError!Result {
    const sources = [_]rx.ModuleSource{.{ .path = options.owner, .node = options.module }};

    return @import("project.zig").infer(allocator, .{ .entry = options.owner, .modules = &sources, .stores = options.stores, .sources = options.sources, .project = options.project });
}

pub fn locate(node: rx.ast.Node, offset: usize) ?rx.ast.Location {
    return SourceMap.locateNode(node, offset);
}

pub const SourceMap = struct {
    const Self = @This();
    pub const Origin = struct { source_index: usize, path: []const u8, location: rx.ast.Location };
    sources: []const rx.ModuleSource,
    ends: []const u64,
    pub fn init(allocator: std.mem.Allocator, sources: []const rx.ModuleSource) error{ OutOfMemory, InternalOverflow, SourceTooLarge }!Self {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxSourceMapExtent", "rx_source_map_extent");
        const LayoutField = @FieldType(rule.ValueInput, "layout");
        const layout_val = comptime rx.astLayout(zx.facade.DerefOne(LayoutField));
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temp = scratch.allocator();
        const roots = try temp.alloc([]const u8, sources.len);
        const known = try temp.alloc(?u64, sources.len);

        for (sources, roots, known) |*source, *root, *ext| {
            root.* = std.mem.asBytes(&source.node);
            ext.* = if (source.indexedExtent()) |v| @intCast(v) else null;
        }

        const out = rule.executeCanonical(temp, .{
            .roots = roots,
            .known_extents = known,
            .layout = layout_val,
            .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
            .max_offset = std.math.maxInt(usize),
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (out.overflow) return error.SourceTooLarge;

        return .{ .sources = sources, .ends = try allocator.dupe(u64, out.ends) };
    }
    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        allocator.free(self.ends);
    }

    pub fn base(self: Self, source_index: usize) usize {
        return if (source_index == 0) 0 else @intCast(self.ends[source_index - 1]);
    }

    pub fn find(self: Self, offset: usize) ?Origin {
        const index = self.moduleAt(offset);

        if (index == self.ends.len) return null;

        const source = self.sources[index];

        return .{ .source_index = index, .path = source.path, .location = locateSource(source, offset - self.base(index)) };
    }
    fn moduleAt(self: Self, offset: usize) usize {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return @intCast(zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxSourceModule", "rx_source_module").executeCanonical(scratch.allocator(), .{
            .ends = self.ends,
            .offset = offset,
        }) catch unreachable);
    }

    pub fn locateSource(source: rx.ModuleSource, offset: usize) rx.ast.Location {
        if (source.indexedPositions()) |positions| {
            if (positions.attributeAt(offset)) |attribute| return rx.rawAttributeLocation(attribute.raw_value.?, attribute.value_location, offset, false);
            if (offset == source.node.location.offset) return source.node.location;

            return locateIn(source.node, offset, true) orelse source.node.location;
        }

        return locateIn(source.node, offset, false) orelse source.node.location;
    }
    pub fn locateNode(node: rx.ast.Node, offset: usize) ?rx.ast.Location {
        return locateIn(node, offset, false);
    }

    fn locateIn(node: rx.ast.Node, offset: usize, tag_only: bool) ?rx.ast.Location {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxSourceMapLocate", "rx_source_map_locate");
        const LayoutField = @FieldType(rule.ValueInput, "layout");
        const layout_val = comptime rx.astLayout(zx.facade.DerefOne(LayoutField));
        var buffer: [4096]u8 = undefined;
        const backing_allocator = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
        var backing = std.heap.BufferFirstAllocator.init(&buffer, backing_allocator);
        var arena = std.heap.ArenaAllocator.init(backing.allocator());

        defer arena.deinit();

        const hit = rule.executeCanonical(arena.allocator(), .{
            .root = std.mem.asBytes(&node),
            .offset = offset,
            .layout = layout_val,
            .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
            .tag_only = tag_only,
        }) catch unreachable;

        if (hit.raw_value) |raw| return rx.rawAttributeLocation(raw, @as(*const rx.ast.Location, @ptrCast(@alignCast(hit.value_location.?.ptr))).*, offset, false);

        return if (hit.location) |loc| @as(*const rx.ast.Location, @ptrCast(@alignCast(loc.ptr))).* else null;
    }
};
