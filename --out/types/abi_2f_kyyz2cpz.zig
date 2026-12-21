const val_zuzadxn2 = ((@import("../types_ref/b_02.zig")).shard).val_zuzadxn2;
pub const val_tuq9578o = struct { val_zuzadxn2, };

pub const viw_u24ef4td = struct {
    bytes: []const u8,
    pos: u64,
};

pub const zx = struct {
    pub fn Slice(comptime T: type) type {
        return struct {
            ptr: [*]T = (@as([]T, (&.{ }))).ptr,
            len: usize = 0,
            cap: usize = 0,
            pub fn view(self: @This()) []const T {
                return ((self).ptr)[0..(self).len];
            }

            pub fn fromSlice(items: []const T, capacity: ?usize) @This() {
                return .{ .ptr = @constCast((items).ptr), .len = (items).len, .cap = (if (((items).len == 0)) 0 else (capacity orelse (items).len)), };
            }
        };
    }

    pub fn allocate(comptime T: type, allocator: ((@import("std")).mem).Allocator, items: []const T, count: usize, comptime exact: bool, minimum: usize) error{ OutOfMemory, }![]T {
        const buffer = (try (allocator).alloc(T, (if ((exact or (@max(count, minimum) == 0))) @max(count, minimum) else @max(@max(count, minimum), 8))));
        (mem).copy((buffer)[0..(items).len], items);

        return (buffer)[0..count];
    }

    pub inline fn reserve(comptime T: type, allocator: ((@import("std")).mem).Allocator, items: []const T, count: usize, comptime _: bool) error{ OutOfMemory, }![]T {
        return (try allocate(T, allocator, items, count, true, 0));
    }

    noinline fn reserveExclusiveRaw(allocator: ((@import("std")).mem).Allocator, ptr: [*]u8, len: usize, cap: usize, count: usize, minimum: usize, elem_size: usize, elem_align: ((@import("std")).mem).Alignment) error{ OutOfMemory, }!Slice(u8) {
        const needed = @max(count, minimum);

        if (((cap != 0) and (needed <= cap))) {
            return .{ .ptr = ptr, .len = count, .cap = cap, };
        }

        if ((needed == 0)) {
            return .{ };
        }

        const new_cap = @max(needed, (((@import("std")).math).add(usize, cap, (cap / 2)) catch {
            return zx_err_b_14: { var zx_err_14: @TypeOf(error.OutOfMemory) = error.OutOfMemory;

_ = (&zx_err_14);

break :zx_err_b_14 zx_err_14;
};
        }), 8);

        const new_bytes = (((@import("std")).math).mul(usize, new_cap, elem_size) catch {
            return zx_err_b_16: { var zx_err_16: @TypeOf(error.OutOfMemory) = error.OutOfMemory;

_ = (&zx_err_16);

break :zx_err_b_16 zx_err_16;
};
        });

        if ((cap != 0)) {
            if ((allocator).rawRemap((ptr)[0..(cap * elem_size)], elem_align, new_bytes, 0)) |remapped| {
                return .{ .ptr = remapped, .len = count, .cap = new_cap, };
            }
        }

        if ((allocator).rawAlloc(new_bytes, elem_align, 0)) |fresh| {
            if ((len != 0)) {
                (mem).copyBytes((fresh)[0..(len * elem_size)], (ptr)[0..(len * elem_size)]);
            }

            if ((cap != 0)) {
                (allocator).rawFree((ptr)[0..(cap * elem_size)], elem_align, 0);
            }

            return .{ .ptr = fresh, .len = count, .cap = new_cap, };
        }

        return zx_err_b_22: { var zx_err_22: @TypeOf(error.OutOfMemory) = error.OutOfMemory;
_ = (&zx_err_22);

break :zx_err_b_22 zx_err_22;
};
    }

    pub noinline fn reserveExclusive(comptime T: type, allocator: ((@import("std")).mem).Allocator, list: anytype, count: usize, comptime frontier: bool, minimum: usize) error{ OutOfMemory, }!@TypeOf(list) {
        const current_cap = (if (frontier) (list).cap else 0);

        if ((comptime (@sizeOf(T) == 0))) {
            const needed = @max(count, minimum);

            if ((needed == 0)) {
                return .{ };
            }

            return .{ .ptr = (list).ptr, .len = count, .cap = @max(needed, 8), };
        }

        const raw = (try reserveExclusiveRaw(allocator, @ptrCast((list).ptr), (list).len, current_cap, count, minimum, @sizeOf(T), (comptime (((@import("std")).mem).Alignment).of(T))));

        if (((raw).cap == 0)) {
            return .{ };
        }

        return .{ .ptr = @ptrCast(@alignCast((raw).ptr)), .len = (raw).len, .cap = (raw).cap, };
    }

    pub noinline fn duplicate(comptime T: type, allocator: ((@import("std")).mem).Allocator, items: []const T) error{ OutOfMemory, }![]T {
        return (allocator).dupe(T, items);
    }

    pub fn renew(allocator: ((@import("std")).mem).Allocator, target: anytype, comptime path: []const [2][]const u8, comptime exact: bool, comptime writable: bool) error{ OutOfMemory, }!void {
        const V = @TypeOf((target).*);
        const info = @typeInfo(V);

        if ((info == .optional)) {
            if ((target).*) |*inner| {
                (try renew(allocator, inner, path, exact, writable));
            }
        } else {
            if ((info == .pointer)) {
                if ((((info).pointer).size == .slice)) {
                    (target).* = (try reserve(((info).pointer).child, allocator, (target).*, ((target).*).len, false));
                } else {
                    const fresh = (try (allocator).create(((info).pointer).child));
                    (fresh).* = ((target).*).*;
                    (try renew(allocator, fresh, path, exact, writable));
                    (target).* = fresh;
                }
            } else {
                if (((path).len == 0)) {
                    if ((((target).*).cap == 0)) {
                        (target).* = (if (exact) (V).fromSlice((try allocate(((@typeInfo(@TypeOf(((target).*).ptr))).pointer).child, allocator, ((target).*).view(), ((target).*).len, true, 0)), null) else (try reserveExclusive(((@typeInfo(@TypeOf(((target).*).ptr))).pointer).child, allocator, (target).*, ((target).*).len, false, 0)));
                    }
                } else {
                    if (@hasField(V, ((path)[0])[1])) {
                        @field((target).*, ((path)[0])[1]) = null;
                    }

                    (try renew(allocator, (&@field((target).*, ((path)[0])[0])), (path)[1..], exact, writable));
                }
            }
        }
    }

    fn convertFields(comptime Dst: type, comptime idx: usize, out: *Dst, src: anytype) void {
        if ((comptime (idx < (((@typeInfo(Dst)).@"struct").field_names).len))) {
            @field((out).*, (((@typeInfo(Dst)).@"struct").field_names)[idx]) = convertValue(@FieldType(Dst, (((@typeInfo(Dst)).@"struct").field_names)[idx]), (&@field((src).*, (((@typeInfo(Dst)).@"struct").field_names)[idx])));
            convertFields(Dst, (idx + 1), out, src);
        }
    }
    fn convertValue(comptime Dst: type, src: anytype) Dst {
        if ((comptime (Dst == @TypeOf((src).*)))) {
            return (src).*;
        } else {
            if ((comptime ((@typeInfo(@TypeOf((src).*)) == .pointer) and (((@typeInfo(@TypeOf((src).*))).pointer).size == .one)))) {
                return convertValue(Dst, (src).*);
            } else {
                if ((comptime (@typeInfo(Dst) == .optional))) {
                    if ((src).*) |v| {
                        return convertValue(((@typeInfo(Dst)).optional).child, (&v));
                    }

                    return null;
                } else {
                    if ((comptime (@typeInfo(Dst) == .@"struct"))) {
                        if ((comptime @hasDecl(Dst, "fromSlice"))) {
                            return (Dst).fromSlice((src).*, 0);
                        } else {
                            var out: Dst = undefined;

                            convertFields(Dst, 0, (&out), src);

                            return out;
                        }
                    } else {
                        return ((src).*).view();
                    }
                }
            }
        }
    }

    pub fn convert(comptime Dst: type, src: anytype) Dst {
        return convertValue(Dst, src);
    }

    fn isPlainFields(comptime T: type, comptime idx: usize) bool {
        if ((comptime (@typeInfo(T) == .@"struct"))) {
            if ((comptime (idx < (((@typeInfo(T)).@"struct").field_types).len))) {
                if ((comptime (!isPlainData((((@typeInfo(T)).@"struct").field_types)[idx])))) {
                    return false;
                }

                return isPlainFields(T, (idx + 1));
            }

            return true;
        } else {
            if ((comptime (idx < (((@typeInfo(T)).@"union").field_types).len))) {
                if ((comptime (!isPlainData((((@typeInfo(T)).@"union").field_types)[idx])))) {
                    return false;
                }

                return isPlainFields(T, (idx + 1));
            }

            return true;
        }
    }

    fn isPlainData(comptime T: type) bool {
        if ((comptime ((((((@typeInfo(T) == .int) or (@typeInfo(T) == .float)) or (@typeInfo(T) == .@"bool")) or (@typeInfo(T) == .@"enum")) or (@typeInfo(T) == .@"void")) or (@typeInfo(T) == .error_set)))) {
            return true;
        } else {
            if ((comptime (@typeInfo(T) == .vector))) {
                return isPlainData(((@typeInfo(T)).vector).child);
            } else {
                if ((comptime (@typeInfo(T) == .array))) {
                    return isPlainData(((@typeInfo(T)).array).child);
                } else {
                    if ((comptime (@typeInfo(T) == .optional))) {
                        return isPlainData(((@typeInfo(T)).optional).child);
                    } else {
                        if ((comptime ((@typeInfo(T) == .@"struct") or (@typeInfo(T) == .@"union")))) {
                            return isPlainFields(T, 0);
                        } else {
                            return false;
                        }
                    }
                }
            }
        }
    }

    fn copySlice(comptime T: type, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }![]const T {
        if (((src).len == 0)) {
            return (&.{ });
        }

        if ((comptime (isPlainData(T) and (((@import("std")).meta).Elem(@TypeOf(src)) == T)))) {
            return (try (allocator).dupe(T, src));
        } else {
            const buf = (try (allocator).alloc(T, (src).len));
            var idx: usize = 0;

            while ((idx < (src).len)) {
                (buf)[idx] = (try copy(T, allocator, (src)[idx], writable));
                idx = (idx + 1);
            }

            return buf;
        }
    }

    fn copySliceShallow(comptime T: type, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }![]const T {
        if (((src).len == 0)) {
            return (&.{ });
        }

        if ((comptime (((@import("std")).meta).Elem(@TypeOf(src)) == T))) {
            return (try (allocator).dupe(T, src));
        } else {
            return (try copySlice(T, allocator, src, writable));
        }
    }

    fn copyFields(comptime Dst: type, comptime idx: usize, allocator: ((@import("std")).mem).Allocator, out: *Dst, src: anytype, comptime writable: bool) error{ OutOfMemory, }!void {
        if ((comptime (idx < (((@typeInfo(Dst)).@"struct").field_names).len))) {
            @field((out).*, (((@typeInfo(Dst)).@"struct").field_names)[idx]) = (try copy(@FieldType(Dst, (((@typeInfo(Dst)).@"struct").field_names)[idx]), allocator, @field((src).*, (((@typeInfo(Dst)).@"struct").field_names)[idx]), writable));
            (try copyFields(Dst, (idx + 1), allocator, out, src, writable));
        }
    }

    fn copyUnion(comptime Dst: type, comptime idx: usize, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }!Dst {
        if ((comptime (idx < (((@typeInfo(Dst)).@"union").field_names).len))) {
            if ((((@import("std")).meta).activeTag((src).*) == @field(((@import("std")).meta).Tag(@TypeOf((src).*)), (((@typeInfo(Dst)).@"union").field_names)[idx]))) {
                return @unionInit(Dst, (((@typeInfo(Dst)).@"union").field_names)[idx], (try copy((((@typeInfo(Dst)).@"union").field_types)[idx], allocator, @field((src).*, (((@typeInfo(Dst)).@"union").field_names)[idx]), writable)));
            }

            return (try copyUnion(Dst, (idx + 1), allocator, src, writable));
        } else {
            unreachable;
        }
    }

    fn copyMap(comptime Dst: type, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }!Dst {
        if (((src).len == 0)) {
            return .{ };
        }

        const n: usize = @as(usize, (src).len);
        const new_entries = (try (allocator).alloc((Dst).Entry, n));
        var idx: usize = 0;

        while ((idx < n)) {
            (new_entries)[idx] = .{ .key = (try copy(@FieldType((Dst).Entry, "key"), allocator, (((src).entries)[idx]).key, writable)), .val = (try copy(@FieldType((Dst).Entry, "val"), allocator, (((src).entries)[idx]).val, writable)), };
            idx = (idx + 1);
        }

        const new_ctrl = (try (allocator).dupe(u8, ((src).ctrl)[0..(@as(usize, (src).bucket_mask) + 1)]));
        const new_slots = (try (allocator).dupe(@TypeOf((src).len), ((src).slots)[0..(@as(usize, (src).bucket_mask) + 1)]));

        return .{ .entries = (new_entries).ptr, .len = (src).len, .cap = (if (writable) (src).len else 0), .ctrl = (new_ctrl).ptr, .slots = (new_slots).ptr, .bucket_mask = (src).bucket_mask, };
    }
    pub fn copy(comptime Dst: type, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }!Dst {
        if ((comptime ((((@typeInfo(@TypeOf(src)) == .pointer) and (((@typeInfo(@TypeOf(src))).pointer).size == .one)) and (@typeInfo(((@typeInfo(@TypeOf(src))).pointer).child) != .array)) and (!((@typeInfo(Dst) == .pointer) and (((@typeInfo(Dst)).pointer).size == .one)))))) {
            return (try copy(Dst, allocator, (src).*, writable));
        } else {
            if ((comptime (@typeInfo(Dst) == .pointer))) {
                if ((comptime (((@typeInfo(Dst)).pointer).size == .slice))) {
                    if ((comptime ((@typeInfo(@TypeOf(src)) == .@"struct") and @hasDecl(@TypeOf(src), "view")))) {
                        return (try copySlice(((@typeInfo(Dst)).pointer).child, allocator, (src).view(), writable));
                    } else {
                        return (try copySlice(((@typeInfo(Dst)).pointer).child, allocator, src, writable));
                    }
                } else {
                    if ((comptime ((((@typeInfo(Dst)).pointer).size == .one) and (@typeInfo(((@typeInfo(Dst)).pointer).child) != .@"opaque")))) {
                        const ptr = (try (allocator).create(((@typeInfo(Dst)).pointer).child));

                        (ptr).* = (try copy(((@typeInfo(Dst)).pointer).child, allocator, (src).*, writable));

                        return ptr;
                    } else {
                        return src;
                    }
                }
            } else {
                if ((comptime (@typeInfo(Dst) == .optional))) {
                    if (src) |v| {
                        return (try copy(((@typeInfo(Dst)).optional).child, allocator, v, writable));
                    }

                    return null;
                } else {
                    if ((comptime (@typeInfo(Dst) == .@"struct"))) {
                        if ((comptime @hasDecl(Dst, "fromSlice"))) {
                            if ((comptime ((@typeInfo(@TypeOf(src)) == .@"struct") and @hasDecl(@TypeOf(src), "view")))) {
                                const copied = (try copySlice(((@typeInfo(@FieldType(Dst, "ptr"))).pointer).child, allocator, (src).view(), writable));

                                if (writable) {
                                    return (Dst).fromSlice(copied, (copied).len);
                                } else {
                                    return (Dst).fromSlice(copied, 0);
                                }
                            } else {
                                const copied = (try copySlice(((@typeInfo(@FieldType(Dst, "ptr"))).pointer).child, allocator, src, writable));

                                if (writable) {
                                    return (Dst).fromSlice(copied, (copied).len);
                                } else {
                                    return (Dst).fromSlice(copied, 0);
                                }
                            }
                        } else {
                            if ((comptime (@hasDecl(Dst, "Entry") and @hasField(Dst, "bucket_mask")))) {
                                return (try copyMap(Dst, allocator, src, writable));
                            } else {
                                var out: Dst = undefined;

                                (try copyFields(Dst, 0, allocator, (&out), (&src), writable));

                                return out;
                            }
                        }
                    } else {
                        if ((comptime ((@typeInfo(Dst) == .@"union") and (((@typeInfo(Dst)).@"union").tag_type != null)))) {
                            return (try copyUnion(Dst, 0, allocator, (&src), writable));
                        } else {
                            if ((comptime (@typeInfo(Dst) == .array))) {
                                var out: Dst = undefined;
                                var arr_idx: usize = 0;

                                while ((arr_idx < ((@typeInfo(Dst)).array).len)) {
                                    (out)[arr_idx] = (try copy(((@typeInfo(Dst)).array).child, allocator, (src)[arr_idx], writable));
                                    arr_idx = (arr_idx + 1);
                                }

                                return out;
                            } else {
                                return @as(Dst, src);
                            }
                        }
                    }
                }
            }
        }
    }

    pub fn copyShallow(comptime Dst: type, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }!Dst {
        if ((comptime ((((@typeInfo(@TypeOf(src)) == .pointer) and (((@typeInfo(@TypeOf(src))).pointer).size == .one)) and (@typeInfo(((@typeInfo(@TypeOf(src))).pointer).child) != .array)) and (!((@typeInfo(Dst) == .pointer) and (((@typeInfo(Dst)).pointer).size == .one)))))) {
            return (try copyShallow(Dst, allocator, (src).*, writable));
        } else {
            if ((comptime (@typeInfo(Dst) == .pointer))) {
                if ((comptime (((@typeInfo(Dst)).pointer).size == .slice))) {
                    if ((comptime ((@typeInfo(@TypeOf(src)) == .@"struct") and @hasDecl(@TypeOf(src), "view")))) {
                        return (try copySliceShallow(((@typeInfo(Dst)).pointer).child, allocator, (src).view(), writable));
                    } else {
                        return (try copySliceShallow(((@typeInfo(Dst)).pointer).child, allocator, src, writable));
                    }
                } else {
                    return (try copy(Dst, allocator, src, writable));
                }
            } else {
                if ((comptime (@typeInfo(Dst) == .@"struct"))) {
                    if ((comptime @hasDecl(Dst, "fromSlice"))) {
                        if ((comptime ((@typeInfo(@TypeOf(src)) == .@"struct") and @hasDecl(@TypeOf(src), "view")))) {
                            const copied = (try copySliceShallow(((@typeInfo(@FieldType(Dst, "ptr"))).pointer).child, allocator, (src).view(), writable));

                            if (writable) {
                                return (Dst).fromSlice(copied, (copied).len);
                            } else {
                                return (Dst).fromSlice(copied, 0);
                            }
                        } else {
                            const copied = (try copySliceShallow(((@typeInfo(@FieldType(Dst, "ptr"))).pointer).child, allocator, src, writable));

                            if (writable) {
                                return (Dst).fromSlice(copied, (copied).len);
                            } else {
                                return (Dst).fromSlice(copied, 0);
                            }
                        }
                    } else {
                        return (try copy(Dst, allocator, src, writable));
                    }
                } else {
                    return (try copy(Dst, allocator, src, writable));
                }
            }
        }
    }

    pub const Arena = struct {
        child: ((@import("std")).mem).Allocator,
        first: ?*Chunk = null,
        current: ?*Chunk = null,
        end: usize = 0,
        inline_end: usize = 0,
        inline_buf: [1024]u8 = undefined,
        const Chunk = struct {
            next: ?*Chunk,
            size: usize,
        };

        pub fn init(child: ((@import("std")).mem).Allocator) @This() {
            return .{ .child = child, };
        }
        pub fn deinit(self: *@This()) void {
            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 64);
            var next = (self).first;

            while ((next != null)) {
                const chunk = next.?;
                next = (chunk).next;

                const raw: [*]u8 = @ptrCast(chunk);

                ((self).child).rawFree((raw)[0..(header + (chunk).size)], (((@import("std")).mem).Alignment).fromByteUnits(64), 0);
            }

            (self).first = null;
            (self).current = null;
            (self).end = 0;
            (self).inline_end = 0;
        }
        pub fn reset(self: *@This(), limit: usize) void {
            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 64);
            var retained: usize = 0;
            var prev: ?*Chunk = null;
            var cur: ?*Chunk = (self).first;

            while ((cur != null)) {
                const chunk = cur.?;
                const next_retained: usize = (retained +| (chunk).size);

                if ((next_retained <= limit)) {
                    retained = next_retained;
                    prev = chunk;
                    cur = (chunk).next;
                } else {
                    if ((prev != null)) {
                        (prev.?).next = null;
                    } else {
                        (self).first = null;
                    }

                    var drop: ?*Chunk = chunk;

                    while ((drop != null)) {
                        const doomed = drop.?;
                        drop = (doomed).next;

                        const raw: [*]u8 = @ptrCast(doomed);

                        ((self).child).rawFree((raw)[0..(header + (doomed).size)], (((@import("std")).mem).Alignment).fromByteUnits(64), 0);
                    }

                    cur = null;
                }
            }

            (self).current = (self).first;
            (self).end = 0;
            (self).inline_end = 0;
        }

        pub fn rewindRetainingCapacity(self: *@This()) void {
            (self).reset(65536);
        }

        pub fn allocator(self: *@This()) ((@import("std")).mem).Allocator {
            return .{ .ptr = self, .vtable = (&.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free, }), };
        }
        fn alloc(context: *anyopaque, len: usize, alignment: ((@import("std")).mem).Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(context));
            const inline_slice: []u8 = (&(self).inline_buf);
            const inline_base: usize = @intFromPtr((inline_slice).ptr);
            const inline_aligned: usize = (alignment).forward((inline_base + (self).inline_end));
            const inline_offset: usize = (inline_aligned - inline_base);

            if (((inline_offset <= (inline_slice).len) and (len <= ((inline_slice).len - inline_offset)))) {
                (self).inline_end = (inline_offset + len);

                return ((inline_slice)[inline_offset..(inline_offset + len)]).ptr;
            }

            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 64);
            const align_bytes: usize = (alignment).toByteUnits();
            var cur: ?*Chunk = (self).current;
            var tail: ?*Chunk = (self).current;
            var end: usize = (self).end;

            while ((cur != null)) {
                const chunk = cur.?;
                const raw: [*]u8 = @ptrCast(chunk);
                const aligned_addr: usize = (alignment).forward(((@intFromPtr(raw) + header) + end));
                const offset: usize = (aligned_addr - @intFromPtr(raw));
                const cap: usize = (header + (chunk).size);

                if (((offset <= cap) and (len <= (cap - offset)))) {
                    (self).current = chunk;
                    (self).end = ((offset + len) - header);

                    return ((raw)[offset..(offset + len)]).ptr;
                }

                tail = chunk;
                cur = (chunk).next;
                end = 0;
            }

            const prev_size: usize = (if ((tail != null)) (tail.?).size else 512);
            const needed: usize = (len +| align_bytes);
            const grown: usize = (prev_size +| @divTrunc(prev_size, 2));
            const size: usize = @max(needed, grown);
            const total: usize = (header +| size);
            const maybe_mem: ?[*]u8 = ((self).child).rawAlloc(total, (((@import("std")).mem).Alignment).fromByteUnits(64), ret_addr);

            if ((maybe_mem == null)) {
                return null;
            }

            const chunk_mem: [*]u8 = maybe_mem.?;
            const chunk: *Chunk = @ptrCast(@alignCast(chunk_mem));

            (chunk).* = .{ .next = null, .size = size, };

            if ((tail != null)) {
                (tail.?).next = chunk;
            } else {
                (self).first = chunk;
            }

            const aligned_addr: usize = (alignment).forward((@intFromPtr(chunk_mem) + header));
            const offset: usize = (aligned_addr - @intFromPtr(chunk_mem));
            (self).current = chunk;
            (self).end = ((offset + len) - header);

            return ((chunk_mem)[offset..(offset + len)]).ptr;
        }
        fn resize(context: *anyopaque, memory: []u8, alignment: ((@import("std")).mem).Alignment, new_len: usize, ret_addr: usize) bool {
            _ = alignment;

            const self: *@This() = @ptrCast(@alignCast(context));
            const inline_slice: []u8 = (&(self).inline_buf);
            const inline_base: usize = @intFromPtr((inline_slice).ptr);
            const mem_addr: usize = @intFromPtr((memory).ptr);

            if (((mem_addr >= inline_base) and (mem_addr <= (inline_base + (inline_slice).len)))) {
                const inline_start: usize = (mem_addr - inline_base);
                const inline_is_last: bool = ((inline_start + (memory).len) == (self).inline_end);

                if ((new_len <= (memory).len)) {
                    if (inline_is_last) {
                        (self).inline_end = (inline_start + new_len);
                    }

                    return (0 == 0);
                }

                if ((inline_is_last and (new_len <= ((inline_slice).len - inline_start)))) {
                    (self).inline_end = (inline_start + new_len);

                    return (0 == 0);
                }

                return (0 != 0);
            }

            if (((self).current == null)) {
                return (0 != 0);
            }

            const chunk = (self).current.?;
            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 64);
            const raw: [*]u8 = @ptrCast(chunk);
            const base_addr: usize = (@intFromPtr(raw) + header);

            if (((@intFromPtr((memory).ptr) < base_addr) or ((@intFromPtr((memory).ptr) + (memory).len) != (base_addr + (self).end)))) {
                return (new_len <= (memory).len);
            }

            const start: usize = (@intFromPtr((memory).ptr) - base_addr);

            if (((new_len <= (chunk).size) and (start <= ((chunk).size - new_len)))) {
                (self).end = (start + new_len);

                return (0 == 0);
            }

            const required: usize = (start +| new_len);
            const grown: usize = ((chunk).size +| @divTrunc((chunk).size, 2));
            const target: usize = @max(required, grown);
            const chunk_align = (((@import("std")).mem).Alignment).fromByteUnits(64);

            if (((self).child).rawResize((raw)[0..(header + (chunk).size)], chunk_align, (header +| target), ret_addr)) {
                (chunk).size = target;
                (self).end = required;

                return (0 == 0);
            }

            if (((target != required) and ((self).child).rawResize((raw)[0..(header + (chunk).size)], chunk_align, (header +| required), ret_addr))) {
                (chunk).size = required;
                (self).end = required;

                return (0 == 0);
            }

            return (0 != 0);
        }
        fn remap(context: *anyopaque, memory: []u8, alignment: ((@import("std")).mem).Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            if (resize(context, memory, alignment, new_len, ret_addr)) {
                return (memory).ptr;
            }

            return null;
        }
        fn free(context: *anyopaque, memory: []u8, alignment: ((@import("std")).mem).Alignment, ret_addr: usize) void {
            _ = alignment;
            _ = ret_addr;

            const self: *@This() = @ptrCast(@alignCast(context));
            const inline_slice: []u8 = (&(self).inline_buf);
            const inline_base: usize = @intFromPtr((inline_slice).ptr);
            const mem_addr: usize = @intFromPtr((memory).ptr);

            if (((mem_addr >= inline_base) and (mem_addr <= (inline_base + (inline_slice).len)))) {
                const inline_start: usize = (mem_addr - inline_base);

                if ((((memory).len != 0) and ((inline_start + (memory).len) == (self).inline_end))) {
                    (self).inline_end = inline_start;
                }
            } else {
                if (((self).current != null)) {
                    const chunk = (self).current.?;
                    const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 64);
                    const raw: [*]u8 = @ptrCast(chunk);
                    const base_addr: usize = (@intFromPtr(raw) + header);

                    if (((((memory).len != 0) and ((memory).len <= (self).end)) and ((@intFromPtr((memory).ptr) + (memory).len) == (base_addr + (self).end)))) {
                        (self).end = ((self).end - (memory).len);
                    }
                }
            }
        }
    };
    pub fn Vec(comptime n: usize, comptime T: type) type {
        return (if (((@import("builtin")).zig_backend == .stage2_llvm)) @Vector(n, T) else [n]T);
    }
    pub const vec = struct {
        pub inline fn vecLen(comptime V: type) comptime_int {
            return (if ((@typeInfo(V) == .vector)) ((@typeInfo(V)).vector).len else ((@typeInfo(V)).array).len);
        }
        pub inline fn vecChild(comptime V: type) type {
            return (if ((@typeInfo(V) == .vector)) ((@typeInfo(V)).vector).child else ((@typeInfo(V)).array).child);
        }

        pub inline fn splat(comptime n: usize, comptime T: type, value: T) Vec(n, T) {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return @splat(value);
            }

            var out: Vec(n, T) = undefined;
            var i: usize = 0;

            while ((i < n)) {
                (out)[i] = value;
                i = (i + 1);
            }

            return out;
        }

        pub inline fn load16(pair: anytype) Vec(16, u8) {
            return (((((pair).@"0").ptr)[@as(usize, @intCast((pair).@"1"))..])[0..16]).*;
        }

        pub inline fn unary(comptime op: anytype, value: anytype) @TypeOf(value) {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return (if ((op == .negate)) (-value) else (if ((op == .bit_not)) (~value) else (value == @as(@TypeOf(value), @splat(false)))));
            }

            var out: @TypeOf(value) = undefined;
            var i: usize = 0;

            while ((i < vecLen(@TypeOf(value)))) {
                (out)[i] = (if ((op == .negate)) (-(value)[i]) else (if ((op == .bit_not)) (~(value)[i]) else (!(value)[i])));
                i = (i + 1);
            }

            return out;
        }

        pub inline fn binary(comptime op: anytype, left: anytype, right: @TypeOf(left)) @TypeOf(left) {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return (if ((op == .bit_xor)) (left ^ right) else (if ((op == .bit_or)) (left | right) else (if ((op == .bit_and)) (left & right) else (if ((op == .wrap_mul)) (left *% right) else (if ((op == .wrap_sub)) (left -% right) else (if ((op == .wrap_add)) (left +% right) else (if ((op == .mul)) (left * right) else (if ((op == .sub)) (left - right) else (if ((op == .add)) (left + right) else (if ((op == .div)) (if ((@typeInfo(vecChild(@TypeOf(left))) == .float)) (left / right) else @divTrunc(left, right)) else (if ((op == .sat_sub)) (left -| right) else (if ((op == .shl)) (left << @as(@Vector(vecLen(@TypeOf(left)), ((@import("std")).math).Log2Int(vecChild(@TypeOf(left)))), @truncate(right))) else (left >> @as(@Vector(vecLen(@TypeOf(left)), ((@import("std")).math).Log2Int(vecChild(@TypeOf(left)))), @truncate(right)))))))))))))));
            }

            var out: @TypeOf(left) = undefined;
            var i: usize = 0;

            while ((i < vecLen(@TypeOf(left)))) {
                (out)[i] = (if ((@typeInfo(vecChild(@TypeOf(left))) == .@"bool")) (if ((op == .bit_or)) ((left)[i] or (right)[i]) else (if ((op == .bit_and)) ((left)[i] and (right)[i]) else ((left)[i] != (right)[i]))) else (if ((op == .bit_xor)) ((left)[i] ^ (right)[i]) else (if ((op == .bit_or)) ((left)[i] | (right)[i]) else (if ((op == .bit_and)) ((left)[i] & (right)[i]) else (if ((op == .wrap_mul)) ((left)[i] *% (right)[i]) else (if ((op == .wrap_sub)) ((left)[i] -% (right)[i]) else (if ((op == .wrap_add)) ((left)[i] +% (right)[i]) else (if ((op == .mul)) ((left)[i] * (right)[i]) else (if ((op == .sub)) ((left)[i] - (right)[i]) else (if ((op == .add)) ((left)[i] + (right)[i]) else (if ((op == .div)) (if ((@typeInfo(vecChild(@TypeOf(left))) == .float)) ((left)[i] / (right)[i]) else @divTrunc((left)[i], (right)[i])) else (if ((op == .sat_sub)) (if (((left)[i] > (right)[i])) ((left)[i] - (right)[i]) else 0) else (if ((op == .shl)) ((left)[i] << @as(((@import("std")).math).Log2Int(vecChild(@TypeOf(left))), @truncate((right)[i]))) else ((left)[i] >> @as(((@import("std")).math).Log2Int(vecChild(@TypeOf(left))), @truncate((right)[i]))))))))))))))));
                i = (i + 1);
            }

            return out;
        }

        pub inline fn compare(comptime op: anytype, left: anytype, right: @TypeOf(left)) Vec(vecLen(@TypeOf(left)), bool) {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return (if ((op == .ge)) (left >= right) else (if ((op == .gt)) (left > right) else (if ((op == .le)) (left <= right) else (if ((op == .lt)) (left < right) else (if ((op == .ne)) (left != right) else (left == right))))));
            }

            var out: Vec(vecLen(@TypeOf(left)), bool) = undefined;
            var i: usize = 0;

            while ((i < vecLen(@TypeOf(left)))) {
                (out)[i] = (if ((op == .ge)) ((left)[i] >= (right)[i]) else (if ((op == .gt)) ((left)[i] > (right)[i]) else (if ((op == .le)) ((left)[i] <= (right)[i]) else (if ((op == .lt)) ((left)[i] < (right)[i]) else (if ((op == .ne)) ((left)[i] != (right)[i]) else ((left)[i] == (right)[i]))))));
                i = (i + 1);
            }

            return out;
        }

        pub inline fn eql(left: anytype, right: @TypeOf(left)) bool {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return @reduce(.And, (left == right));
            }

            var out: bool = true;
            var i: usize = 0;

            while ((i < vecLen(@TypeOf(left)))) {
                out = (out and ((left)[i] == (right)[i]));
                i = (i + 1);
            }

            return out;
        }

        pub inline fn select(cond: anytype, yes: anytype, no: @TypeOf(yes)) @TypeOf(yes) {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return @select(vecChild(@TypeOf(yes)), cond, yes, no);
            }

            var out: @TypeOf(yes) = undefined;
            var i: usize = 0;

            while ((i < vecLen(@TypeOf(yes)))) {
                (out)[i] = (if ((cond)[i]) (yes)[i] else (no)[i]);
                i = (i + 1);
            }

            return out;
        }

        pub inline fn reduce(comptime op: anytype, value: anytype) vecChild(@TypeOf(value)) {
            if (((@import("builtin")).zig_backend == .stage2_llvm)) {
                return @reduce(op, value);
            }

            var out: vecChild(@TypeOf(value)) = (value)[0];
            var i: usize = 1;

            while ((i < vecLen(@TypeOf(value)))) {
                out = (if ((op == .Max)) (if ((out > (value)[i])) out else (value)[i]) else (if ((op == .Min)) (if ((out > (value)[i])) (value)[i] else out) else (if ((op == .Or)) (if ((@typeInfo(vecChild(@TypeOf(value))) == .@"bool")) (out or (value)[i]) else (out | (value)[i])) else (if ((op == .And)) (if ((@typeInfo(vecChild(@TypeOf(value))) == .@"bool")) (out and (value)[i]) else (out & (value)[i])) else (if ((@typeInfo(vecChild(@TypeOf(value))) == .float)) (out + (value)[i]) else (out +% (value)[i]))))));
                i = (i + 1);
            }

            return out;
        }

        pub inline fn get(value: anytype, index: u64) error{ IndexOutOfBounds, }!vecChild(@TypeOf(value)) {
            if ((index >= vecLen(@TypeOf(value)))) {
                return zx_err_b_214: { var zx_err_214: @TypeOf(error.IndexOutOfBounds) = error.IndexOutOfBounds;

_ = (&zx_err_214);

break :zx_err_b_214 zx_err_214;
};
            }

            return (@as([vecLen(@TypeOf(value))]vecChild(@TypeOf(value)), value))[@intCast(index)];
        }
    };
    pub const mem = struct {
        const use_simd = (((@import("builtin")).zig_backend == .stage2_llvm) and ((((@import("builtin")).cpu).arch).endian() == .little));
        const Vec16 = (if (use_simd) @Vector(16, u8) else [16]u8);

        fn fixedElemLen(comptime T: type, comptime Elem: type) ?usize {
            const info = @typeInfo(T);

            if ((info == .array)) {
                if ((((info).array).child == Elem)) {
                    return ((info).array).len;
                }

                return null;
            }

            if ((info == .pointer)) {
                if ((((info).pointer).size == .one)) {
                    const child_info = @typeInfo(((info).pointer).child);

                    if ((child_info == .array)) {
                        if ((((child_info).array).child == Elem)) {
                            return ((child_info).array).len;
                        }
                    }
                }
            }

            return null;
        }
        fn fixedByteLen(comptime T: type) ?usize {
            return fixedElemLen(T, u8);
        }
        pub fn copyBytesLarge(dst: []u8, src: []const u8) void {
            const n = (src).len;
            const d = (dst).ptr;
            const s = (src).ptr;

            if ((d == s)) {
                return;
            }

            if (((n >= 64) and (n <= 65536))) {
                var i: usize = 0;

                while (((i + 64) <= n)) {
                    const v0: Vec16 = @as(Vec16, (((s)[i..])[0..16]).*);
                    const v1: Vec16 = @as(Vec16, (((s)[(i + 16)..])[0..16]).*);
                    const v2: Vec16 = @as(Vec16, (((s)[(i + 32)..])[0..16]).*);
                    const v3: Vec16 = @as(Vec16, (((s)[(i + 48)..])[0..16]).*);
                    (((d)[i..])[0..16]).* = v0;
                    (((d)[(i + 16)..])[0..16]).* = v1;
                    (((d)[(i + 32)..])[0..16]).* = v2;
                    (((d)[(i + 48)..])[0..16]).* = v3;
                    i = (i + 64);
                }

                if ((i < n)) {
                    const v0: Vec16 = @as(Vec16, (((s)[(n - 64)..])[0..16]).*);
                    const v1: Vec16 = @as(Vec16, (((s)[((n - 64) + 16)..])[0..16]).*);
                    const v2: Vec16 = @as(Vec16, (((s)[((n - 64) + 32)..])[0..16]).*);
                    const v3: Vec16 = @as(Vec16, (((s)[((n - 64) + 48)..])[0..16]).*);
                    (((d)[(n - 64)..])[0..16]).* = v0;
                    (((d)[((n - 64) + 16)..])[0..16]).* = v1;
                    (((d)[((n - 64) + 32)..])[0..16]).* = v2;
                    (((d)[((n - 64) + 48)..])[0..16]).* = v3;
                }

                return;
            }

            @memcpy((d)[0..n], (s)[0..n]);
        }
        pub fn copyBytesFixed(comptime n: usize, dst: []u8, src: []const u8) void {
            if ((comptime (n == 0))) {
                return;
            }

            if ((((dst).len < n) or ((src).len < n))) {
                unreachable;
            }

            const d = (dst).ptr;
            const s = (src).ptr;

            if ((d == s)) {
                return;
            }

            if ((comptime (n == 1))) {
                (d)[0] = (s)[0];
            } else {
                if ((comptime (n == 2))) {
                    ((d)[0..2]).* = ((s)[0..2]).*;
                } else {
                    if ((comptime (n < 4))) {
                        const c0 = ((s)[0..2]).*;
                        const c1 = (((s)[(n - 2)..])[0..2]).*;
                        ((d)[0..2]).* = c0;
                        (((d)[(n - 2)..])[0..2]).* = c1;
                    } else {
                        if ((comptime (n == 4))) {
                            ((d)[0..4]).* = ((s)[0..4]).*;
                        } else {
                            if ((comptime (n < 8))) {
                                const c0 = ((s)[0..4]).*;
                                const c1 = (((s)[(n - 4)..])[0..4]).*;
                                ((d)[0..4]).* = c0;
                                (((d)[(n - 4)..])[0..4]).* = c1;
                            } else {
                                if ((comptime (n == 8))) {
                                    ((d)[0..8]).* = ((s)[0..8]).*;
                                } else {
                                    if ((comptime (n <= 16))) {
                                        const c0 = ((s)[0..8]).*;
                                        const c1 = (((s)[(n - 8)..])[0..8]).*;
                                        ((d)[0..8]).* = c0;
                                        (((d)[(n - 8)..])[0..8]).* = c1;
                                    } else {
                                        if ((comptime (n <= 32))) {
                                            const c0: Vec16 = ((s)[0..16]).*;
                                            const c1: Vec16 = (((s)[(n - 16)..])[0..16]).*;
                                            ((d)[0..16]).* = c0;
                                            (((d)[(n - 16)..])[0..16]).* = c1;
                                        } else {
                                            if ((comptime (n <= 64))) {
                                                const c0: Vec16 = ((s)[0..16]).*;
                                                const c1: Vec16 = (((s)[16..])[0..16]).*;
                                                const c2: Vec16 = (((s)[(n - 32)..])[0..16]).*;
                                                const c3: Vec16 = (((s)[(n - 16)..])[0..16]).*;
                                                ((d)[0..16]).* = c0;
                                                (((d)[16..])[0..16]).* = c1;
                                                (((d)[(n - 32)..])[0..16]).* = c2;
                                                (((d)[(n - 16)..])[0..16]).* = c3;
                                            } else {
                                                copyBytesLarge((d)[0..n], (s)[0..n]);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        pub inline fn copyBytes(dst: []u8, src: []const u8) void {
            const n = (src).len;

            if ((n == 0)) {
                return;
            }

            if (((dst).len < n)) {
                unreachable;
            }

            const d = (dst).ptr;
            const s = (src).ptr;

            if ((n <= 16)) {
                if ((n >= 8)) {
                    const c0 = ((s)[0..8]).*;
                    const c1 = (((s)[(n - 8)..])[0..8]).*;
                    ((d)[0..8]).* = c0;
                    (((d)[(n - 8)..])[0..8]).* = c1;

                    return;
                }

                if ((n >= 4)) {
                    const c0 = ((s)[0..4]).*;
                    const c1 = (((s)[(n - 4)..])[0..4]).*;
                    ((d)[0..4]).* = c0;
                    (((d)[(n - 4)..])[0..4]).* = c1;

                    return;
                }

                if ((n >= 2)) {
                    const c0 = ((s)[0..2]).*;
                    const c1 = (((s)[(n - 2)..])[0..2]).*;
                    ((d)[0..2]).* = c0;
                    (((d)[(n - 2)..])[0..2]).* = c1;

                    return;
                }

                (d)[0] = (s)[0];

                return;
            }

            if ((n <= 32)) {
                const c0: Vec16 = ((s)[0..16]).*;
                const c1: Vec16 = (((s)[(n - 16)..])[0..16]).*;
                ((d)[0..16]).* = c0;
                (((d)[(n - 16)..])[0..16]).* = c1;

                return;
            }

            if ((n <= 64)) {
                const c0: Vec16 = ((s)[0..16]).*;
                const c1: Vec16 = (((s)[16..])[0..16]).*;
                const c2: Vec16 = (((s)[(n - 32)..])[0..16]).*;
                const c3: Vec16 = (((s)[(n - 16)..])[0..16]).*;
                ((d)[0..16]).* = c0;
                (((d)[16..])[0..16]).* = c1;
                (((d)[(n - 32)..])[0..16]).* = c2;
                (((d)[(n - 16)..])[0..16]).* = c3;

                return;
            }

            copyBytesLarge(dst, src);
        }
        pub fn copy(dst: anytype, src: anytype) void {
            const D = @TypeOf(dst);
            const S = @TypeOf(src);
            const Elem = ((@import("std")).meta).Elem(D);
            const s_slice: []const Elem = (if ((comptime (@typeInfo(S) == .array))) (&src) else src);

            if ((comptime (Elem == u8))) {
                const s_len = (comptime fixedByteLen(S));

                if ((comptime (s_len != null))) {
                    copyBytesFixed(s_len.?, dst, s_slice);

                    return;
                }

                copyBytes(dst, s_slice);

                return;
            }

            const d_slice: []Elem = dst;

            @memcpy((d_slice)[0..(s_slice).len], s_slice);
        }
        fn eqlBytesLarge(a: []const u8, b: []const u8) bool {
            if (((a).len != (b).len)) {
                return false;
            }

            const n = (a).len;
            const ap = (a).ptr;
            const bp = (b).ptr;

            if ((ap == bp)) {
                return true;
            }

            if ((comptime use_simd)) {
                if ((n >= 16)) {
                    var i: usize = 0;

                    while (((i + 64) <= n)) {
                        if ((@reduce(.Or, (((@as(Vec16, (((ap)[i..])[0..16]).*) ^ @as(Vec16, (((bp)[i..])[0..16]).*)) | (@as(Vec16, (((ap)[(i + 16)..])[0..16]).*) ^ @as(Vec16, (((bp)[(i + 16)..])[0..16]).*))) | ((@as(Vec16, (((ap)[(i + 32)..])[0..16]).*) ^ @as(Vec16, (((bp)[(i + 32)..])[0..16]).*)) | (@as(Vec16, (((ap)[(i + 48)..])[0..16]).*) ^ @as(Vec16, (((bp)[(i + 48)..])[0..16]).*))))) != 0)) {
                            return false;
                        }

                        i = (i + 64);
                    }

                    while (((i + 16) <= n)) {
                        const va: Vec16 = (((ap)[i..])[0..16]).*;
                        const vb: Vec16 = (((bp)[i..])[0..16]).*;

                        if (@reduce(.Or, (va != vb))) {
                            return false;
                        }

                        i = (i + 16);
                    }

                    if ((i < n)) {
                        const va: Vec16 = (((ap)[(n - 16)..])[0..16]).*;
                        const vb: Vec16 = (((bp)[(n - 16)..])[0..16]).*;

                        return (!@reduce(.Or, (va != vb)));
                    }

                    return true;
                }
            }

            var i: usize = 0;

            while ((i < n)) {
                if (((ap)[i] != (bp)[i])) {
                    return false;
                }

                i = (i + 1);
            }

            return true;
        }
        pub fn eqlBytesFixed(comptime n: usize, a: []const u8, b: []const u8) bool {
            if ((((a).len != n) or ((b).len != n))) {
                return false;
            }

            if ((comptime (n == 0))) {
                return true;
            }

            const ap = (a).ptr;
            const bp = (b).ptr;

            if ((ap == bp)) {
                return true;
            }

            if ((comptime (n == 1))) {
                return ((ap)[0] == (bp)[0]);
            } else {
                if ((comptime (n == 2))) {
                    return (@as(u16, @bitCast(((ap)[0..2]).*)) == @as(u16, @bitCast(((bp)[0..2]).*)));
                } else {
                    if ((comptime (n == 3))) {
                        return ((@as(u16, @bitCast(((ap)[0..2]).*)) == @as(u16, @bitCast(((bp)[0..2]).*))) and ((ap)[2] == (bp)[2]));
                    } else {
                        if ((comptime (n == 4))) {
                            return (@as(u32, @bitCast(((ap)[0..4]).*)) == @as(u32, @bitCast(((bp)[0..4]).*)));
                        } else {
                            if ((comptime (n < 8))) {
                                return (((@as(u32, @bitCast(((ap)[0..4]).*)) ^ @as(u32, @bitCast(((bp)[0..4]).*))) | (@as(u32, @bitCast((((ap)[(n - 4)..])[0..4]).*)) ^ @as(u32, @bitCast((((bp)[(n - 4)..])[0..4]).*)))) == 0);
                            } else {
                                if ((comptime (n == 8))) {
                                    return (@as(u64, @bitCast(((ap)[0..8]).*)) == @as(u64, @bitCast(((bp)[0..8]).*)));
                                } else {
                                    if ((comptime (n <= 16))) {
                                        return (((@as(u64, @bitCast(((ap)[0..8]).*)) ^ @as(u64, @bitCast(((bp)[0..8]).*))) | (@as(u64, @bitCast((((ap)[(n - 8)..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[(n - 8)..])[0..8]).*)))) == 0);
                                    } else {
                                        if ((comptime (n <= 32))) {
                                            const a0 = (@as(u64, @bitCast(((ap)[0..8]).*)) ^ @as(u64, @bitCast(((bp)[0..8]).*)));
                                            const a1 = (@as(u64, @bitCast((((ap)[8..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[8..])[0..8]).*)));
                                            const b0 = (@as(u64, @bitCast((((ap)[(n - 16)..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[(n - 16)..])[0..8]).*)));
                                            const b1 = (@as(u64, @bitCast((((ap)[(n - 8)..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[(n - 8)..])[0..8]).*)));

                                            return (((a0 | a1) | (b0 | b1)) == 0);
                                        } else {
                                            return eqlBytesLarge(a, b);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        pub fn eqlBytes(a: []const u8, b: []const u8) bool {
            if (((a).len != (b).len)) {
                return false;
            }

            const n = (a).len;

            if ((n == 0)) {
                return true;
            }

            const ap = (a).ptr;
            const bp = (b).ptr;

            if ((ap == bp)) {
                return true;
            }

            if ((n > 32)) {
                return eqlBytesLarge(a, b);
            }

            if ((n >= 16)) {
                const a0 = (@as(u64, @bitCast(((ap)[0..8]).*)) ^ @as(u64, @bitCast(((bp)[0..8]).*)));
                const a1 = (@as(u64, @bitCast((((ap)[8..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[8..])[0..8]).*)));
                const b0 = (@as(u64, @bitCast((((ap)[(n - 16)..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[(n - 16)..])[0..8]).*)));
                const b1 = (@as(u64, @bitCast((((ap)[(n - 8)..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[(n - 8)..])[0..8]).*)));

                return (((a0 | a1) | (b0 | b1)) == 0);
            }

            if ((n >= 8)) {
                return (((@as(u64, @bitCast(((ap)[0..8]).*)) ^ @as(u64, @bitCast(((bp)[0..8]).*))) | (@as(u64, @bitCast((((ap)[(n - 8)..])[0..8]).*)) ^ @as(u64, @bitCast((((bp)[(n - 8)..])[0..8]).*)))) == 0);
            }

            if ((n >= 4)) {
                return (((@as(u32, @bitCast(((ap)[0..4]).*)) ^ @as(u32, @bitCast(((bp)[0..4]).*))) | (@as(u32, @bitCast((((ap)[(n - 4)..])[0..4]).*)) ^ @as(u32, @bitCast((((bp)[(n - 4)..])[0..4]).*)))) == 0);
            }

            if ((n >= 2)) {
                return (((@as(u16, @bitCast(((ap)[0..2]).*)) ^ @as(u16, @bitCast(((bp)[0..2]).*))) | (@as(u16, @bitCast((((ap)[(n - 2)..])[0..2]).*)) ^ @as(u16, @bitCast((((bp)[(n - 2)..])[0..2]).*)))) == 0);
            }

            return ((ap)[0] == (bp)[0]);
        }
        pub fn eql(a: anytype, b: anytype) bool {
            const A = @TypeOf(a);
            const B = @TypeOf(b);
            const a_raw = (if ((comptime (@typeInfo(A) == .@"struct"))) (a).view() else (if ((comptime (@typeInfo(A) == .array))) (&a) else a));
            const b_raw = (if ((comptime (@typeInfo(B) == .@"struct"))) (b).view() else (if ((comptime (@typeInfo(B) == .array))) (&b) else b));
            const Elem = ((@import("std")).meta).Elem(@TypeOf(a_raw));
            const a_slice: []const Elem = a_raw;
            const b_slice: []const Elem = b_raw;

            if ((comptime (Elem == u8))) {
                const a_len = (comptime fixedByteLen(A));
                const b_len = (comptime fixedByteLen(B));

                if ((comptime ((a_len != null) and (b_len != null)))) {
                    if ((comptime (a_len.? != b_len.?))) {
                        return false;
                    }

                    return eqlBytesFixed(a_len.?, a_slice, b_slice);
                }

                if ((comptime (a_len != null))) {
                    return eqlBytesFixed(a_len.?, a_slice, b_slice);
                }

                if ((comptime (b_len != null))) {
                    return eqlBytesFixed(b_len.?, a_slice, b_slice);
                }

                return eqlBytes(a_slice, b_slice);
            }

            return ((@import("std")).mem).eql(Elem, a_slice, b_slice);
        }
        fn lessThanBytes16(a: []const u8, b: []const u8, start: usize, n: usize, len_lt: bool) bool {
            const ap = (a).ptr;
            const bp = (b).ptr;
            var i: usize = start;

            if ((comptime use_simd)) {
                while (((n - i) >= 8)) {
                    const aw = @byteSwap(@as(u64, @bitCast((((ap)[i..])[0..8]).*)));
                    const bw = @byteSwap(@as(u64, @bitCast((((bp)[i..])[0..8]).*)));

                    if ((aw != bw)) {
                        return (aw < bw);
                    }

                    i = (i + 8);
                }

                if (((n - i) >= 4)) {
                    const aw = @byteSwap(@as(u32, @bitCast((((ap)[i..])[0..4]).*)));
                    const bw = @byteSwap(@as(u32, @bitCast((((bp)[i..])[0..4]).*)));

                    if ((aw != bw)) {
                        return (aw < bw);
                    }

                    i = (i + 4);
                }

                if (((n - i) >= 2)) {
                    const aw = @byteSwap(@as(u16, @bitCast((((ap)[i..])[0..2]).*)));
                    const bw = @byteSwap(@as(u16, @bitCast((((bp)[i..])[0..2]).*)));

                    if ((aw != bw)) {
                        return (aw < bw);
                    }

                    i = (i + 2);
                }

                if ((i < n)) {
                    const ac = (ap)[i];
                    const bc = (bp)[i];

                    if ((ac != bc)) {
                        return (ac < bc);
                    }
                }

                return len_lt;
            }

            while ((i < n)) {
                const ac = (ap)[i];
                const bc = (bp)[i];

                if ((ac != bc)) {
                    return (ac < bc);
                }

                i = (i + 1);
            }

            return len_lt;
        }
        fn cmpBlock16(a: []const u8, b: []const u8, start: usize, len_lt: bool) bool {
            const ap = (a).ptr;
            const bp = (b).ptr;
            const aw0 = @byteSwap(@as(u64, @bitCast((((ap)[start..])[0..8]).*)));
            const bw0 = @byteSwap(@as(u64, @bitCast((((bp)[start..])[0..8]).*)));

            if ((aw0 != bw0)) {
                return (aw0 < bw0);
            }

            const aw1 = @byteSwap(@as(u64, @bitCast((((ap)[(start + 8)..])[0..8]).*)));
            const bw1 = @byteSwap(@as(u64, @bitCast((((bp)[(start + 8)..])[0..8]).*)));

            if ((aw1 != bw1)) {
                return (aw1 < bw1);
            }

            return len_lt;
        }
        fn lessThanBytesLarge(a: []const u8, b: []const u8, n: usize, len_lt: bool) bool {
            if ((comptime use_simd)) {
                const ap = (a).ptr;
                const bp = (b).ptr;
                var i: usize = 0;

                while (((i + 64) <= n)) {
                    const d0: Vec16 = (@as(Vec16, (((ap)[i..])[0..16]).*) ^ @as(Vec16, (((bp)[i..])[0..16]).*));
                    const d1: Vec16 = (@as(Vec16, (((ap)[(i + 16)..])[0..16]).*) ^ @as(Vec16, (((bp)[(i + 16)..])[0..16]).*));
                    const d2: Vec16 = (@as(Vec16, (((ap)[(i + 32)..])[0..16]).*) ^ @as(Vec16, (((bp)[(i + 32)..])[0..16]).*));
                    const d3: Vec16 = (@as(Vec16, (((ap)[(i + 48)..])[0..16]).*) ^ @as(Vec16, (((bp)[(i + 48)..])[0..16]).*));

                    if ((@reduce(.Or, ((d0 | d1) | (d2 | d3))) != 0)) {
                        if ((@reduce(.Or, d0) != 0)) {
                            return cmpBlock16(a, b, i, len_lt);
                        }

                        if ((@reduce(.Or, d1) != 0)) {
                            return cmpBlock16(a, b, (i + 16), len_lt);
                        }

                        if ((@reduce(.Or, d2) != 0)) {
                            return cmpBlock16(a, b, (i + 32), len_lt);
                        }

                        return cmpBlock16(a, b, (i + 48), len_lt);
                    }

                    i = (i + 64);
                }

                while (((i + 16) <= n)) {
                    const va: Vec16 = (((ap)[i..])[0..16]).*;
                    const vb: Vec16 = (((bp)[i..])[0..16]).*;

                    if (@reduce(.Or, (va != vb))) {
                        return cmpBlock16(a, b, i, len_lt);
                    }

                    i = (i + 16);
                }

                if ((i < n)) {
                    return cmpBlock16(a, b, (n - 16), len_lt);
                }

                return len_lt;
            }

            return lessThanBytes16(a, b, 0, n, len_lt);
        }
        pub fn lessThanBytes(a: []const u8, b: []const u8) bool {
            const len_lt = ((a).len < (b).len);

            if (((a).ptr == (b).ptr)) {
                return len_lt;
            }

            const n = (if (len_lt) (a).len else (b).len);

            if ((n == 0)) {
                return len_lt;
            }

            if ((n <= 16)) {
                return lessThanBytes16(a, b, 0, n, len_lt);
            }

            return lessThanBytesLarge(a, b, n, len_lt);
        }
    };
};

