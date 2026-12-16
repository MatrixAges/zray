const std = @import("std");
const crypto = std.crypto;
const mem = std.mem;
const Sha256 = crypto.hash.sha2.Sha256;
const pool = @import("pool.zig");
const http1 = @import("http1.zig");
const udp = @import("udp.zig");
const pqc = @import("pqc.zig");
pub const MAGIC = [4]u8{ 'Z', 'P', 'Q', 'E' };
pub const VERSION: u8 = 1;
pub const COMMON_HEADER_LEN: usize = 8;
pub const DATA_HEADER_LEN: usize = 42;
pub const NONCE_LEN: usize = 32;
pub const SIG_CONTEXT = "zray.pqc.overlay.v1";
pub const FLAG_REKEY_KEM: u8 = 0x10;
pub const FLAG_REKEY_SUGGESTED: u8 = 0x80;

pub const FrameType = enum(u8) {
    client_hello = 1,
    server_hello = 2,
    data = 3,
    rekey_req = 4,
    rekey_ack = 5,
    alert = 6,
};

pub const AlertCode = enum(u8) {
    encryption_required = 1,
    unknown_session = 2,
    bad_frame = 3,
    auth_failed = 4,
    rekey_required = 5,
    internal_error = 6,
};

pub const OverlayError = error{
    InvalidFrame,
    UnsupportedVersion,
    UnexpectedFrameType,
    UnknownSession,
    InvalidEpoch,
    InvalidSignature,
    MissingServerIdentityKey,
    ClientNotReady,
    EncryptionRequired,
    ReplayDetected,
    AuthenticationFailed,
    SequenceExhausted,
    RekeyRequired,
    OutOfMemory,
};

pub const OverlayConfig = struct {
    io: std.Io = std.Options.debug_io,
    sig_alg: ?pqc.SignatureAlgorithm = .mldsa65,
    mldsa65_kp: ?pqc.MlDsa65.KeyPair = null,
    mldsa87_kp: ?pqc.MlDsa87.KeyPair = null,
    require_encrypted: bool = true,
    ordered_replay: bool = false,
    rekey_max_bytes: u64 = 1 << 30,
    rekey_max_msgs: u64 = 1 << 24,
    max_sessions_per_shard: usize = 1024,
};

pub fn hasEnvelopeMagic(buf: []const u8) bool {
    return buf.len >= COMMON_HEADER_LEN and mem.eql(u8, buf[0..4], &MAGIC);
}

fn encodeMetaByte(cipher: pqc.CipherSuite, flags: u8) u8 {
    return (@intFromEnum(cipher) & 0x0F) | (flags & 0xF0);
}

fn decodeCipher(meta: u8) OverlayError!pqc.CipherSuite {
    return switch (meta & 0x0F) {
        @intFromEnum(pqc.CipherSuite.aegis256) => .aegis256,
        @intFromEnum(pqc.CipherSuite.aes256_gcm) => .aes256_gcm,
        else => error.InvalidFrame,
    };
}

fn decodeKem(raw: u8) OverlayError!pqc.KemAlgorithm {
    return switch (raw) {
        @intFromEnum(pqc.KemAlgorithm.x25519_mlkem768) => .x25519_mlkem768,
        @intFromEnum(pqc.KemAlgorithm.x25519_mlkem1024) => .x25519_mlkem1024,
        else => error.InvalidFrame,
    };
}

fn decodeFrameType(raw: u8) OverlayError!FrameType {
    return switch (raw) {
        @intFromEnum(FrameType.client_hello) => .client_hello,
        @intFromEnum(FrameType.server_hello) => .server_hello,
        @intFromEnum(FrameType.data) => .data,
        @intFromEnum(FrameType.rekey_req) => .rekey_req,
        @intFromEnum(FrameType.rekey_ack) => .rekey_ack,
        @intFromEnum(FrameType.alert) => .alert,
        else => error.InvalidFrame,
    };
}

fn kemPublicKeyLen(alg: pqc.KemAlgorithm) usize {
    return switch (alg) {
        .x25519_mlkem768 => pqc.X25519MlKem768.public_key_length,
        .x25519_mlkem1024 => pqc.X25519MlKem1024.public_key_length,
    };
}

fn kemCiphertextLen(alg: pqc.KemAlgorithm) usize {
    return switch (alg) {
        .x25519_mlkem768 => pqc.X25519MlKem768.ciphertext_length,
        .x25519_mlkem1024 => pqc.X25519MlKem1024.ciphertext_length,
    };
}

fn writeCommonHeader(
    dst: []u8,
    frame_type: FrameType,
    kem_alg: pqc.KemAlgorithm,
    cipher: pqc.CipherSuite,
    flags: u8,
) void {
    dst[0..4].* = MAGIC;
    dst[4] = VERSION;
    dst[5] = @intFromEnum(frame_type);
    dst[6] = @intFromEnum(kem_alg);
    dst[7] = encodeMetaByte(cipher, flags);
}

fn computeTranscriptHash(
    client_hello_digest: *const [32]u8,
    session_id: u64,
    server_nonce: *const [NONCE_LEN]u8,
    kem_ct: []const u8,
) [32]u8 {
    var h = Sha256.init(.{});

    h.update("zray-pqc-overlay-v1");
    h.update(client_hello_digest);

    var sid_bytes: [8]u8 = undefined;

    mem.writeInt(u64, &sid_bytes, session_id, .little);
    h.update(&sid_bytes);
    h.update(server_nonce);
    h.update(kem_ct);

    var out: [32]u8 = undefined;

    h.final(&out);

    return out;
}

fn computeRekeyEntropy(
    client_nonce: *const [NONCE_LEN]u8,
    server_nonce: *const [NONCE_LEN]u8,
    opt_kem_ss: ?*const [pqc.SHARED_SECRET_LEN]u8,
) [32]u8 {
    var h = Sha256.init(.{});

    h.update("zray-pqc-rekey-v1");
    h.update(client_nonce);
    h.update(server_nonce);

    if (opt_kem_ss) |ss| {
        h.update(ss);
    }

    var out: [32]u8 = undefined;

    h.final(&out);

    return out;
}

fn sealEnvelopeFrame(
    allocator: std.mem.Allocator,
    session: *pqc.SessionKeys,
    session_id: u64,
    frame_type: FrameType,
    kem_alg: pqc.KemAlgorithm,
    flags: u8,
    plaintext: []const u8,
) ![]u8 {
    const out = try allocator.alloc(u8, DATA_HEADER_LEN + plaintext.len);

    errdefer allocator.free(out);

    const effective_flags = flags | if (session.needsRekey()) FLAG_REKEY_SUGGESTED else 0;

    writeCommonHeader(out[0..COMMON_HEADER_LEN], frame_type, kem_alg, session.cipher, effective_flags);
    mem.writeInt(u64, out[8..16], session_id, .little);
    mem.writeInt(u16, out[16..18], session.epoch, .little);
    mem.writeInt(u64, out[18..26], session.tx_seq, .little);

    const payload_buf = out[DATA_HEADER_LEN..];

    @memcpy(payload_buf, plaintext);

    const meta = try session.sealInPlace(payload_buf, out[0..26]);

    @memcpy(out[26..42], &meta.tag);

    return out;
}

fn openEnvelopeFrame(
    allocator: std.mem.Allocator,
    session: *pqc.SessionKeys,
    ordered: bool,
    frame: []const u8,
) !struct { frame_type: FrameType, kem_alg: pqc.KemAlgorithm, flags: u8, plaintext: []u8, epoch: u16, seq: u64 } {
    if (frame.len < DATA_HEADER_LEN or !mem.eql(u8, frame[0..4], &MAGIC)) return error.InvalidFrame;
    if (frame[4] != VERSION) return error.UnsupportedVersion;

    const frame_type = try decodeFrameType(frame[5]);
    const kem_alg = try decodeKem(frame[6]);
    _ = try decodeCipher(frame[7]);
    const flags = frame[7] & 0xF0;
    const epoch = mem.readInt(u16, frame[16..18], .little);

    if (epoch != session.epoch) return error.InvalidEpoch;

    const seq = mem.readInt(u64, frame[18..26], .little);
    const tag = frame[26..42].*;
    const payload_copy = try allocator.dupe(u8, frame[DATA_HEADER_LEN..]);

    errdefer allocator.free(payload_copy);

    try session.openInPlace(payload_copy, frame[0..26], seq, tag, ordered);

    return .{
        .frame_type = frame_type,
        .kem_alg = kem_alg,
        .flags = flags,
        .plaintext = payload_copy,
        .epoch = epoch,
        .seq = seq,
    };
}

pub fn buildAlertFrame(allocator: std.mem.Allocator, code: AlertCode, msg: []const u8) ![]u8 {
    const frame = try allocator.alloc(u8, COMMON_HEADER_LEN + 1 + msg.len);

    writeCommonHeader(frame[0..COMMON_HEADER_LEN], .alert, .x25519_mlkem768, .aegis256, 0);

    frame[COMMON_HEADER_LEN] = @intFromEnum(code);

    @memcpy(frame[COMMON_HEADER_LEN + 1 ..], msg);

    return frame;
}

const SessionEntry = struct {
    session: pqc.SessionKeys,
    kem_alg: pqc.KemAlgorithm,
};

const Shard = struct {
    mutex: std.Io.Mutex = .init,
    sessions: std.AutoHashMapUnmanaged(u64, SessionEntry) = .empty,
};

const CaptureSink = struct {
    status_code: u16 = 200,
    status_text: []const u8 = "OK",
    body: []u8 = &.{},
    gpa: std.mem.Allocator,
    has_response: bool = false,
    fn send(
        raw_ctx: ?*anyopaque,
        status_code: u16,
        status_text: []const u8,
        body: []const u8,
    ) anyerror!void {
        const self: *CaptureSink = @ptrCast(@alignCast(raw_ctx.?));

        if (self.has_response) return;

        self.status_code = status_code;
        self.status_text = status_text;
        self.body = try self.gpa.dupe(u8, body);
        self.has_response = true;
    }

    fn deinit(self: *CaptureSink) void {
        if (self.has_response) {
            self.gpa.free(self.body);

            self.body = &.{};
            self.has_response = false;
        }
    }
};

pub const ProtocolOverlay = struct {
    pub const SHARDS: usize = 16;

    gpa: std.mem.Allocator,
    cfg: OverlayConfig,
    inner_cfg: http1.Http1Config,
    mldsa65_kp: ?pqc.MlDsa65.KeyPair = null,
    mldsa87_kp: ?pqc.MlDsa87.KeyPair = null,
    shards: [SHARDS]Shard = @splat(.{}),
    pub fn init(
        gpa: std.mem.Allocator,
        cfg: OverlayConfig,
        inner_cfg: http1.Http1Config,
    ) OverlayError!ProtocolOverlay {
        var self = ProtocolOverlay{
            .gpa = gpa,
            .cfg = cfg,
            .inner_cfg = inner_cfg,
            .mldsa65_kp = cfg.mldsa65_kp,
            .mldsa87_kp = cfg.mldsa87_kp,
        };

        if (cfg.sig_alg) |alg| {
            switch (alg) {
                .mldsa65 => {
                    if (self.mldsa65_kp == null) {
                        self.mldsa65_kp = pqc.MlDsa65.KeyPair.generate(cfg.io);
                    }
                },
                .mldsa87 => {
                    if (self.mldsa87_kp == null) {
                        self.mldsa87_kp = pqc.MlDsa87.KeyPair.generate(cfg.io);
                    }
                },
            }
        }

        return self;
    }
    pub fn deinit(self: *ProtocolOverlay) void {
        for (&self.shards) |*shard| {
            shard.mutex.lockUncancelable(self.cfg.io);
            defer shard.mutex.unlock(self.cfg.io);

            var it = shard.sessions.valueIterator();

            while (it.next()) |entry| {
                entry.session.zeroize();
            }

            shard.sessions.deinit(self.gpa);
        }

        if (self.mldsa65_kp) |*kp| kp.zeroize();
        if (self.mldsa87_kp) |*kp| kp.zeroize();

        self.mldsa65_kp = null;
        self.mldsa87_kp = null;
    }

    pub fn serverPublicKey65(self: *const ProtocolOverlay) ?pqc.MlDsa65.PublicKey {
        return if (self.mldsa65_kp) |kp| kp.public_key else null;
    }

    pub fn serverPublicKey87(self: *const ProtocolOverlay) ?pqc.MlDsa87.PublicKey {
        return if (self.mldsa87_kp) |kp| kp.public_key else null;
    }
    pub fn wrappedHttpConfig(self: *ProtocolOverlay) http1.Http1Config {
        return .{
            .max_header_bytes = self.inner_cfg.max_header_bytes,
            .max_body_bytes = @max(self.inner_cfg.max_body_bytes, 64 * 1024 + 8192),
            .dispatch = overlayDispatch,
            .user_ctx = self,
        };
    }

    fn shardFor(self: *ProtocolOverlay, session_id: u64) *Shard {
        return &self.shards[@intCast(session_id & (SHARDS - 1))];
    }
    fn handleClientHello(self: *ProtocolOverlay, allocator: std.mem.Allocator, frame: []const u8) ![]u8 {
        const kem_alg = try decodeKem(frame[6]);
        const cipher = try decodeCipher(frame[7]);
        const pk_len = kemPublicKeyLen(kem_alg);
        const ct_len = kemCiphertextLen(kem_alg);
        const expected_len = COMMON_HEADER_LEN + NONCE_LEN + pk_len;

        if (frame.len != expected_len) return error.InvalidFrame;

        const client_pk_bytes = frame[COMMON_HEADER_LEN + NONCE_LEN ..];
        var server_nonce: [NONCE_LEN]u8 = undefined;

        self.cfg.io.random(&server_nonce);

        var kem_ss: [pqc.SHARED_SECRET_LEN]u8 = undefined;

        defer crypto.secureZero(u8, &kem_ss);

        var kem_ct_buf: [pqc.X25519MlKem1024.ciphertext_length]u8 = undefined;
        const kem_ct = kem_ct_buf[0..ct_len];

        switch (kem_alg) {
            .x25519_mlkem768 => {
                const pk = pqc.X25519MlKem768.PublicKey.fromBytes(client_pk_bytes[0..pqc.X25519MlKem768.public_key_length]);
                const enc = pk.encapsulate(self.cfg.io) catch return error.InvalidFrame;
                kem_ss = enc.shared_secret;

                @memcpy(kem_ct, &enc.ciphertext);
            },
            .x25519_mlkem1024 => {
                const pk = pqc.X25519MlKem1024.PublicKey.fromBytes(client_pk_bytes[0..pqc.X25519MlKem1024.public_key_length]);
                const enc = pk.encapsulate(self.cfg.io) catch return error.InvalidFrame;
                kem_ss = enc.shared_secret;

                @memcpy(kem_ct, &enc.ciphertext);
            },
        }

        var ch_digest: [32]u8 = undefined;

        Sha256.hash(frame, &ch_digest, .{});

        var pre_session = SessionEntry{
            .kem_alg = kem_alg,
            .session = undefined,
        };

        var session_id: u64 = 0;

        self.cfg.io.random(mem.asBytes(&session_id));

        if (session_id == 0) session_id = 1;

        var shard = self.shardFor(session_id);

        shard.mutex.lockUncancelable(self.cfg.io);

        var tries: usize = 0;

        while (shard.sessions.contains(session_id) and tries < 16) : (tries += 1) {
            shard.mutex.unlock(self.cfg.io);
            self.cfg.io.random(mem.asBytes(&session_id));

            if (session_id == 0) session_id = 1;

            shard = self.shardFor(session_id);

            shard.mutex.lockUncancelable(self.cfg.io);
        }

        const transcript = computeTranscriptHash(&ch_digest, session_id, &server_nonce, kem_ct);
        var session = pqc.SessionKeys.derive(.server, cipher, &kem_ss, &transcript);

        session.rekey_max_bytes = self.cfg.rekey_max_bytes;
        session.rekey_max_msgs = self.cfg.rekey_max_msgs;
        pre_session.session = session;

        if (self.cfg.max_sessions_per_shard > 0 and shard.sessions.count() >= self.cfg.max_sessions_per_shard) {
            var it = shard.sessions.iterator();

            if (it.next()) |victim| {
                const victim_id = victim.key_ptr.*;

                victim.value_ptr.session.zeroize();

                _ = shard.sessions.remove(victim_id);
            }
        }

        shard.sessions.put(self.gpa, session_id, pre_session) catch {
            shard.mutex.unlock(self.cfg.io);
            session.zeroize();

            return error.OutOfMemory;
        };

        shard.mutex.unlock(self.cfg.io);

        const sig_len: usize = if (self.cfg.sig_alg) |alg| switch (alg) {
            .mldsa65 => pqc.MlDsa65.signature_length,
            .mldsa87 => pqc.MlDsa87.signature_length,
        } else 0;

        const out_len = COMMON_HEADER_LEN + 8 + NONCE_LEN + ct_len + 1 + sig_len;
        const out = try allocator.alloc(u8, out_len);

        errdefer allocator.free(out);
        writeCommonHeader(out[0..COMMON_HEADER_LEN], .server_hello, kem_alg, cipher, 0);
        mem.writeInt(u64, out[8..16], session_id, .little);
        @memcpy(out[16 .. 16 + NONCE_LEN], &server_nonce);
        @memcpy(out[16 + NONCE_LEN .. 16 + NONCE_LEN + ct_len], kem_ct);

        const sig_alg_off = 16 + NONCE_LEN + ct_len;

        if (self.cfg.sig_alg) |alg| {
            out[sig_alg_off] = @intFromEnum(alg);

            switch (alg) {
                .mldsa65 => {
                    const kp = self.mldsa65_kp orelse return error.MissingServerIdentityKey;
                    const sig = kp.sign(self.cfg.io, &transcript, SIG_CONTEXT) catch return error.InvalidSignature;

                    @memcpy(out[sig_alg_off + 1 ..], &sig.toBytes());
                },
                .mldsa87 => {
                    const kp = self.mldsa87_kp orelse return error.MissingServerIdentityKey;
                    const sig = kp.sign(self.cfg.io, &transcript, SIG_CONTEXT) catch return error.InvalidSignature;

                    @memcpy(out[sig_alg_off + 1 ..], &sig.toBytes());
                },
            }
        } else {
            out[sig_alg_off] = 0;
        }

        return out;
    }
    fn handleRekeyReq(self: *ProtocolOverlay, allocator: std.mem.Allocator, frame: []const u8) ![]u8 {
        if (frame.len < DATA_HEADER_LEN) return error.InvalidFrame;

        const session_id = mem.readInt(u64, frame[8..16], .little);
        const shard = self.shardFor(session_id);

        shard.mutex.lockUncancelable(self.cfg.io);

        defer shard.mutex.unlock(self.cfg.io);

        const entry = shard.sessions.getPtr(session_id) orelse return error.UnknownSession;
        const opened = try openEnvelopeFrame(allocator, &entry.session, self.cfg.ordered_replay, frame);

        defer {
            crypto.secureZero(u8, opened.plaintext);
            allocator.free(opened.plaintext);
        }

        if (opened.frame_type != .rekey_req or opened.plaintext.len < 1 + NONCE_LEN) {
            return error.InvalidFrame;
        }

        const rekey_flags = opened.plaintext[0];
        const use_kem = (rekey_flags & 0x01) != 0;
        const client_rekey_nonce = opened.plaintext[1 .. 1 + NONCE_LEN];
        var server_rekey_nonce: [NONCE_LEN]u8 = undefined;

        self.cfg.io.random(&server_rekey_nonce);

        var kem_ss: [pqc.SHARED_SECRET_LEN]u8 = undefined;

        defer crypto.secureZero(u8, &kem_ss);

        var kem_ct_buf: [pqc.X25519MlKem1024.ciphertext_length]u8 = undefined;
        var ct_len: usize = 0;

        if (use_kem) {
            const pk_len = kemPublicKeyLen(entry.kem_alg);

            if (opened.plaintext.len != 1 + NONCE_LEN + pk_len) return error.InvalidFrame;

            const pk_bytes = opened.plaintext[1 + NONCE_LEN ..];

            ct_len = kemCiphertextLen(entry.kem_alg);

            switch (entry.kem_alg) {
                .x25519_mlkem768 => {
                    const pk = pqc.X25519MlKem768.PublicKey.fromBytes(pk_bytes[0..pqc.X25519MlKem768.public_key_length]);
                    const enc = pk.encapsulate(self.cfg.io) catch return error.InvalidFrame;
                    kem_ss = enc.shared_secret;

                    @memcpy(kem_ct_buf[0..ct_len], &enc.ciphertext);
                },
                .x25519_mlkem1024 => {
                    const pk = pqc.X25519MlKem1024.PublicKey.fromBytes(pk_bytes[0..pqc.X25519MlKem1024.public_key_length]);
                    const enc = pk.encapsulate(self.cfg.io) catch return error.InvalidFrame;
                    kem_ss = enc.shared_secret;

                    @memcpy(kem_ct_buf[0..ct_len], &enc.ciphertext);
                },
            }
        } else if (opened.plaintext.len != 1 + NONCE_LEN) {
            return error.InvalidFrame;
        }

        const ack_pt = try allocator.alloc(u8, 1 + NONCE_LEN + ct_len);

        defer allocator.free(ack_pt);

        ack_pt[0] = if (use_kem) 1 else 0;

        @memcpy(ack_pt[1 .. 1 + NONCE_LEN], &server_rekey_nonce);

        if (use_kem) {
            @memcpy(ack_pt[1 + NONCE_LEN ..], kem_ct_buf[0..ct_len]);
        }

        const out_flags: u8 = if (use_kem) FLAG_REKEY_KEM else 0;

        const ack_frame = try sealEnvelopeFrame(
            allocator,
            &entry.session,
            session_id,
            .rekey_ack,
            entry.kem_alg,
            out_flags,
            ack_pt,
        );

        var extra_entropy = computeRekeyEntropy(
            client_rekey_nonce,
            &server_rekey_nonce,
            if (use_kem) &kem_ss else null,
        );

        defer crypto.secureZero(u8, &extra_entropy);
        entry.session.rekey(.server, &extra_entropy);

        return ack_frame;
    }
    fn handleData(
        self: *ProtocolOverlay,
        allocator: std.mem.Allocator,
        frame: []const u8,
        outer_req: ?*const http1.HttpRequest,
    ) ![]u8 {
        if (frame.len < DATA_HEADER_LEN) return error.InvalidFrame;

        const session_id = mem.readInt(u64, frame[8..16], .little);
        const shard = self.shardFor(session_id);
        var plaintext: []u8 = undefined;
        var kem_alg: pqc.KemAlgorithm = undefined;

        {
            shard.mutex.lockUncancelable(self.cfg.io);
            defer shard.mutex.unlock(self.cfg.io);

            const entry = shard.sessions.getPtr(session_id) orelse return error.UnknownSession;
            const opened = try openEnvelopeFrame(allocator, &entry.session, self.cfg.ordered_replay, frame);

            if (opened.frame_type != .data) {
                crypto.secureZero(u8, opened.plaintext);
                allocator.free(opened.plaintext);

                return error.UnexpectedFrameType;
            }

            plaintext = opened.plaintext;
            kem_alg = opened.kem_alg;
        }

        defer {
            crypto.secureZero(u8, plaintext);
            allocator.free(plaintext);
        }

        var path: []const u8 = "/";
        var target: []const u8 = "/";
        var query: []const u8 = "";
        var method: http1.Method = .POST;
        var body: []const u8 = plaintext;
        var socket_handle: usize = 0;

        if (outer_req) |oq| {
            path = oq.path;
            target = oq.target;
            query = oq.query;
            method = oq.method;
            socket_handle = oq.socket_handle;
        }

        if (plaintext.len > 0 and plaintext[0] == '/') {
            const parts = udp.splitRoutePayload(plaintext);

            path = parts.path;
            target = parts.path;
            query = "";
            body = parts.body;
        }

        const inner_req = http1.HttpRequest{
            .method = method,
            .target = target,
            .path = path,
            .query = query,
            .raw_head = &.{},
            .body = body,
            .socket_handle = socket_handle,
            .keep_alive = true,
        };

        var scratch = pool.WorkerScratch.init(allocator);

        defer scratch.deinit();

        var dummy_conn = pool.Conn{};
        var capture = CaptureSink{ .gpa = allocator };

        defer capture.deinit();

        var inner_res = http1.HttpResponse{
            .conn = &dummy_conn,
            .gpa = allocator,
            .scratch = &scratch,
            .keep_alive = true,
            .is_head = false,
            .datagram_sink = CaptureSink.send,
            .datagram_ctx = &capture,
        };

        try self.inner_cfg.dispatch(self.inner_cfg.user_ctx, scratch.allocator(), &inner_req, &inner_res);

        const resp_body: []const u8 = if (capture.has_response) capture.body else &.{};

        shard.mutex.lockUncancelable(self.cfg.io);
        defer shard.mutex.unlock(self.cfg.io);

        const entry = shard.sessions.getPtr(session_id) orelse return error.UnknownSession;

        return sealEnvelopeFrame(allocator, &entry.session, session_id, .data, kem_alg, 0, resp_body);
    }
    pub fn processEnvelope(
        self: *ProtocolOverlay,
        allocator: std.mem.Allocator,
        raw_frame: []const u8,
        outer_req: ?*const http1.HttpRequest,
    ) ![]u8 {
        if (!hasEnvelopeMagic(raw_frame)) {
            if (self.cfg.require_encrypted) return error.EncryptionRequired;

            return error.InvalidFrame;
        }

        if (raw_frame[4] != VERSION) return error.UnsupportedVersion;

        const ft = try decodeFrameType(raw_frame[5]);

        return switch (ft) {
            .client_hello => self.handleClientHello(allocator, raw_frame),
            .rekey_req => self.handleRekeyReq(allocator, raw_frame),
            .data => self.handleData(allocator, raw_frame, outer_req),
            else => error.UnexpectedFrameType,
        };
    }
    fn overlayDispatch(
        raw_ctx: ?*anyopaque,
        allocator: std.mem.Allocator,
        req: *const http1.HttpRequest,
        res: *http1.HttpResponse,
    ) anyerror!void {
        const self: *ProtocolOverlay = @ptrCast(@alignCast(raw_ctx.?));
        const raw_frame = req.body;

        if (!hasEnvelopeMagic(raw_frame)) {
            if (!self.cfg.require_encrypted) {
                return self.inner_cfg.dispatch(self.inner_cfg.user_ctx, allocator, req, res);
            }

            const alert = try buildAlertFrame(allocator, .encryption_required, "ZPQE envelope required");

            defer allocator.free(alert);

            const hdrs = [_]http1.Header{
                .{ .name = "content-type", .value = "application/octet-stream" },
            };

            return res.send(426, "Upgrade Required", &hdrs, alert);
        }

        const out_frame = self.processEnvelope(allocator, raw_frame, req) catch |err| {
            const code: AlertCode = switch (err) {
                error.UnknownSession => .unknown_session,
                error.AuthenticationFailed, error.ReplayDetected, error.InvalidEpoch => .auth_failed,
                error.EncryptionRequired => .encryption_required,
                error.InvalidFrame, error.UnsupportedVersion, error.UnexpectedFrameType => .bad_frame,
                else => .internal_error,
            };

            const alert = try buildAlertFrame(allocator, code, @errorName(err));

            defer allocator.free(alert);

            const status_code: u16 = switch (code) {
                .encryption_required => 426,
                .auth_failed, .unknown_session => 401,
                else => 400,
            };

            const hdrs = [_]http1.Header{
                .{ .name = "content-type", .value = "application/octet-stream" },
            };

            return res.send(status_code, "Error", &hdrs, alert);
        };

        defer allocator.free(out_frame);

        const hdrs = [_]http1.Header{
            .{ .name = "content-type", .value = "application/octet-stream" },
        };

        return res.send(200, "OK", &hdrs, out_frame);
    }
};

pub const OpenResult = struct {
    plaintext: []u8,
    rekey_suggested: bool,
    epoch: u16,
    seq: u64,
};

const PendingHandshake = union(pqc.KemAlgorithm) {
    x25519_mlkem768: struct {
        kp: pqc.X25519MlKem768.KeyPair,
        client_nonce: [NONCE_LEN]u8,
        hello_digest: [32]u8,
    },
    x25519_mlkem1024: struct {
        kp: pqc.X25519MlKem1024.KeyPair,
        client_nonce: [NONCE_LEN]u8,
        hello_digest: [32]u8,
    },
};

const PendingRekey = union(enum) {
    sym: struct {
        client_nonce: [NONCE_LEN]u8,
    },
    kem768: struct {
        client_nonce: [NONCE_LEN]u8,
        kp: pqc.X25519MlKem768.KeyPair,
    },
    kem1024: struct {
        client_nonce: [NONCE_LEN]u8,
        kp: pqc.X25519MlKem1024.KeyPair,
    },
};

pub const PqcClient = struct {
    kem_alg: pqc.KemAlgorithm,
    cipher: pqc.CipherSuite,
    ordered_replay: bool,
    session_id: u64 = 0,
    ready: bool = false,
    session: pqc.SessionKeys = undefined,
    pending_hs: ?PendingHandshake = null,
    pending_rekey: ?PendingRekey = null,
    pub fn init(
        kem_alg: pqc.KemAlgorithm,
        cipher: pqc.CipherSuite,
        ordered_replay: bool,
    ) PqcClient {
        return .{
            .kem_alg = kem_alg,
            .cipher = cipher,
            .ordered_replay = ordered_replay,
        };
    }

    pub fn deinit(self: *PqcClient) void {
        if (self.ready) {
            self.session.zeroize();

            self.ready = false;
        }

        if (self.pending_hs) |*hs| {
            switch (hs.*) {
                .x25519_mlkem768 => |*s| s.kp.zeroize(),
                .x25519_mlkem1024 => |*s| s.kp.zeroize(),
            }

            self.pending_hs = null;
        }

        if (self.pending_rekey) |*rk| {
            switch (rk.*) {
                .sym => {},
                .kem768 => |*s| s.kp.zeroize(),
                .kem1024 => |*s| s.kp.zeroize(),
            }

            self.pending_rekey = null;
        }
    }
    pub fn buildClientHello(self: *PqcClient, io: std.Io, allocator: std.mem.Allocator) ![]u8 {
        var client_nonce: [NONCE_LEN]u8 = undefined;

        io.random(&client_nonce);

        const pk_len = kemPublicKeyLen(self.kem_alg);
        const frame = try allocator.alloc(u8, COMMON_HEADER_LEN + NONCE_LEN + pk_len);

        errdefer allocator.free(frame);
        writeCommonHeader(frame[0..COMMON_HEADER_LEN], .client_hello, self.kem_alg, self.cipher, 0);
        @memcpy(frame[COMMON_HEADER_LEN .. COMMON_HEADER_LEN + NONCE_LEN], &client_nonce);

        switch (self.kem_alg) {
            .x25519_mlkem768 => {
                const kp = try pqc.X25519MlKem768.KeyPair.generate(io);

                @memcpy(frame[COMMON_HEADER_LEN + NONCE_LEN ..], &kp.public_key.toBytes());

                var digest: [32]u8 = undefined;

                Sha256.hash(frame, &digest, .{});

                self.pending_hs = .{ .x25519_mlkem768 = .{
                    .kp = kp,
                    .client_nonce = client_nonce,
                    .hello_digest = digest,
                } };
            },
            .x25519_mlkem1024 => {
                const kp = try pqc.X25519MlKem1024.KeyPair.generate(io);

                @memcpy(frame[COMMON_HEADER_LEN + NONCE_LEN ..], &kp.public_key.toBytes());

                var digest: [32]u8 = undefined;

                Sha256.hash(frame, &digest, .{});

                self.pending_hs = .{ .x25519_mlkem1024 = .{
                    .kp = kp,
                    .client_nonce = client_nonce,
                    .hello_digest = digest,
                } };
            },
        }

        return frame;
    }
    pub fn processServerHello(
        self: *PqcClient,
        frame: []const u8,
        expected_pk65: ?*const pqc.MlDsa65.PublicKey,
        expected_pk87: ?*const pqc.MlDsa87.PublicKey,
    ) !void {
        if (frame.len < COMMON_HEADER_LEN + 8 + NONCE_LEN + 1 or !mem.eql(u8, frame[0..4], &MAGIC)) {
            return error.InvalidFrame;
        }

        if (frame[4] != VERSION) return error.UnsupportedVersion;
        if (try decodeFrameType(frame[5]) != .server_hello) return error.UnexpectedFrameType;

        const kem_alg = try decodeKem(frame[6]);

        if (kem_alg != self.kem_alg) return error.InvalidFrame;

        const cipher = try decodeCipher(frame[7]);

        if (cipher != self.cipher) return error.InvalidFrame;

        const ct_len = kemCiphertextLen(kem_alg);
        const sig_alg_off = 16 + NONCE_LEN + ct_len;

        if (frame.len <= sig_alg_off) return error.InvalidFrame;

        const session_id = mem.readInt(u64, frame[8..16], .little);
        const server_nonce = frame[16 .. 16 + NONCE_LEN];
        const kem_ct = frame[16 + NONCE_LEN .. sig_alg_off];
        const sig_alg_raw = frame[sig_alg_off];
        var hs = self.pending_hs orelse return error.ClientNotReady;
        self.pending_hs = null;

        const hello_digest: [32]u8 = switch (hs) {
            .x25519_mlkem768 => |s| s.hello_digest,
            .x25519_mlkem1024 => |s| s.hello_digest,
        };

        const transcript = computeTranscriptHash(&hello_digest, session_id, server_nonce, kem_ct);

        switch (sig_alg_raw) {
            0 => {
                if (expected_pk65 != null or expected_pk87 != null) return error.InvalidSignature;
                if (frame.len != sig_alg_off + 1) return error.InvalidFrame;
            },
            @intFromEnum(pqc.SignatureAlgorithm.mldsa65) => {
                if (frame.len != sig_alg_off + 1 + pqc.MlDsa65.signature_length) return error.InvalidFrame;

                const pk = expected_pk65 orelse return error.MissingServerIdentityKey;
                const sig = pqc.MlDsa65.Signature.fromBytes(frame[sig_alg_off + 1 ..][0..pqc.MlDsa65.signature_length]) catch return error.InvalidSignature;

                sig.verify(&transcript, pk.*, SIG_CONTEXT) catch return error.InvalidSignature;
            },
            @intFromEnum(pqc.SignatureAlgorithm.mldsa87) => {
                if (frame.len != sig_alg_off + 1 + pqc.MlDsa87.signature_length) return error.InvalidFrame;

                const pk = expected_pk87 orelse return error.MissingServerIdentityKey;
                const sig = pqc.MlDsa87.Signature.fromBytes(frame[sig_alg_off + 1 ..][0..pqc.MlDsa87.signature_length]) catch return error.InvalidSignature;

                sig.verify(&transcript, pk.*, SIG_CONTEXT) catch return error.InvalidSignature;
            },
            else => return error.InvalidSignature,
        }

        var shared_secret: [pqc.SHARED_SECRET_LEN]u8 = undefined;

        defer crypto.secureZero(u8, &shared_secret);

        switch (hs) {
            .x25519_mlkem768 => |*s| {
                defer s.kp.zeroize();

                shared_secret = s.kp.secret_key.decapsulate(kem_ct[0..pqc.X25519MlKem768.ciphertext_length]) catch return error.InvalidFrame;
            },
            .x25519_mlkem1024 => |*s| {
                defer s.kp.zeroize();

                shared_secret = s.kp.secret_key.decapsulate(kem_ct[0..pqc.X25519MlKem1024.ciphertext_length]) catch return error.InvalidFrame;
            },
        }

        self.session_id = session_id;
        self.session = pqc.SessionKeys.derive(.client, cipher, &shared_secret, &transcript);
        self.ready = true;
    }
    pub fn sealData(self: *PqcClient, allocator: std.mem.Allocator, plaintext: []const u8) ![]u8 {
        if (!self.ready) return error.ClientNotReady;

        return sealEnvelopeFrame(allocator, &self.session, self.session_id, .data, self.kem_alg, 0, plaintext);
    }
    pub fn openData(self: *PqcClient, allocator: std.mem.Allocator, frame: []const u8) !OpenResult {
        if (!self.ready) return error.ClientNotReady;

        const res = try openEnvelopeFrame(allocator, &self.session, self.ordered_replay, frame);

        if (res.frame_type != .data) {
            crypto.secureZero(u8, res.plaintext);
            allocator.free(res.plaintext);

            return error.UnexpectedFrameType;
        }

        return .{
            .plaintext = res.plaintext,
            .rekey_suggested = (res.flags & FLAG_REKEY_SUGGESTED) != 0,
            .epoch = res.epoch,
            .seq = res.seq,
        };
    }
    pub fn buildRekeyReq(self: *PqcClient, io: std.Io, allocator: std.mem.Allocator, use_kem: bool) ![]u8 {
        if (!self.ready) return error.ClientNotReady;

        var nonce: [NONCE_LEN]u8 = undefined;

        io.random(&nonce);

        const pk_len: usize = if (use_kem) kemPublicKeyLen(self.kem_alg) else 0;
        const pt = try allocator.alloc(u8, 1 + NONCE_LEN + pk_len);

        defer {
            crypto.secureZero(u8, pt);
            allocator.free(pt);
        }

        pt[0] = if (use_kem) 1 else 0;

        @memcpy(pt[1 .. 1 + NONCE_LEN], &nonce);

        if (use_kem) {
            switch (self.kem_alg) {
                .x25519_mlkem768 => {
                    const kp = try pqc.X25519MlKem768.KeyPair.generate(io);

                    @memcpy(pt[1 + NONCE_LEN ..], &kp.public_key.toBytes());

                    self.pending_rekey = .{ .kem768 = .{ .client_nonce = nonce, .kp = kp } };
                },
                .x25519_mlkem1024 => {
                    const kp = try pqc.X25519MlKem1024.KeyPair.generate(io);

                    @memcpy(pt[1 + NONCE_LEN ..], &kp.public_key.toBytes());

                    self.pending_rekey = .{ .kem1024 = .{ .client_nonce = nonce, .kp = kp } };
                },
            }
        } else {
            self.pending_rekey = .{ .sym = .{ .client_nonce = nonce } };
        }

        const out_flags: u8 = if (use_kem) FLAG_REKEY_KEM else 0;

        return sealEnvelopeFrame(allocator, &self.session, self.session_id, .rekey_req, self.kem_alg, out_flags, pt);
    }
    pub fn processRekeyAck(self: *PqcClient, allocator: std.mem.Allocator, frame: []const u8) !void {
        if (!self.ready) return error.ClientNotReady;

        const pending = self.pending_rekey orelse return error.ClientNotReady;
        self.pending_rekey = null;
        const opened = try openEnvelopeFrame(allocator, &self.session, self.ordered_replay, frame);

        defer {
            crypto.secureZero(u8, opened.plaintext);
            allocator.free(opened.plaintext);
        }

        if (opened.frame_type != .rekey_ack or opened.plaintext.len < 1 + NONCE_LEN) {
            return error.UnexpectedFrameType;
        }

        const server_nonce = opened.plaintext[1 .. 1 + NONCE_LEN];
        var kem_ss: [pqc.SHARED_SECRET_LEN]u8 = undefined;

        defer crypto.secureZero(u8, &kem_ss);

        var extra_entropy: [32]u8 = undefined;

        defer crypto.secureZero(u8, &extra_entropy);

        switch (pending) {
            .sym => |s| {
                if (opened.plaintext.len != 1 + NONCE_LEN or opened.plaintext[0] != 0) return error.InvalidFrame;

                extra_entropy = computeRekeyEntropy(&s.client_nonce, server_nonce, null);
            },
            .kem768 => |s_const| {
                var s = s_const;

                defer s.kp.zeroize();

                if (opened.plaintext[0] != 1 or opened.plaintext.len != 1 + NONCE_LEN + pqc.X25519MlKem768.ciphertext_length) {
                    return error.InvalidFrame;
                }

                const ct = opened.plaintext[1 + NONCE_LEN ..][0..pqc.X25519MlKem768.ciphertext_length];
                kem_ss = s.kp.secret_key.decapsulate(ct) catch return error.InvalidFrame;
                extra_entropy = computeRekeyEntropy(&s.client_nonce, server_nonce, &kem_ss);
            },
            .kem1024 => |s_const| {
                var s = s_const;

                defer s.kp.zeroize();

                if (opened.plaintext[0] != 1 or opened.plaintext.len != 1 + NONCE_LEN + pqc.X25519MlKem1024.ciphertext_length) {
                    return error.InvalidFrame;
                }

                const ct = opened.plaintext[1 + NONCE_LEN ..][0..pqc.X25519MlKem1024.ciphertext_length];
                kem_ss = s.kp.secret_key.decapsulate(ct) catch return error.InvalidFrame;
                extra_entropy = computeRekeyEntropy(&s.client_nonce, server_nonce, &kem_ss);
            },
        }

        self.session.rekey(.client, &extra_entropy);
    }
};
