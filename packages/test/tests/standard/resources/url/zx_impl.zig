const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const Text = []const u8;
const Record = @FieldType(program.Input, "url_val");

const Request = struct {
    op: Text,
    text: Text = "",
    opt_text: ?Text = null,
    flag: bool = false,
    set: u8 = 0,
    u32_val: u32 = 0,
    u16_list: []const u16 = &.{},
    points: []const u21 = &.{},
    url_val: Record = .{
        .scheme = "",
        .username = "",
        .password = "",
        .host = null,
        .port = null,
        .path = &.{},
        .opaque_path = null,
        .query = null,
        .fragment = null,
    },
};

fn execute(arena: *Arena, request: Request) !program.Output {
    const points = try arena.allocator().alloc(u32, request.points.len);

    for (points, request.points) |*dest, source| dest.* = source;

    const raw = try program.execute(arena, .{
        .op = request.op,
        .text = request.text,
        .opt_text = request.opt_text,
        .flag = request.flag,
        .set = request.set,
        .u32_val = request.u32_val,
        .u16_list = request.u16_list,
        .points = points,
        .url_val = request.url_val,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn copyBytes(allocator: Allocator, request: Request, comptime field: []const u8) !Text {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const output = try execute(&arena, request);

    return allocator.dupe(u8, @field(output, field));
}

fn copyPoints(allocator: Allocator, request: Request) ![]const u21 {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const output = try execute(&arena, request);
    const points = try allocator.alloc(u21, output.points.len);

    for (points, output.points) |*dest, source| dest.* = @intCast(source);

    return points;
}

pub const percent = struct {
    pub const Set = enum { control, fragment, query, special_query, path, userinfo, component };

    pub fn encode(allocator: Allocator, input: Text, set: Set) !Text {
        return copyBytes(allocator, .{ .op = "percent_encode", .text = input, .set = @intFromEnum(set) }, "text");
    }

    pub fn decode(allocator: Allocator, input: Text) !Text {
        return copyBytes(allocator, .{ .op = "percent_decode", .text = input }, "bytes");
    }
};

pub const ipv4 = struct {
    pub fn parse(input: Text) !u32 {
        var arena = Arena.init(std.testing.allocator);

        defer arena.deinit();

        return (try execute(&arena, .{ .op = "ipv4_parse", .text = input })).u32_val;
    }
    pub fn endsInNumber(input: Text) bool {
        var arena = Arena.init(std.testing.allocator);

        defer arena.deinit();

        const output = execute(&arena, .{ .op = "ipv4_ends_in_number", .text = input }) catch |err| @panic(@errorName(err));

        return output.bool_val;
    }
    pub fn serialize(allocator: Allocator, address: u32) !Text {
        return copyBytes(allocator, .{ .op = "ipv4_serialize", .u32_val = address }, "text");
    }
};

pub const ipv6 = struct {
    pub fn parse(input: Text) ![8]u16 {
        var arena = Arena.init(std.testing.allocator);

        defer arena.deinit();

        const output = try execute(&arena, .{ .op = "ipv6_parse", .text = input });

        try std.testing.expectEqual(@as(usize, 8), output.u16_list.len);

        return output.u16_list[0..8].*;
    }
    pub fn serialize(allocator: Allocator, address: [8]u16) !Text {
        return copyBytes(allocator, .{ .op = "ipv6_serialize", .u16_list = &address }, "text");
    }
};

pub const punycode = struct {
    pub fn encode(allocator: Allocator, points: []const u21) !Text {
        return copyBytes(allocator, .{ .op = "punycode_encode", .points = points }, "text");
    }
    pub fn decode(allocator: Allocator, input: Text) ![]const u21 {
        return copyPoints(allocator, .{ .op = "punycode_decode", .text = input });
    }
};

pub const nfc = struct {
    pub fn normalize(allocator: Allocator, points: []const u21) ![]const u21 {
        return copyPoints(allocator, .{ .op = "nfc_normalize", .points = points });
    }
};

pub const idna = struct {
    pub fn toAscii(allocator: Allocator, input: Text) !Text {
        return copyBytes(allocator, .{ .op = "idna_to_ascii", .text = input }, "text");
    }
    pub fn toUnicode(allocator: Allocator, input: Text) !Text {
        return copyBytes(allocator, .{ .op = "idna_to_unicode", .text = input }, "text");
    }
};

const Parsed = struct {
    value: Record,
    storage: Arena,
    pub fn deinit(self: *Parsed) void {
        self.storage.deinit();
    }
    fn copy(allocator: Allocator, record: Record) !Parsed {
        var storage = Arena.init(allocator);

        errdefer storage.deinit();

        const memory = storage.allocator();
        var value = record;

        inline for (.{ "scheme", "username", "password" }) |field| {
            @field(value, field) = try memory.dupe(u8, @field(record, field));
        }

        inline for (.{ "host", "opaque_path", "query", "fragment" }) |field| {
            if (@field(record, field)) |text| @field(value, field) = try memory.dupe(u8, text);
        }

        const path = try memory.alloc(Text, record.path.len);

        for (path, record.path) |*dest, segment| dest.* = try memory.dupe(u8, segment);

        value.path = path;

        return .{ .value = value, .storage = storage };
    }
};

fn parseRecord(allocator: Allocator, request: Request) !Parsed {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const output = try execute(&arena, request);

    return Parsed.copy(allocator, output.url_val);
}

pub const url = struct {
    pub const Url = Record;
    pub const host = struct {
        pub fn parse(allocator: Allocator, input: Text, is_opaque: bool) !Text {
            return copyBytes(allocator, .{ .op = "host_parse", .text = input, .flag = is_opaque }, "text");
        }
    };
    pub fn parse(allocator: Allocator, input: Text, base: ?Text) !Parsed {
        return parseRecord(allocator, .{ .op = "url_parse_base", .text = input, .opt_text = base });
    }

    pub fn serialize(allocator: Allocator, value: Url, exclude_fragment: bool) !Text {
        return copyBytes(allocator, .{ .op = "url_serialize", .url_val = value, .flag = exclude_fragment }, "text");
    }

    pub fn serializePath(allocator: Allocator, value: Url) !Text {
        return copyBytes(allocator, .{ .op = "url_serialize_path", .url_val = value }, "text");
    }

    pub fn origin(allocator: Allocator, value: Url) !Text {
        return copyBytes(allocator, .{ .op = "url_origin", .url_val = value }, "text");
    }

    pub fn pathToFileUrl(allocator: Allocator, path: Text, windows: bool, cwd: Text) !Text {
        return copyBytes(allocator, .{ .op = "url_path_to_file_url", .text = path, .flag = windows, .opt_text = cwd }, "text");
    }

    pub fn fileUrlToPath(allocator: Allocator, value: Url, windows: bool) !Text {
        return copyBytes(allocator, .{ .op = "url_file_url_to_path", .url_val = value, .flag = windows }, "text");
    }

    pub fn fileUrlToBytes(allocator: Allocator, value: Url, windows: bool) !Text {
        return copyBytes(allocator, .{ .op = "url_file_url_to_bytes", .url_val = value, .flag = windows }, "bytes");
    }
};

pub const url_api = struct {
    const Resolve = struct { input: Text, base: ?Text };

    pub fn parse(allocator: Allocator, input: Text) !Parsed {
        return parseRecord(allocator, .{ .op = "api_parse", .text = input });
    }
    pub fn resolve(allocator: Allocator, request: Resolve) !Parsed {
        return parseRecord(allocator, .{ .op = "api_resolve", .text = request.input, .opt_text = request.base });
    }
    pub fn tryParse(allocator: Allocator, request: Resolve) !?Parsed {
        var arena = Arena.init(allocator);

        defer arena.deinit();

        const output = try execute(&arena, .{ .op = "api_try_parse", .text = request.input, .opt_text = request.base });

        return try Parsed.copy(allocator, output.opt_url orelse return null);
    }
    pub fn canParse(allocator: Allocator, request: Resolve) !bool {
        var arena = Arena.init(allocator);

        defer arena.deinit();

        const output = try execute(&arena, .{ .op = "api_can_parse", .text = request.input, .opt_text = request.base });

        return output.bool_val;
    }
    pub fn stringify(allocator: Allocator, value: Record) !Text {
        return copyBytes(allocator, .{ .op = "api_stringify", .url_val = value }, "text");
    }

    pub fn domainToASCII(allocator: Allocator, input: Text) !Text {
        return copyBytes(allocator, .{ .op = "api_domain_to_ascii", .text = input }, "text");
    }

    pub fn domainToUnicode(allocator: Allocator, input: Text) !Text {
        return copyBytes(allocator, .{ .op = "api_domain_to_unicode", .text = input }, "text");
    }
};
