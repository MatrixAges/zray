const std = @import("std");
pub const MAX_REMAINING_LEN: usize = 268_435_455;

pub const ProtocolVersion = enum(u8) {
    v311 = 4,
    v50 = 5,
};

pub const PacketType = enum(u4) {
    connect = 1,
    connack = 2,
    publish = 3,
    puback = 4,
    pubrec = 5,
    pubrel = 6,
    pubcomp = 7,
    subscribe = 8,
    suback = 9,
    unsubscribe = 10,
    unsuback = 11,
    pingreq = 12,
    pingresp = 13,
    disconnect = 14,
    auth = 15,
};

pub const FixedHeader = struct {
    packet_type: PacketType,
    flags: u4,
    remaining_len: usize,
    header_len: usize,
};

pub const VarIntResult = union(enum) {
    incomplete,
    invalid,
    ok: struct {
        value: usize,
        bytes: usize,
    },
};

pub const ConnectPacket = struct {
    version: ProtocolVersion,
    clean_session: bool,
    will_flag: bool,
    will_qos: u2,
    will_retain: bool,
    keep_alive: u16,
    client_id: []const u8,
    will_topic: ?[]const u8 = null,
    will_payload: ?[]const u8 = null,
    username: ?[]const u8 = null,
    password: ?[]const u8 = null,
};

pub const PublishPacket = struct {
    dup: bool,
    qos: u2,
    retain: bool,
    topic: []const u8,
    packet_id: u16,
    response_topic: ?[]const u8 = null,
    payload: []const u8,
};

pub const PacketIdSlice = struct {
    packet_id: u16,
    rest: []const u8,
};

pub const SubscribeFilter = struct {
    filter: []const u8,
    qos: u2,
    no_local: bool,
    retain_as_published: bool,
    retain_handling: u2,
};

pub const PINGRESP_BYTES = [2]u8{ 0xD0, 0x00 };

pub fn decodeVarInt(buf: []const u8) VarIntResult {
    var multiplier: usize = 1;
    var value: usize = 0;
    var idx: usize = 0;

    while (idx < 4) : (idx += 1) {
        if (idx >= buf.len) return .incomplete;

        const byte = buf[idx];

        value += @as(usize, byte & 0x7F) * multiplier;

        if ((byte & 0x80) == 0) {
            // Reject non-canonical trailing zeroes except for 0 itself.
            if (idx > 0 and byte == 0) return .invalid;

            return .{ .ok = .{
                .value = value,
                .bytes = idx + 1,
            } };
        }

        if (idx == 3) return .invalid;

        multiplier *= 128;
    }

    return .invalid;
}

pub fn encodeVarInt(out: *[4]u8, value: usize) !usize {
    if (value > MAX_REMAINING_LEN) return error.PacketTooLarge;

    var v = value;
    var i: usize = 0;

    while (true) {
        var encoded: u8 = @intCast(v % 128);
        v /= 128;

        if (v > 0) encoded |= 0x80;

        out[i] = encoded;
        i += 1;

        if (v == 0) return i;
    }
}

pub fn parseFixedHeader(buf: []const u8) !?FixedHeader {
    if (buf.len == 0) return null;

    const first = buf[0];
    const raw_type = first >> 4;

    if (raw_type == 0 or raw_type > 15) return error.MalformedPacket;

    const packet_type: PacketType = @fromBackingInt(@intCast(@as(u4, @intCast(raw_type))));
    const flags: u4 = @intCast(first & 0x0F);

    switch (packet_type) {
        .publish => {
            const qos = (flags >> 1) & 0x03;

            if (qos == 3) return error.MalformedPacket;
        },
        .pubrel, .subscribe, .unsubscribe => {
            if (flags != 0x02) return error.MalformedPacket;
        },
        else => {
            if (flags != 0x00) return error.MalformedPacket;
        },
    }

    switch (decodeVarInt(buf[1..])) {
        .incomplete => return null,
        .invalid => return error.MalformedPacket,
        .ok => |v| return .{
            .packet_type = packet_type,
            .flags = flags,
            .remaining_len = v.value,
            .header_len = 1 + v.bytes,
        },
    }
}

pub fn readUtf8String(buf: []const u8, pos: *usize) ![]const u8 {
    if (pos.* + 2 > buf.len) return error.MalformedPacket;

    const str_len: usize = @intCast(std.mem.readInt(u16, buf[pos.*..][0..2], .big));
    pos.* += 2;

    if (pos.* + str_len > buf.len) return error.MalformedPacket;

    const s = buf[pos.* .. pos.* + str_len];

    pos.* += str_len;

    if (std.mem.indexOfScalar(u8, s, 0) != null) return error.MalformedPacket;
    if (!std.unicode.utf8ValidateSlice(s)) return error.MalformedPacket;

    return s;
}

pub fn readBinaryData(buf: []const u8, pos: *usize) ![]const u8 {
    if (pos.* + 2 > buf.len) return error.MalformedPacket;

    const data_len: usize = @intCast(std.mem.readInt(u16, buf[pos.*..][0..2], .big));
    pos.* += 2;

    if (pos.* + data_len > buf.len) return error.MalformedPacket;

    const s = buf[pos.* .. pos.* + data_len];

    pos.* += data_len;

    return s;
}

fn readVarIntField(buf: []const u8, pos: *usize) !usize {
    switch (decodeVarInt(buf[pos.*..])) {
        .incomplete, .invalid => return error.MalformedPacket,
        .ok => |v| {
            pos.* += v.bytes;

            return v.value;
        },
    }
}

pub fn scanProperties(buf: []const u8, pos: *usize, response_topic: ?*?[]const u8) !void {
    const props_len = try readVarIntField(buf, pos);

    if (pos.* + props_len > buf.len) return error.MalformedPacket;

    const end = pos.* + props_len;

    while (pos.* < end) {
        const prop_id = try readVarIntField(buf, pos);

        switch (prop_id) {
            0x01, 0x17, 0x19, 0x24, 0x25, 0x28, 0x29, 0x2A => {
                if (pos.* + 1 > end) return error.MalformedPacket;

                pos.* += 1;
            },
            0x13, 0x21, 0x22, 0x23 => {
                if (pos.* + 2 > end) return error.MalformedPacket;

                pos.* += 2;
            },
            0x02, 0x11, 0x18, 0x27 => {
                if (pos.* + 4 > end) return error.MalformedPacket;

                pos.* += 4;
            },
            0x0B => {
                _ = try readVarIntField(buf, pos);

                if (pos.* > end) return error.MalformedPacket;
            },
            0x03, 0x08, 0x12, 0x15, 0x1A, 0x1C, 0x1F => {
                const s = try readUtf8String(buf[0..end], pos);

                if (prop_id == 0x08) {
                    if (response_topic) |out_rt| out_rt.* = s;
                }
            },
            0x09, 0x16 => {
                _ = try readBinaryData(buf[0..end], pos);
            },
            0x26 => {
                _ = try readUtf8String(buf[0..end], pos);
                _ = try readUtf8String(buf[0..end], pos);
            },
            else => return error.MalformedPacket,
        }
    }

    if (pos.* != end) return error.MalformedPacket;
}

pub fn validateTopicName(topic: []const u8) bool {
    if (topic.len == 0) return false;
    if (std.mem.indexOfAny(u8, topic, &.{ 0, '+', '#' }) != null) return false;

    return std.unicode.utf8ValidateSlice(topic);
}

pub fn validateTopicFilter(filter: []const u8) bool {
    if (filter.len == 0) return false;
    if (std.mem.indexOfScalar(u8, filter, 0) != null) return false;
    if (!std.unicode.utf8ValidateSlice(filter)) return false;

    var start: usize = 0;

    while (true) {
        const slash = std.mem.indexOfScalarPos(u8, filter, start, '/');
        const level = if (slash) |idx| filter[start..idx] else filter[start..];

        if (std.mem.indexOfScalar(u8, level, '#') != null) {
            if (level.len != 1 or slash != null) return false;
        }

        if (std.mem.indexOfScalar(u8, level, '+') != null) {
            if (level.len != 1) return false;
        }

        if (slash) |idx| {
            start = idx + 1;
        } else {
            return true;
        }
    }
}

const LevelCursor = struct {
    src: []const u8,
    pos: usize = 0,
    done: bool = false,
    fn next(self: *LevelCursor) ?[]const u8 {
        if (self.done) return null;

        if (std.mem.indexOfScalarPos(u8, self.src, self.pos, '/')) |idx| {
            const level = self.src[self.pos..idx];

            self.pos = idx + 1;

            return level;
        }

        self.done = true;

        return self.src[self.pos..];
    }
};

pub fn topicMatches(filter: []const u8, topic: []const u8) bool {
    if (!validateTopicFilter(filter) or !validateTopicName(topic)) return false;
    if (topic[0] == '$' and (filter[0] == '+' or filter[0] == '#')) return false;

    var fc = LevelCursor{ .src = filter };
    var tc = LevelCursor{ .src = topic };

    while (true) {
        const fl = fc.next();
        const tl = tc.next();

        if (fl == null and tl == null) return true;

        if (fl) |f_level| {
            if (std.mem.eql(u8, f_level, "#")) return true;
            if (tl == null) return false;

            const t_level = tl.?;

            if (!std.mem.eql(u8, f_level, "+") and !std.mem.eql(u8, f_level, t_level)) {
                return false;
            }
        } else {
            return false;
        }
    }
}

pub fn parseConnect(body: []const u8) !ConnectPacket {
    var pos: usize = 0;
    const proto_name = try readUtf8String(body, &pos);

    if (!std.mem.eql(u8, proto_name, "MQTT")) return error.UnsupportedProtocol;
    if (pos + 4 > body.len) return error.MalformedPacket;

    const raw_level = body[pos];
    pos += 1;

    const version: ProtocolVersion = switch (raw_level) {
        4 => .v311,
        5 => .v50,
        else => return error.UnsupportedProtocolVersion,
    };

    const flags = body[pos];

    pos += 1;

    if ((flags & 0x01) != 0) return error.MalformedPacket;

    const clean_session = (flags & 0x02) != 0;
    const will_flag = (flags & 0x04) != 0;
    const will_qos: u2 = @intCast((flags >> 3) & 0x03);
    const will_retain = (flags & 0x20) != 0;
    const password_flag = (flags & 0x40) != 0;
    const username_flag = (flags & 0x80) != 0;

    if (!will_flag and (will_qos != 0 or will_retain)) return error.MalformedPacket;
    if (will_flag and will_qos == 3) return error.MalformedPacket;
    if (version == .v311 and !username_flag and password_flag) return error.MalformedPacket;

    const keep_alive = std.mem.readInt(u16, body[pos..][0..2], .big);

    pos += 2;

    if (version == .v50) {
        try scanProperties(body, &pos, null);
    }

    const client_id = try readUtf8String(body, &pos);
    var will_topic: ?[]const u8 = null;
    var will_payload: ?[]const u8 = null;

    if (will_flag) {
        if (version == .v50) {
            try scanProperties(body, &pos, null);
        }

        will_topic = try readUtf8String(body, &pos);
        will_payload = try readBinaryData(body, &pos);
    }

    var username: ?[]const u8 = null;
    var password: ?[]const u8 = null;

    if (username_flag) username = try readUtf8String(body, &pos);
    if (password_flag) password = try readBinaryData(body, &pos);
    if (pos != body.len) return error.MalformedPacket;

    return .{
        .version = version,
        .clean_session = clean_session,
        .will_flag = will_flag,
        .will_qos = will_qos,
        .will_retain = will_retain,
        .keep_alive = keep_alive,
        .client_id = client_id,
        .will_topic = will_topic,
        .will_payload = will_payload,
        .username = username,
        .password = password,
    };
}

pub fn parsePublish(version: ProtocolVersion, flags: u4, body: []const u8) !PublishPacket {
    const dup = (flags & 0x08) != 0;
    const qos: u2 = @intCast((flags >> 1) & 0x03);
    const retain = (flags & 0x01) != 0;

    if (qos == 3) return error.MalformedPacket;
    if (qos == 0 and dup) return error.MalformedPacket;

    var pos: usize = 0;
    const topic = try readUtf8String(body, &pos);

    if (!validateTopicName(topic)) return error.MalformedPacket;

    var packet_id: u16 = 0;

    if (qos > 0) {
        if (pos + 2 > body.len) return error.MalformedPacket;

        packet_id = std.mem.readInt(u16, body[pos..][0..2], .big);
        pos += 2;

        if (packet_id == 0) return error.MalformedPacket;
    }

    var response_topic: ?[]const u8 = null;

    if (version == .v50) {
        try scanProperties(body, &pos, &response_topic);

        if (response_topic) |rt| {
            if (!validateTopicName(rt)) return error.MalformedPacket;
        }
    }

    return .{
        .dup = dup,
        .qos = qos,
        .retain = retain,
        .topic = topic,
        .packet_id = packet_id,
        .response_topic = response_topic,
        .payload = body[pos..],
    };
}

pub fn parsePacketIdAndPayload(version: ProtocolVersion, body: []const u8) !PacketIdSlice {
    if (body.len < 2) return error.MalformedPacket;

    const packet_id = std.mem.readInt(u16, body[0..2], .big);

    if (packet_id == 0) return error.MalformedPacket;

    var pos: usize = 2;

    if (version == .v50) {
        try scanProperties(body, &pos, null);
    }

    return .{
        .packet_id = packet_id,
        .rest = body[pos..],
    };
}

pub fn nextSubscribeFilter(buf: []const u8, pos: *usize) !SubscribeFilter {
    const filter = try readUtf8String(buf, pos);

    if (pos.* >= buf.len) return error.MalformedPacket;

    const opts = buf[pos.*];

    pos.* += 1;

    // Upper 2 bits of Subscribe Options are reserved and must be zero.
    if ((opts & 0xC0) != 0) return error.MalformedPacket;

    const raw_qos = opts & 0x03;

    if (raw_qos == 3) return error.MalformedPacket;

    const raw_rh = (opts >> 4) & 0x03;

    if (raw_rh == 3) return error.MalformedPacket;

    return .{
        .filter = filter,
        .qos = @intCast(raw_qos),
        .no_local = (opts & 0x04) != 0,
        .retain_as_published = (opts & 0x08) != 0,
        .retain_handling = @intCast(raw_rh),
    };
}

pub fn nextUnsubscribeFilter(buf: []const u8, pos: *usize) ![]const u8 {
    return readUtf8String(buf, pos);
}

pub fn writeConnack(out: *[5]u8, version: ProtocolVersion, session_present: bool, reason_code: u8) []const u8 {
    out[0] = 0x20;
    out[2] = if (session_present) 0x01 else 0x00;
    out[3] = reason_code;

    if (version == .v50) {
        out[1] = 3;
        out[4] = 0x00;

        return out[0..5];
    }

    out[1] = 2;

    return out[0..4];
}

pub fn writePuback(out: *[4]u8, packet_id: u16) []const u8 {
    out[0] = 0x40;
    out[1] = 0x02;

    std.mem.writeInt(u16, out[2..4], packet_id, .big);

    return out[0..4];
}

pub fn writePubrec(out: *[4]u8, packet_id: u16) []const u8 {
    out[0] = 0x50;
    out[1] = 0x02;

    std.mem.writeInt(u16, out[2..4], packet_id, .big);

    return out[0..4];
}

pub fn writePubcomp(out: *[4]u8, packet_id: u16) []const u8 {
    out[0] = 0x70;
    out[1] = 0x02;

    std.mem.writeInt(u16, out[2..4], packet_id, .big);

    return out[0..4];
}

pub fn writeSubackHeader(out: *[8]u8, version: ProtocolVersion, packet_id: u16, codes_len: usize) ![]const u8 {
    const props_len: usize = if (version == .v50) 1 else 0;
    const rem_len = 2 + props_len + codes_len;
    out[0] = 0x90;
    var var_buf: [4]u8 = undefined;
    const var_len = try encodeVarInt(&var_buf, rem_len);

    @memcpy(out[1..][0..var_len], var_buf[0..var_len]);

    const pid_pos = 1 + var_len;

    std.mem.writeInt(u16, out[pid_pos..][0..2], packet_id, .big);

    var end = pid_pos + 2;

    if (version == .v50) {
        out[end] = 0x00;
        end += 1;
    }

    return out[0..end];
}

pub fn writeUnsubackHeader(out: *[8]u8, version: ProtocolVersion, packet_id: u16, codes_len: usize) ![]const u8 {
    const extra: usize = if (version == .v50) 1 + codes_len else 0;
    const rem_len = 2 + extra;
    out[0] = 0xB0;

    var var_buf: [4]u8 = undefined;
    const var_len = try encodeVarInt(&var_buf, rem_len);

    @memcpy(out[1..][0..var_len], var_buf[0..var_len]);

    const pid_pos = 1 + var_len;

    std.mem.writeInt(u16, out[pid_pos..][0..2], packet_id, .big);

    var end = pid_pos + 2;

    if (version == .v50) {
        out[end] = 0x00;
        end += 1;
    }

    return out[0..end];
}

pub fn writePublishPrefix(
    out: *[7]u8,
    version: ProtocolVersion,
    qos: u2,
    retain: bool,
    topic_len: usize,
    payload_len: usize,
) ![]const u8 {
    if (topic_len == 0 or topic_len > std.math.maxInt(u16)) return error.InvalidTopic;

    const pid_len: usize = if (qos > 0) 2 else 0;
    const props_len: usize = if (version == .v50) 1 else 0;
    const rem_len = 2 + topic_len + pid_len + props_len + payload_len;
    const flags: u8 = (@as(u8, qos) << 1) | (@as(u8, @intFromBool(retain)));
    out[0] = 0x30 | flags;
    var var_buf: [4]u8 = undefined;
    const var_len = try encodeVarInt(&var_buf, rem_len);

    @memcpy(out[1..][0..var_len], var_buf[0..var_len]);

    const len_pos = 1 + var_len;

    std.mem.writeInt(u16, out[len_pos..][0..2], @intCast(topic_len), .big);

    return out[0 .. len_pos + 2];
}

pub fn writePublishMeta(out: *[3]u8, version: ProtocolVersion, qos: u2, packet_id: u16) []const u8 {
    var pos: usize = 0;

    if (qos > 0) {
        std.mem.writeInt(u16, out[0..2], packet_id, .big);

        pos = 2;
    }

    if (version == .v50) {
        out[pos] = 0x00;
        pos += 1;
    }

    return out[0..pos];
}
