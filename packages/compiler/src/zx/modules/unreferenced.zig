const std = @import("std");
const dsl = @import("dsl");
const zx = @import("zx");
const project = @import("project.zig");
const standard_sources = @import("standard_sources.zig");
const Rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "Unreferenced", "unreferenced");
const Alias = std.meta.Elem(@FieldType(@FieldType(Rule.Input, "ScanAliases"), "aliases"));
const Format = @FieldType(Rule.Input, "Format");
const ReportInput = @FieldType(Format, "MergedJson");
const FindingInput = @FieldType(Format, "Warning");

fn run(allocator: std.mem.Allocator, request: Rule.Input) std.mem.Allocator.Error!Rule.Output {
    return Rule.executeIn(allocator, request) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        else => unreachable,
    };
}

pub const ExportKind = enum {
    constant,
    @"type",
    enumeration,
    function,
    pub fn label(self: ExportKind) []const u8 {
        return switch (self) {
            .constant => "constant",
            .@"type" => "type",
            .enumeration => "enum",
            .function => "function",
        };
    }
};

pub const DeclaredExport = struct {
    path: []const u8,
    kind: ExportKind,
    name: []const u8,
    line: usize,
    col: usize,
    self_used: bool,
};

pub const FindingKind = enum {
    unreferenced_file,
    unreferenced_export,
};

pub const Finding = struct {
    kind: FindingKind,
    export_kind: ?ExportKind = null,
    path: []const u8,
    name: []const u8 = "",
    line: usize = 1,
    col: usize = 1,
};

pub const Report = struct {
    arena: std.heap.ArenaAllocator,
    findings: []const Finding,
    pub fn deinit(self: *Report) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn formatFinding(writer: *std.Io.Writer, finding: Finding) !void {
    var temp = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer temp.deinit();

    const result = try run(temp.allocator(), .{ .Format = .{ .Warning = findingInput(finding) } });

    try writer.writeAll(result.Text);
}

pub fn scanZxExports(allocator: std.mem.Allocator, scratch: std.mem.Allocator, path: []const u8, source: []const u8) std.mem.Allocator.Error![]const DeclaredExport {
    var temp = std.heap.ArenaAllocator.init(scratch);

    defer temp.deinit();

    const result = try run(temp.allocator(), .{ .ScanExports = .{ .path = path, .source = source } });
    const rows = try allocator.alloc(DeclaredExport, result.Exports.len);

    errdefer allocator.free(rows);

    var initialized: usize = 0;

    errdefer for (rows[0..initialized]) |row| allocator.free(row.name);

    for (rows, result.Exports) |*row, item| {
        row.* = .{
            .path = path,
            .kind = @fromBackingInt(@intCast(item.kind)),
            .name = try allocator.dupe(u8, item.name),
            .line = @intCast(item.line),
            .col = @intCast(item.col),
            .self_used = item.self_used,
        };

        initialized += 1;
    }

    return rows;
}

pub const Collector = struct {
    arena: std.heap.ArenaAllocator,
    all_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    reachable_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    entry_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    wildcard_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    referenced_set: std.StringArrayHashMapUnmanaged(void) = .empty,
    exports: std.ArrayList(DeclaredExport) = .empty,
    exports_index: std.StringHashMapUnmanaged(usize) = .empty,
    pub const ReferencePair = struct { path: []const u8, name: []const u8 };

    pub fn init(backing: std.mem.Allocator) Collector {
        return .{ .arena = std.heap.ArenaAllocator.init(backing) };
    }

    pub fn deinit(self: *Collector) void {
        self.arena.deinit();

        self.* = undefined;
    }

    fn alloc(self: *Collector) std.mem.Allocator {
        return self.arena.allocator();
    }
    fn addPath(self: *Collector, map: *std.StringArrayHashMapUnmanaged(void), path: []const u8) std.mem.Allocator.Error![]const u8 {
        const gop = try map.getOrPut(self.alloc(), path);

        if (!gop.found_existing) {
            gop.key_ptr.* = try self.alloc().dupe(u8, path);
        }

        return gop.key_ptr.*;
    }
    pub fn markAll(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.all_set, path);
    }
    pub fn markReachable(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.reachable_set, path);
    }
    pub fn markEntry(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.entry_set, path);
    }
    pub fn markWildcard(self: *Collector, path: []const u8) std.mem.Allocator.Error!void {
        _ = try self.addPath(&self.wildcard_set, path);
    }
    pub fn markReference(self: *Collector, path: []const u8, name: []const u8) std.mem.Allocator.Error!void {
        if (path.len == 0 or name.len == 0) return;

        const key = try std.fmt.allocPrint(self.alloc(), "{s}\x00{s}", .{ path, name });

        _ = try self.referenced_set.getOrPut(self.alloc(), key);
    }
    pub fn recordExportDecl(self: *Collector, decl: DeclaredExport) std.mem.Allocator.Error!void {
        const owned_path = try self.alloc().dupe(u8, decl.path);
        const key = try std.fmt.allocPrint(self.alloc(), "{s}\x00{s}\x00{d}\x00{d}", .{ owned_path, decl.name, decl.line, decl.col });
        const gop = try self.exports_index.getOrPut(self.alloc(), key);

        if (gop.found_existing) {
            if (decl.self_used) self.exports.items[gop.value_ptr.*].self_used = true;

            return;
        }

        gop.value_ptr.* = self.exports.items.len;

        try self.exports.append(self.alloc(), .{
            .path = owned_path,
            .kind = decl.kind,
            .name = try self.alloc().dupe(u8, decl.name),
            .line = decl.line,
            .col = decl.col,
            .self_used = decl.self_used,
        });
    }

    pub fn recordExports(self: *Collector, path: []const u8, source: []const u8) std.mem.Allocator.Error!void {
        const owned_path = try self.addPath(&self.reachable_set, path);
        const found = try scanZxExports(self.alloc(), self.arena.child_allocator, owned_path, source);

        for (found) |decl| try self.recordExportDecl(decl);
    }
    pub fn recordRxGraph(self: *Collector, deps: anytype, sources: []const project.Source, rx_modules: anytype, stores: anytype, prefetched: anytype, exports_list: anytype) std.mem.Allocator.Error!void {
        _ = stores;
        _ = exports_list;

        const paths = deps.modules.items(.path);
        const edge_lists = deps.modules.items(.dependencies);

        for (paths, 0..) |p, row| {
            const is_std_source = (row < deps.sources.zx_count and row < sources.len and standard_sources.isSourcePath(sources[row].path)) or standard_sources.isSourcePath(p);

            if (!is_std_source) try self.markAll(p);
        }

        if (deps.entry < paths.len) try self.markEntry(paths[deps.entry]);

        for (deps.additional_roots) |root_row| {
            if (root_row < paths.len) try self.markEntry(paths[root_row]);
        }

        for (deps.order) |row| {
            if (row >= paths.len) continue;

            const owner_path = paths[row];

            try self.markReachable(owner_path);

            if (row < deps.sources.zx_count) {
                const is_std_source = (row < sources.len and standard_sources.isSourcePath(sources[row].path)) or standard_sources.isSourcePath(owner_path);

                if (!is_std_source) {
                    const src_text = sources[row].original orelse sources[row].source;

                    try self.recordExports(owner_path, src_text);
                }

                if (prefetched.get(row)) |version| {
                    switch (version.result.*) {
                        .native => |*native| try self.recordZxHeader(native.value.parsed.header(), sources[row].source, edge_lists[row], paths),
                        .indexed => |*indexed| try self.recordZxHeader(indexed.header(), sources[row].source, edge_lists[row], paths),
                    }
                }
            } else if (row < deps.sources.rx_end) {
                const mod_row = row - deps.sources.zx_count;

                if (mod_row < rx_modules.len) {
                    try self.recordRxModule(rx_modules[mod_row].node, edge_lists[row], paths);
                }
            }
        }
    }
    fn recordZxHeader(self: *Collector, header: anytype, source_text: []const u8, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        const count = header.importCount();

        for (0..count) |i| {
            const imp = project.import_view.get(header, i);
            var target_path: ?[]const u8 = null;

            for (edges) |edge| {
                if (edge.target == .source and edge.location.offset == imp.span.start) {
                    const target_row = edge.target.source;

                    if (target_row < paths.len) target_path = paths[target_row];

                    break;
                }
            }

            const target = target_path orelse continue;

            if (imp.wildcard) {
                try self.markWildcard(target);

                continue;
            }

            const is_braced = imp.span.end <= source_text.len and imp.span.start < imp.span.end and
                std.mem.indexOfScalar(u8, source_text[imp.span.start..imp.span.end], '{') != null;

            if (imp.kind == .function and !is_braced and !imp.exported) {
                continue;
            }

            const name_count = imp.nameCount();

            for (0..name_count) |k| {
                const orig = header.importSourceAt(i, k).text;

                try self.markReference(target, orig);
            }
        }
    }

    fn recordRxModule(self: *Collector, root_node: dsl.ast.Node, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();
        var aliases: std.StringHashMapUnmanaged([]const u8) = .empty;

        try self.collectRxAliases(&aliases, ta, root_node, edges, paths);

        const rows = try ta.alloc(Alias, aliases.count());
        var it = aliases.iterator();

        for (rows) |*row| {
            const item = it.next().?;

            row.* = .{ .name = item.key_ptr.*, .target_path = item.value_ptr.* };
        }

        try self.scanRxNode(rows, root_node, edges, paths);
    }
    fn findSourceEdge(edges: anytype, paths: []const []const u8, offset: usize) ?struct { path: []const u8, named: bool } {
        for (edges) |edge| {
            if (edge.target == .source and edge.location.offset == offset) {
                const idx = edge.target.source;

                if (idx < paths.len) return .{ .path = paths[idx], .named = edge.named };
            }
        }

        return null;
    }

    fn findAttr(node: dsl.ast.Node, name: []const u8) ?dsl.ast.Attribute {
        for (node.attributes) |attr| {
            if (std.mem.eql(u8, attr.name, name)) return attr;
        }

        return null;
    }
    fn collectRxAliases(self: *Collector, aliases: *std.StringHashMapUnmanaged([]const u8), ta: std.mem.Allocator, node: dsl.ast.Node, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        if (std.mem.eql(u8, node.name, "Type")) {
            if (findAttr(node, "from")) |from_attr| {
                if (findAttr(node, "as")) |as_attr| {
                    if (findSourceEdge(edges, paths, from_attr.value_location.offset)) |found| {
                        try aliases.put(ta, as_attr.value, found.path);
                    }
                }
            }
        }

        for (node.children) |child| {
            try self.collectRxAliases(aliases, ta, child, edges, paths);
        }
    }
    fn scanRxNode(self: *Collector, aliases: []const Alias, node: dsl.ast.Node, edges: anytype, paths: []const []const u8) std.mem.Allocator.Error!void {
        if (std.mem.eql(u8, node.name, "Call")) {
            if (findAttr(node, "fn")) |fn_attr| {
                if (findSourceEdge(edges, paths, fn_attr.value_location.offset)) |found| {
                    if (found.named) {
                        if (std.mem.lastIndexOfScalar(u8, fn_attr.value, '.')) |dot| {
                            try self.markReference(found.path, fn_attr.value[dot + 1 ..]);
                        }
                    }
                }
            }
        }

        for (node.attributes) |attr| {
            if (attr.kind == .expression) {
                try self.scanRxExpressionAliases(aliases, attr.value);
            }
        }

        for (node.children) |child| {
            try self.scanRxNode(aliases, child, edges, paths);
        }
    }
    fn scanRxExpressionAliases(self: *Collector, aliases: []const Alias, expr: []const u8) std.mem.Allocator.Error!void {
        if (aliases.len == 0) return;

        var temp = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer temp.deinit();

        const result = try run(temp.allocator(), .{ .ScanAliases = .{ .expr = expr, .aliases = aliases } });

        for (result.References) |ref| try self.markReference(ref.target_path, ref.member);
    }
    pub fn buildReport(self: *const Collector, backing: std.mem.Allocator, extra_all_files: []const []const u8) std.mem.Allocator.Error!Report {
        var temp = std.heap.ArenaAllocator.init(backing);

        defer temp.deinit();

        const ta = temp.allocator();
        const Export = std.meta.Elem(@FieldType(@FieldType(Rule.Input, "BuildReport"), "exports"));
        const exports = try ta.alloc(Export, self.exports.items.len);

        for (exports, self.exports.items) |*row, decl| {
            row.* = .{
                .path = decl.path,
                .name = decl.name,
                .kind = @backingInt(decl.kind),
                .line = decl.line,
                .col = decl.col,
                .self_used = decl.self_used,
            };
        }

        const keys = self.referenced_set.keys();
        const paths = try ta.alloc([]const u8, keys.len);
        const names = try ta.alloc([]const u8, keys.len);

        for (keys, paths, names) |key, *path, *name| {
            const sep = std.mem.indexOfScalar(u8, key, 0).?;
            path.* = key[0..sep];
            name.* = key[sep + 1 ..];
        }

        const result = try run(ta, .{ .BuildReport = .{
            .all_paths = self.all_set.keys(),
            .extra_all_files = extra_all_files,
            .reachable_paths = self.reachable_set.keys(),
            .entry_paths = self.entry_set.keys(),
            .wildcard_paths = self.wildcard_set.keys(),
            .ref_paths = paths,
            .ref_names = names,
            .exports = exports,
        } });

        var arena = std.heap.ArenaAllocator.init(backing);

        errdefer arena.deinit();

        const ra = arena.allocator();
        const findings = try ra.alloc(Finding, result.Findings.len);

        for (findings, result.Findings) |*row, item| {
            row.* = .{
                .kind = @fromBackingInt(@intCast(item.kind)),
                .export_kind = if (item.kind == 0) null else @as(ExportKind, @fromBackingInt(@intCast(item.export_kind))),
                .path = try ra.dupe(u8, item.path),
                .name = try ra.dupe(u8, item.name),
                .line = @intCast(item.line),
                .col = @intCast(item.col),
            };
        }

        return .{ .arena = arena, .findings = findings };
    }
    pub fn writeJson(self: *const Collector, io: std.Io, out_path: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();
        var refs: std.ArrayList(ReferencePair) = .empty;

        for (self.referenced_set.keys()) |key| {
            if (std.mem.indexOfScalar(u8, key, 0)) |sep| {
                try refs.append(ta, .{ .path = key[0..sep], .name = key[sep + 1 ..] });
            }
        }

        const ExportRow = struct {
            path: []const u8,
            kind: []const u8,
            name: []const u8,
            line: usize,
            col: usize,
            self_used: bool,
        };

        var export_rows = try ta.alloc(ExportRow, self.exports.items.len);

        for (self.exports.items, 0..) |decl, idx| {
            export_rows[idx] = .{
                .path = decl.path,
                .kind = decl.kind.label(),
                .name = decl.name,
                .line = decl.line,
                .col = decl.col,
                .self_used = decl.self_used,
            };
        }

        const Payload = struct {
            all_files: []const []const u8,
            reachable_files: []const []const u8,
            entry_files: []const []const u8,
            wildcards: []const []const u8,
            referenced: []const ReferencePair,
            exports: []const ExportRow,
        };

        const data = try std.json.Stringify.valueAlloc(ta, Payload{
            .all_files = self.all_set.keys(),
            .reachable_files = self.reachable_set.keys(),
            .entry_files = self.entry_set.keys(),
            .wildcards = self.wildcard_set.keys(),
            .referenced = refs.items,
            .exports = export_rows,
        }, .{});

        if (std.fs.path.dirname(out_path)) |dir| {
            if (dir.len != 0) try std.Io.Dir.cwd().createDirPath(io, dir);
        }

        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = data });
    }
    pub fn recordZxProject(self: *Collector, analyzed: anytype, sources: []const project.Source, entry_path: []const u8) std.mem.Allocator.Error!void {
        try self.markEntry(entry_path);

        for (analyzed.modules) |mod| {
            if (!standard_sources.isSourcePath(mod.path)) {
                try self.markAll(mod.path);
            }

            try self.markReachable(mod.path);

            var mod_source: ?[]const u8 = null;

            for (sources) |src| {
                if (std.mem.eql(u8, src.path, mod.path)) {
                    mod_source = src.original orelse src.source;

                    break;
                }
            }

            if (mod_source) |text| {
                if (!standard_sources.isSourcePath(mod.path)) {
                    try self.recordExports(mod.path, text);
                }
            }

            for (mod.imports) |imp| {
                if (imp.target.kind != .source) continue;

                if (imp.wildcard) {
                    try self.markWildcard(imp.target.path);

                    continue;
                }

                const is_braced = if (mod_source) |text|
                    imp.span.end <= text.len and imp.span.start < imp.span.end and
                        std.mem.indexOfScalar(u8, text[imp.span.start..imp.span.end], '{') != null

                else
                    imp.names.len > 1 or imp.exported;

                if (imp.kind == .function and !is_braced and !imp.exported) continue;

                const names = if (imp.source_names.len != 0) imp.source_names else imp.names;

                for (names) |orig| {
                    try self.markReference(imp.target.path, orig);
                }
            }
        }
    }
    pub fn mergeFrom(self: *Collector, other: *const Collector, member_root: []const u8, base_root: []const u8) std.mem.Allocator.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();

        for (other.all_set.keys()) |path| {
            try self.markAll(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.reachable_set.keys()) |path| {
            try self.markReachable(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.entry_set.keys()) |path| {
            try self.markEntry(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.wildcard_set.keys()) |path| {
            try self.markWildcard(try normalizeWorkspacePath(ta, path, member_root, base_root));
        }

        for (other.referenced_set.keys()) |key| {
            if (std.mem.indexOfScalar(u8, key, 0)) |sep| {
                const norm_path = try normalizeWorkspacePath(ta, key[0..sep], member_root, base_root);

                try self.markReference(norm_path, key[sep + 1 ..]);
            }
        }

        for (other.exports.items) |decl| {
            const norm_path = try normalizeWorkspacePath(ta, decl.path, member_root, base_root);

            try self.recordExportDecl(.{
                .path = norm_path,
                .kind = decl.kind,
                .name = decl.name,
                .line = decl.line,
                .col = decl.col,
                .self_used = decl.self_used,
            });
        }
    }
    pub fn mergeJson(self: *Collector, json_bytes: []const u8, scope: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.arena.child_allocator);

        defer arena.deinit();

        const ta = arena.allocator();
        const parsed = try std.json.parseFromSlice(std.json.Value, ta, json_bytes, .{});

        if (parsed.value != .object) return error.InvalidUnreferencedReport;

        const obj = parsed.value.object;

        if (obj.get("all_files") == null and obj.get("unreferenced_files") != null) {
            try self.mergeSummaryObject(ta, obj, scope);

            return;
        }

        try self.mergeStringArrayField(ta, obj, "all_files", scope, markAll);
        try self.mergeStringArrayField(ta, obj, "reachable_files", scope, markReachable);
        try self.mergeStringArrayField(ta, obj, "entry_files", scope, markEntry);
        try self.mergeStringArrayField(ta, obj, "wildcards", scope, markWildcard);

        if (obj.get("referenced")) |refs_val| {
            if (refs_val == .array) {
                for (refs_val.array.items) |item| {
                    if (item != .object) continue;

                    const raw_path = jsonString(item.object.get("path")) orelse "";
                    const name = jsonString(item.object.get("name")) orelse "";

                    if (raw_path.len == 0 or name.len == 0) continue;
                    if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

                    const path = try remapPackagePath(ta, raw_path, scope);

                    try self.markReference(path, name);
                }
            }
        }

        if (obj.get("exports")) |exports_val| {
            if (exports_val == .array) {
                for (exports_val.array.items) |item| {
                    if (item != .object) continue;

                    const raw_path = jsonString(item.object.get("path")) orelse "";

                    if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

                    const path = try remapPackagePath(ta, raw_path, scope);
                    const name = jsonString(item.object.get("name")) orelse continue;
                    const kind_str = jsonString(item.object.get("kind")) orelse "constant";
                    const line = jsonUsize(item.object.get("line")) orelse 1;
                    const col = jsonUsize(item.object.get("col")) orelse 1;
                    const self_used = jsonBool(item.object.get("self_used")) orelse false;

                    try self.recordExportDecl(.{
                        .path = path,
                        .kind = parseExportKind(kind_str),
                        .name = name,
                        .line = line,
                        .col = col,
                        .self_used = self_used,
                    });
                }
            }
        }
    }
    fn mergeSummaryObject(self: *Collector, ta: std.mem.Allocator, obj: std.json.ObjectMap, scope: []const u8) !void {
        try self.mergeStringArrayField(ta, obj, "unreferenced_files", scope, markAll);

        if (obj.get("unreferenced_exports")) |exports_val| {
            if (exports_val == .array) {
                for (exports_val.array.items) |item| {
                    if (item != .object) continue;

                    const raw_path = jsonString(item.object.get("path")) orelse "";

                    if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

                    const path = try remapPackagePath(ta, raw_path, scope);
                    const name = jsonString(item.object.get("name")) orelse continue;
                    const kind_str = jsonString(item.object.get("kind")) orelse "constant";
                    const line = jsonUsize(item.object.get("line")) orelse 1;
                    const col = jsonUsize(item.object.get("col")) orelse 1;

                    try self.recordExportDecl(.{
                        .path = path,
                        .kind = parseExportKind(kind_str),
                        .name = name,
                        .line = line,
                        .col = col,
                        .self_used = false,
                    });
                }
            }
        }
    }
    fn mergeStringArrayField(self: *Collector, ta: std.mem.Allocator, obj: std.json.ObjectMap, field_name: []const u8, scope: []const u8, add_fn: *const fn (*Collector, []const u8) std.mem.Allocator.Error!void) !void {
        const arr_val = obj.get(field_name) orelse return;

        if (arr_val != .array) return;

        for (arr_val.array.items) |item| {
            const raw_path = jsonString(item) orelse continue;

            if (std.mem.eql(u8, scope, "test") and isTestFixturePath(raw_path)) continue;

            const path = try remapPackagePath(ta, raw_path, scope);

            try add_fn(self, path);
        }
    }
};

fn jsonString(maybe: ?std.json.Value) ?[]const u8 {
    const val = maybe orelse return null;

    return if (val == .string) val.string else null;
}

fn jsonUsize(maybe: ?std.json.Value) ?usize {
    const val = maybe orelse return null;

    return switch (val) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    };
}

fn jsonBool(maybe: ?std.json.Value) ?bool {
    const val = maybe orelse return null;

    return if (val == .bool) val.bool else null;
}

fn parseExportKind(label: []const u8) ExportKind {
    if (std.mem.eql(u8, label, "type")) return .@"type";
    if (std.mem.eql(u8, label, "enum")) return .enumeration;
    if (std.mem.eql(u8, label, "function")) return .function;

    return .constant;
}

pub fn isTestFixturePath(path: []const u8) bool {
    return (run(std.heap.page_allocator, .{ .Fixture = path }) catch unreachable).Fixture;
}

pub fn remapPackagePath(allocator: std.mem.Allocator, path: []const u8, scope: []const u8) std.mem.Allocator.Error![]const u8 {
    const result = try run(allocator, .{ .Path = .{ .RemapPath = .{ .path = path, .scope = scope } } });

    return result.Text;
}

pub fn normalizeWorkspacePath(allocator: std.mem.Allocator, path: []const u8, member_root: []const u8, base_root: []const u8) std.mem.Allocator.Error![]const u8 {
    var temp = std.heap.ArenaAllocator.init(allocator);

    defer temp.deinit();

    const result = try run(temp.allocator(), .{ .Path = .{ .NormalizePath = .{
        .path = path,
        .member_root = member_root,
        .base_root = base_root,
    } } });

    return allocator.dupe(u8, result.Text);
}

fn findingInput(item: Finding) FindingInput {
    return .{
        .kind = @backingInt(item.kind),
        .export_kind = @backingInt(item.export_kind orelse .constant),
        .path = item.path,
        .name = item.name,
        .line = item.line,
        .col = item.col,
    };
}

fn reportInput(allocator: std.mem.Allocator, manifests: usize, collector: *const Collector, report: *const Report) !ReportInput {
    const rows = try allocator.alloc(FindingInput, report.findings.len);

    for (rows, report.findings) |*row, item| row.* = findingInput(item);

    return .{
        .manifests = manifests,
        .all_files_count = collector.all_set.count(),
        .reachable_files_count = collector.reachable_set.count(),
        .exports_count = collector.exports.items.len,
        .findings = rows,
    };
}

pub fn formatMergedJson(allocator: std.mem.Allocator, manifest_count: usize, collector: *const Collector, report: *const Report) ![]u8 {
    var temp = std.heap.ArenaAllocator.init(allocator);

    defer temp.deinit();

    const input = try reportInput(temp.allocator(), manifest_count, collector, report);
    const result = try run(temp.allocator(), .{ .Format = .{ .MergedJson = input } });

    return allocator.dupe(u8, result.Text);
}

pub fn writeSummary(writer: *std.Io.Writer, manifest_count: usize, collector: *const Collector, report: *const Report) !void {
    var temp = std.heap.ArenaAllocator.init(collector.arena.child_allocator);

    defer temp.deinit();

    const input = try reportInput(temp.allocator(), manifest_count, collector, report);
    const result = try run(temp.allocator(), .{ .Format = .{ .Summary = input } });

    try writer.writeAll(result.Text);
}

pub fn emitMergedReport(io: std.Io, allocator: std.mem.Allocator, manifest_count: usize, collector: *const Collector, report: *const Report, json_mode: bool, out_json_path: []const u8, stdout: *std.Io.Writer) !void {
    if (out_json_path.len != 0 or json_mode) {
        const json_text = try formatMergedJson(allocator, manifest_count, collector, report);

        if (out_json_path.len != 0) {
            if (std.fs.path.dirname(out_json_path)) |dir| {
                if (dir.len != 0) try std.Io.Dir.cwd().createDirPath(io, dir);
            }

            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_json_path, .data = json_text });
        }

        if (json_mode) {
            try stdout.writeAll(json_text);
            try stdout.writeByte('\n');

            return;
        }
    }

    for (report.findings) |finding| {
        if (finding.kind == .unreferenced_file) try formatFinding(stdout, finding);
    }

    for (report.findings) |finding| {
        if (finding.kind == .unreferenced_export) try formatFinding(stdout, finding);
    }

    try writeSummary(stdout, manifest_count, collector, report);
}

pub const ReportsOptions = struct {
    reports: []const []const u8,
    json_mode: bool = false,
    out_json: []const u8 = "",
    fail_on_findings: bool = false,
};

pub fn runReports(io: std.Io, allocator: std.mem.Allocator, opts: ReportsOptions, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    if (opts.reports.len == 0) {
        try stderr.writeAll("[report_unreferenced] ERROR: specify --reports <file...>\n");

        return false;
    }

    var collector = Collector.init(allocator);

    defer collector.deinit();

    for (opts.reports) |spec| {
        var scope: []const u8 = "compiler";
        var path: []const u8 = spec;

        if (std.mem.indexOfScalar(u8, spec, '=')) |eq| {
            const candidate_scope = spec[0..eq];

            if (std.mem.indexOfAny(u8, candidate_scope, "/\\.") == null and candidate_scope.len != 0) {
                scope = candidate_scope;
                path = spec[eq + 1 ..];
            }
        }

        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);

        try collector.mergeJson(bytes, scope);
    }

    var report = try collector.buildReport(allocator, &.{});

    defer report.deinit();

    try emitMergedReport(io, allocator, opts.reports.len, &collector, &report, opts.json_mode, opts.out_json, stdout);

    return !opts.fail_on_findings or report.findings.len == 0;
}

pub fn analyzeZxProject(allocator: std.mem.Allocator, analyzed: anytype, sources: []const project.Source, entry_path: []const u8, all_project_files: []const []const u8) std.mem.Allocator.Error!Report {
    var collector = Collector.init(allocator);

    defer collector.deinit();

    try collector.recordZxProject(analyzed, sources, entry_path);

    return collector.buildReport(allocator, all_project_files);
}
