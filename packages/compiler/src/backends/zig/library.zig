const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const facade_scratch = @import("../facade/scratch.zig");
const zx = @import("zx");
const memory = zx.memory;
const Batch = modules.Batch;
const FunctionId = zx.ir.FunctionId;
const PublicMember = @import("genz").zx.modules.PublicMember;
const Library = model.Result;
const Export = model.Export;
const model = @import("../../library/root.zig");
const frontend = @import("frontend");
const validation = frontend.project.compiled;
const modules = @import("modules.zig");
const name_generator = @import("genz").zx.names;
const references = @import("genz").zx.references;
const Cache = @import("cache.zig");
const appendImportIfNeeded = @import("ref_fn_support.zig").appendImportIfNeeded;
const appendReferencedNativeImports = @import("ref_fn_support.zig").appendReferencedNativeImports;
const Rendered = @import("genz").zx.modules.Rendered;
const RenderCache = @import("ref_fn_support.zig").RenderCache;
pub const HostError = std.mem.Allocator.Error || error{InternalOverflow};
pub const Error = modules.Error || modules.state.Error || error{ InvalidLibrary, InvalidModule, OwnershipConflict, SourceTooLarge };

fn mapHostErr(err: anyerror) HostError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}

pub const IoRequirement = enum(u8) {
    unknown = 0,
    disabled = 1,
    enabled = 2,
};

pub const PublicModule = struct {
    name: []const u8,
    file: modules.File,
    value_entry: bool = false,
    state_entry: bool = false,
    state_companion: []const u8 = "",
    allocator_entry: bool = false,
    pending_entry: bool = false,
    constant_only: bool = false,
    io_requirement: IoRequirement = .unknown,
    requires_process: bool = false,
};

pub const SourceRoot = struct { prefix: []const u8 = "", path: []const u8 };

pub const Options = struct {
    compact: bool = true,
    signatures: bool = false,
    type_names: bool = true,
    ownership_audit_io: ?std.Io = null,
    source_roots: []const SourceRoot = &.{},
    ownership_audit_writer: ?*std.Io.Writer = null,
};

pub const Bundle = struct {
    arena: std.heap.ArenaAllocator,
    public_modules: []const PublicModule,
    types: []const u8,
    type_declarations: ?@import("output.zig").tree.RawSource = null,
    signatures: ?[]const u8 = null,
    signature_declarations: ?@import("output.zig").tree.RawSource = null,
    modules: []const modules.File,
    type_names: []const []const u8,
    native_modules: @import("zx").ir.NativeModuleTable,
    store_initializers: []const modules.StoreInitializer = &.{},
    pub fn deinit(self: *Bundle) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn createCached(allocator: std.mem.Allocator, library: *const model.Result, cache: ?*Cache) Error!Bundle {
    return createCachedWith(allocator, library, cache, true);
}

pub fn createCachedWith(allocator: std.mem.Allocator, library: *const model.Result, cache: ?*Cache, compact: bool) Error!Bundle {
    return create(allocator, allocator, library, cache, false, false, .{ .compact = compact });
}

/// A bundle of files that import each other, held in memory from `output`; what building it needs only meanwhile
/// comes from `allocator`.
pub fn createFilesCachedConcurrentWith(allocator: std.mem.Allocator, output: std.mem.Allocator, library: *const model.Result, cache: ?*Cache, options: Options) Error!Bundle {
    return create(allocator, output, library, cache, true, true, options);
}

fn create(allocator: std.mem.Allocator, output: std.mem.Allocator, library: *const model.Result, cache: ?*Cache, file_imports: bool, comptime concurrent_analysis: bool, options: Options) Error!Bundle {
    if (frontend.checks_internal_ir) try validation.validate(allocator, library.graph()) else try validation.validateHeader(&library.program, library.exports.len);

    var arena = std.heap.ArenaAllocator.init(output);

    errdefer arena.deinit();

    var publication_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer publication_arena.deinit();

    const owned = arena.allocator();
    const workspace = publication_arena.allocator();
    const prof = zx.profile;
    const program = try @import("genz").zx.prepareWithWorkspace(workspace, allocator, library.program);

    prof.mark("04_prepare_done");

    const publication = try planPublication(workspace, library, program.functions.count(), program.type_only);
    const manifest_digest = publication.manifest_digest;
    const keeps_memo = if (cache) |store| store.keeps_memo else false;
    var loaded = if (keeps_memo) null else try Cache.loadMemoFor(cache, allocator, manifest_digest);

    if (loaded) |*value| value.borrow_planned = true;

    defer if (loaded) |*value| value.deinit();

    if (keeps_memo) cache.?.setManifestDigest(manifest_digest);

    const memo = if (loaded) |*value| value else if (keeps_memo) try cache.?.keepMemo() else null;
    const Analysis = @import("genz").zx.modules.Analysis;

    const analysis_roots: []const FunctionId = if (library.store_initializers.len == 0)
        publication.roots

    else blk: {
        const combined = try workspace.alloc(FunctionId, publication.roots.len + library.store_initializers.len);

        @memcpy(combined[0..publication.roots.len], publication.roots);

        for (library.store_initializers, combined[publication.roots.len..]) |initializer, *dst| dst.* = initializer.function;

        break :blk combined;
    };

    var batch = initialized: {
        var analysis = if (concurrent_analysis) try Analysis.createRememberedConcurrent(allocator, program, analysis_roots, memo) else try Analysis.createRemembered(allocator, program, analysis_roots, memo);

        errdefer analysis.deinit();
        prof.mark("05_genz_analysis_done");

        const identities = try name_generator.createWith(owned, allocator, program, library.nominal_types, .{ .io = analysis.value.io, .process = analysis.value.process });
        var result = modules.Batch.fromAnalysis(allocator, program, identities, cache, analysis);

        result.names.shard_functions = file_imports;

        break :initialized result;
    };

    batch.compact = options.compact;
    batch.borrow_cached = true;
    const identities = batch.names;

    defer batch.deinit();

    if (loaded) |*value| {
        try Cache.saveMemoFor(cache, allocator, value, manifest_digest);

        value.deinit();

        loaded = null;
    }

    if (options.ownership_audit_io) |audit_io| try auditOwnershipFromAnalysis(audit_io, options.source_roots, options.ownership_audit_writer, program, batch.analysis.value);

    var prepared_library = library.*;
    prepared_library.program = program;
    var entries_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer entries_arena.deinit();

    const entries = try publishEntries(owned, entries_arena.allocator(), &prepared_library, &batch, publication, file_imports);
    const graph = try references.plan(workspace, allocator, program.functions, entries.roots, publication.member_ids);
    const prune_types = entries.roots.len <= 1;
    const type_program = if (entries.roots.len == 1) entries.roots[0].* else program;
    batch.reachable_functions = graph.needed;
    batch.prune_unreachable_types = prune_types;
    batch.thread_needed = try references.thread(workspace, allocator, program, entries.roots, identities.functions, graph.needed, batch.analysis.value.value.values);

    const units = try modules.publishFunctionUnits(workspace, graph, publication.regular, batch.analysis.value.value.values);

    prof.mark("05b_entries_plan_done");

    var type_decls: ?@import("output.zig").tree.RawSource = null;

    const type_source: []const u8 = if (file_imports) blk: {
        var type_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer type_arena.deinit();

        const needed: ?[]const bool = if (prune_types or graph.count < graph.needed.len) graph.needed else null;

        const type_ast = try @import("genz").zx.modules.typeDeclarationNodesReachable(
            type_arena.allocator(),
            std.heap.page_allocator,
            type_program,
            identities,
            batch.analysis.value,
            needed,
            prune_types,
        );

        type_decls = try @import("output.zig").tree.extractRawSourceWith(owned, &type_ast, options.compact);

        break :blk &.{};
    } else blk: {
        var type_batch = batch;

        type_batch.program = type_program;

        break :blk try type_batch.emit(owned, .types);
    };

    prof.mark("06_types_done");

    if (entries.modules.len > 1 and zx.parallel.width() > 1) {
        const EntrySlot = struct {
            name: []const u8 = &.{},
            key: [32]u8 = undefined,
            fetched: Cache.Fetched = .{},
            rendered: ?Rendered = null,
        };

        const EntryTask = struct {
            batches: []const Batch,
            cache: ?*Cache,
            slots: []EntrySlot,
            outputs: []zx.Arena,
            scratches: []zx.Arena,
            next: std.atomic.Value(usize) = .init(0),
            failure: std.atomic.Value(u32) = .init(0),
            fn run(self: *@This(), participant: usize) void {
                const worker_output = self.outputs[participant].allocator();
                const scratch = &self.scratches[participant];

                while (self.failure.load(.monotonic) == 0) {
                    const index = self.next.fetchAdd(1, .monotonic);

                    if (index >= self.batches.len) return;

                    self.step(index, worker_output, scratch) catch |err| {
                        _ = self.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                        return;
                    };
                }
            }
            fn step(self: *@This(), index: usize, worker_output: std.mem.Allocator, scratch: *zx.Arena) modules.Error!void {
                defer scratch.reset(4 << 20);

                const entry_batch = &self.batches[index];

                if (self.cache) |store| {
                    const found = try entry_batch.identifyWithScratch(worker_output, scratch.allocator(), .entry);
                    const fetched = try store.fetchRendered(found.name, found.key, scratch.allocator());

                    self.slots[index] = .{
                        .name = found.name,
                        .key = found.key,
                        .fetched = fetched,
                        .rendered = if (fetched.source == null) try entry_batch.generateRendered(worker_output, scratch.allocator(), .entry) else null,
                    };
                } else {
                    self.slots[index] = .{
                        .rendered = try entry_batch.generateRendered(worker_output, scratch.allocator(), .entry),
                    };
                }
            }
        };

        const worker_count: usize = @min(entries.modules.len, zx.parallel.width(), 16);
        const slots = try workspace.alloc(EntrySlot, entries.modules.len);

        @memset(slots, .{});
        errdefer if (cache) |store| for (slots) |slot| store.releaseFetched(slot.fetched);

        const outputs = try workspace.alloc(zx.Arena, worker_count);
        const scratches = try workspace.alloc(zx.Arena, worker_count);

        for (outputs, scratches) |*out_arena, *scratch_arena| {
            out_arena.* = .init(std.heap.page_allocator);
            scratch_arena.* = .init(std.heap.page_allocator);
        }

        defer {
            for (outputs, scratches) |*out_arena, *scratch_arena| {
                out_arena.deinit();
                scratch_arena.deinit();
            }
        }

        var task: EntryTask = .{
            .batches = entries.batches,
            .cache = cache,
            .slots = slots,
            .outputs = outputs,
            .scratches = scratches,
        };

        zx.parallel.spread(EntryTask, &task, EntryTask.run, worker_count);

        const code = task.failure.load(.monotonic);

        if (code != 0) return @as(modules.Error, @errorCast(@errorFromInt(@as(u16, @intCast(code)))));

        for (entries.modules, slots) |*facade, *slot| {
            const rendered = if (slot.rendered) |fresh| blk: {
                if (cache) |store| {
                    _ = try store.record(slot.name, slot.key, &slot.fetched);

                    try RenderCache.put(store, slot.name, slot.key, fresh);
                }

                break :blk Rendered{
                    .source = try owned.dupe(u8, fresh.source),
                    .uses_standard = fresh.uses_standard,
                    .regular_calls = try Rendered.dupeCalls(owned, fresh.regular_calls),
                };
            } else try RenderCache.read(owned, (try cache.?.record(slot.name, slot.key, &slot.fetched)).?);

            facade.file.source = rendered.source;
            facade.file.regular_calls = rendered.regular_calls;
            facade.file.imports = try appendReferencedNativeImports(owned, try appendImportIfNeeded(owned, facade.file.imports, "zxc_standard", rendered.uses_standard), rendered.source, program.native_modules.import_names);
        }
    } else if (entries.modules.len != 0) {
        var entry_scratch: zx.Arena = .init(allocator);

        defer entry_scratch.deinit();

        for (entries.modules, entries.batches) |*facade, *entry_batch| {
            const rendered = try entry_batch.emitWithDeps(owned, entry_scratch.allocator(), .entry);

            facade.file.source = rendered.source;
            facade.file.regular_calls = rendered.regular_calls;
            facade.file.imports = try appendReferencedNativeImports(owned, try appendImportIfNeeded(owned, facade.file.imports, "zxc_standard", rendered.uses_standard), rendered.source, program.native_modules.import_names);

            entry_scratch.reset(4 << 20);
        }
    }

    const initializers = try InitializerPublication.publishBacked(owned, &batch, library.store_initializers);
    var support: std.ArrayList(modules.File) = .fromOwnedSlice(initializers.files);
    var state: modules.state.Bindings = .{ .allocator = owned, .temporary = workspace, .initializers = initializers.entries, .cache = cache };

    if (file_imports) for (entries.modules, entries.roots[0..entries.modules.len]) |*facade, root| {
        if (root.stores.count() == 0) continue;

        const companion = try modules.state.bind(&state, root, identities, .{ .io = facade.io_requirement == .enabled, .process = facade.requires_process }, facade.file.name, true);

        facade.state_companion = companion.name;

        try support.append(owned, companion);
    };

    _ = entries_arena.reset(.free_all);

    const native_modules = try modules.nativeModules(owned, program);
    const root_calls = try workspace.alloc([]const []const u8, entries.modules.len);
    var uses_standard = false;

    for (entries.modules, root_calls) |facade, *slot| {
        slot.* = facade.file.regular_calls;
        uses_standard = uses_standard or modules.usesStandard(&.{facade.file});
    }

    const files = try modules.functionFilesFrom(owned, &batch, units, native_modules.import_names, root_calls, support.items);

    prof.mark("06b_funcs_done");

    var sig_decls: ?@import("output.zig").tree.RawSource = null;

    const signatures = if (options.signatures) blk: {
        const select = zx.facade.Operation(@import("generated_compiler_facade"), "LibrarySignatureSelect", "library_signature_select");
        const SelectIn = select.ValueInput;
        const UnitView = @FieldType(SelectIn, "units");
        const files_view = zx.memory.borrowReadFields(.{ .names = "name", .variants = "variants", .inline_names = "inline_names", .imports = "imports" }, files);
        const entry_imports = zx.memory.borrowNestedColumn([]const []const u8, &.{ "file", "imports" }, entries.modules);
        const support_imports = zx.memory.borrowReadColumn([]const []const u8, "imports", support.items);
        const unit_ids = zx.memory.borrowReadColumn(FunctionId, "id", units);
        const unit_regular = zx.memory.borrowReadColumn(bool, "regular", units);

        const planned = select.executeCanonical(workspace, .{
            .files = files_view.bind(@FieldType(SelectIn, "files")),
            .entry_imports = zx.columns.pointer(@FieldType(SelectIn, "entry_imports"), &entry_imports),
            .support_imports = zx.columns.pointer(@FieldType(SelectIn, "support_imports"), &support_imports),
            .function_names = identities.functions,
            .units = .{ .ids = zx.columns.pointer(@FieldType(UnitView, "ids"), &unit_ids), .regular = zx.columns.pointer(@FieldType(UnitView, "regular"), &unit_regular), .count = units.len },
        }) catch |err| return mapHostErr(err);

        const tree = @import("output.zig").tree;
        const chunk_size = 512;
        const selected = try workspace.alloc(@import("genz").zx.modules.FunctionUnit, planned.selected_rows.len);
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var count: usize = 0;

        // Preserve the lowerer's first occurrence of each module name across chunks.
        if (selected.len > chunk_size) try seen.ensureTotalCapacity(workspace, @intCast(selected.len));

        for (planned.selected_rows) |row| {
            const unit = units[@intCast(row)];

            if (selected.len > chunk_size) {
                const name = identities.functions[@backingInt(unit.id)];

                if (seen.getOrPutAssumeCapacity(name).found_existing) continue;
            }

            selected[count] = unit;
            count += 1;
        }

        const sig_units = selected[0..count];

        const extracted = extract: {
            const lower = @import("genz").zx.modules.functionSignatureDeclarations;
            var sig_arena = zx.Arena.init(std.heap.page_allocator);

            defer sig_arena.deinit();

            const scratch = sig_arena.allocator();

            if (sig_units.len <= chunk_size) {
                const sig_ast = try lower(scratch, std.heap.page_allocator, program, identities, batch.analysis.value, sig_units, batch.thread_needed);

                break :extract try tree.extractRawSourceWith(owned, &sig_ast, options.compact);
            }

            var merger: tree.RawSourceMerger = .{};
            var start: usize = 0;

            while (start < sig_units.len) {
                const end = @min(start + chunk_size, sig_units.len);
                const sig_ast = try lower(scratch, std.heap.page_allocator, program, identities, batch.analysis.value, sig_units[start..end], batch.thread_needed);
                const chunk = try tree.extractRawSourceWith(scratch, &sig_ast, options.compact);

                try merger.append(workspace, owned, chunk);

                sig_arena.reset(512 << 10);

                start = end;
            }

            break :extract try merger.finish(owned);
        };

        sig_decls = extracted;

        const assemble = zx.facade.Operation(@import("generated_compiler_facade"), "LibrarySignatureAssemble", "library_signature_assemble");

        break :blk assemble.executeCanonical(owned, .{
            .names = extracted.names,
            .sources = extracted.sources,
            .exported = extracted.exported,
            .root_decl_names = planned.root_decl_names,
        }) catch |err| return mapHostErr(err);
    } else null;

    prof.mark("06c_sigs_done");

    const type_names = if (options.type_names) try modules.typeNamesAnalyzed(owned, batch.backing, program, identities, batch.analysis.value.value.state) else &.{};

    return .{
        .arena = arena,
        .public_modules = entries.modules,
        .types = type_source,
        .type_declarations = type_decls,
        .signatures = signatures,
        .signature_declarations = sig_decls,
        .modules = files,
        .type_names = type_names,
        .native_modules = try ensureStandardNativeModule(owned, native_modules, uses_standard or modules.usesStandard(files)),
        .store_initializers = initializers.entries,
    };
}

const AuditSource = struct { path: []const u8, text: []const u8 };

fn resolveAuditSource(io: std.Io, alloc: std.mem.Allocator, source_roots: []const SourceRoot, file_part: []const u8) AuditSource {
    var best: ?SourceRoot = null;

    for (source_roots) |root| {
        if (std.mem.startsWith(u8, file_part, root.prefix) and (best == null or root.prefix.len > best.?.prefix.len)) best = root;
    }

    if (best) |root| {
        const rel = std.mem.trimStart(u8, file_part[root.prefix.len..], "/\\");

        if (std.fs.path.join(alloc, &.{ root.path, rel })) |full| {
            if (std.Io.Dir.cwd().readFileAlloc(io, full, alloc, .limited(8 * 1024 * 1024))) |text| return .{ .path = full, .text = text } else |_| {}
        } else |_| {}
    }

    return .{ .path = file_part, .text = std.Io.Dir.cwd().readFileAlloc(io, file_part, alloc, .limited(8 * 1024 * 1024)) catch "" };
}

fn auditOwnershipFromAnalysis(io: std.Io, source_roots: []const SourceRoot, writer: ?*std.Io.Writer, program: zx.ir.Program, analyzed: @import("genz").zx.function_analysis) Error!void {
    const raw = if (std.c.getenv("ZXC_CHECK_OWNERSHIP")) |val| std.mem.span(val) else "";

    if (writer == null and std.mem.eql(u8, raw, "0")) return;

    const print_summary = std.mem.eql(u8, raw, "1") or std.mem.eql(u8, raw, "audit");
    var audit_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer audit_arena.deinit();

    const alloc = audit_arena.allocator();
    const loop_copy = @import("genz").zx.loop_copy;
    const conflicts = try loop_copy.analyzeOwnershipConflictsFromAnalysis(alloc, std.heap.page_allocator, program, analyzed);

    defer loop_copy.deinitWarnings(alloc, conflicts);

    if (conflicts.len == 0 and !print_summary) return;

    var counts: [@typeInfo(loop_copy.Reason).@"enum".field_names.len]usize = @splat(0);
    var buf: std.Io.Writer.Allocating = .init(alloc);
    var sources: std.StringHashMapUnmanaged(AuditSource) = .empty;
    var lines: loop_copy.LineCache = .empty;

    for (conflicts) |c| {
        counts[@backingInt(c.reason)] += 1;

        const raw_path = if (c.function_index) |i| if (i < program.functions.files.len) program.functions.files[i] else "<entry>" else "<entry>";
        const file = std.mem.sliceTo(raw_path, '#');
        const virtual = file.len == 0 or file[0] == '<';
        const key = if (virtual) raw_path else file;
        const entry = try sources.getOrPut(alloc, key);

        if (!entry.found_existing) {
            entry.value_ptr.* = if (virtual) .{ .path = raw_path, .text = "" } else resolveAuditSource(io, alloc, source_roots, file);
        }

        const resolved = entry.value_ptr.*;
        const offsets = try loop_copy.cachedLines(&lines, alloc, resolved.path, resolved.text);

        loop_copy.formatConflictWithLines(&buf.writer, resolved.path, resolved.text, c, offsets) catch return error.OutOfMemory;
    }

    const fmt = "{s}[ownership-audit] total={d} subsequent_ref={d} alias_binding={d} loop_capture={d} borrowed_input={d} shared_storage={d} missing_capacity={d} readonly_constant={d}\n";
    const args = .{ buf.written(), conflicts.len, counts[0], counts[1], counts[2], counts[3], counts[4], counts[5], counts[6] };

    if (writer) |w| w.print(fmt, args) catch return error.OutOfMemory else std.debug.print(fmt, args);
    if (conflicts.len > 0) return error.OwnershipConflict;
}

pub const PublicationPlan = struct {
    roots: []const FunctionId,
    member_ids: []const FunctionId,
    members: []PublicMember,
    ends: []const u64,
    regular: []const u8,
    constant_only: []const bool = &.{},
    manifest_digest: [32]u8,
};

fn planPublication(workspace: std.mem.Allocator, library: *const model.Result, function_count: usize, type_only: bool) HostError!PublicationPlan {
    const exports = library.exports;
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryPublication", "library_publication");
    const Input = rule.ValueInput;
    const Source = @FieldType(Input, "source");
    const Manifest = @FieldType(Input, "manifest");
    const ids = memory.borrowListColumn(?u32, "members", "id", exports);
    const defaults = memory.borrowOptionalU32Column("function", exports);
    const names = memory.borrowListColumn([]const u8, "members", "name", exports);
    const types = memory.borrowListColumn([]const u8, "types", "name", exports);
    const constants = memory.borrowListColumn([]const u8, "constants", "name", exports);
    const export_names = memory.borrowTextColumn("name", exports);
    const export_paths = memory.borrowTextColumn("path", exports);

    const collected = rule.executeCanonical(workspace, .{
        .function_count = function_count,
        .types = zx.columns.pointer(@FieldType(Input, "types"), &types),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .type_only = type_only,
        .source = .{
            .count = exports.len,
            .defaults = zx.columns.pointer(@FieldType(Source, "defaults"), &defaults),
            .member_ids = zx.columns.pointer(@FieldType(Source, "member_ids"), &ids),
            .member_names = zx.columns.pointer(@FieldType(Source, "member_names"), &names),
        },
        .manifest = .{
            .file_name = library.program.file_name,
            .export_count = exports.len,
            .export_names = zx.columns.pointer(@FieldType(Manifest, "export_names"), &export_names),
            .export_paths = zx.columns.pointer(@FieldType(Manifest, "export_paths"), &export_paths),
            .function_files = library.program.functions.files,
        },
    }) catch |err| return mapHostErr(err);

    return .{
        .roots = @ptrCast(collected.roots),
        .member_ids = @ptrCast(collected.member_ids),
        .members = try zx.columns.bridge([]PublicMember, workspace, collected.members),
        .ends = collected.ends,
        .regular = collected.regular,
        .constant_only = collected.constant_only,
        .manifest_digest = collected.manifest_digest[0..32].*,
    };
}

const Published = struct { modules: []PublicModule, batches: []Batch, roots: []*const zx.ir.Program };

fn publishEntries(owned: std.mem.Allocator, workspace: std.mem.Allocator, library: *const Library, batch: *const Batch, plan: PublicationPlan, file_imports: bool) Error!Published {
    const count = library.exports.len;

    const published: Published = .{
        .modules = try owned.alloc(PublicModule, count),
        .batches = try workspace.alloc(Batch, count),
        .roots = try workspace.alloc(*const zx.ir.Program, count + library.store_initializers.len),
    };

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "LibraryPublishEntries", "library_publish_entries");
    const Input = rule.ValueInput;
    const names = memory.borrowTextColumn("name", library.exports);
    const defaults = memory.borrowOptionalU32Column("function", library.exports);

    const entries = rule.executeCanonical(workspace, .{
        .ends = plan.ends,
        .constant_only = plan.constant_only,
        .names = zx.columns.pointer(@FieldType(Input, "names"), &names),
        .defaults = zx.columns.pointer(@FieldType(Input, "defaults"), &defaults),
        .functions = zx.columns.borrow(@FieldType(Input, "functions"), &library.program.functions),
        .file_imports = file_imports,
    }) catch |err| return mapHostErr(err);

    for (entries, 0..) |entry, index| {
        var view = try library.moduleMetadata(index);
        const body_changed = entry.selected != null or entry.forwarded != null;

        if (entry.selected) |body| try frontend.applyFunctionBody(owned, &view, body);
        if (entry.forwarded) |body| try frontend.applyForwardedBody(workspace, &view, body);

        const identity = try InitializerPublication.Identity.pack(owned, entry.name, entry.prefix, entry.digest);
        const first: usize = @intCast(entry.first);
        const end: usize = @intCast(entry.end);
        const entry_batch = &published.batches[index];
        entry_batch.* = batch.*;
        entry_batch.program = view;
        entry_batch.public_members = plan.members[first..end];

        if (body_changed or !view.type_only) try entry_batch.analysis.value.reentry(workspace, entry_batch.backing, view);

        const program = &entry_batch.program;
        const imports = if (first == end and program.expressions.kinds.len == 0 and program.contracts.expressions.len == 0) &.{} else try references.imports(owned, entry_batch.backing, program.expressions, program.contracts, entry_batch.names.functions, plan.member_ids[first..end]);
        const flags = entry_batch.analysis.value.entry_flags;
        const has_entry = !program.type_only;

        published.modules[index] = .{
            .name = identity.identity,
            .value_entry = has_entry and flags.value,
            .state_entry = has_entry and flags.state,
            .allocator_entry = has_entry and flags.allocator,
            .pending_entry = has_entry and program.stores.count() > 0,
            .constant_only = entry.constant_only,
            .io_requirement = if (flags.io) .enabled else .disabled,
            .requires_process = flags.process,
            .file = .{ .name = identity.module, .source = &.{}, .imports = imports },
        };

        published.roots[index] = program;
    }

    const initializers = try workspace.alloc(zx.ir.Program, library.store_initializers.len);

    for (initializers, library.store_initializers, published.roots[count..]) |*root, initializer, *slot| {
        const id = @backingInt(initializer.function);
        root.* = library.program;
        root.expressions = library.program.functions.expressions[id];
        root.contracts = library.program.functions.contracts[id];
        slot.* = root;
    }

    return published;
}

pub const InitializerPublication = struct {
    const ir = zx.ir;
    const Names = @import("genz").zx.modules.Names;

    file: modules.File,
    entry: modules.StoreInitializer,
    pub fn emit(output: std.mem.Allocator, backing: std.mem.Allocator, identity: []const u8, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
        return emitWith(output, backing, identity, version, program, names, cache, true);
    }
    pub fn emitWith(output: std.mem.Allocator, backing: std.mem.Allocator, identity: []const u8, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache, compact: bool) modules.Error!@This() {
        const published = try Identity.create(output, .Store, identity);
        var view = program.*;
        view.file_name = published.module;
        const rendered = try modules.emitBackedRendered(output, backing, view, names, .entry, cache, compact);

        return .{
            .file = .{ .name = published.module, .source = rendered.source, .regular_calls = rendered.regular_calls, .imports = try appendImportIfNeeded(output, &.{}, "zxc_standard", rendered.uses_standard) },
            .entry = .{ .identity = published.identity, .schema_version = version, .module_name = published.module, .type_name = names.types[@backingInt(view.output_type)] },
        };
    }
    pub const Identity = struct {
        const entry = zx.facade.Operation(@import("generated_compiler_facade"), "PublicationName", "publication_name");
        const Kind = @FieldType(entry.ValueInput, "kind");
        identity: []const u8,
        module: []const u8,
        pub fn create(allocator: std.mem.Allocator, comptime kind: Kind, name: []const u8) std.mem.Allocator.Error!@This() {
            const width = zx.Sha256.digest_length;
            var bytes: [width + width * 2 + facade_scratch.compiler + facade_scratch.bytes(entry.ValueOutput)]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&bytes);
            const input: entry.ValueInput = .{ .kind = kind, .identity = name };

            const parts = zx.columns.invoke(entry.executeCanonical, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return pack(allocator, name, parts.prefix, parts.digest);
        }
        pub fn pack(allocator: std.mem.Allocator, name: []const u8, prefix: []const u8, digest: []const u8) std.mem.Allocator.Error!@This() {
            const data = try std.mem.concat(allocator, u8, &.{ prefix, digest, name });
            const end = data.len - name.len;

            return .{ .module = data[0..end], .identity = data[end..] };
        }
    };
    pub const Result = struct { files: []modules.File, entries: []const modules.StoreInitializer };

    pub fn publishBacked(allocator: std.mem.Allocator, batch: *const Batch, initializers: []const frontend.project.compiled.StoreInitializer) modules.Error!Result {
        const count = initializers.len;
        const files = try allocator.alloc(modules.File, count);
        const entries = try allocator.alloc(modules.StoreInitializer, count);
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryInitializerWorkflow", "library_initializer_workflow");
        const Input = rule.ValueInput;
        const identities = zx.memory.borrowTextColumn("identity", initializers);
        const functions = zx.memory.borrowReadColumn(zx.ir.FunctionId, "function", initializers);
        const versions = zx.memory.borrowReadColumn(u32, "schema_version", initializers);
        var arena = std.heap.ArenaAllocator.init(batch.backing);

        defer arena.deinit();

        const planned = rule.executeCanonical(arena.allocator(), .{
            .count = count,
            .identities = zx.columns.pointer(@FieldType(Input, "identities"), &identities),
            .functions = zx.columns.pointer(@FieldType(Input, "functions"), &functions),
            .versions = zx.columns.pointer(@FieldType(Input, "versions"), &versions),
            .bodies = zx.columns.borrow(@FieldType(Input, "bodies"), &batch.program.functions),
            .store_mode = @fromBackingInt(@backingInt(batch.program.store_mode)),
        }) catch |err| return mapHostErr(err);

        var emit_scratch: zx.Arena = .init(batch.backing);

        defer emit_scratch.deinit();

        for (planned, files, entries) |row, *file, *entry| {
            const identity = try Identity.pack(allocator, row.identity, row.prefix, row.digest);
            var scratch = std.heap.ArenaAllocator.init(batch.backing);

            defer scratch.deinit();

            var local = batch.*;

            local.program.exports = &.{};

            if (row.body) |view| try frontend.applyFunctionBody(scratch.allocator(), &local.program, view);

            local.program.file_name = identity.module;

            try local.analysis.value.reentry(scratch.allocator(), local.backing, local.program);

            const imports = if (local.program.expressions.kinds.len == 0 and local.program.contracts.expressions.len == 0) &.{} else try references.imports(allocator, local.backing, local.program.expressions, local.program.contracts, local.names.functions, &.{});
            const rendered = try local.emitWithDeps(allocator, emit_scratch.allocator(), .entry);

            file.* = .{ .name = identity.module, .source = rendered.source, .regular_calls = rendered.regular_calls, .imports = try appendReferencedNativeImports(allocator, try appendImportIfNeeded(allocator, imports, "zxc_standard", rendered.uses_standard), rendered.source, local.program.native_modules.import_names) };
            entry.* = .{ .identity = identity.identity, .schema_version = row.schema_version, .module_name = identity.module, .type_name = local.names.types[@backingInt(local.program.output_type)] };

            emit_scratch.reset(4 << 20);
        }

        return .{ .files = files, .entries = entries };
    }
};

pub fn ensureStandardNativeModule(owned: std.mem.Allocator, base: zx.ir.NativeModuleTable, needed: bool) error{OutOfMemory}!zx.ir.NativeModuleTable {
    if (!needed) return base;

    const standard = comptime for (frontend.project.standard) |iface| {
        if (std.mem.eql(u8, iface.module, "zxc_standard")) break iface;
    } else @compileError("missing zxc_standard in the standard library catalog");

    const tail = .{
        .specifiers = standard.specifier,
        .identities = null,
        .import_names = standard.module,
        .type_namespaces = &.{},
        .type_names = &.{},
        .type_ids = &.{},
    };

    for (base.import_names) |name| if (std.mem.eql(u8, name, tail.import_names)) return base;

    const n = base.count();
    var result: zx.ir.NativeModuleTable = undefined;

    inline for (@typeInfo(zx.ir.NativeModuleTable).@"struct".field_names) |name| {
        const column = @field(base, name);
        const extended = try owned.alloc(std.meta.Elem(@TypeOf(column)), n + 1);

        @memcpy(extended[0..n], column);

        extended[n] = @field(tail, name);

        @field(result, name) = extended;
    }

    return result;
}

pub const Gateway = struct {
    const File = modules.File;
    pub const Options = struct { routes: []const Route, listen: []const u8, protocol: []const u8 = "http", security: []const u8 = "none", max_header_bytes: u32, max_body_bytes: u32 };
    pub const Route = struct { method: ?[]const u8, path: []const u8, service: u64, timeout_ms: u32 = 0 };
    const RouteError = HostError || error{MissingGatewayService};

    /// Gateway analysis and library linking both publish services in input order.
    pub fn bindRoutes(allocator: std.mem.Allocator, definition: anytype, exports: []const Export) RouteError![]const Route {
        const route_rule = zx.facade.OperationWith(@import("generated_execution_compiler_facade"), "GatewayRoutePublish", "gateway_route_publish", .{ .wrap_out = true });
        const rows = definition.routes;
        const Method = @typeInfo(@FieldType(std.meta.Child(@TypeOf(rows)), "method")).optional.child;

        const names = comptime block: {
            const fields = std.meta.fieldNames(Method);
            var result: [fields.len][]const u8 = undefined;

            for (fields) |name| result[@backingInt(@field(Method, name))] = name;

            break :block result;
        };

        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const columns = memory.borrowReadFields(.{ .paths = "path", .services = "service_index", .timeouts = "timeout_ms" }, rows);
        const methods = memory.borrowOptionalU8Column("method", rows);
        const route_names = memory.borrowTextColumn("service", rows);
        const export_names = memory.borrowTextColumn("name", exports);
        const Input = route_rule.ValueInput;
        const Services = @FieldType(Input, "services");
        var data: @FieldType(Input, "routes") = undefined;

        columns.fill(&data);

        data.methods = zx.columns.pointer(@FieldType(@TypeOf(data), "methods"), &methods);
        data.method_names = &names;

        const published = (route_rule.executeCanonical(scratch.allocator(), .{
            .services = .{ .routes = zx.columns.pointer(@FieldType(Services, "routes"), &route_names), .first_routes = definition.service_routes, .exports = zx.columns.pointer(@FieldType(Services, "exports"), &export_names), .export_count = exports.len },
            .routes = data,
        }) catch |err| return mapHostErr(err)) orelse return error.MissingGatewayService;

        return zx.columns.bridge([]const Route, allocator, published);
    }
    pub fn create(result: *const Library, bundle: *Bundle, options: Gateway.Options) !modules.Bundle {
        const generated = try assemble(&bundle.arena, bundle, result, options);

        bundle.* = undefined;

        return generated;
    }
    pub fn empty(allocator: std.mem.Allocator, options: Gateway.Options) !modules.Bundle {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        return assemble(&arena, null, null, options);
    }

    const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "GatewayBundle", "gateway_bundle");
    const Request = rule.ValueInput;
    const Bindings = @typeInfo(@FieldType(Request, "library")).optional.child;
    const BindingError = name_generator.Error || error{ UnsupportedHostReference, InvalidModule, ConflictingStore, MissingInitializer, InvalidInitializer };
    fn assemble(arena: *std.heap.ArenaAllocator, bundle: ?*const Bundle, library: ?*const Library, options: Gateway.Options) BindingError!modules.Bundle {
        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const owned = arena.allocator();
        const existing = if (bundle) |value| value.modules else &.{};
        const facades = if (bundle) |value| value.public_modules else &.{};
        const Columns = @typeInfo(@FieldType(Request, "existing")).optional.child;
        const existing_cols = memory.borrowReadFields(.{ .names = "name", .sources = "source", .imports = "imports", .regular_calls = "regular_calls" }, existing).bind(Columns);
        const public_names = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, facades);
        const public_sources = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, facades);
        const public_calls = memory.borrowNestedColumn([]const []const u8, &.{ "file", "regular_calls" }, facades);
        const public_imports = memory.borrowNestedColumn([]const []const u8, &.{ "file", "imports" }, facades);

        var input: Request = .{
            .library = null,
            .facade_count = facades.len,
            .routes = try zx.columns.bridge(@FieldType(Request, "routes"), scratch.allocator(), options.routes),
            .listen = options.listen,
            .protocol = options.protocol,
            .security = options.security,
            .max_header_bytes = options.max_header_bytes,
            .max_body_bytes = options.max_body_bytes,
            .uses_standard = true,
            .existing = existing_cols,
            .facades = .{
                .count = facades.len,
                .names = zx.columns.pointer(@FieldType(Columns, "names"), &public_names),
                .sources = zx.columns.pointer(@FieldType(Columns, "sources"), &public_sources),
                .imports = zx.columns.pointer(@FieldType(Columns, "imports"), &public_imports),
                .regular_calls = zx.columns.pointer(@FieldType(Columns, "regular_calls"), &public_calls),
            },
        };

        const emitted = if (library) |value| try bindAndRender(owned, arena.child_allocator, bundle.?, value, &input) else try render(owned, &input);

        switch (emitted.status) {
            .Valid => {},
            inline else => |status| return @field(BindingError, @tagName(status)),
        }

        if (emitted.invalid_route) @panic("invalid Gateway method group");

        const published = emitted.published orelse return error.OutOfMemory;
        const files = try owned.alloc(File, published.modules.len);

        for (published.modules, files) |item, *slot| slot.* = .{ .name = item.name, .source = item.source, .regular_calls = item.regular_calls, .imports = item.imports };

        return .{
            .arena = arena.*,
            .entry = .{ .name = published.entry.name, .source = published.entry.source, .regular_calls = published.entry.regular_calls, .imports = try appendReferencedNativeImports(owned, try appendImportIfNeeded(owned, published.entry.imports, "zxc_standard", input.uses_standard), published.entry.source, if (bundle) |value| value.native_modules.import_names else &.{}) },
            .modules = files,
            .types = if (bundle) |value| value.types else "",
            .type_names = if (bundle) |value| value.type_names else &.{},
            .native_modules = try ensureStandardNativeModule(owned, if (bundle) |value| value.native_modules else .{}, input.uses_standard),
            .store_initializers = if (bundle) |value| value.store_initializers else &.{},
        };
    }
    fn bindAndRender(owned: std.mem.Allocator, backing: std.mem.Allocator, bundle: *const Bundle, library: *const Library, input: *Request) BindingError!rule.ValueOutput {
        if (library.exports.len != bundle.public_modules.len) return error.InvalidModule;

        const identities = try name_generator.create(owned, backing, library.program, library.nominal_types);
        const Members = @FieldType(Bindings, "members");
        const initializers = modules.borrowInitializers(bundle.store_initializers);
        const export_names = memory.borrowTextColumn("name", library.exports);
        const facade_names = memory.borrowTextColumn("name", bundle.public_modules);
        const facade_file_names = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, bundle.public_modules);
        const facade_functions = memory.borrowOptionalU32Column("function", library.exports);
        const facade_io = memory.borrowReadColumn(IoRequirement, "io_requirement", bundle.public_modules);
        const facade_process = memory.borrowReadColumn(bool, "requires_process", bundle.public_modules);

        input.library = .{
            .types = zx.ir.TypeTable.borrow(@FieldType(Bindings, "types"), library.program.types),
            .type_names = identities.types,
            .functions = zx.columns.borrow(@FieldType(Bindings, "functions"), &library.program.functions),
            .members = .{
                .export_names = zx.columns.pointer(@FieldType(Members, "export_names"), &export_names),
                .names = zx.columns.pointer(@FieldType(Members, "names"), &facade_names),
                .file_names = zx.columns.pointer(@FieldType(Members, "file_names"), &facade_file_names),
                .functions = zx.columns.pointer(@FieldType(Members, "functions"), &facade_functions),
                .io_requirement = zx.columns.pointer(@FieldType(Members, "io_requirement"), &facade_io),
                .requires_process = zx.columns.pointer(@FieldType(Members, "requires_process"), &facade_process),
                .count = library.exports.len,
            },
            .initializers = initializers.bind(@FieldType(Bindings, "initializers")),
            .independent = true,
        };

        return render(owned, input);
    }
    fn render(owned: std.mem.Allocator, input: *const Request) HostError!rule.ValueOutput {
        return rule.executeCanonical(owned, input.*) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow, error.TableFull => return mapHostErr(err),
            else => @panic("invalid Gateway entry AST"),
        };
    }
};

pub const store_initializers = struct {
    const names = @import("genz").zx.names;
    const selector = zx.facade.Operation(@import("generated_compiler_facade"), "StoreInitializerSelection", "store_initializer_selection");
    const workflow = zx.facade.Operation(@import("generated_compiler_facade"), "ApplicationInitializerWorkflow", "application_initializer_workflow");
    const Selection = selector.ValueInput;
    const StepInput = workflow.ValueInput;
    const Candidate = std.meta.Elem(@FieldType(StepInput, "candidates"));
    const ValidationStorage = frontend.ir_validation_input.Storage(@FieldType(Candidate, "validation"));
    pub const Initializer = frontend.project.SourceStoreInitializer;
    pub const Options = struct {
        analysis: *const frontend.AnalysisResult,
        initializers: []const Initializer = &.{},
        borrowed_initializers: []const Initializer.Borrowed = &.{},
        cache: ?*Cache = null,
    };

    pub const Error = modules.Error || error{ InvalidInitializer, DuplicateInitializer, MissingInitializer };

    pub fn append(bundle: *modules.Bundle, options: store_initializers.Options) store_initializers.Error!void {
        if (options.analysis.value != .ir or bundle.store_initializers.len != 0) return error.InvalidInitializer;

        const application = &options.analysis.value.ir;
        const backing = bundle.arena.child_allocator;
        const owned = bundle.arena.allocator();
        var scratch_arena = std.heap.ArenaAllocator.init(backing);

        defer scratch_arena.deinit();

        const scratch = scratch_arena.allocator();
        const expected = try names.createTypes(owned, backing, application, options.analysis.nominal_types);
        const paths = application.stores.paths;
        const path_keys = memory.borrowTextSlice(paths);
        const linked_inits = options.analysis.store_initializers;
        const init_keys = memory.borrowTextColumn("identity", linked_inits);
        const init_fns = memory.borrowReadColumn(zx.ir.FunctionId, "function", linked_inits);
        const CandidatesVal = @FieldType(Selection, "candidates");

        const selected = selector.executeCanonical(scratch, .{
            .sources = .{ .owned = options.initializers.len, .borrowed = options.borrowed_initializers.len, .files = bundle.modules.len, .maximum = std.math.maxInt(usize) },
            .paths = paths,
            .path_keys = zx.columns.pointer(@FieldType(Selection, "path_keys"), &path_keys),
            .candidates = .{ .keys = zx.columns.pointer(@FieldType(CandidatesVal, "keys"), &init_keys), .count = linked_inits.len, .functions = zx.columns.pointer(@FieldType(CandidatesVal, "functions"), &init_fns), .function_count = application.functions.count(), .externals = application.functions.externals },
        }) catch |err| return failure(err);

        switch (selected.status) {
            .Ready => {},
            .Invalid => return error.InvalidInitializer,
            .Overflow => return error.OutOfMemory,
        }

        const count: usize = @intCast(selected.count);
        const sources = try scratch.alloc(Initializer.Borrowed, count);
        const linked_progs = try scratch.alloc(zx.ir.Program, selected.indices.len);
        const candidates = try scratch.alloc(Candidate, count);
        const validations = try scratch.alloc(ValidationStorage, count);

        for (options.initializers, 0..) |*init, i| sources[i] = init.borrow();

        @memcpy(sources[options.initializers.len..][0..options.borrowed_initializers.len], options.borrowed_initializers);

        for (selected.indices, linked_progs, sources[options.initializers.len + options.borrowed_initializers.len ..]) |idx, *prog, *dst| {
            const initial = linked_inits[@intCast(idx)];

            prog.* = model.program(application.types, application.functions, .{});

            try model.applyEntry(scratch, prog, initial.function, false);

            prog.functions = .{};
            dst.* = .{ .identity = initial.identity, .schema_version = initial.schema_version, .program = prog };
        }

        for (sources, validations, candidates) |src, *val, *cand| {
            try val.init(scratch, src.program, .{});

            cand.* = .{ .identity = src.identity, .type_id = @backingInt(src.program.output_type), .names = try names.typeNamesIn(scratch, src.program, options.analysis.nominal_types), .validation = val.input };
        }

        const status = workflow.executeCanonical(scratch, .{
            .expected = expected,
            .paths = paths,
            .types = application.stores.types,
            .candidates = candidates,
        }) catch |err| return failure(err);

        switch (status) {
            .Ready => {},
            .Overflow => return error.OutOfMemory,
            inline else => |code| return @field(store_initializers.Error, @tagName(code)),
        }

        if (@import("ref_initializer.zig").hasRefs(sources)) {
            return @import("ref_initializer.zig").publishAll(bundle, owned, backing, options.analysis, sources, expected, options.cache);
        }

        const files = try owned.alloc(modules.File, @intCast(selected.file_count));
        const entries = try owned.alloc(modules.StoreInitializer, count);

        @memcpy(files[0..bundle.modules.len], bundle.modules);

        for (sources, 0..) |src, row| {
            const published = try InitializerPublication.emitWith(owned, backing, src.identity, src.schema_version, src.program, .{ .types = expected, .functions = &.{} }, options.cache, bundle.compact);

            files[bundle.modules.len + row] = published.file;
            entries[row] = published.entry;
        }

        bundle.modules = files;
        bundle.store_initializers = entries;

        if (sources.len != 0) {
            var batch = try @import("ref_fn_support.zig").createBatch(scratch, backing, scratch, application, options.analysis.nominal_types, null);

            defer batch.deinit();

            try @import("ref_initializer.zig").reemitPrunedTypes(bundle, scratch, &batch, options.analysis, sources);
        }
    }
    fn failure(err: anyerror) store_initializers.Error {
        return switch (err) {
            error.InvalidInitializer, error.InvalidAnalysis, error.ConflictingFunction, error.InvalidNames, error.InvalidFunction, error.MissingNominalOrigin, error.InvalidNominalOrigin => @errorCast(err),
            else => mapHostErr(err),
        };
    }
};
