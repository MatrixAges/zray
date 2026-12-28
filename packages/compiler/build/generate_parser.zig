const std = @import("std");
const zx = @import("zx");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const manifest_loader = @import("manifest_loader.zig");
const Resident = @import("resident/state.zig");
const Files = @import("resident/files.zig");
const fingerprint = compiler.input_fingerprint;
const publication = compiler.input_generation;
const generation = @import("shared_generation.zig");
pub const is_bootstrap_generator = true;

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = init.minimal.args.toSlice(allocator) catch |err| return failMain("args", "", err);

    if (args.len >= 2 and std.mem.eql(u8, args[1], "--report-unreferenced")) {
        @import("report_unreferenced.zig").run(init, args[2..]) catch |err| return failMain("report_unreferenced", "", err);

        return;
    }

    const kind = compiler.resident_protocol.command(args);

    return switch (kind) {
        .Missing => failMain("command", "", error.MissingCommand),
        .Unknown => failMain("command", if (args.len >= 2) args[1] else "", error.UnknownCommand),
        .Incomplete => failMain("command", if (args.len >= 2) args[1] else "", error.OutputCountMismatch),
        .StandardAbi => @import("generate_types.zig").generate(init, args[2]) catch |err| failMain("standard_abi", args[2], err),
        .Manifest, .Partitioned => blk: {
            const partitions = if (kind == .Partitioned) std.fmt.parseInt(u32, args[6], 10) catch |err| return failMain("parse_partitions", args[6], err) else 0;

            break :blk @import("resident/service.zig").run(init, .{
                .manifest = args[2],
                .output = args[3],
                .cache = args[4],
                .partitions = partitions,
            });
        },
        .Serve, .Warm => blk: {
            const warm: ?Request = if (kind == .Warm) .{
                .manifest = args[3],
                .output = args[4],
                .cache = args[2],
                .partitions = std.fmt.parseInt(u32, args[5], 10) catch |err| return failMain("parse_partitions", args[5], err),
                .write = false,
            } else null;

            break :blk @import("resident/service.zig").serve(init, args[2], warm);
        },
    };
}

/// One generation: the manifest naming the entries and source roots, the output tree, the cache directory and the
/// partition count. Without `write` it only analyzes, leaving the output as it is.
pub const Request = compiler.resident_protocol.Request;

fn failStage(stage: []const u8, manifest_path: []const u8, err: anyerror) anyerror {
    if (err != error.InvalidParserSource and err != error.InvalidParserModule) {
        std.debug.print("generate-parser: stage={s} manifest={s} err={s}\n", .{ stage, manifest_path, @errorName(err) });
    }

    return err;
}

fn failMain(stage: []const u8, target: []const u8, err: anyerror) anyerror {
    if (err != error.InvalidParserSource and err != error.InvalidParserModule) {
        std.debug.print("generate-parser: stage={s} target={s} err={s}\n", .{ stage, target, @errorName(err) });
    }

    return err;
}

/// Runs `request` and returns its summary line, or nothing when the output is already current.
pub fn generate(io: std.Io, allocator: std.mem.Allocator, resident: *Resident, request: Request) ![]const u8 {
    const loaded = manifest_loader.load(io, allocator, request.manifest) catch |err| return failStage("manifest_load", request.manifest, err);
    const manifest_source = loaded.source;
    const project = loaded.project;

    if (project.entries.len == 0) return failStage("manifest_entries", request.manifest, error.EmptyEntrySet);

    var one_shot_inputs: ?std.heap.ArenaAllocator = if (resident.request == null) .init(std.heap.page_allocator) else null;

    defer if (one_shot_inputs) |*inputs_arena| inputs_arena.deinit();

    const owned = if (one_shot_inputs) |*inputs_arena| inputs_arena.allocator() else resident.inputAllocator(allocator);
    var alias_roots_list: std.ArrayList([]const u8) = .empty;

    for (project.roots) |root| {
        const trimmed = std.mem.trimEnd(u8, root.alias_root orelse root.prefix, "/\\");

        if (trimmed.len != 0) alias_roots_list.append(allocator, trimmed) catch |err| return failStage("prepare_request", request.manifest, err);
    }

    extras: for (loaded.extra_alias_roots) |extra| {
        for (alias_roots_list.items) |existing| {
            if (std.mem.eql(u8, existing, extra)) continue :extras;
        }

        alias_roots_list.append(allocator, extra) catch |err| return failStage("prepare_request", request.manifest, err);
    }

    const alias_roots = alias_roots_list.items;
    const stamp_path = if (request.write) std.fs.path.join(allocator, &.{ request.output, publication.stamp_name }) catch |err| return failStage("prepare_request", request.manifest, err) else "";
    const workflow = @import("generated_generation_request");
    const StepInput = workflow.Input;
    const Input = @FieldType(StepInput, "input");
    const memory = zx.memory;
    const pkg_cols = memory.borrowReadFields(.{ .specifiers = "specifier", .entries = "entry" }, project.packages);
    const root_cols = memory.borrowReadFields(.{ .paths = "path", .prefixes = "prefix" }, project.roots);
    const iface_cols = memory.borrowReadFields(.{ .specifiers = "specifier", .paths = "path", .modules = "module", .resolve_members = "resolve_members" }, project.interfaces);
    const epoch_cols = memory.borrowReadFields(.{ .fingerprints = "fingerprint" }, resident.epochs.items);
    const packages = pkg_cols.bind(@FieldType(Input, "packages"));
    const roots = root_cols.bind(@FieldType(Input, "roots"));
    const interfaces = iface_cols.bind(@FieldType(Input, "interfaces"));
    const history = epoch_cols.bind(@FieldType(Input, "history"));
    var arena = std.heap.ArenaAllocator.init(if (resident.request == null or @import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const now = compiler.input_snapshot.timestamp(std.Io.Timestamp.now(io, .real).nanoseconds);
    const now_val: @FieldType(Input, "now") = .{ .high = now.high, .low = now.low };

    const input: Input = .{
        .packages = packages,
        .history = history,
        .write = request.write,
        .stamp_path = stamp_path,
        .roots = roots,
        .interfaces = interfaces,
        .generator = &resident.digest,
        .manifest = manifest_source,
        .partitions = request.partitions,
        .cache = request.cache,
        .cwd = if (request.write) std.process.currentPathAlloc(io, allocator) catch |err| return failStage("prepare_request", request.manifest, err) else "",
        .now = now_val,
    };

    const CatalogStage = @typeInfo(@FieldType(StepInput, "catalog")).optional.child;
    const PlanStage = @typeInfo(@FieldType(StepInput, "plan")).optional.child;
    const FinalizeStage = @typeInfo(@FieldType(StepInput, "finalize")).optional.child;
    const ReadResult = @FieldType(PlanStage, "external_read");
    const Batch = std.meta.Elem(@FieldType(CatalogStage, "batches"));
    const step1: StepInput = .{ .input = input, .catalog = null, .plan = null, .finalize = null };
    const stage1 = workflow.executeIn(scratch, step1, io) catch |err| return failStage("workflow_stage1", request.manifest, err);

    if (stage1.phase == .Done) return allocator.dupe(u8, stage1.text.?) catch |err| failStage("copy_summary", request.manifest, err);

    const observed = stage1.observed.?;
    const root_reads = stage1.root_reads.?;
    const batches = scratch.alloc(Batch, root_reads.len) catch |err| return failStage("alloc_batches", request.manifest, err);

    for (root_reads, batches) |read_req, *batch| {
        const read_res = readRequestFiles(ReadResult, resident, request.write, scratch, io, read_req) catch |err| return failStage("read_roots", request.manifest, err);

        batch.* = read_res.documents;
    }

    const catalog_val: CatalogStage = .{ .observed = observed, .batches = batches };
    const step2: StepInput = .{ .input = input, .catalog = catalog_val, .plan = null, .finalize = null };
    const stage2 = workflow.executeIn(scratch, step2, io) catch |err| return failStage("workflow_stage2", request.manifest, err);
    const ext_read = readRequestFiles(ReadResult, resident, request.write, scratch, io, stage2.interface_read.?) catch |err| return failStage("read_interfaces", request.manifest, err);

    const plan_val: PlanStage = .{
        .observed = observed,
        .batches = batches,
        .catalog = stage2.catalog.?,
        .rows = stage2.interface_rows.?,
        .external_read = ext_read,
    };

    const step3: StepInput = .{
        .input = input,
        .catalog = null,
        .plan = plan_val,
        .finalize = null,
    };

    const stage3 = workflow.executeIn(scratch, step3, io) catch |err| return failStage("workflow_stage3", request.manifest, err);
    const source_roots = allocator.alloc(compiler.zig.LibrarySourceRoot, project.roots.len) catch |err| return failStage("alloc_roots", request.manifest, err);

    for (project.roots, source_roots) |root, *dst| dst.* = .{ .prefix = root.prefix, .path = root.path };

    const target: generation.Target = .{
        .io = io,
        .allocator = allocator,
        .resident = resident,
        .output = if (request.write) request.output else null,
        .cache_path = request.cache,
        .partitions = request.partitions,
        .source_roots = source_roots,
    };

    var finalize_arena: ?std.heap.ArenaAllocator = null;

    defer if (finalize_arena) |*fa| fa.deinit();

    var one_shot_finalize: ?FinalizeStage = null;

    const summary = switch (stage3.phase) {
        .Done => return allocator.dupe(u8, stage3.text.?) catch |err| failStage("copy_summary", request.manifest, err),
        .CompileFail => {
            _ = prepareInputs(owned, resident, stage3.preparation.?, alias_roots, project.path_prefixes) catch |err| return failStage("prepare_inputs", request.manifest, err);

            return failStage("compile_fail", request.manifest, @errorFromInt(stage3.failure.?));
        },
        .Restore => generation.restore(target, resident.analysisAt(@intCast(stage3.cached.?)), project.entries.len) catch |err| return failStage("generation_restore", request.manifest, err),
        .Compile => blk: {
            if (resident.request == null and (observed.enabled or observed.snapshot != null)) {
                finalize_arena = .init(std.heap.page_allocator);
                one_shot_finalize = cloneFinalizeStage(FinalizeStage, finalize_arena.?.allocator(), observed, batches, stage3.external.?, stage3.digest.?) catch |err| return failStage("clone_finalize", request.manifest, err);
            }

            const prepared = prepareInputs(owned, resident, stage3.preparation.?, alias_roots, project.path_prefixes) catch |err| return failStage("prepare_inputs", request.manifest, err);
            const emission = stage3.emission.?;
            const fp = emission.fingerprints;
            const width = @sizeOf(fingerprint.Digest);
            const digests = owned.alloc(analysis.project.ModuleDigest, fp.digests.len) catch |err| return failStage("prepare_digests", request.manifest, err);
            const one_shot = resident.request == null;

            for (digests, fp.digests) |*slot, row| {
                slot.* = .{
                    .path = if (one_shot) owned.dupe(u8, row.path) catch |err| return failStage("prepare_digests", request.manifest, err) else row.path,
                    .digest = row.digest[0..width].*,
                };
            }

            const reg = emission.registered;
            const bindings = materializeInterfaces(owned, resident, reg) catch |err| return failStage("materialize_interfaces", request.manifest, err);
            const frame_digest = fp.content[0..width].*;
            const shape_digest = fp.shape[0..width].*;
            const fp_digest = fp.digest[0..width].*;
            const external_count: usize = @intCast(reg.external);

            if (one_shot) {
                arena.deinit();

                arena = .init(std.heap.page_allocator);
            }

            compiler.profile.mark("01_inputs_done");

            break :blk generation.run(target, owned, project.entries, .{
                .modules = prepared.modules,
                .sources = prepared.sources,
                .interfaces = bindings[0..external_count],
                .internal_modules = bindings[external_count..],
                .packages = prepared.packages,
                .alias_roots = alias_roots,
                .path_prefixes = prepared.path_prefixes,
                .frame = frame_digest,
                .shape = shape_digest,
                .rx_digests = digests,
                .fingerprint = fp_digest,
                .frontend_arenas = if (one_shot_inputs) |*inputs_arena| .{ .inputs = inputs_arena } else null,
            }) catch |err| return failStage("generation_run", request.manifest, err);
        },
        else => unreachable,
    };

    if (observed.enabled or observed.snapshot != null) {
        const finalize_val = one_shot_finalize orelse FinalizeStage{ .observed = observed, .batches = batches, .external = stage3.external.?, .digest = stage3.digest.? };
        const finalize_scratch = if (finalize_arena) |*fa| fa.allocator() else scratch;

        const step4: StepInput = .{
            .input = input,
            .catalog = null,
            .plan = null,
            .finalize = finalize_val,
        };

        _ = workflow.executeIn(finalize_scratch, step4, io) catch |err| return failStage("workflow_finalize", request.manifest, err);
    }

    return summary;
}

const PreparedInputs = struct {
    sources: []const compiler.project.Source,
    modules: generation.PartitionedModules,
    packages: []const compiler.project.Package,
    path_prefixes: []const compiler.project.PathPrefix,
};

fn readRequestFiles(comptime ReadResult: type, resident: *Resident, write: bool, allocator: std.mem.Allocator, io: std.Io, input: anytype) !ReadResult {
    const directory = if (input.root) |root| try std.Io.Dir.cwd().openDir(io, root, .{}) else std.Io.Dir.cwd();

    defer if (input.root != null) directory.close(io);

    const Document = std.meta.Elem(@FieldType(ReadResult, "documents"));
    const Version = @typeInfo(@FieldType(Document, "version")).optional.child;
    const documents = try allocator.alloc(Document, input.files.len);
    const digests = try allocator.alloc(fingerprint.Digest, if (input.root != null) input.files.len else 0);
    const files = &resident.files;
    var failure: ?u16 = null;

    if (resident.request == null and files.text_arena != null and input.root != null and input.files.len >= 64) {
        const worker_count: usize = @min(zx.parallel.width(), 12, input.files.len / 32);

        if (worker_count > 1) {
            const ItemResult = struct {
                text: []u8 = &.{},
                meta: Files.Metadata = undefined,
                read: i96 = 0,
                digest: fingerprint.Digest = undefined,
                err: ?anyerror = null,
            };

            const FileSlice = @TypeOf(input.files);

            const Worker = struct {
                io: std.Io,
                dir: std.Io.Dir,
                arena: *std.heap.ArenaAllocator,
                files: FileSlice,
                items: []ItemResult,
                start: usize,
                end: usize,
                fn run(self: *const @This()) void {
                    const alloc = self.arena.allocator();

                    for (self.files[self.start..self.end], self.items[self.start..self.end]) |item, *out| {
                        out.* = readOne(self.io, self.dir, alloc, item.relative);
                    }
                }
                fn readOne(w_io: std.Io, dir: std.Io.Dir, alloc: std.mem.Allocator, rel: []const u8) ItemResult {
                    const started = std.Io.Timestamp.now(w_io, .real).nanoseconds;
                    const file = dir.openFile(w_io, rel, .{}) catch |err| return .{ .err = err };

                    defer file.close(w_io);

                    const stat = file.stat(w_io) catch |err| return .{ .err = err };
                    const text = alloc.alloc(u8, @intCast(stat.size)) catch |err| return .{ .err = err };

                    if ((file.readPositionalAll(w_io, text, 0) catch |err| return .{ .err = err }) != text.len) {
                        return .{ .err = error.FileChanged };
                    }

                    return .{
                        .text = text,
                        .meta = Files.metadata(stat),
                        .read = started,
                        .digest = Files.hash(text),
                        .err = null,
                    };
                }
            };

            const items = try allocator.alloc(ItemResult, input.files.len);

            while (files.extra_arenas.items.len < worker_count) {
                try files.extra_arenas.append(files.gpa, .init(std.heap.page_allocator));
            }

            const contexts = try allocator.alloc(Worker, worker_count);
            const threads = try allocator.alloc(?std.Thread, worker_count - 1);

            @memset(threads, null);

            const base_chunk = input.files.len / worker_count;
            const extra = input.files.len % worker_count;
            var offset: usize = 0;

            for (0..worker_count) |idx| {
                const len = base_chunk + @intFromBool(idx < extra);

                contexts[idx] = .{
                    .io = io,
                    .dir = directory,
                    .arena = &files.extra_arenas.items[idx],
                    .files = input.files,
                    .items = items,
                    .start = offset,
                    .end = offset + len,
                };

                offset += len;
            }

            var spawned: usize = 0;

            errdefer {
                for (threads[0..spawned]) |maybe_t| if (maybe_t) |t| t.join();
            }

            for (1..worker_count) |idx| {
                threads[idx - 1] = try std.Thread.spawn(.{}, Worker.run, .{&contexts[idx]});
                spawned += 1;
            }

            contexts[0].run();

            for (threads[0..spawned]) |maybe_t| if (maybe_t) |t| t.join();

            spawned = 0;

            for (input.files, items, documents, 0..) |item, res, *document, row| {
                const key = item.path;

                if (res.err) |err| {
                    if (!input.optional) return err;
                    if (failure == null) failure = @intFromError(err);

                    digests[row] = files.digest(key, "");
                    document.* = .{ .path = key, .source = "", .digest = &digests[row], .version = null };

                    continue;
                }

                const read = try files.recordPreloaded(key, res.text, res.meta, res.read, res.digest, item.retain);

                digests[row] = res.digest;

                const version: ?Version = if (write) blk: {
                    const v = read.version;
                    const ts = compiler.input_snapshot.timestamp;
                    const m, const c, const r = .{ ts(v.metadata.mtime), ts(v.metadata.ctime), ts(v.read) };

                    break :blk .{ .inode = v.metadata.inode, .size = v.metadata.size, .mtime_low = m.low, .ctime_low = c.low, .read_low = r.low, .mtime_high = m.high, .ctime_high = c.high, .read_high = r.high };
                } else null;

                document.* = .{ .path = read.key, .source = read.text, .digest = &digests[row], .version = version };
            }

            return .{ .documents = documents, .failure = failure };
        }
    }

    for (input.files, documents, 0..) |item, *document, row| {
        const key = if (input.root != null) item.path else try std.fs.path.resolve(allocator, &.{item.path});

        const meta: ?Files.Metadata = if (item.inode != null and item.size != null and item.mtime_ns != null and item.ctime_ns != null)
            .{ .inode = item.inode.?, .size = item.size.?, .mtime = nanoseconds(item.mtime_ns.?), .ctime = nanoseconds(item.ctime_ns.?) }

        else
            null;

        const read = files.readObserved(io, directory, item.relative, key, item.retain, meta) catch |err| read: {
            if (!input.optional) return err;
            if (failure == null) failure = @intFromError(err);

            break :read null;
        };

        const source = if (read) |value| value.text else "";
        const path = if (read) |value| value.key else key;

        const digest: []const u8 = if (input.root != null) blk: {
            digests[row] = files.digest(key, source);

            break :blk &digests[row];
        } else &.{};

        const version: ?Version = if (write and read != null) blk: {
            const v = read.?.version;
            const ts = compiler.input_snapshot.timestamp;
            const m, const c, const r = .{ ts(v.metadata.mtime), ts(v.metadata.ctime), ts(v.read) };

            break :blk .{ .inode = v.metadata.inode, .size = v.metadata.size, .mtime_low = m.low, .ctime_low = c.low, .read_low = r.low, .mtime_high = m.high, .ctime_high = c.high, .read_high = r.high };
        } else null;

        document.* = .{ .path = path, .source = source, .digest = digest, .version = version };
    }

    return .{ .documents = documents, .failure = failure };
}

fn nanoseconds(time: anytype) i96 {
    return (@as(i96, @as(i32, @bitCast(time.high ^ (1 << 31)))) << 64) | time.low;
}

fn resolveOneShotSource(owned: std.mem.Allocator, resident: *Resident, path: []const u8, source: []const u8) ![]const u8 {
    if (resident.request != null) return source;
    if (resident.files.entries.get(path)) |entry| return entry.text;

    return owned.dupe(u8, source);
}

fn prepareInputs(owned: std.mem.Allocator, resident: *Resident, plan: anytype, alias_roots: []const []const u8, manifest_prefixes: []const @import("generation_manifest.zig").Prefix) !PreparedInputs {
    const catalog = plan.catalog;
    const templates = try owned.alloc(compiler.project.Resource, catalog.templates.len);
    const sources = try owned.alloc(compiler.project.Source, catalog.sources.len);
    const one_shot = resident.request == null;

    for (templates, catalog.templates) |*slot, doc| slot.* = .{
        .path = if (one_shot) try owned.dupe(u8, doc.path) else doc.path,
        .source = try resolveOneShotSource(owned, resident, doc.path, doc.source),
    };

    for (sources, catalog.sources) |*slot, doc| slot.* = .{
        .path = if (one_shot) try owned.dupe(u8, doc.path) else doc.path,
        .source = try resolveOneShotSource(owned, resident, doc.path, doc.source),
        .templates = templates,
    };

    for (plan.template_rows) |row| {
        const source = &sources[@intCast(row)];
        var reporter: zx.Reporter = .{};

        source.* = compiler.project.resources.expand(owned, source.*, .{ .entry = "", .alias_roots = alias_roots }, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            std.debug.print("{s}: {s}\n", .{ source.path, reporter.diagnostic.?.message });

            return error.InvalidTemplateResource;
        };
    }

    const packages = try owned.alloc(compiler.project.Package, catalog.packages.len);

    for (catalog.packages, packages) |row, *slot| {
        slot.* = .{
            .specifier = if (one_shot) try owned.dupe(u8, row.specifier) else try resident.retainText(owned, row.specifier),
            .entry = if (one_shot) try owned.dupe(u8, row.entry) else try resident.retainText(owned, row.entry),
        };
    }

    const path_prefixes = try owned.alloc(compiler.project.PathPrefix, manifest_prefixes.len);

    for (manifest_prefixes, path_prefixes) |src_prefix, *slot| {
        slot.* = .{
            .name = if (one_shot) try owned.dupe(u8, src_prefix.name) else try resident.retainText(owned, src_prefix.name),
            .target = if (one_shot) try owned.dupe(u8, src_prefix.target) else try resident.retainText(owned, src_prefix.target),
        };
    }

    const input = try owned.alloc(@import("rx").TextSource, catalog.modules.len);

    for (input, catalog.modules) |*slot, doc| slot.* = .{
        .path = if (one_shot) try owned.dupe(u8, doc.path) else doc.path,
        .source = try resolveOneShotSource(owned, resident, doc.path, doc.source),
        .alias_root = (compiler.project.Options{ .entry = "", .alias_roots = alias_roots }).aliasRoot(doc.path, ""),
        .packages = packages,
        .package_prefixes = alias_roots,
        .path_prefixes = path_prefixes,
    };

    const digest = plan.package_digest[0..@sizeOf(fingerprint.Digest)].*;

    return .{ .sources = sources, .modules = try resident.modules.prepare(owned, input, digest), .packages = packages, .path_prefixes = path_prefixes };
}

fn cloneFinalizeStage(comptime FinalizeStage: type, allocator: std.mem.Allocator, observed: anytype, batches: anytype, external: anytype, digest: []const u8) !FinalizeStage {
    const Snapshot = @typeInfo(@FieldType(@TypeOf(observed), "snapshot")).optional.child;
    const Fact = std.meta.Elem(@FieldType(Snapshot, "facts"));
    const Batch = std.meta.Elem(@FieldType(FinalizeStage, "batches"));
    const Document = std.meta.Elem(Batch);

    const cloned_snapshot: ?Snapshot = if (observed.snapshot) |snap| blk: {
        const facts = try allocator.alloc(Fact, snap.facts.len);

        for (snap.facts, facts) |fact, *dst| {
            dst.* = .{
                .path = try allocator.dupe(u8, fact.path),
                .key = try allocator.dupe(u8, fact.key),
                .inode = fact.inode,
                .size = fact.size,
                .mtime_ns = fact.mtime_ns,
                .ctime_ns = fact.ctime_ns,
            };
        }

        break :blk .{
            .path = try allocator.dupe(u8, snap.path),
            .context = try allocator.dupe(u8, snap.context),
            .facts = facts,
        };
    } else null;

    const cloned_batches = try allocator.alloc(Batch, batches.len);

    for (batches, cloned_batches) |batch, *dst| {
        dst.* = try cloneFinalizeDocuments(Document, allocator, batch);
    }

    return .{
        .observed = .{
            .enabled = observed.enabled,
            .roots = &.{},
            .digest = null,
            .snapshot = cloned_snapshot,
        },
        .batches = cloned_batches,
        .external = try cloneFinalizeDocuments(Document, allocator, external),
        .digest = try allocator.dupe(u8, digest),
    };
}

fn cloneFinalizeDocuments(comptime Document: type, allocator: std.mem.Allocator, docs: []const Document) ![]const Document {
    const cloned = try allocator.alloc(Document, docs.len);

    for (docs, cloned) |doc, *dst| {
        dst.* = .{
            .path = try allocator.dupe(u8, doc.path),
            .source = "",
            .digest = &.{},
            .version = doc.version,
        };
    }

    return cloned;
}

fn materializeInterfaces(owned: std.mem.Allocator, resident: *Resident, typed: anytype) ![]const compiler.project.NativeInterface {
    const bindings = try owned.alloc(compiler.project.NativeInterface, typed.bindings.len);
    const one_shot = resident.request == null;

    for (bindings, typed.bindings, 0..) |*slot, binding, row| {
        slot.* = .{
            .specifier = if (one_shot or row >= typed.external) try owned.dupe(u8, binding.name) else try resident.retainText(owned, binding.name),
            .path = if (one_shot) try owned.dupe(u8, binding.path) else try resident.retainText(owned, binding.path),
            .source = try resolveOneShotSource(owned, resident, binding.path, binding.source),
            .namespace = if (binding.resolve_members) &.{compiler.native_lookup.marker} else &.{},
            .module = if (one_shot) try owned.dupe(u8, binding.module) else try resident.retainText(owned, binding.module),
        };
    }

    return bindings;
}
