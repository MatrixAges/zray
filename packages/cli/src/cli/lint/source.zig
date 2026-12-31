const std = @import("std");
const lint_io_ops = @import("cli_source").lint_io_ops;
const lint_exports = @import("cli_source").lint_exports;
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

        break :config (try lint_io_ops.executeIn(allocator, .{
            .op = .ResolveConfig,
            .initial_source = null,
            .resolve_config = .{
                .start_dir = start_dir,
                .project_manifest = context.options.project,
            },
            .batch_collect = null,
            .workspace_run = null,
            .policy_check = null,
        }, context.io)).resolve_config.?;
    };

    var input = (try lint_io_ops.executeIn(allocator, .{
        .op = .InitialSource,
        .initial_source = .{
            .options = context.options,
            .no_comments = no_comments,
            .formatting_notice = lint.source.formatting_required,
        },
        .resolve_config = null,
        .batch_collect = null,
        .workspace_run = null,
        .policy_check = null,
    }, context.io)).initial_source.?;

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
                    const is_state = std.mem.endsWith(u8, input.input_path, ".state.zx") or std.mem.endsWith(u8, input.input_path, ".listener.zx");
                    const has_policy_errors = try reportPolicyChecks(allocator, context.io, input.input_path, input.source, context.stderr);
                    var shortcut_count: usize = 0;

                    if (!is_state) {
                        _ = try @import("../shortcuts.zig").reportGeneratorFile(allocator, input.input_path, input.source, context.stderr);
                        _ = try @import("../shortcuts.zig").reportPitfallFile(allocator, input.input_path, input.source, context.stderr);
                        const shortcut_spans = try @import("../shortcuts.zig").reportFile(allocator, input.input_path, input.source, true, context.stderr);
                        shortcut_count = shortcut_spans.len;
                    }

                    if (has_policy_errors or shortcut_count != 0) return .failed;
                }

                return .success;
            }

            if (context.options.linting) {
                if (outcome.diagnostic) |message| {
                    if (std.mem.indexOf(u8, message, "run zxc format") != null or std.mem.indexOf(u8, message, lint.source.formatting_required) != null) {
                        _ = try reportPolicyChecks(allocator, context.io, input.input_path, input.source, context.stderr);
                    }
                }
            }

            return .failed;
        }

        try syntax.apply(allocator, &input, step.stage);
    }
}

pub fn reportPolicyChecks(allocator: std.mem.Allocator, io: std.Io, path: []const u8, source: []const u8, stderr: *std.Io.Writer) !bool {
    var analysis = try lint.source.analyzePolicy(allocator, path, source);

    defer analysis.deinit();

    if (analysis.items.len == 0) return false;

    const Request = std.meta.Child(@FieldType(lint_io_ops.Input, "policy_check"));
    const Finding = std.meta.Child(@FieldType(Request, "items"));
    const scratch = analysis.arena.allocator();
    const items = try scratch.alloc(Finding, analysis.items.len);

    for (items, analysis.items) |*row, item| row.* = .{
        .kind = item.kind, .line = item.line, .column = item.column,
        .start = item.start, .end = item.end, .text = item.text, .extra = item.extra,
    };

    const res = (try lint_io_ops.executeIn(scratch, .{
        .op = .PolicyCheck,
        .initial_source = null,
        .resolve_config = null,
        .batch_collect = null,
        .workspace_run = null,
        .policy_check = .{ .path = path, .source = source, .parsed = analysis.parsed, .items = items },
    }, io)).policy_check.?;

    if (res.output.len != 0) try stderr.writeAll(res.output);

    return res.has_errors;
}

fn issueRow(allocator: std.mem.Allocator, line: usize, column: usize, code: []const u8, message: []const u8) Error!Issue {
    return lint_exports.lint_owned_issue(allocator, .{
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
                var checked = try rx.validateSyntaxView(allocator, input.input_path, node);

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

                if (std.mem.endsWith(u8, input.input_path, ".state.zx") or std.mem.endsWith(u8, input.input_path, ".listener.zx")) {
                    self.formatted_zx = try allocator.dupe(u8, input.source);

                    return;
                }

                input.extra_issues = null;

                switch (try compiler.lintAndFormatAll(allocator, input.source, input.input_path)) {
                    .diagnostics => |issues| {
                        defer {
                            for (issues) |issue| issue.deinit();

                            allocator.free(issues);
                        }

                        input.issue = try sourceIssue(allocator, input.source, issues[0]);

                        if (issues.len > 1) {
                            const ExtraSlice = @typeInfo(@FieldType(@TypeOf(input.*), "extra_issues")).optional.child;
                            const extras = try allocator.alloc(std.meta.Elem(ExtraSlice), issues.len - 1);

                            for (issues[1..], extras) |issue, *slot| {
                                slot.* = try sourceIssue(allocator, input.source, issue);
                            }

                            input.extra_issues = extras;
                        }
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
    if (std.mem.endsWith(u8, path, ".state.zx") or std.mem.endsWith(u8, path, ".listener.zx")) {
        return .{ .source = try allocator.dupe(u8, source), .issue = null };
    }

    switch (try compiler.format(allocator, source, path)) {
        .diagnostic => |issue| {
            defer issue.deinit();

            return .{ .source = "", .issue = try sourceIssue(allocator, source, issue) };
        },
        .source => |formatted| return .{ .source = formatted, .issue = null },
    }
}
