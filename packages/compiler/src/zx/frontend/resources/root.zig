const std = @import("std");
const zx = @import("zx");
const project = @import("../../modules/project.zig");
const literal = @import("../parser.zig").StringLiteral;
const indexed = @import("parser_options").generated_parser;
pub const Reference = struct { span: zx.Span, path: []const u8 };
pub const Origin = struct { expanded: zx.Span, reference: zx.Span, path: []const u8, source: []const u8 };
pub const Location = struct { path: []const u8, source: []const u8, offset: usize, reference: ?zx.Span = null };

pub fn references(allocator: std.mem.Allocator, source: []const u8, reporter: *zx.Reporter) zx.Error![]const Reference {
    if (comptime indexed) {
        const diagnostics = @import("../parse.zig").Diagnostics;

        const output = @import("generated_resource_references").executeValue(allocator, source) catch |err| {
            const issue = try diagnostics.generatedFailure(allocator, "resource scanner", err);

            return reporter.fail(issue.code, issue.span, issue.message);
        };

        if (output.diagnostic.message.len != 0) return diagnostics.report(allocator, reporter, output.diagnostic);
        if (output.references.len == 0) return &.{};

        const result = try allocator.alloc(Reference, output.references.len);

        for (output.references, result) |reference, *item| {
            item.* = .{
                .span = .{ .start = @intCast(reference.start), .end = @intCast(reference.end) },
                .path = reference.path,
            };
        }

        return result;
    }

    if (std.mem.indexOf(u8, source, "templateFile") == null) return &.{};

    const generated = @import("generated_resource_scan");
    const lexed = try @import("lexer").lex(allocator, source, reporter);
    const Item = std.meta.Child(std.meta.Child(generated.Input));
    const tokens = try allocator.alloc(*const Item, lexed.tokens.len);
    const values = try allocator.alloc(Item, lexed.tokens.len);

    for (lexed.tokens, tokens, values) |token, *item, *value| {
        value.* = .{ .text = token.text(source), .start = token.span.start, .end = token.span.end, .quoted = token.kind == .string };
        item.* = value;
    }

    const output = generated.executeIn(allocator, tokens) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    if (output.invalid) return reporter.fail(.module, .{ .start = @intCast(output.start), .end = @intCast(output.end) }, "templateFile requires one static .tpl path");

    const result = try allocator.alloc(Reference, output.references.len);

    for (output.references, result) |reference, *item| item.* = .{
        .span = .{ .start = @intCast(reference.start), .end = @intCast(reference.end) },
        .path = try literal.decode(allocator, reference.literal[1 .. reference.literal.len - 1]),
    };

    return result;
}

pub fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: Reference, options: project.Options, reporter: *zx.Reporter) zx.Error![]const u8 {
    if (comptime indexed) return Indexed.resolve(allocator, owner, reference, options, reporter);

    return (try selectSeed(allocator, owner, reference, options, null, reporter)).path;
}

const Indexed = struct {
    fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: Reference, options: project.Options, reporter: *zx.Reporter) zx.Error![]const u8 {
        const roots = zx.memory.borrowTextColumn("root", options.package_scopes);

        const target = @import("generated_resource_resolve").executeIn(allocator, &.{
            .roots = &.{ .items = @ptrCast(&roots), .length = roots.count },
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
            const issue = failure.issue;
            const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable;

            return reporter.fail(code, .{ .start = @intCast(issue.start), .end = @intCast(issue.end) }, issue.message);
        }

        return if (output.editions.len == 0) source else publish(allocator, source, output.editions[0]);
    }
    fn publish(allocator: std.mem.Allocator, source: project.Source, expanded: anytype) std.mem.Allocator.Error!project.Source {
        const origins = try allocator.alloc(Origin, expanded.origins.len);

        for (origins, expanded.origins) |*origin, row| origin.* = .{
            .expanded = zx.syntax.header.span(row.expanded),
            .reference = zx.syntax.header.span(row.reference),
            .path = row.path,
            .source = row.content,
        };

        return .{ .path = source.path, .source = expanded.source, .original = source.source, .template_origins = origins };
    }

    const preparation = @import("generated_resource_prepare");
    const Batch = @typeInfo(@typeInfo(@TypeOf(preparation.executeValue)).@"fn".return_type.?).error_union.payload;

    fn batch(allocator: std.mem.Allocator, inputs: []const project.Source, options: project.Options, refs: ?[]const Reference) std.mem.Allocator.Error!Batch {
        const Input = std.meta.Child(preparation.Input);
        const roots = zx.memory.borrowTextColumn("root", options.package_scopes);
        const sources = zx.memory.borrowReadFields(.{ .paths = "path", .contents = "source" }, inputs);
        const templates = zx.memory.borrowListFields(&.{"templates"}, .{ .paths = "path", .contents = "source" }, inputs);
        const references_rows = refs orelse &.{};
        const starts = zx.memory.borrowNestedColumn(usize, &.{ "span", "start" }, references_rows);
        const ends = zx.memory.borrowNestedColumn(usize, &.{ "span", "end" }, references_rows);
        const paths = zx.memory.borrowTextColumn("path", references_rows);

        const input: Input = .{
            .roots = &.{ .items = @ptrCast(&roots), .length = roots.count },
            .root = options.root_dir,
            .windows = @import("builtin").os.tag == .windows,
            .sources = &sources.bind(std.meta.Child(@FieldType(Input, "sources"))),
            .templates = &templates.bind(std.meta.Child(@FieldType(Input, "templates"))),
            .references = if (refs != null) &.{
                .starts = @ptrCast(&starts),
                .ends = @ptrCast(&ends),
                .paths = @ptrCast(&paths),
                .count = references_rows.len,
            } else null,
        };

        return zx.columns.invoke(preparation.executeValue, allocator, &input) catch |err| expansionError(err);
    }
    fn prepare(allocator: std.mem.Allocator, inputs: []const project.Source, options: project.Options) std.mem.Allocator.Error!Preparation {
        const output = try batch(allocator, inputs, options, null);

        if (output.failure) |failure| {
            var issue = try @import("../parse.zig").Diagnostics.publish(allocator, failure.issue);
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

    const locator = @import("generated_resource_locate");
    const Remapped = @typeInfo(@typeInfo(@TypeOf(locator.executeValue)).@"fn".return_type.?).error_union.payload;

    fn remap(allocator: std.mem.Allocator, rows: []const Origin, offset: usize, issue: ?zx.Diagnostic) std.mem.Allocator.Error!Remapped {
        const Input = std.meta.Child(locator.Input);
        const Report = std.meta.Child(@typeInfo(@FieldType(Input, "report")).optional.child);
        const starts = zx.memory.borrowNestedColumn(usize, &.{ "expanded", "start" }, rows);
        const ends = zx.memory.borrowNestedColumn(usize, &.{ "expanded", "end" }, rows);
        const references_ends = zx.memory.borrowNestedColumn(usize, &.{ "reference", "end" }, rows);
        const references_starts = zx.memory.borrowNestedColumn(usize, &.{ "reference", "start" }, rows);
        const paths = zx.memory.borrowTextColumn("path", rows);
        const contents = zx.memory.borrowTextColumn("source", rows);

        return locator.executeValue(allocator, &.{
            .count = rows.len,
            .offset = offset,
            .starts = zx.columns.pointer(@FieldType(Input, "starts"), &starts),
            .ends = zx.columns.pointer(@FieldType(Input, "ends"), &ends),
            .reference_ends = zx.columns.pointer(@FieldType(Input, "reference_ends"), &references_ends),
            .report = if (issue) |finding| &.{
                .end = finding.span.end,
                .message = finding.message,
                .paths = zx.columns.pointer(@FieldType(Report, "paths"), &paths),
                .contents = zx.columns.pointer(@FieldType(Report, "contents"), &contents),
                .reference_starts = zx.columns.pointer(@FieldType(Report, "reference_starts"), &references_starts),
            } else null,
        }) catch |err| expansionError(err);
    }
};

const Selection = struct { path: []const u8, content: ?[]const u8 = null };

fn selectSeed(allocator: std.mem.Allocator, owner: []const u8, reference: Reference, options: project.Options, templates: ?[]const project.Resource, reporter: *zx.Reporter) zx.Error!Selection {
    const path = reference.path;
    const scope = project.package_scope.owner(options.package_scopes, owner);
    const root = if (scope) |index| options.package_scopes[index].root else options.root_dir;

    if (options.package_scopes.len != 0 and scope == null) return reporter.fail(.module, reference.span, "template owner does not belong to a declared package");
    if (!std.mem.endsWith(u8, path, ".tpl") or std.mem.indexOfAny(u8, path, "\\\x00\r\n\t") != null) return reporter.fail(.module, reference.span, "templateFile requires a .tpl resource path");

    const target = if (std.mem.startsWith(u8, path, "@/"))
        try std.fs.path.resolve(allocator, &.{ root, path[2..] })

    else if (std.mem.startsWith(u8, path, "./") or std.mem.startsWith(u8, path, "../"))
        try std.fs.path.resolve(allocator, &.{ std.fs.path.dirname(owner) orelse ".", path })
    else
        return reporter.fail(.module, reference.span, "template paths require ./, ../ or @/");

    if (scope != null and project.package_scope.owner(options.package_scopes, target) != scope) return reporter.fail(.module, reference.span, "template reference crosses a package boundary");

    const resources = templates orelse return .{ .path = target };
    var text: ?[]const u8 = null;

    for (resources) |resource| {
        const resource_path = try std.fs.path.resolve(allocator, &.{ options.root_dir, resource.path });

        if (!std.mem.eql(u8, resource_path, target)) continue;
        if (text != null) return reporter.fail(.module, reference.span, "template resource paths must be unique after normalization");

        text = resource.source;
    }

    const content = text orelse return reporter.fail(.module, reference.span, "template resource is missing from the source inputs");
    const body = try std.mem.concat(allocator, u8, &.{ "`", content, "`" });
    var boundary: zx.Reporter = .{};

    const end = @import("../parser.zig").Template.end(body, 0, &boundary, 0) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        const issue = boundary.diagnostic.?;

        return templateIssue(allocator, reporter, reference.span, target, content, issue.code, issue.span.start, issue.message);
    };

    if (end != body.len) return reporter.fail(.syntax, reference.span, "template resource contains an unescaped closing backtick");

    return .{ .path = target, .content = content };
}

fn templateIssue(allocator: std.mem.Allocator, reporter: *zx.Reporter, reference: zx.Span, path: []const u8, content: []const u8, code: @FieldType(zx.Diagnostic, "code"), start: usize, issue: []const u8) zx.Error {
    const position = zx.source.locate(content, start -| 1);
    const message = try std.fmt.allocPrint(allocator, "{s}:{d}:{d}: {s}", .{ path, position.line, position.column, issue });

    return reporter.fail(code, reference, message);
}

pub fn expand(allocator: std.mem.Allocator, source: project.Source, options: project.Options, reporter: *zx.Reporter) zx.Error!project.Source {
    if (comptime indexed) return Indexed.expand(allocator, source, null, options, reporter);

    return expandReferences(allocator, source, try references(allocator, source.source, reporter), options, reporter);
}

pub fn expandReferences(allocator: std.mem.Allocator, source: project.Source, refs: []const Reference, options: project.Options, reporter: *zx.Reporter) zx.Error!project.Source {
    if (refs.len == 0) return source;

    return if (comptime indexed) Indexed.expand(allocator, source, refs, options, reporter) else expandSeed(allocator, source, refs, options, reporter);
}

fn expandSeed(allocator: std.mem.Allocator, source: project.Source, refs: []const Reference, options: project.Options, reporter: *zx.Reporter) zx.Error!project.Source {
    const owner = try std.fs.path.resolve(allocator, &.{ options.root_dir, source.path });
    var output: std.Io.Writer.Allocating = .init(allocator);
    var offset: usize = 0;
    var origins: std.ArrayList(Origin) = .empty;

    for (refs) |reference| {
        const selected = try selectSeed(allocator, owner, reference, options, source.templates, reporter);
        const content = selected.content.?;

        output.writer.writeAll(source.source[offset..reference.span.start]) catch return error.OutOfMemory;

        const start = output.written().len + 1;

        try origins.append(allocator, .{ .expanded = .{ .start = start, .end = start + content.len }, .reference = reference.span, .path = selected.path, .source = content });

        output.writer.writeByte('`') catch return error.OutOfMemory;
        output.writer.writeAll(content) catch return error.OutOfMemory;
        output.writer.writeByte('`') catch return error.OutOfMemory;

        offset = reference.span.end;
    }

    output.writer.writeAll(source.source[offset..]) catch return error.OutOfMemory;

    return .{ .path = source.path, .source = try output.toOwnedSlice(), .original = source.source, .template_origins = try origins.toOwnedSlice(allocator) };
}

pub fn locate(source: project.Source, offset: usize) Location {
    if (comptime indexed) {
        const rows = source.template_origins;
        const picked = Indexed.remap(.failing, rows, offset, null) catch unreachable;

        return if (picked.row) |index| selected: {
            const origin = rows[@intCast(index)];

            break :selected .{ .path = origin.path, .source = origin.source, .offset = @intCast(picked.offset), .reference = origin.reference };
        } else .{ .path = source.path, .source = source.original orelse source.source, .offset = @intCast(picked.offset) };
    }

    var expanded_end: usize = 0;
    var original_end: usize = 0;

    for (source.template_origins) |origin| {
        if (offset < origin.expanded.start - 1) break;
        if (offset <= origin.expanded.end) return .{ .path = origin.path, .source = origin.source, .offset = offset -| origin.expanded.start, .reference = origin.reference };

        expanded_end = origin.expanded.end + 1;
        original_end = origin.reference.end;
    }

    return .{ .path = source.path, .source = source.original orelse source.source, .offset = offset - expanded_end + original_end };
}

pub fn diagnostic(allocator: std.mem.Allocator, source: project.Source, issue: zx.Diagnostic) std.mem.Allocator.Error!zx.Diagnostic {
    var result = issue;

    if (comptime indexed) {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const mapped = (try Indexed.remap(scratch.allocator(), source.template_origins, issue.span.start, issue)).diagnostic.?;

        result.span = zx.syntax.header.span(mapped);

        if (mapped.message) |message| result.message = try allocator.dupe(u8, message);

        return result;
    }

    const origin = locate(source, issue.span.start);

    if (origin.reference) |reference| {
        const position = zx.source.locate(origin.source, origin.offset);
        result.message = try std.fmt.allocPrint(allocator, "{s}:{d}:{d}: {s}", .{ origin.path, position.line, position.column, issue.message });
        result.span = reference;
    } else result.span = .{ .start = origin.offset, .end = origin.offset + issue.span.end - issue.span.start };

    return result;
}

pub const Preparation = union(enum) { sources: []const project.Source, diagnostic: zx.Diagnostic };

pub fn prepareSources(allocator: std.mem.Allocator, inputs: []const project.Source, options: project.Options) std.mem.Allocator.Error!Preparation {
    if (comptime indexed) return Indexed.prepare(allocator, inputs, options);

    var updated: ?[]project.Source = null;

    for (inputs, 0..) |source, index| {
        if (std.mem.indexOf(u8, source.source, "templateFile") == null) continue;

        var reporter: zx.Reporter = .{};

        const expanded = expand(allocator, source, options, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            var issue = reporter.diagnostic.?;
            issue.source_index = index;

            return .{ .diagnostic = issue };
        };

        if (expanded.source.ptr == source.source.ptr) continue;
        if (updated == null) updated = try allocator.dupe(project.Source, inputs);

        updated.?[index] = expanded;
    }

    return .{ .sources = updated orelse inputs };
}
