const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Prepared = @import("prepare.zig");
const SourceMap = @import("../module.zig").SourceMap;
const Source = PortSource;

pub const Ports = struct {
    owners: []const u64 = &.{},
    types: []const zx.ir.TypeId = &.{},
};

pub fn resolve(temporary: std.mem.Allocator, types_table: *frontend.types, reporter: *zx.Reporter, err_alloc: std.mem.Allocator, modules: []const Prepared.Module, source_map: SourceMap) zx.Error!Ports {
    var source = Source{ .allocator = temporary };

    try source.collect(modules);

    const owners = source.owners;

    if (owners.len == 0) return .{};

    var parsed = try frontend.parseModule(temporary, source.text, modules[@intCast(owners[0])].source.path);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return reporter.fail(issue.code, source.span(source_map, issue.span.start), try err_alloc.dupe(u8, issue.message));

    const indexed = parsed.indexed;
    const admission = validateIndexed(indexed.source, indexed.output, source.names, null);

    if (!admission.valid or admission.mismatch != null) return reporter.fail(.syntax, source.span(source_map, 0), "Args declarations must contain only ZX types");

    return resolveIndexed(types_table, reporter, err_alloc, temporary, modules, &source, source_map, indexed.source, indexed.output);
}

fn resolveIndexed(types_table: *frontend.types, reporter: *zx.Reporter, err_alloc: std.mem.Allocator, scratch_alloc: std.mem.Allocator, modules: []const Prepared.Module, source: *const Source, source_map: SourceMap, text: []const u8, output: anytype) zx.Error!Ports {
    const owners = source.owners;
    const types = try source.allocator.alloc(zx.ir.TypeId, owners.len);
    comptime _ = zx.memory.borrowNamedRows("type_id", @as([]const zx.ir.Export, &.{}));
    const imports = zx.memory.borrowReadColumn([]const zx.ir.Export, "type_imports", modules);
    var scratch = std.heap.ArenaAllocator.init(scratch_alloc);

    defer scratch.deinit();

    const request: frontend.type_batch.Request = .{
        .allocator = types_table.allocator,
        .target = &types_table.items,
        .ids = types,
        .resolved = &types_table.resolved,
        .grouping = .{ .owners = owners, .imports = &imports },
    };

    if (try frontend.type_batch.resolve(&scratch, request, text, output)) |issue| return reporter.fail(issue.code, source.span(source_map, issue.span.start), try err_alloc.dupe(u8, issue.message));

    return .{ .owners = owners, .types = types };
}

const validation = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsValidate", "rx_args_validate");
const ValidationInput = validation.ValueInput;
const NamesField = @FieldType(ValidationInput, "names");
const Names = zx.facade.DerefOne(NamesField);

pub const Admission = struct { valid: bool, mismatch: ?usize };

pub fn validateIndexed(text: []const u8, output: anytype, expected: []const []const u8, ends: ?[]const u64) Admission {
    const names: Names = .{
        .text = text,
        .expected = expected,
        .declarations = zx.columns.slice(@FieldType(Names, "declarations"), output.declarations),
        .ends = ends,
    };

    const input: ValidationInput = .{
        .has_imports = output.imports.len != 0,
        .has_constants = output.constants.len != 0,
        .has_contracts = output.contracts.len != 0,
        .has_body = output.body != null,
        .has_store = output.has_store,
        .names = names,
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = zx.columns.invoke(validation.executeCanonical, scratch.allocator(), &input) catch unreachable;

    return .{ .valid = result.valid, .mismatch = if (result.mismatch) |row| @intCast(row) else null };
}

const PortSource = struct {
    const Flow = @import("flow.zig");
    const Self = @This();
    const assemble = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsSource", "rx_args_source");
    const Output = assemble.ValueOutput;

    allocator: std.mem.Allocator,
    text: []const u8 = &.{},
    owners: []const u64 = &.{},
    expressions: []const []const u8 = &.{},
    origins: @FieldType(Output, "origins") = &.{},
    names: []const []const u8 = &.{},
    ends: []const u64 = &.{},
    pub fn collect(self: *Self, modules: []const Prepared.Module) std.mem.Allocator.Error!void {
        const Input = assemble.ValueInput;
        const LayoutField = @FieldType(Input, "layout");
        const Layout = zx.facade.DerefOne(LayoutField);
        const layout_val = comptime rx.astLayout(Layout);
        const children = zx.memory.borrowSliceColumn(&.{ "source", "node", "children" }, modules);

        const input: Input = .{
            .children = zx.columns.pointer(@FieldType(Input, "children"), &children),
            .layout = layout_val,
        };

        const result = zx.columns.invoke(assemble.executeCanonical, self.allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        self.text = result.text;
        self.owners = result.owners;
        self.expressions = result.expressions;
        self.origins = result.origins;
        self.names = result.names;
        self.ends = result.ends;
    }
    pub fn span(self: Self, source_map: SourceMap, offset: usize) zx.Span {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const selected = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsLocation", "rx_args_location").executeCanonical(scratch.allocator(), .{
            .expressions = self.expressions,
            .ends = self.ends,
            .offset = offset,
        }) catch unreachable;

        const index: usize = @intCast(selected.entry);
        const origin = self.origins[index];
        const attribute = Flow.borrow(rx.ast.Attribute, origin.attribute);

        const location = if (selected.relative) |relative|
            rx.attributeLocation(attribute.*, @intCast(relative)) orelse attribute.value_location
        else
            Flow.borrow(rx.ast.Location, origin.location).*;

        const start = source_map.base(@intCast(self.owners[index])) + location.offset;

        return .{ .start = start, .end = start };
    }
};
