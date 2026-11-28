const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const watch = @import("watch_inputs");
const resources = compiler.project.resources;
const Registration = watch.observation.registration.Context;
const abi = @import("cli_abi").layouts.@"zig:source_loader_host";
const TemplateFile = @import("cli_abi").native.@"zig:source_loader_host".TemplateFile;
const rule = @import("cli_source").load_source_template;
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn prepare(io: std.Io, allocator: std.mem.Allocator, source: compiler.project.Source, project: compiler.project.Options, inputs: ?*watch.Inputs) !compiler.project.Source {
    var reporter: zx.Reporter = .{};

    const references = resources.references(allocator, source.source, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return source;
    };

    if (references.len == 0) return source;

    const roots = try allocator.alloc([]const u8, project.package_scopes.len);
    const values = try allocator.alloc(abi.TemplateReference, references.len);
    const spans = try allocator.alloc(abi.TemplateSpan, references.len);
    const views = try allocator.alloc(*const abi.TemplateReference, references.len);

    for (project.package_scopes, roots) |scope, *root| root.* = scope.root;

    for (references, values, spans, views) |ref, *value, *span, *view| {
        span.* = .{ .start = ref.span.start, .end = ref.span.end };
        value.* = .{ .span = span, .path = ref.path };
        view.* = value;
    }

    var registration: Registration = if (inputs) |observed| .{ .inputs = observed } else undefined;
    const reference = &registration;
    var loaded: StoreState = &.{ .paths = &.{}, .files = &.{} };
    var host: StoreHost = .{ .store_0 = &loaded };

    const outcome = rule.executeIn(allocator, &.{
        .request = &.{ .source = source.source, .root = project.root_dir, .path = source.path, .roots = roots, .references = views },
        .registration = if (inputs != null) @ptrCast(&reference) else null,
    }, &host, io) catch |err| return if (err == error.ObservationFailure) registration.failure.? else err;

    if (outcome.expanded) |expanded| {
        const origins = try allocator.alloc(resources.Origin, expanded.origins.len);

        for (expanded.origins, origins) |origin, *row| {
            row.* = .{
                .path = origin.path,
                .source = origin.source,
                .expanded = .{ .start = @intCast(origin.expanded.start), .end = @intCast(origin.expanded.end) },
                .reference = .{ .start = @intCast(origin.reference.start), .end = @intCast(origin.reference.end) },
            };
        }

        return .{ .path = source.path, .source = expanded.source, .original = source.source, .template_origins = origins };
    }

    var original = source;
    original.templates = try templateFiles(allocator, outcome.files);

    return original;
}

pub fn expandSourceTemplate(allocator: std.mem.Allocator, request: *const abi.TemplateRequest, files: []const TemplateFile) std.mem.Allocator.Error!*const abi.TemplateOutput {
    const output = try allocator.create(abi.TemplateOutput);
    const references = try allocator.alloc(resources.Reference, request.references.len);
    const scopes = try allocator.alloc(compiler.project.PackageScope, request.roots.len);

    defer allocator.free(references);
    defer allocator.free(scopes);

    for (request.references, references) |ref, *row| {
        row.* = .{ .path = ref.path, .span = .{ .start = @intCast(ref.span.start), .end = @intCast(ref.span.end) } };
    }

    for (request.roots, scopes) |root, *scope| scope.* = .{ .root = root, .packages = &.{} };

    const templates = try templateFiles(allocator, files);

    defer allocator.free(templates);

    const source: compiler.project.Source = .{ .path = request.path, .source = request.source, .templates = templates };
    var reporter: zx.Reporter = .{};

    const expanded = resources.expandReferences(allocator, source, references, .{
        .root_dir = request.root,
        .entry = request.path,
        .package_scopes = scopes,
    }, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        output.* = .{ .expanded = null, .files = files };

        return output;
    };

    const origins = try allocator.alloc(abi.TemplateOrigin, expanded.template_origins.len);
    const spans = try allocator.alloc([2]abi.TemplateSpan, origins.len);
    const views = try allocator.alloc(*const abi.TemplateOrigin, origins.len);

    for (expanded.template_origins, origins, spans, views) |origin, *row, *span, *view| {
        span.* = .{
            .{ .start = origin.expanded.start, .end = origin.expanded.end },
            .{ .start = origin.reference.start, .end = origin.reference.end },
        };

        row.* = .{ .path = origin.path, .source = origin.source, .expanded = &span[0], .reference = &span[1] };
        view.* = row;
    }

    const value = try allocator.create(abi.ExpandedTemplate);

    value.* = .{ .source = expanded.source, .origins = views };
    output.* = .{ .expanded = value, .files = files };

    return output;
}

fn templateFiles(allocator: std.mem.Allocator, files: []const TemplateFile) std.mem.Allocator.Error![]const compiler.project.Resource {
    const templates = try allocator.alloc(compiler.project.Resource, files.len);

    for (templates, files) |*target, file| {
        target.* = .{ .path = file.path, .source = file.source };
    }

    return templates;
}
