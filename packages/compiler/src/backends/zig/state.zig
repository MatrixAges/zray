const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const modules = @import("modules.zig");
const names = @import("genz").zx.names;
const Cache = @import("cache.zig");
const InitializerView = modules.InitializerView;
const generating = @import("genz").zx.state;

pub const Options = struct { analysis: *const frontend.AnalysisResult, cache: ?*Cache = null };
pub const Error = names.Error || error{ InvalidAnalysis, MissingInitializer, InvalidInitializer, DuplicateState };

pub fn append(bundle: *modules.Bundle, options: Options) Error!void {
    if (comptime !@import("parser_options").generated_parser) return @import("state_seed.zig").append(bundle, .{ .analysis = options.analysis, .cache = options.cache });

    var scratch = std.heap.ArenaAllocator.init(bundle.arena.child_allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();

    if (!try available(temporary, bundle, options.analysis)) return;

    const program = options.analysis.value.ir;
    const allocator = bundle.arena.allocator();
    const shared = try names.create(allocator, bundle.arena.child_allocator, program, options.analysis.nominal_types);
    const independent = try frontend.storesOwnValues(bundle.arena.child_allocator, program);
    const entry = @import("generated_state_bindings");
    const Input = std.meta.Child(entry.Input);
    const Stores = std.meta.Child(@FieldType(Input, "stores"));
    const Initializers = std.meta.Child(@FieldType(Input, "initializers"));
    const stores = zx.columns.borrow(Stores, &program.stores);
    const initializers = InitializerView.init(bundle.store_initializers);

    const input: Input = .{
        .stores = &stores,
        .type_names = shared.types,
        .initializers = &initializers.input(Initializers),
        .has_requirements = bundle.requirements != null,
    };

    const plan = zx.columns.invoke(entry.executeValue, allocator, &input) catch |err| return failure(err);

    switch (plan.status) {
        .Ready => {},
        .MissingInitializer => return error.MissingInitializer,
        .InvalidInitializer => return error.InvalidInitializer,
        .InvalidAnalysis => return error.InvalidAnalysis,
        else => unreachable,
    }

    var publication = Publication{
        .bundle = bundle,
        .temporary = temporary,
        .imports = plan.imports,
        .writable = program.stores.writable,
        .independent = independent,
        .requirements = bundle.requirements.?,
        .cache = options.cache,
    };

    try publication.run();
}

fn available(allocator: std.mem.Allocator, bundle: *const modules.Bundle, analysis: *const frontend.AnalysisResult) Error!bool {
    const entry = @import("generated_state_available");
    const valid_ir = analysis.value == .ir;
    const count = if (valid_ir) analysis.value.ir.stores.count() else 0;
    const Parameter = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
    const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;

    const input: Input = .{
        .valid_ir = valid_ir,
        .store_count = count,
        .modules = zx.columns.slice(@FieldType(Input, "modules"), bundle.modules),
    };

    const status = entry.executeValue(allocator, if (comptime @typeInfo(Parameter) == .pointer) &input else input) catch |err| return failure(err);

    return switch (status) {
        .Ready => true,
        .NoChange => false,
        .InvalidAnalysis => error.InvalidAnalysis,
        .DuplicateState => error.DuplicateState,
        else => unreachable,
    };
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}

const Publication = struct {
    const Self = @This();
    bundle: *modules.Bundle,
    temporary: std.mem.Allocator,
    imports: []const []const u8,
    writable: []const bool,
    independent: bool,
    requirements: generating.Requirements,
    cache: ?*Cache,
    pub fn run(self: *Self) std.mem.Allocator.Error!void {
        const entry = @import("generated_publish_state");
        const Input = std.meta.Child(entry.Input);
        const Lookup = std.meta.Child(@typeInfo(@FieldType(Input, "lookup")).optional.child);

        var input: Input = .{
            .name = @import("generated_state_constants").@"zx.constants".state_name,
            .key = &.{
                .imports = self.imports,
                .writable = self.writable,
                .independent = self.independent,
                .io = self.requirements.io,
                .process = self.requirements.process,
            },
            .cached = self.cache != null,
            .lookup = null,
        };

        var publication = entry.executeIn(self.temporary, &input) catch |err| return failure(err);

        if (publication.action == .Lookup) {
            const key = publication.cache_key.?;

            const lookup: Lookup = .{
                .key = key,
                .source = try self.cache.?.get(publication.name, key[0..32].*),
            };

            input.lookup = &lookup;
            publication = entry.executeIn(self.temporary, &input) catch |err| return failure(err);
        }

        const allocator = self.bundle.arena.allocator();

        const source = switch (publication.action) {
            .Lookup => unreachable,
            .Reuse => try allocator.dupe(u8, publication.source.?),
            .Render => try self.render(allocator, publication.render_imports.?),
        };

        if (publication.cache_key) |key| {
            const cache = self.cache.?;
            cache.generated += 1;

            try cache.put(publication.name, key[0..32].*, source);
        }

        try self.appendFile(.{ .name = publication.name, .source = source, .imports = publication.imports });
    }
    fn render(self: *const Self, allocator: std.mem.Allocator, render_names: []const []const u8) std.mem.Allocator.Error![]const u8 {
        if (comptime generating.generated) {
            const columns = generating.ObjectColumns.fromBindings(render_names, self.writable, self.independent);

            return generating.renderColumns(allocator, columns, self.requirements, true);
        }

        const objects = try createObjects(self.temporary, render_names, self.writable, self.independent);

        return generating.renderWithCapabilities(allocator, objects, self.requirements);
    }
    fn appendFile(self: *Self, file: modules.File) std.mem.Allocator.Error!void {
        const bundle = self.bundle;
        const old = bundle.modules;
        const files = try bundle.arena.allocator().alloc(modules.File, old.len + 1);

        @memcpy(files[0..old.len], old);

        files[old.len] = file;
        bundle.modules = files;
        bundle.state_module = file.name;
    }
};

pub fn createObjects(allocator: std.mem.Allocator, module_names: []const []const u8, writable: []const bool, independent: bool) std.mem.Allocator.Error![]const generating.Object {
    const rule = @import("generated_state_objects");
    var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());

    defer scratch.deinit();

    const input: std.meta.Child(rule.Input) = .{
        .modules = module_names,
        .writable = writable,
        .independent = independent,
    };

    const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const objects = try allocator.alloc(generating.Object, result.len);

    for (result, objects) |item, *slot| {
        slot.* = .{
            .module_name = item.module_name,
            .writable = item.writable,
            .independent = item.independent,
        };
    }

    return objects;
}
