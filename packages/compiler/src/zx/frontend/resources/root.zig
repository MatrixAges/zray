const std = @import("std");
const zx = @import("zx");
const project = @import("../../modules/project.zig");
const materialize = @import("../parse.zig").NativeTree.materialize;
pub const Reference = struct { span: zx.Span, path: []const u8 };
pub const Origin = struct { expanded: zx.Span, reference: zx.Span, path: []const u8, source: []const u8 };
pub const Location = struct { path: []const u8, source: []const u8, offset: usize, reference: ?zx.Span = null };

pub fn references(allocator: std.mem.Allocator, source: []const u8, reporter: *zx.Reporter) zx.Error![]const Reference {
    const diagnostics = @import("../parse.zig").Diagnostics;

    const output = zx.facade.Operation(@import("generated_parser"), "ResourceReferences", "resource_references").executeCanonical(allocator, source) catch |err| {
        const issue = try diagnostics.generatedFailure(allocator, "resource scanner", err);

        return reporter.fail(issue.code, issue.span, issue.message);
    };

    if (output.diagnostic) |finding| {
        const issue = diagnostics.borrow(finding);

        return reporter.fail(issue.code, issue.span, issue.message);
    }

    return materialize(.{ .allocator = allocator }, []const Reference, output.references);
}

pub fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: Reference, options: project.Options, reporter: *zx.Reporter) zx.Error![]const u8 {
    return Indexed.resolve(allocator, owner, reference, options, reporter);
}

const Indexed = struct {
    fn ptrOrVal(comptime T: type, value: anytype) T {
        return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
    }
    fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: Reference, options: project.Options, reporter: *zx.Reporter) zx.Error![]const u8 {
        const roots = zx.memory.borrowTextColumn("root", options.package_scopes);
        const rule = zx.facade.Operation(@import("generated_parser"), "ResourceResolve", "resource_resolve");
        const ResolveInput = rule.ValueInput;
        const RootsView = zx.facade.DerefOne(@FieldType(ResolveInput, "roots"));
        const roots_view: RootsView = .{ .items = zx.columns.pointer(@FieldType(RootsView, "items"), &roots), .length = roots.count };

        const target = rule.executeCanonical(allocator, .{
            .roots = ptrOrVal(@FieldType(ResolveInput, "roots"), &roots_view),
            .root = options.root_dir,
            .owner = owner,
            .reference = reference.path,
            .windows = @import("builtin").os.tag == .windows,
        }) catch |err| return expansionError(err);

        if (target.issue) |message| return reporter.fail(.module, reference.span, message);

        return target.path;
    }
    fn expand(allocator: std.mem.Allocator, source: project.Source, refs: ?[]const Reference, options: project.Options, reporter: *zx.Reporter) zx.Error!project.Source {
        const output = try batch(allocator, @as([]const project.Source, (&source)[0..1]), options, refs);

        if (output.failure) |failure| {
            const issue = @import("../parse.zig").Diagnostics.borrow(failure.issue);

            return reporter.fail(issue.code, issue.span, issue.message);
        }

        return if (output.editions.len == 0) source else publish(allocator, source, output.editions[0]);
    }
    fn publish(allocator: std.mem.Allocator, source: project.Source, expanded: anytype) std.mem.Allocator.Error!project.Source {
        return .{
            .path = source.path,
            .source = expanded.source,
            .original = source.source,
            .template_origins = try materialize(.{ .allocator = allocator }, []const Origin, expanded.origins),
        };
    }

    const preparation = zx.facade.Operation(@import("generated_parser"), "ResourcePrepare", "resource_prepare");
    const Batch = preparation.ValueOutput;

    fn batch(allocator: std.mem.Allocator, inputs: []const project.Source, options: project.Options, refs: ?[]const Reference) std.mem.Allocator.Error!Batch {
        const Input = preparation.ValueInput;
        const roots = zx.memory.borrowTextColumn("root", options.package_scopes);
        const sources = zx.memory.borrowReadFields(.{ .paths = "path", .contents = "source" }, inputs);
        const templates = zx.memory.borrowListFields(&.{"templates"}, .{ .paths = "path", .contents = "source" }, inputs);
        const references_rows = refs orelse &.{};
        const starts = zx.memory.borrowNestedColumn(usize, &.{ "span", "start" }, references_rows);
        const ends = zx.memory.borrowNestedColumn(usize, &.{ "span", "end" }, references_rows);
        const paths = zx.memory.borrowTextColumn("path", references_rows);
        const RootsView = zx.facade.DerefOne(@FieldType(Input, "roots"));
        const roots_view: RootsView = .{ .items = zx.columns.pointer(@FieldType(RootsView, "items"), &roots), .length = roots.count };
        const sources_view = sources.bind(zx.facade.DerefOne(@FieldType(Input, "sources")));
        const templates_view = templates.bind(zx.facade.DerefOne(@FieldType(Input, "templates")));
        const References = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "references")).optional.child);

        const refs_view: ?References = if (refs != null) .{
            .starts = zx.columns.pointer(@FieldType(References, "starts"), &starts),
            .ends = zx.columns.pointer(@FieldType(References, "ends"), &ends),
            .paths = zx.columns.pointer(@FieldType(References, "paths"), &paths),
            .count = references_rows.len,
        } else null;

        const input: Input = .{
            .roots = ptrOrVal(@FieldType(Input, "roots"), &roots_view),
            .root = options.root_dir,
            .windows = @import("builtin").os.tag == .windows,
            .sources = ptrOrVal(@FieldType(Input, "sources"), &sources_view),
            .templates = ptrOrVal(@FieldType(Input, "templates"), &templates_view),
            .references = if (refs_view) |*view| ptrOrVal(@typeInfo(@FieldType(Input, "references")).optional.child, view) else null,
        };

        return zx.columns.invoke(preparation.executeCanonical, allocator, &input) catch |err| expansionError(err);
    }
    fn prepare(allocator: std.mem.Allocator, inputs: []const project.Source, options: project.Options) std.mem.Allocator.Error!Preparation {
        const output = try batch(allocator, inputs, options, null);

        if (output.failure) |failure| {
            var issue = @import("../parse.zig").Diagnostics.borrow(failure.issue);
            issue.source_index = @intCast(failure.index);

            return .{ .diagnostic = issue };
        }

        if (output.editions.len == 0) return .{ .sources = inputs };

        const updated = try allocator.dupe(project.Source, inputs);

        for (output.editions) |edition| {
            const index: usize = @intCast(edition.index);
            updated[index] = try publish(allocator, inputs[index], edition);
        }

        return .{ .sources = updated };
    }
    fn expansionError(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }

    const locator = zx.facade.Operation(@import("generated_parser"), "ResourceLocate", "resource_locate");
    const Remapped = locator.ValueOutput;

    fn remap(allocator: std.mem.Allocator, source: project.Source, offset: usize, issue: ?zx.Diagnostic) std.mem.Allocator.Error!Remapped {
        const Input = locator.ValueInput;
        const rows = source.template_origins;
        const starts = zx.memory.borrowNestedColumn(usize, &.{ "expanded", "start" }, rows);
        const ends = zx.memory.borrowNestedColumn(usize, &.{ "expanded", "end" }, rows);
        const references_ends = zx.memory.borrowNestedColumn(usize, &.{ "reference", "end" }, rows);
        const references_starts = zx.memory.borrowNestedColumn(usize, &.{ "reference", "start" }, rows);
        const paths = zx.memory.borrowTextColumn("path", rows);
        const contents = zx.memory.borrowTextColumn("source", rows);
        const Report = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "report")).optional.child);

        const report: ?Report = if (issue) |finding| .{
            .end = finding.span.end,
            .message = finding.message,
        } else null;

        const input: Input = .{
            .count = rows.len,
            .offset = offset,
            .path = source.path,
            .source = source.source,
            .original = source.original,
            .paths = zx.columns.pointer(@FieldType(Input, "paths"), &paths),
            .contents = zx.columns.pointer(@FieldType(Input, "contents"), &contents),
            .reference_starts = zx.columns.pointer(@FieldType(Input, "reference_starts"), &references_starts),
            .starts = zx.columns.pointer(@FieldType(Input, "starts"), &starts),
            .ends = zx.columns.pointer(@FieldType(Input, "ends"), &ends),
            .reference_ends = zx.columns.pointer(@FieldType(Input, "reference_ends"), &references_ends),
            .report = if (report) |*value| ptrOrVal(@typeInfo(@FieldType(Input, "report")).optional.child, value) else null,
        };

        return zx.columns.invoke(locator.executeCanonical, allocator, &input) catch |err| expansionError(err);
    }
};

pub fn expand(allocator: std.mem.Allocator, source: project.Source, options: project.Options, reporter: *zx.Reporter) zx.Error!project.Source {
    return Indexed.expand(allocator, source, null, options, reporter);
}

pub fn locate(source: project.Source, offset: usize) Location {
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const picked = Indexed.remap(scratch.allocator(), source, offset, null) catch unreachable;

    return .{
        .path = picked.path,
        .source = picked.source,
        .offset = @intCast(picked.offset),
        .reference = if (picked.reference_start) |start| .{ .start = @intCast(start), .end = @intCast(picked.reference_end.?) } else null,
    };
}

pub fn diagnostic(allocator: std.mem.Allocator, source: project.Source, issue: zx.Diagnostic) std.mem.Allocator.Error!zx.Diagnostic {
    var result = issue;
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const mapped = (try Indexed.remap(scratch.allocator(), source, issue.span.start, issue)).diagnostic.?;

    result.span = zx.syntax.header.span(mapped);

    if (mapped.message) |message| result.message = try allocator.dupe(u8, message);

    return result;
}

pub const Preparation = union(enum) { sources: []const project.Source, diagnostic: zx.Diagnostic };

pub fn prepareSources(allocator: std.mem.Allocator, inputs: []const project.Source, options: project.Options) std.mem.Allocator.Error!Preparation {
    return Indexed.prepare(allocator, inputs, options);
}
