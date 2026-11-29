const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const rx = @import("rx");
const zx = @import("zx");
const Compile = @import("../compilation/state.zig");
const layouts = @import("cli_abi").layouts.@"zig:lint_workflow_host";
const Issue = layouts.SourceIssue;
const Error = std.mem.Allocator.Error;

pub fn check(context: Compile.Context, source: []const u8) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const path = context.options.input;
    const rule = @import("cli_source").lint_source;
    const allocator = arena.allocator();

    var input: std.meta.Child(rule.Input) = .{
        .input_path = path,
        .source = source,
        .maximum_lines = context.options.max_lines,
        .stage = .Start,
        .issue = null,
        .formatted = null,
    };

    var syntax: Syntax = .{};

    defer syntax.deinit();

    while (true) {
        const step = try rule.executeIn(allocator, &input);

        if (step.result) |outcome| return report(context.stderr, path, outcome);
        try syntax.apply(allocator, &input, step.stage);
    }
}

pub fn report(writer: *std.Io.Writer, path: []const u8, outcome: anytype) !Compile.Status {
    if (outcome.status == .Unformatted) try writer.print("{s}: {s}\n", .{ path, lint.source.formatting_required });
    if (outcome.diagnostic) |message| try writer.print("{s}: {s}", .{ path, message });
    if (outcome.issue) |issue| try writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ path, issue.line, issue.column, issue.code, issue.message });

    return if (outcome.status == .Valid) .success else .failed;
}

fn issueRow(allocator: std.mem.Allocator, line: usize, column: usize, code: []const u8, message: []const u8) Error!*const Issue {
    const row = try allocator.create(Issue);

    row.* = .{ .line = line, .column = column, .code = code, .message = try allocator.dupe(u8, message) };

    return row;
}

pub const Syntax = struct {
    parsed: ?rx.document.Parsed = null,
    pub fn deinit(self: *Syntax) void {
        if (self.parsed) |*parsed| parsed.deinit();

        self.parsed = null;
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

                if (try compiler.checkSource(allocator, input.source, input.input_path)) |issue| {
                    defer issue.deinit();

                    input.issue = try sourceIssue(allocator, input.source, issue);
                }
            },
            .FormatZx => {
                const formatted = try formatSource(allocator, input.source, input.input_path);

                input.issue = formatted.issue;

                if (formatted.issue == null) input.formatted = formatted.source;
            },
            .Start, .Done => unreachable,
        }
    }
};

fn sourceIssue(allocator: std.mem.Allocator, source: []const u8, issue: anytype) Error!*const Issue {
    const location = zx.source.locate(source, issue.span.start);

    return issueRow(allocator, location.line, location.column, @tagName(issue.code), issue.message);
}

pub fn formatSource(allocator: std.mem.Allocator, source: []const u8, path: []const u8) Error!layouts.FormattedSource {
    switch (try compiler.format(allocator, source, path)) {
        .diagnostic => |issue| {
            defer issue.deinit();

            return .{ .source = "", .issue = try sourceIssue(allocator, source, issue) };
        },
        .source => |formatted| return .{ .source = formatted, .issue = null },
    }
}

pub fn run(context: Compile.Context) !Compile.Status {
    const path = context.options.input;

    const source = std.Io.Dir.cwd().readFileAlloc(context.io, path, context.allocator, .limited(16 * 1024 * 1024)) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: {s}\n", .{ path, @errorName(err) });

        return .failed;
    };

    defer context.allocator.free(source);

    return check(context, source);
}
