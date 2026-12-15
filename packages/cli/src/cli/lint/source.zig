const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const rx = @import("rx");
const zx = @import("zx");
const Compile = @import("../compilation/state.zig");
const Issue = std.meta.Child(@FieldType(@import("cli_source").lint_source.Input, "issue"));
const Formatted = std.meta.Child(@FieldType(@import("cli_source").compile_command.Input, "formatted"));
const Error = rx.HostError;

pub fn run(context: Compile.Context) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const rule = @import("cli_source").lint_source;
    const allocator = arena.allocator();

    const no_comments = if (context.options.no_comments) |explicit|
        explicit

    else config: {
        const cwd = try std.Io.Dir.cwd().realPathFileAlloc(context.io, ".", allocator);
        const source_path = try std.fs.path.resolve(allocator, &.{ cwd, context.options.input });
        const start_dir = std.fs.path.dirname(source_path) orelse cwd;

        break :config try @import("cli_source").lint_resolve_config.executeIn(allocator, .{
            .start_dir = start_dir,
            .project_manifest = context.options.project,
        }, context.io);
    };

    var input = try @import("cli_source").initial_lint_source.executeIn(allocator, .{
        .options = context.options,
        .no_comments = no_comments,
        .formatting_notice = lint.source.formatting_required,
    }, context.io);

    if (input.fatal_read) |failure| return switch (failure) {
        .OutOfMemory => error.OutOfMemory,
        .Canceled => error.Canceled,
    };

    var syntax: Syntax = .{};

    defer syntax.deinit();

    while (true) {
        const step = try rule.executeIn(allocator, input);

        if (step.result) |outcome| {
            if (outcome.diagnostic) |message| try context.stderr.writeAll(message);

            if (outcome.status == .Valid) {
                const count = try compiler.privateFunctionCount(allocator, input.source, input.input_path);

                if (count > 6) {
                    const hint = try std.fmt.allocPrint(allocator, "hint: {s} defines {d} private functions (> 6); consider splitting into separate modules\n", .{ input.input_path, count });

                    try context.stderr.writeAll(hint);
                }

                if (context.options.linting) {
                    const has_barrel_errors = try reportImportDiagnostics(allocator, context.io, input.input_path, input.source, context.stderr);
                    _ = try @import("../shortcuts.zig").reportGeneratorFile(allocator, input.input_path, input.source, context.stderr);
                    const shortcut_spans = try @import("../shortcuts.zig").reportFile(allocator, input.input_path, input.source, true, context.stderr);

                    if (has_barrel_errors or shortcut_spans.len != 0) return .failed;
                }

                return .success;
            }

            return .failed;
        }

        try syntax.apply(allocator, &input, step.stage);
    }
}

const barrel_prefer_message = "prefer-barrel-import: import multiple files from the same directory via its index.zx barrel";
const barrel_bypass_message = "no-barrel-bypass: import through the directory index.zx barrel instead of a child file directly";
const barrel_self_message = "barrel-self-import: do not import the current directory barrel from inside the same directory";
const barrel_explicit_index_message = "barrel-explicit-index: omit explicit /index suffix and import the directory path directly";

const AliasRoots = struct {
    primary: []const u8,
    secondary: ?[]const u8 = null,
};

fn reportImportDiagnostics(allocator: std.mem.Allocator, io: std.Io, path: []const u8, source: []const u8, stderr: *std.Io.Writer) !bool {
    var has_barrel_errors = false;

    if (std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".d.zx")) {
        for (try lint.source.collectDeepRelativeImports(allocator, source)) |w| {
            const loc = zx.source.locate(source, w.span.start);

            try stderr.print("warning[deep-relative-import]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, w.message });
        }

        const is_index = std.mem.eql(u8, std.fs.path.basename(path), "index.zx");

        for (try lint.source.collectBarrelSyntaxIssues(allocator, source, is_index)) |w| {
            if (try isIndexDirectoryBarrelWarning(allocator, io, path, source, w.span, w.message)) continue;

            const loc = zx.source.locate(source, w.span.start);

            try stderr.print("error[barrel]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, w.message });

            has_barrel_errors = true;
        }

        if (!is_index and try reportZxFilesystemBarrelIssues(allocator, io, path, source, stderr)) {
            has_barrel_errors = true;
        }
    } else if (std.mem.endsWith(u8, path, ".rx")) {
        var parsed = try rx.parseBorrowedIndexedXml(allocator, source);

        defer parsed.xml.deinit();

        if (parsed.xml.value != .node) return false;

        var stack: std.ArrayList(*const rx.ast.Node) = .empty;

        try stack.append(allocator, &parsed.xml.value.node);

        while (stack.pop()) |node| {
            for (node.attributes) |attr| {
                const is_ref = attr.kind == .string and (std.mem.eql(u8, attr.name, "from") or std.mem.eql(u8, attr.name, "module") or std.mem.eql(u8, attr.name, "fn"));

                if (!is_ref) continue;

                if (std.mem.startsWith(u8, attr.value, "../../../")) {
                    try stderr.print("warning[deep-relative-import]: {s}:{d}:{d}: prefer package-root @/ import instead of >=3-level relative path\n", .{ path, attr.value_location.line, attr.value_location.column });
                }

                if (isRxBarrelSelfImport(attr.value)) {
                    try stderr.print("error[barrel]: {s}:{d}:{d}: {s}\n", .{ path, attr.value_location.line, attr.value_location.column, barrel_self_message });

                    has_barrel_errors = true;
                } else if (isRxBarrelExplicitIndex(attr.value)) {
                    try stderr.print("error[barrel]: {s}:{d}:{d}: {s}\n", .{ path, attr.value_location.line, attr.value_location.column, barrel_explicit_index_message });

                    has_barrel_errors = true;
                }
            }

            for (node.children) |*child| try stack.append(allocator, child);
        }
    }

    return has_barrel_errors;
}

fn isRxBarrelSelfImport(value: []const u8) bool {
    return std.mem.eql(u8, value, ".") or
        std.mem.eql(u8, value, "./") or
        std.mem.eql(u8, value, "index") or
        std.mem.eql(u8, value, "./index") or
        std.mem.startsWith(u8, value, "index.") or
        std.mem.startsWith(u8, value, "./index.");
}

fn isRxBarrelExplicitIndex(value: []const u8) bool {
    return std.mem.endsWith(u8, value, "/index") or std.mem.indexOf(u8, value, "/index.") != null;
}

fn isRegularFile(io: std.Io, path: []const u8) bool {
    const info = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true }) catch return false;

    return info.kind == .file;
}

fn isAncestorOrEqual(ancestor: []const u8, candidate: []const u8) bool {
    if (std.mem.eql(u8, ancestor, candidate)) return true;
    if (candidate.len <= ancestor.len or !std.mem.startsWith(u8, candidate, ancestor)) return false;

    return ancestor.len == 0 or ancestor[ancestor.len - 1] == '/' or candidate[ancestor.len] == '/';
}

fn resolveAliasRoots(allocator: std.mem.Allocator, io: std.Io, current_dir: []const u8) !AliasRoots {
    var cursor: []const u8 = current_dir;

    while (true) {
        const manifest = try std.fs.path.join(allocator, &.{ cursor, "pkg.yaml" });

        if (isRegularFile(io, manifest)) {
            const pkg_src = try std.fs.path.join(allocator, &.{ cursor, "src" });

            if (isAncestorOrEqual(pkg_src, current_dir)) return .{ .primary = pkg_src, .secondary = cursor };

            return .{ .primary = cursor, .secondary = null };
        }

        cursor = std.fs.path.dirname(cursor) orelse break;
    }

    cursor = current_dir;

    while (true) {
        if (std.mem.eql(u8, std.fs.path.basename(cursor), "src")) {
            if (current_dir.len > cursor.len + 1) {
                const tail = current_dir[cursor.len + 1 ..];
                const slash = std.mem.indexOfScalar(u8, tail, '/');
                const child = if (slash) |idx| tail[0..idx] else tail;

                if (child.len > 0) {
                    const secondary = try std.fs.path.join(allocator, &.{ cursor, child });

                    return .{ .primary = cursor, .secondary = secondary };
                }
            }

            return .{ .primary = cursor, .secondary = null };
        }

        cursor = std.fs.path.dirname(cursor) orelse break;
    }

    return .{ .primary = current_dir, .secondary = null };
}

fn hasBarrelIndex(allocator: std.mem.Allocator, io: std.Io, dir: []const u8) !bool {
    const candidate = try std.fs.path.join(allocator, &.{ dir, "index.zx" });

    return isRegularFile(io, candidate);
}

fn hasWorkspaceBarrelIndex(allocator: std.mem.Allocator, io: std.Io, current_dir: []const u8, norm: []const u8) !bool {
    if (std.mem.startsWith(u8, norm, "./") or std.mem.startsWith(u8, norm, "@/")) return false;

    var stripped = norm;

    while (std.mem.startsWith(u8, stripped, "../")) {
        stripped = stripped[3..];
    }

    if (std.mem.indexOfScalar(u8, stripped, '/')) |slash| {
        const pkg_name = stripped[0..slash];
        const sub_path = stripped[slash + 1 ..];

        if (pkg_name.len > 0 and sub_path.len > 0) {
            var cursor: []const u8 = current_dir;

            while (true) {
                const candidate = try std.fs.path.join(allocator, &.{ cursor, "packages", pkg_name, "src", sub_path });

                if (try hasBarrelIndex(allocator, io, candidate)) return true;

                cursor = std.fs.path.dirname(cursor) orelse break;
            }
        }
    }

    return false;
}

fn isIndexDirectoryBarrelWarning(allocator: std.mem.Allocator, io: std.Io, path: []const u8, source: []const u8, span: zx.Span, message: []const u8) !bool {
    const is_explicit = std.mem.startsWith(u8, message, "barrel-explicit-index:");
    const is_self = std.mem.startsWith(u8, message, "barrel-self-import:");

    if ((!is_explicit and !is_self) or span.end <= span.start + 2) return false;

    const raw = source[span.start + 1 .. span.end - 1];
    const norm = if (raw.len > 3 and std.mem.endsWith(u8, raw, ".zx")) raw[0 .. raw.len - 3] else raw;
    const is_dot_index = std.mem.eql(u8, norm, "./index");

    if (is_self and !is_dot_index) return false;
    if (is_explicit and is_dot_index) return false;

    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    const abs_file = try std.fs.path.resolve(allocator, &.{ cwd, path });
    const current_dir = std.fs.path.dirname(abs_file) orelse cwd;
    var roots: ?AliasRoots = null;

    if (try resolveImportTarget(allocator, io, current_dir, &roots, norm)) |target| {
        if (try hasBarrelIndex(allocator, io, target)) return true;
    }

    if (is_self) return false;

    return try hasWorkspaceBarrelIndex(allocator, io, current_dir, norm);
}

fn directFileExists(allocator: std.mem.Allocator, io: std.Io, base: []const u8) !bool {
    const direct = try std.fmt.allocPrint(allocator, "{s}.zx", .{base});

    return isRegularFile(io, direct);
}

fn moduleExists(allocator: std.mem.Allocator, io: std.Io, base: []const u8) !bool {
    if (try directFileExists(allocator, io, base)) return true;

    return hasBarrelIndex(allocator, io, base);
}

fn resolveImportTarget(allocator: std.mem.Allocator, io: std.Io, current_dir: []const u8, roots: *?AliasRoots, norm: []const u8) !?[]const u8 {
    if (std.mem.startsWith(u8, norm, "@/")) {
        if (roots.* == null) roots.* = try resolveAliasRoots(allocator, io, current_dir);

        const resolved_roots = roots.*.?;
        const tail = norm[2..];
        const primary = try std.fs.path.resolve(allocator, &.{ resolved_roots.primary, tail });

        if (!isAncestorOrEqual(resolved_roots.primary, primary)) return null;

        if (resolved_roots.secondary) |secondary_root| {
            if (!try moduleExists(allocator, io, primary)) {
                const secondary = try std.fs.path.resolve(allocator, &.{ secondary_root, tail });

                if (isAncestorOrEqual(secondary_root, secondary) and try moduleExists(allocator, io, secondary)) {
                    return secondary;
                }
            }
        }

        return primary;
    }

    if (std.mem.startsWith(u8, norm, "./") or std.mem.startsWith(u8, norm, "../")) {
        return try std.fs.path.resolve(allocator, &.{ current_dir, norm });
    }

    return null;
}

fn reportZxFilesystemBarrelIssues(allocator: std.mem.Allocator, io: std.Io, path: []const u8, source: []const u8, stderr: *std.Io.Writer) !bool {
    var parsed = try compiler.parse(allocator, source, path);

    defer parsed.deinit();

    if (parsed.value != .parsed) return false;

    var has_barrel_errors = false;
    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    const abs_file = try std.fs.path.resolve(allocator, &.{ cwd, path });
    const current_dir = std.fs.path.dirname(abs_file) orelse cwd;
    var roots: ?AliasRoots = null;
    var seen_targets: std.StringHashMapUnmanaged(void) = .empty;
    var dir_counts: std.StringHashMapUnmanaged(usize) = .empty;

    for (parsed.value.parsed.output.imports) |item| {
        if (item.path.end <= item.path.start + 2) continue;

        const raw = source[item.path.start + 1 .. item.path.end - 1];
        const norm = if (raw.len > 3 and std.mem.endsWith(u8, raw, ".zx")) raw[0 .. raw.len - 3] else raw;

        if (std.mem.startsWith(u8, norm, "std:") or std.mem.startsWith(u8, norm, "zig:") or std.mem.startsWith(u8, norm, "c:")) continue;
        if (std.mem.eql(u8, norm, ".") or std.mem.eql(u8, norm, "./") or std.mem.eql(u8, norm, "./index")) continue;
        if (std.mem.endsWith(u8, norm, "/index")) continue;

        const target = try resolveImportTarget(allocator, io, current_dir, &roots, norm) orelse continue;
        const loc = zx.source.locate(source, item.path.start);
        const is_direct_file = try directFileExists(allocator, io, target);

        if (std.mem.eql(u8, target, current_dir) and !is_direct_file) {
            try stderr.print("error[barrel]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, barrel_self_message });

            has_barrel_errors = true;

            continue;
        }

        const target_dir = std.fs.path.dirname(target) orelse continue;

        if (isAncestorOrEqual(target_dir, current_dir)) continue;
        if (!is_direct_file and (try hasBarrelIndex(allocator, io, target) or try hasWorkspaceBarrelIndex(allocator, io, current_dir, norm))) continue;

        if (try hasBarrelIndex(allocator, io, target_dir)) {
            try stderr.print("error[barrel]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, barrel_bypass_message });

            has_barrel_errors = true;

            continue;
        }

        const gop = try seen_targets.getOrPut(allocator, target);

        if (gop.found_existing) continue;

        const dir_entry = try dir_counts.getOrPutValue(allocator, target_dir, 0);

        dir_entry.value_ptr.* += 1;

        if (dir_entry.value_ptr.* == 2) {
            try stderr.print("error[barrel]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, barrel_prefer_message });

            has_barrel_errors = true;
        }
    }

    return has_barrel_errors;
}

fn issueRow(allocator: std.mem.Allocator, line: usize, column: usize, code: []const u8, message: []const u8) Error!Issue {
    return @import("cli_source").lint_owned_issue.executeIn(allocator, .{
        .line = line,
        .column = column,
        .code = code,
        .message = message,
    });
}

pub const Syntax = struct {
    parsed: ?rx.document.Parsed = null,
    formatted_zx: ?[]u8 = null,
    pub fn deinit(self: *Syntax) void {
        if (self.parsed) |*parsed| parsed.deinit();

        self.parsed = null;
        self.formatted_zx = null;
    }

    pub fn apply(self: *Syntax, allocator: std.mem.Allocator, input: anytype, stage: @FieldType(@TypeOf(input.*), "stage")) Error!void {
        input.stage = stage;

        switch (stage) {
            .ParseRx => {
                self.deinit();

                self.parsed = try rx.document.parse(allocator, input.source, true);

                if (self.parsed.?.value == .diagnostic) {
                    const issue = self.parsed.?.value.diagnostic;

                    input.issue = try issueRow(allocator, issue.location.line, issue.location.column, @tagName(issue.code), issue.message);
                }
            },
            .ValidateRx => {
                const node = rx.document.schemaRoot(&self.parsed.?);
                var checked = try rx.validateView(allocator, input.input_path, node);

                defer checked.deinit();

                if (checked.value == .diagnostic) {
                    const issue = checked.value.diagnostic;

                    input.issue = try issueRow(allocator, issue.location.line, issue.location.column, @tagName(issue.code), issue.message);
                }
            },
            .CheckRxValues => {
                const node = rx.document.schemaRoot(&self.parsed.?);

                if (try @import("rx_analysis").expression.checkValues(allocator, node, input.input_path)) |diagnostic| {
                    defer diagnostic.issue.deinit();

                    input.issue = try issueRow(allocator, diagnostic.location.line, diagnostic.location.column, @tagName(diagnostic.issue.code), diagnostic.issue.message);
                }
            },
            .FormatRx => input.formatted = try rx.document.formatParsed(allocator, input.source, &self.parsed),
            .CheckZx => {
                self.deinit();

                switch (try compiler.checkAndFormatSource(allocator, input.source, input.input_path)) {
                    .diagnostic => |issue| {
                        defer issue.deinit();

                        input.issue = try sourceIssue(allocator, input.source, issue);
                    },
                    .source => |formatted| self.formatted_zx = formatted,
                }
            },
            .FormatZx => {
                if (self.formatted_zx) |formatted| {
                    input.formatted = formatted;
                    self.formatted_zx = null;
                } else {
                    const formatted = try formatSource(allocator, input.source, input.input_path);

                    input.issue = formatted.issue;

                    if (formatted.issue == null) input.formatted = formatted.source;
                }
            },
            .Start, .Done => unreachable,
        }
    }
};

fn sourceIssue(allocator: std.mem.Allocator, source: []const u8, issue: anytype) Error!Issue {
    const location = zx.source.locate(source, issue.span.start);

    return issueRow(allocator, location.line, location.column, @tagName(issue.code), issue.message);
}

pub fn formatSource(allocator: std.mem.Allocator, source: []const u8, path: []const u8) Error!Formatted {
    switch (try compiler.format(allocator, source, path)) {
        .diagnostic => |issue| {
            defer issue.deinit();

            return .{ .source = "", .issue = try sourceIssue(allocator, source, issue) };
        },
        .source => |formatted| return .{ .source = formatted, .issue = null },
    }
}
