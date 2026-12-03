/// Single entry manifest for public generation and build module wiring.
/// `name` selects the public module and its compatibility import.
pub const Entry = struct {
    path: []const u8,
    name: []const u8,
    owner: enum { core, frontend, compiler, rx, rx_analysis, lint, genz, bootstrap } = .frontend,
    import_name: ?[]const u8 = null,
    pub fn importName(comptime self: Entry) []const u8 {
        return self.import_name orelse "generated_" ++ self.name;
    }
    pub fn jsonStringify(self: Entry, writer: anytype) !void {
        try writer.write(.{ .path = self.path, .name = self.name });
    }
};

pub const Set = enum { main, collections, growth, execution, host };

pub const main = [_]Entry{
    .{ .path = "core/facade/facade.rx", .name = "core_facade", .owner = .core },
    .{ .path = "lint/facade/facade.rx", .name = "lint_facade", .owner = .lint },
    .{ .path = "zx/frontend/facade/facade.rx", .name = "frontend_syntax_facade", .owner = .frontend, .import_name = "generated_parser" },
    .{ .path = "zx/modules/facade/facade.rx", .name = "frontend_modules_facade", .owner = .frontend },
    .{ .path = "zx/modules/bootstrap_constants.zx", .name = "bootstrap_constants", .owner = .frontend },
    .{ .path = "rx/facade/facade.rx", .name = "rx_facade", .owner = .rx },
    .{ .path = "rx/analysis/facade/facade.rx", .name = "rx_analysis_facade", .owner = .rx_analysis },
    .{ .path = "rx/analysis/task_captures/initialize.zx", .name = "rx_task_capture_init", .owner = .rx_analysis },
    .{ .path = "rx/analysis/task_captures/mark.zx", .name = "rx_task_capture_mark", .owner = .rx_analysis },
    .{ .path = "backends/facade/facade.rx", .name = "compiler_facade", .owner = .compiler },
    .{ .path = "genz/analysis/facade/analysis.rx", .name = "genz_analysis_facade", .owner = .genz },
    .{ .path = "genz/analysis/facade/emit.rx", .name = "genz_emit_facade", .owner = .genz },
};

pub const collections = [_]Entry{
    .{ .path = "genz/analysis/facade/cache/facade.rx", .name = "cache_facade", .owner = .genz },
    .{ .path = "genz/analysis/members/facade/facade.rx", .name = "members_facade", .owner = .genz },
};

pub const growth = [_]Entry{
    .{ .path = "genz/ast/declarations/table/facade/facade.rx", .name = "auxiliary_facade", .owner = .genz },
    .{ .path = "genz/analysis/functions/requests/facade/facade.rx", .name = "requests_facade", .owner = .genz },
    .{ .path = "genz/analysis/value/locals/block.rx", .name = "value_block_register", .owner = .genz },
};

pub const execution = [_]Entry{
    .{ .path = "inputs/generation/request/run.rx", .name = "generation_request", .owner = .bootstrap },
    .{ .path = "verification/solver/publication/run.rx", .name = "publish_verification_proof", .owner = .compiler },
    .{ .path = "zx/modules/execution_facade/facade.rx", .name = "execution_frontend_facade", .owner = .frontend },
    .{ .path = "rx/analysis/execution_facade/facade.rx", .name = "execution_rx_facade", .owner = .rx_analysis },
    .{ .path = "backends/execution_facade/facade.rx", .name = "execution_compiler_facade", .owner = .compiler },
    .{ .path = "genz/analysis/facade/execution.rx", .name = "execution_genz_facade", .owner = .genz },
};

pub const host = [_]Entry{
    .{ .path = "genz/analysis/host/facade/facade.rx", .name = "host_facade", .owner = .genz },
    .{ .path = "genz/analysis/partition/cache/workflow/run.rx", .name = "partition_objects", .owner = .frontend },
};

pub fn of(set: Set) []const Entry {
    return switch (set) {
        .main => &main,
        .collections => &collections,
        .growth => &growth,
        .execution => &execution,
        .host => &host,
    };
}

pub const ModuleEntry = struct {
    set: Set,
    entry: Entry,
    file: []const u8,
    import_name: []const u8,
};

pub const module_entries = block: {
    @setEvalBranchQuota(10_000);

    const sets = .{ Set.main, Set.collections, Set.growth, Set.execution, Set.host };
    var count: usize = 0;

    for (sets) |set| {
        for (of(set)) |entry| {
            if (entry.owner != .lint) count += 1;
        }
    }

    var result: [count]ModuleEntry = undefined;
    var index: usize = 0;

    for (sets) |set| {
        for (of(set)) |entry| {
            if (entry.owner == .lint) continue;

            result[index] = .{ .set = set, .entry = entry, .file = entry.name ++ ".zig", .import_name = entry.importName() };
            index += 1;
        }
    }

    break :block result;
};
