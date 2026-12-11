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

        @memcpy((buffer)[0..(items).len], items);

        return (buffer)[0..count];
    }

    pub inline fn reserve(comptime T: type, allocator: ((@import("std")).mem).Allocator, items: []const T, count: usize, comptime _: bool) error{ OutOfMemory, }![]T {
        return (try allocate(T, allocator, items, count, true, 0));
    }

    pub fn reserveExclusive(comptime T: type, allocator: ((@import("std")).mem).Allocator, list: anytype, count: usize, comptime frontier: bool, minimum: usize) error{ OutOfMemory, }!@TypeOf(list) {
        const current_cap = (if (frontier) (list).cap else 0);

        if (((current_cap != 0) and (@max(count, minimum) <= current_cap))) {
            return .{ .ptr = (list).ptr, .len = count, .cap = current_cap, };
        }

        if ((@max(count, minimum) == 0)) {
            return .{ };
        }

        const new_cap = @max(@max(count, minimum), (((@import("std")).math).add(usize, current_cap, (current_cap / 2)) catch {
            return error.OutOfMemory;
        }), 8);

        if ((current_cap != 0)) {
            if ((allocator).remap(((list).ptr)[0..current_cap], new_cap)) |remapped| {
                return .{ .ptr = (remapped).ptr, .len = count, .cap = (remapped).len, };
            }
        }

        const buffer = (try (allocator).alloc(T, new_cap));

        if (((list).len != 0)) {
            @memcpy((buffer)[0..(list).len], ((list).ptr)[0..(list).len]);
        }

        if ((current_cap != 0)) {
            (allocator).free(((list).ptr)[0..current_cap]);
        }

        return .{ .ptr = (buffer).ptr, .len = count, .cap = new_cap, };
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

    pub noinline fn convert(comptime Dst: type, src: anytype) Dst {
        return convertValue(Dst, src);
    }

    fn copySlice(comptime T: type, allocator: ((@import("std")).mem).Allocator, src: anytype, comptime writable: bool) error{ OutOfMemory, }![]const T {
        if (((src).len == 0)) {
            return (&.{ });
        }

        if ((comptime (((@typeInfo(T) == .int) or (@typeInfo(T) == .float)) or ((@typeInfo(T) == .@"bool") or (@typeInfo(T) == .@"enum"))))) {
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
                        return (try copySlice(((@typeInfo(Dst)).pointer).child, allocator, @as([]const ((@typeInfo(Dst)).pointer).child, src), writable));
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
                                const copied = (try copySlice(((@typeInfo(@FieldType(Dst, "ptr"))).pointer).child, allocator, @as([]const ((@typeInfo(@FieldType(Dst, "ptr"))).pointer).child, src), writable));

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
                            return @as(Dst, src);
                        }
                    }
                }
            }
        }
    }

    pub const Arena = struct {
        child: ((@import("std")).mem).Allocator,
        first: ?*Chunk = null,
        current: ?*Chunk = null,
        end: usize = 0,
        const Chunk = struct {
            next: ?*Chunk,
            size: usize,
        };

        pub fn init(child: ((@import("std")).mem).Allocator) @This() {
            return .{ .child = child, };
        }
        pub fn deinit(self: *@This()) void {
            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 16);
            var next = (self).first;

            while ((next != null)) {
                const chunk = next.?;
                next = (chunk).next;

                const raw: [*]u8 = @ptrCast(chunk);

                ((self).child).rawFree((raw)[0..(header + (chunk).size)], (((@import("std")).mem).Alignment).fromByteUnits(16), 0);
            }

            (self).first = null;
            (self).current = null;
            (self).end = 0;
        }

        pub fn rewindRetainingCapacity(self: *@This()) void {
            (self).current = (self).first;
            (self).end = 0;
        }

        pub fn allocator(self: *@This()) ((@import("std")).mem).Allocator {
            return .{ .ptr = self, .vtable = (&.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free, }), };
        }
        fn alloc(context: *anyopaque, len: usize, alignment: ((@import("std")).mem).Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(context));
            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 16);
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
            const maybe_mem: ?[*]u8 = ((self).child).rawAlloc(total, (((@import("std")).mem).Alignment).fromByteUnits(16), ret_addr);

            if ((maybe_mem == null)) {
                return null;
            }

            const mem: [*]u8 = maybe_mem.?;
            const chunk: *Chunk = @ptrCast(@alignCast(mem));

            (chunk).* = .{ .next = null, .size = size, };

            if ((tail != null)) {
                (tail.?).next = chunk;
            } else {
                (self).first = chunk;
            }

            const aligned_addr: usize = (alignment).forward((@intFromPtr(mem) + header));
            const offset: usize = (aligned_addr - @intFromPtr(mem));
            (self).current = chunk;
            (self).end = ((offset + len) - header);

            return ((mem)[offset..(offset + len)]).ptr;
        }
        fn resize(context: *anyopaque, memory: []u8, alignment: ((@import("std")).mem).Alignment, new_len: usize, ret_addr: usize) bool {
            _ = alignment;

            const self: *@This() = @ptrCast(@alignCast(context));

            if (((self).current == null)) {
                return (0 != 0);
            }

            const chunk = (self).current.?;
            const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 16);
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
            const align16 = (((@import("std")).mem).Alignment).fromByteUnits(16);

            if (((self).child).rawResize((raw)[0..(header + (chunk).size)], align16, (header +| target), ret_addr)) {
                (chunk).size = target;
                (self).end = required;

                return (0 == 0);
            }

            if (((target != required) and ((self).child).rawResize((raw)[0..(header + (chunk).size)], align16, (header +| required), ret_addr))) {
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

            if (((self).current != null)) {
                const chunk = (self).current.?;
                const header: usize = ((@import("std")).mem).alignForward(usize, @sizeOf(Chunk), 16);
                const raw: [*]u8 = @ptrCast(chunk);
                const base_addr: usize = (@intFromPtr(raw) + header);

                if (((((memory).len != 0) and ((memory).len <= (self).end)) and ((@intFromPtr((memory).ptr) + (memory).len) == (base_addr + (self).end)))) {
                    (self).end = ((self).end - (memory).len);
                }
            }
        }
    };
};

