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
                    try reportDeepRelativeImports(allocator, input.input_path, input.source, context.stderr);

                    _ = try @import("../shortcuts.zig").reportGeneratorFile(allocator, input.input_path, input.source, context.stderr);
                    const shortcut_spans = try @import("../shortcuts.zig").reportFile(allocator, input.input_path, input.source, true, context.stderr);

                    if (shortcut_spans.len != 0) return .failed;
                }

                return .success;
            }

            return .failed;
        }

        try syntax.apply(allocator, &input, step.stage);
    }
}

fn reportDeepRelativeImports(allocator: std.mem.Allocator, path: []const u8, source: []const u8, stderr: *std.Io.Writer) !void {
    if (std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".d.zx")) {
        for (try lint.source.collectDeepRelativeImports(allocator, source)) |w| {
            const loc = zx.source.locate(source, w.span.start);

            try stderr.print("warning[deep-relative-import]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, w.message });
        }
    } else if (std.mem.endsWith(u8, path, ".rx")) {
        var parsed = try rx.parseBorrowedIndexedXml(allocator, source);

        defer parsed.xml.deinit();

        if (parsed.xml.value != .node) return;

        var stack: std.ArrayList(*const rx.ast.Node) = .empty;

        try stack.append(allocator, &parsed.xml.value.node);

        while (stack.pop()) |node| {
            for (node.attributes) |attr| {
                const is_ref = attr.kind == .string and (std.mem.eql(u8, attr.name, "from") or std.mem.eql(u8, attr.name, "module") or std.mem.eql(u8, attr.name, "fn"));

                if (is_ref and std.mem.startsWith(u8, attr.value, "../../../")) {
                    try stderr.print("warning[deep-relative-import]: {s}:{d}:{d}: prefer package-root @/ import instead of >=3-level relative path\n", .{ path, attr.value_location.line, attr.value_location.column });
                }
            }

            for (node.children) |*child| try stack.append(allocator, child);
        }
    }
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
