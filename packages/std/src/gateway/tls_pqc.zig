const std = @import("std");
const crypto = std.crypto;
const mem = std.mem;
const Sha384 = crypto.hash.sha2.Sha384;
const Sha512 = crypto.hash.sha2.Sha512;
const HmacSha384 = crypto.auth.hmac.sha2.HmacSha384;
const HmacSha512 = crypto.auth.hmac.sha2.HmacSha512;
const HkdfSha384 = crypto.kdf.hkdf.Hkdf(HmacSha384);
const HkdfSha512 = crypto.kdf.hkdf.Hkdf(HmacSha512);
const Aegis256 = crypto.aead.aegis.Aegis256;
const Aes256Gcm = crypto.aead.aes_gcm.Aes256Gcm;
const tls = crypto.tls;
const types = @import("types.zig");
const pool = @import("pool.zig");
const reactor = @import("reactor.zig");
const http1 = @import("http1.zig");
const parse = @import("http1_parse.zig");
const pqc = @import("pqc.zig");

pub const TLS_RECORD_HEADER_LEN: usize = tls.record_header_len;
pub const TLS_TAG_LEN: usize = 16;
pub const TLS_MAX_PLAINTEXT_LEN: usize = tls.max_ciphertext_inner_record_len;
pub const TLS_MAX_CIPHERTEXT_LEN: usize = tls.max_ciphertext_len;
pub const TLS_RAW_PUBLIC_KEY_CERT_TYPE: u8 = 2;

pub const TlsCipherSuite = enum(u16) {
    aes_256_gcm_sha384 = 0x1302,
    aegis_256_sha512 = 0x1306,
    pub fn digestLen(self: TlsCipherSuite) usize {
        return switch (self) {
            .aes_256_gcm_sha384 => Sha384.digest_length,
            .aegis_256_sha512 => Sha512.digest_length,
        };
    }

    pub fn ivLen(self: TlsCipherSuite) usize {
        return switch (self) {
            .aes_256_gcm_sha384 => Aes256Gcm.nonce_length,
            .aegis_256_sha512 => Aegis256.nonce_length,
        };
    }
};

pub const FATAL_UNEXPECTED_MESSAGE = [_]u8{
    @intFromEnum(tls.ContentType.alert),
    0x03,
    0x03,
    0x00,
    0x02,
    @intFromEnum(tls.Alert.Level.fatal),
    @intFromEnum(tls.Alert.Description.unexpected_message),
};

pub const FATAL_HANDSHAKE_FAILURE = [_]u8{
    @intFromEnum(tls.ContentType.alert),
    0x03,
    0x03,
    0x00,
    0x02,
    @intFromEnum(tls.Alert.Level.fatal),
    @intFromEnum(tls.Alert.Description.handshake_failure),
};

pub const FATAL_BAD_RECORD_MAC = [_]u8{
    @intFromEnum(tls.ContentType.alert),
    0x03,
    0x03,
    0x00,
    0x02,
    @intFromEnum(tls.Alert.Level.fatal),
    @intFromEnum(tls.Alert.Description.bad_record_mac),
};

const MAX_DIGEST_LEN: usize = Sha512.digest_length;
const CERT_VERIFY_PREFIX: [64]u8 = @splat(' ');
const CERT_VERIFY_SERVER_CTX = "TLS 1.3, server CertificateVerify\x00";

const TranscriptHash = struct {
    suite: TlsCipherSuite,
    s384: Sha384 = Sha384.init(.{}),
    s512: Sha512 = Sha512.init(.{}),
    fn init(suite: TlsCipherSuite) TranscriptHash {
        return .{ .suite = suite };
    }
    fn update(self: *TranscriptHash, bytes: []const u8) void {
        switch (self.suite) {
            .aes_256_gcm_sha384 => self.s384.update(bytes),
            .aegis_256_sha512 => self.s512.update(bytes),
        }
    }

    fn peek(self: *const TranscriptHash, out: *[MAX_DIGEST_LEN]u8) []const u8 {
        switch (self.suite) {
            .aes_256_gcm_sha384 => {
                var copy = self.s384;

                copy.final(out[0..Sha384.digest_length]);

                return out[0..Sha384.digest_length];
            },
            .aegis_256_sha512 => {
                var copy = self.s512;

                copy.final(out[0..Sha512.digest_length]);

                return out[0..Sha512.digest_length];
            },
        }
    }
};

fn emptyDigest(suite: TlsCipherSuite, out: *[MAX_DIGEST_LEN]u8) []const u8 {
    switch (suite) {
        .aes_256_gcm_sha384 => {
            Sha384.hash(&.{}, out[0..Sha384.digest_length], .{});

            return out[0..Sha384.digest_length];
        },
        .aegis_256_sha512 => {
            Sha512.hash(&.{}, out[0..Sha512.digest_length], .{});

            return out[0..Sha512.digest_length];
        },
    }
}

fn hkdfExtract(suite: TlsCipherSuite, salt: []const u8, ikm: []const u8, out: *[MAX_DIGEST_LEN]u8) []const u8 {
    switch (suite) {
        .aes_256_gcm_sha384 => {
            const prk = HkdfSha384.extract(salt, ikm);

            out[0..Sha384.digest_length].* = prk;

            return out[0..Sha384.digest_length];
        },
        .aegis_256_sha512 => {
            const prk = HkdfSha512.extract(salt, ikm);

            out[0..Sha512.digest_length].* = prk;

            return out[0..Sha512.digest_length];
        },
    }
}

fn hkdfExpandLabel(
    suite: TlsCipherSuite,
    out: []u8,
    secret: []const u8,
    label: []const u8,
    context: []const u8,
) void {
    var hkdf_label: [2 + 1 + 6 + 32 + 1 + 64]u8 = undefined;
    var pos: usize = 0;

    mem.writeInt(u16, hkdf_label[0..2], @intCast(out.len), .big);

    pos = 2;
    hkdf_label[pos] = @intCast(6 + label.len);
    pos += 1;

    @memcpy(hkdf_label[pos..][0..6], "tls13 ");

    pos += 6;

    @memcpy(hkdf_label[pos..][0..label.len], label);

    pos += label.len;
    hkdf_label[pos] = @intCast(context.len);
    pos += 1;

    @memcpy(hkdf_label[pos..][0..context.len], context);

    pos += context.len;

    const info = hkdf_label[0..pos];

    switch (suite) {
        .aes_256_gcm_sha384 => HkdfSha384.expand(out, info, secret[0..Sha384.digest_length].*),
        .aegis_256_sha512 => HkdfSha512.expand(out, info, secret[0..Sha512.digest_length].*),
    }
}

fn deriveSecret(
    suite: TlsCipherSuite,
    out: *[MAX_DIGEST_LEN]u8,
    secret: []const u8,
    label: []const u8,
    transcript_digest: []const u8,
) []const u8 {
    const dlen = suite.digestLen();

    hkdfExpandLabel(suite, out[0..dlen], secret, label, transcript_digest);

    return out[0..dlen];
}

fn computeFinishedVerifyData(
    suite: TlsCipherSuite,
    out: *[MAX_DIGEST_LEN]u8,
    traffic_secret: []const u8,
    transcript_digest: []const u8,
) []const u8 {
    const dlen = suite.digestLen();
    var fin_key: [MAX_DIGEST_LEN]u8 = undefined;

    defer crypto.secureZero(u8, &fin_key);
    hkdfExpandLabel(suite, fin_key[0..dlen], traffic_secret, "finished", &.{});

    switch (suite) {
        .aes_256_gcm_sha384 => {
            HmacSha384.create(out[0..Sha384.digest_length], transcript_digest, fin_key[0..Sha384.digest_length]);

            return out[0..Sha384.digest_length];
        },
        .aegis_256_sha512 => {
            HmacSha512.create(out[0..Sha512.digest_length], transcript_digest, fin_key[0..Sha512.digest_length]);

            return out[0..Sha512.digest_length];
        },
    }
}

pub const TrafficCipher = struct {
    suite: TlsCipherSuite,
    secret: [MAX_DIGEST_LEN]u8 = @splat(0),
    key: [32]u8 = @splat(0),
    iv: [32]u8 = @splat(0),
    seq: u64 = 0,
    pub fn fromTrafficSecret(suite: TlsCipherSuite, traffic_secret: []const u8) TrafficCipher {
        var self = TrafficCipher{ .suite = suite };
        const dlen = suite.digestLen();

        @memcpy(self.secret[0..dlen], traffic_secret[0..dlen]);
        hkdfExpandLabel(suite, &self.key, self.secret[0..dlen], "key", &.{});
        hkdfExpandLabel(suite, self.iv[0..suite.ivLen()], self.secret[0..dlen], "iv", &.{});

        return self;
    }
    pub fn ratchetKeyUpdate(self: *TrafficCipher) void {
        const dlen = self.suite.digestLen();
        var next_secret: [MAX_DIGEST_LEN]u8 = @splat(0);

        defer crypto.secureZero(u8, &next_secret);
        hkdfExpandLabel(self.suite, next_secret[0..dlen], self.secret[0..dlen], "traffic upd", &.{});
        self.zeroize();
        @memcpy(self.secret[0..dlen], next_secret[0..dlen]);
        hkdfExpandLabel(self.suite, &self.key, self.secret[0..dlen], "key", &.{});
        hkdfExpandLabel(self.suite, self.iv[0..self.suite.ivLen()], self.secret[0..dlen], "iv", &.{});

        self.seq = 0;
    }

    pub fn zeroize(self: *TrafficCipher) void {
        crypto.secureZero(u8, &self.secret);
        crypto.secureZero(u8, &self.key);
        crypto.secureZero(u8, &self.iv);

        self.seq = 0;
    }
    fn computeNonce32(self: *const TrafficCipher) [32]u8 {
        var nonce = self.iv;
        var seq_be: [8]u8 = undefined;

        mem.writeInt(u64, &seq_be, self.seq, .big);

        for (nonce[24..32], seq_be) |*d, b| d.* ^= b;

        return nonce;
    }
    fn computeNonce12(self: *const TrafficCipher) [12]u8 {
        var nonce = self.iv[0..12].*;
        var seq_be: [8]u8 = undefined;

        mem.writeInt(u64, &seq_be, self.seq, .big);

        for (nonce[4..12], seq_be) |*d, b| d.* ^= b;

        return nonce;
    }
    pub fn sealRecord(
        self: *TrafficCipher,
        allocator: mem.Allocator,
        content_type: tls.ContentType,
        plaintext: []const u8,
    ) ![]u8 {
        if (plaintext.len > TLS_MAX_PLAINTEXT_LEN) return error.TlsRecordOverflow;
        if (self.seq == std.math.maxInt(u64)) return error.TlsSequenceOverflow;

        const inner_len = plaintext.len + 1;
        const encrypted_len = inner_len + TLS_TAG_LEN;
        const record = try allocator.alloc(u8, TLS_RECORD_HEADER_LEN + encrypted_len);

        errdefer allocator.free(record);

        record[0] = @intFromEnum(tls.ContentType.application_data);
        record[1] = 0x03;
        record[2] = 0x03;

        mem.writeInt(u16, record[3..5], @intCast(encrypted_len), .big);

        const body = record[TLS_RECORD_HEADER_LEN..][0..inner_len];

        @memcpy(body[0..plaintext.len], plaintext);

        body[plaintext.len] = @intFromEnum(content_type);

        const tag_ptr = record[TLS_RECORD_HEADER_LEN + inner_len ..][0..TLS_TAG_LEN];

        switch (self.suite) {
            .aegis_256_sha512 => Aegis256.encrypt(body, tag_ptr, body, record[0..TLS_RECORD_HEADER_LEN], self.computeNonce32(), self.key),
            .aes_256_gcm_sha384 => Aes256Gcm.encrypt(body, tag_ptr, body, record[0..TLS_RECORD_HEADER_LEN], self.computeNonce12(), self.key),
        }

        self.seq += 1;

        return record;
    }
    pub const DecryptedRecord = struct {
        content_type: tls.ContentType,
        plaintext: []u8,
    };
    pub fn openRecord(self: *TrafficCipher, allocator: mem.Allocator, record: []const u8) !DecryptedRecord {
        if (record.len < TLS_RECORD_HEADER_LEN + 1 + TLS_TAG_LEN) return error.TlsDecodeError;
        if (record[0] != @intFromEnum(tls.ContentType.application_data)) return error.TlsUnexpectedMessage;

        const rec_len = mem.readInt(u16, record[3..5], .big);

        if (record.len != TLS_RECORD_HEADER_LEN + rec_len) return error.TlsDecodeError;
        if (rec_len > TLS_MAX_CIPHERTEXT_LEN or rec_len < 1 + TLS_TAG_LEN) return error.TlsRecordOverflow;
        if (self.seq == std.math.maxInt(u64)) return error.TlsSequenceOverflow;

        const inner_len = rec_len - TLS_TAG_LEN;
        const buf = try allocator.alloc(u8, inner_len);

        errdefer allocator.free(buf);

        const ct = record[TLS_RECORD_HEADER_LEN..][0..inner_len];
        const tag = record[TLS_RECORD_HEADER_LEN + inner_len ..][0..TLS_TAG_LEN].*;
        const aad = record[0..TLS_RECORD_HEADER_LEN];

        const res = switch (self.suite) {
            .aegis_256_sha512 => Aegis256.decrypt(buf, ct, tag, aad, self.computeNonce32(), self.key),
            .aes_256_gcm_sha384 => Aes256Gcm.decrypt(buf, ct, tag, aad, self.computeNonce12(), self.key),
        };

        res catch {
            crypto.secureZero(u8, buf);
            allocator.free(buf);

            return error.TlsBadRecordMac;
        };

        self.seq += 1;

        var end = buf.len;

        while (end > 0 and buf[end - 1] == 0) : (end -= 1) {}

        if (end == 0) {
            allocator.free(buf);

            return error.TlsUnexpectedMessage;
        }

        const ctype: tls.ContentType = @enumFromInt(buf[end - 1]);
        const pt = try allocator.realloc(buf, end - 1);

        return .{ .content_type = ctype, .plaintext = pt };
    }
};

fn buildCertVerifyInput(transcript_digest: []const u8, out: *[64 + CERT_VERIFY_SERVER_CTX.len + MAX_DIGEST_LEN]u8) []const u8 {
    @memcpy(out[0..64], &CERT_VERIFY_PREFIX);
    @memcpy(out[64..][0..CERT_VERIFY_SERVER_CTX.len], CERT_VERIFY_SERVER_CTX);
    @memcpy(out[64 + CERT_VERIFY_SERVER_CTX.len ..][0..transcript_digest.len], transcript_digest);

    return out[0 .. 64 + CERT_VERIFY_SERVER_CTX.len + transcript_digest.len];
}

pub const TlsServerConfig = struct {
    io: std.Io = std.Options.debug_io,
    preferred_suite: TlsCipherSuite = .aegis_256_sha512,
    mldsa65_kp: ?pqc.MlDsa65.KeyPair = null,
};

pub const ServerStage = enum {
    await_client_hello,
    await_client_finished,
    established,
    closed,
};

pub const ServerSession = struct {
    stage: ServerStage = .await_client_hello,
    suite: TlsCipherSuite = .aegis_256_sha512,
    transcript: TranscriptHash = TranscriptHash.init(.aegis_256_sha512),
    client_hs: ?TrafficCipher = null,
    server_hs: ?TrafficCipher = null,
    client_app: ?TrafficCipher = null,
    server_app: ?TrafficCipher = null,
    client_fin_expected: [MAX_DIGEST_LEN]u8 = @splat(0),
    pub fn zeroize(self: *ServerSession) void {
        if (self.client_hs) |*c| c.zeroize();
        if (self.server_hs) |*c| c.zeroize();
        if (self.client_app) |*c| c.zeroize();
        if (self.server_app) |*c| c.zeroize();

        crypto.secureZero(u8, &self.client_fin_expected);

        self.client_hs = null;
        self.server_hs = null;
        self.client_app = null;
        self.server_app = null;
        self.stage = .closed;
    }

    pub fn onClientHelloRecord(
        self: *ServerSession,
        allocator: mem.Allocator,
        io: std.Io,
        record: []const u8,
        preferred_suite: TlsCipherSuite,
        id_kp: *const pqc.MlDsa65.KeyPair,
    ) ![]u8 {
        if (self.stage != .await_client_hello) return error.TlsUnexpectedMessage;
        if (record.len < TLS_RECORD_HEADER_LEN + 4) return error.TlsDecodeError;
        if (record[0] != @intFromEnum(tls.ContentType.handshake)) return error.TlsUnexpectedMessage;

        const rec_len = mem.readInt(u16, record[3..5], .big);

        if (record.len != TLS_RECORD_HEADER_LEN + rec_len) return error.TlsDecodeError;

        const ch_msg = record[TLS_RECORD_HEADER_LEN..];

        if (ch_msg.len < 39 or ch_msg[0] != @intFromEnum(tls.HandshakeType.client_hello)) return error.TlsDecodeError;

        const hs_len = mem.readInt(u24, ch_msg[1..4], .big);

        if (4 + hs_len != ch_msg.len) return error.TlsDecodeError;

        var pos: usize = 4 + 2 + 32; // version(2) + random(32)
        const sid_len = ch_msg[pos];

        pos += 1;

        if (pos + sid_len + 2 > ch_msg.len) return error.TlsDecodeError;

        const session_id = ch_msg[pos .. pos + sid_len];

        pos += sid_len;

        const cs_len = mem.readInt(u16, ch_msg[pos..][0..2], .big);
        pos += 2;

        if (pos + cs_len + 1 > ch_msg.len or (cs_len % 2) != 0) return error.TlsDecodeError;

        var has_aegis = false;
        var has_aes = false;
        var i: usize = 0;

        while (i < cs_len) : (i += 2) {
            const suite_id = mem.readInt(u16, ch_msg[pos + i ..][0..2], .big);

            if (suite_id == @intFromEnum(TlsCipherSuite.aegis_256_sha512)) has_aegis = true;
            if (suite_id == @intFromEnum(TlsCipherSuite.aes_256_gcm_sha384)) has_aes = true;
        }

        pos += cs_len;

        const comp_len = ch_msg[pos];

        pos += 1 + comp_len;

        if (pos + 2 > ch_msg.len) return error.TlsDecodeError;

        const ext_total = mem.readInt(u16, ch_msg[pos..][0..2], .big);

        pos += 2;

        if (pos + ext_total != ch_msg.len) return error.TlsDecodeError;

        const chosen_suite: TlsCipherSuite = if (preferred_suite == .aegis_256_sha512 and has_aegis)
            .aegis_256_sha512

        else if (has_aes)
            .aes_256_gcm_sha384
        else if (has_aegis)
            .aegis_256_sha512
        else
            return error.TlsHandshakeFailure;

        var has_tls13 = false;
        var client_share: ?*const [pqc.TlsX25519MlKem768.client_share_length]u8 = null;
        const ext_end = pos + ext_total;

        while (pos + 4 <= ext_end) {
            const etype = mem.readInt(u16, ch_msg[pos..][0..2], .big);
            const elen = mem.readInt(u16, ch_msg[pos + 2 ..][0..2], .big);

            pos += 4;

            if (pos + elen > ext_end) return error.TlsDecodeError;

            const edata = ch_msg[pos .. pos + elen];

            pos += elen;

            if (etype == @intFromEnum(tls.ExtensionType.supported_versions) and elen >= 3) {
                const vlist_len = edata[0];

                if (1 + vlist_len == elen and (vlist_len % 2) == 0) {
                    var vi: usize = 1;

                    while (vi < elen) : (vi += 2) {
                        if (mem.readInt(u16, edata[vi..][0..2], .big) == @intFromEnum(tls.ProtocolVersion.tls_1_3)) {
                            has_tls13 = true;
                        }
                    }
                }
            } else if (etype == @intFromEnum(tls.ExtensionType.key_share) and elen >= 2) {
                const klist_len = mem.readInt(u16, edata[0..2], .big);

                if (2 + klist_len == elen) {
                    var ki: usize = 2;

                    while (ki + 4 <= elen) {
                        const grp = mem.readInt(u16, edata[ki..][0..2], .big);
                        const klen = mem.readInt(u16, edata[ki + 2 ..][0..2], .big);
                        ki += 4;

                        if (ki + klen > elen) return error.TlsDecodeError;

                        if (grp == pqc.TLS_X25519MLKEM768_GROUP and klen == pqc.TlsX25519MlKem768.client_share_length) {
                            client_share = edata[ki..][0..pqc.TlsX25519MlKem768.client_share_length];
                        }

                        ki += klen;
                    }
                }
            }
        }

        if (!has_tls13 or client_share == null) return error.TlsHandshakeFailure;

        var enc = pqc.TlsX25519MlKem768.encapsulate(io, client_share.?) catch return error.TlsHandshakeFailure;

        defer crypto.secureZero(u8, &enc.shared_secret);

        self.suite = chosen_suite;
        self.transcript = TranscriptHash.init(chosen_suite);

        self.transcript.update(ch_msg);

        // Build ServerHello (plaintext record)
        var server_random: [32]u8 = undefined;

        io.random(&server_random);

        const ks_ext_len: usize = 4 + pqc.TlsX25519MlKem768.server_share_length;
        const sh_exts_len: usize = (4 + 2) + (4 + ks_ext_len);
        const sh_body_len: usize = 2 + 32 + 1 + session_id.len + 2 + 1 + 2 + sh_exts_len;
        const sh_rec_len: usize = TLS_RECORD_HEADER_LEN + 4 + sh_body_len;
        var sh_rec = try allocator.alloc(u8, sh_rec_len);

        defer allocator.free(sh_rec);

        sh_rec[0] = @intFromEnum(tls.ContentType.handshake);
        sh_rec[1] = 0x03;
        sh_rec[2] = 0x03;

        mem.writeInt(u16, sh_rec[3..5], @intCast(4 + sh_body_len), .big);

        var sp: usize = TLS_RECORD_HEADER_LEN;

        sh_rec[sp] = @intFromEnum(tls.HandshakeType.server_hello);

        mem.writeInt(u24, sh_rec[sp + 1 ..][0..3], @intCast(sh_body_len), .big);

        sp += 4;

        mem.writeInt(u16, sh_rec[sp..][0..2], 0x0303, .big);

        sp += 2;

        @memcpy(sh_rec[sp..][0..32], &server_random);

        sp += 32;
        sh_rec[sp] = @intCast(session_id.len);
        sp += 1;

        @memcpy(sh_rec[sp..][0..session_id.len], session_id);

        sp += session_id.len;

        mem.writeInt(u16, sh_rec[sp..][0..2], @intFromEnum(chosen_suite), .big);

        sp += 2;
        sh_rec[sp] = 0; // compression_method = null
        sp += 1;

        mem.writeInt(u16, sh_rec[sp..][0..2], @intCast(sh_exts_len), .big);

        sp += 2;

        // Extension: supported_versions = 0x0304
        mem.writeInt(u16, sh_rec[sp..][0..2], @intFromEnum(tls.ExtensionType.supported_versions), .big);
        mem.writeInt(u16, sh_rec[sp + 2 ..][0..2], 2, .big);
        mem.writeInt(u16, sh_rec[sp + 4 ..][0..2], 0x0304, .big);

        sp += 6;

        // Extension: key_share (0x11EC)
        mem.writeInt(u16, sh_rec[sp..][0..2], @intFromEnum(tls.ExtensionType.key_share), .big);
        mem.writeInt(u16, sh_rec[sp + 2 ..][0..2], @intCast(ks_ext_len), .big);
        mem.writeInt(u16, sh_rec[sp + 4 ..][0..2], pqc.TLS_X25519MLKEM768_GROUP, .big);
        mem.writeInt(u16, sh_rec[sp + 6 ..][0..2], @intCast(pqc.TlsX25519MlKem768.server_share_length), .big);
        @memcpy(sh_rec[sp + 8 ..][0..pqc.TlsX25519MlKem768.server_share_length], &enc.server_share);
        self.transcript.update(sh_rec[TLS_RECORD_HEADER_LEN..]);

        // RFC 8446 key schedule up to handshake traffic secrets
        const zeros: [MAX_DIGEST_LEN]u8 = @splat(0);
        var digest_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var empty_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const dlen = chosen_suite.digestLen();
        const empty_d = emptyDigest(chosen_suite, &empty_buf);
        var early_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var derived_early_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var hs_sec_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var c_hs_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var s_hs_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var derived_hs_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var master_buf: [MAX_DIGEST_LEN]u8 = undefined;

        defer {
            crypto.secureZero(u8, &early_buf);
            crypto.secureZero(u8, &derived_early_buf);
            crypto.secureZero(u8, &hs_sec_buf);
            crypto.secureZero(u8, &c_hs_buf);
            crypto.secureZero(u8, &s_hs_buf);
            crypto.secureZero(u8, &derived_hs_buf);
            crypto.secureZero(u8, &master_buf);
        }

        const early_sec = hkdfExtract(chosen_suite, zeros[0..dlen], zeros[0..dlen], &early_buf);
        const derived_early = deriveSecret(chosen_suite, &derived_early_buf, early_sec, "derived", empty_d);
        const hs_sec = hkdfExtract(chosen_suite, derived_early, &enc.shared_secret, &hs_sec_buf);
        const ch_sh_d = self.transcript.peek(&digest_buf);
        const c_hs_sec = deriveSecret(chosen_suite, &c_hs_buf, hs_sec, "c hs traffic", ch_sh_d);
        const s_hs_sec = deriveSecret(chosen_suite, &s_hs_buf, hs_sec, "s hs traffic", ch_sh_d);
        var server_hs_cipher = TrafficCipher.fromTrafficSecret(chosen_suite, s_hs_sec);

        errdefer server_hs_cipher.zeroize();

        var client_hs_cipher = TrafficCipher.fromTrafficSecret(chosen_suite, c_hs_sec);

        errdefer client_hs_cipher.zeroize();

        // Build EncryptedExtensions (server_certificate_type = RawPublicKey = 2)
        var ee_msg = [_]u8{
            @intFromEnum(tls.HandshakeType.encrypted_extensions),
            0x00,
            0x00,
            0x07,
            0x00,
            0x05,
            0x00,
            @intFromEnum(tls.ExtensionType.server_certificate_type),
            0x00,
            0x01,
            TLS_RAW_PUBLIC_KEY_CERT_TYPE,
        };

        self.transcript.update(&ee_msg);

        // Build Certificate (RFC 7250 RawPublicKey containing ML-DSA-65 pubkey)
        const pk_bytes = id_kp.public_key.toBytes();
        const cert_body_len = 1 + 3 + (3 + pk_bytes.len + 2);
        const cert_msg = try allocator.alloc(u8, 4 + cert_body_len);

        defer allocator.free(cert_msg);

        cert_msg[0] = @intFromEnum(tls.HandshakeType.certificate);

        mem.writeInt(u24, cert_msg[1..4], @intCast(cert_body_len), .big);

        cert_msg[4] = 0; // certificate_request_context len

        mem.writeInt(u24, cert_msg[5..8], @intCast(3 + pk_bytes.len + 2), .big);
        mem.writeInt(u24, cert_msg[8..11], @intCast(pk_bytes.len), .big);
        @memcpy(cert_msg[11..][0..pk_bytes.len], &pk_bytes);
        mem.writeInt(u16, cert_msg[11 + pk_bytes.len ..][0..2], 0, .big);
        self.transcript.update(cert_msg);

        // Build CertificateVerify (ML-DSA-65 signature over RFC 8446 §4.4.3 content)
        var cv_digest_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const cv_digest = self.transcript.peek(&cv_digest_buf);
        var cv_in_buf: [64 + CERT_VERIFY_SERVER_CTX.len + MAX_DIGEST_LEN]u8 = undefined;
        const cv_input = buildCertVerifyInput(cv_digest, &cv_in_buf);
        const sig = try id_kp.sign(io, cv_input, &.{});
        const sig_bytes = sig.toBytes();
        const cv_msg = try allocator.alloc(u8, 4 + 2 + 2 + sig_bytes.len);

        defer allocator.free(cv_msg);

        cv_msg[0] = @intFromEnum(tls.HandshakeType.certificate_verify);

        mem.writeInt(u24, cv_msg[1..4], @intCast(4 + sig_bytes.len), .big);
        mem.writeInt(u16, cv_msg[4..6], 0x0905, .big); // ML-DSA-65 tentative scheme codepoint
        mem.writeInt(u16, cv_msg[6..8], @intCast(sig_bytes.len), .big);
        @memcpy(cv_msg[8..], &sig_bytes);
        self.transcript.update(cv_msg);

        // Build Server Finished
        var fin_digest_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const fin_digest = self.transcript.peek(&fin_digest_buf);
        var s_verify_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const s_verify = computeFinishedVerifyData(chosen_suite, &s_verify_buf, s_hs_sec, fin_digest);
        const s_fin_msg = try allocator.alloc(u8, 4 + dlen);

        defer allocator.free(s_fin_msg);

        s_fin_msg[0] = @intFromEnum(tls.HandshakeType.finished);

        mem.writeInt(u24, s_fin_msg[1..4], @intCast(dlen), .big);
        @memcpy(s_fin_msg[4..], s_verify);
        self.transcript.update(s_fin_msg);

        // Derive master & application traffic secrets + expected Client Finished
        const post_sfin_d = self.transcript.peek(&digest_buf);
        const derived_hs = deriveSecret(chosen_suite, &derived_hs_buf, hs_sec, "derived", empty_d);
        const master_sec = hkdfExtract(chosen_suite, derived_hs, zeros[0..dlen], &master_buf);
        var c_app_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var s_app_buf: [MAX_DIGEST_LEN]u8 = undefined;

        defer {
            crypto.secureZero(u8, &c_app_buf);
            crypto.secureZero(u8, &s_app_buf);
        }

        const c_app_sec = deriveSecret(chosen_suite, &c_app_buf, master_sec, "c ap traffic", post_sfin_d);
        const s_app_sec = deriveSecret(chosen_suite, &s_app_buf, master_sec, "s ap traffic", post_sfin_d);
        var c_fin_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const c_fin = computeFinishedVerifyData(chosen_suite, &c_fin_buf, c_hs_sec, post_sfin_d);

        @memcpy(self.client_fin_expected[0..dlen], c_fin);

        const hs_bundle_len = ee_msg.len + cert_msg.len + cv_msg.len + s_fin_msg.len;
        const hs_bundle = try allocator.alloc(u8, hs_bundle_len);

        defer allocator.free(hs_bundle);

        var bp: usize = 0;

        @memcpy(hs_bundle[bp..][0..ee_msg.len], &ee_msg);

        bp += ee_msg.len;

        @memcpy(hs_bundle[bp..][0..cert_msg.len], cert_msg);

        bp += cert_msg.len;

        @memcpy(hs_bundle[bp..][0..cv_msg.len], cv_msg);

        bp += cv_msg.len;

        @memcpy(hs_bundle[bp..], s_fin_msg);

        const enc_hs_rec = try server_hs_cipher.sealRecord(allocator, .handshake, hs_bundle);

        defer allocator.free(enc_hs_rec);

        const flight = try allocator.alloc(u8, sh_rec.len + enc_hs_rec.len);

        @memcpy(flight[0..sh_rec.len], sh_rec);
        @memcpy(flight[sh_rec.len..], enc_hs_rec);

        self.server_hs = server_hs_cipher;
        self.client_hs = client_hs_cipher;
        self.server_app = TrafficCipher.fromTrafficSecret(chosen_suite, s_app_sec);
        self.client_app = TrafficCipher.fromTrafficSecret(chosen_suite, c_app_sec);
        self.stage = .await_client_finished;

        return flight;
    }
    pub const RecordEvent = union(enum) {
        none,
        established,
        application_data: []u8,
        key_update_reply: []u8,
        close_notify,
    };

    pub fn onEncryptedRecord(self: *ServerSession, allocator: mem.Allocator, record: []const u8) !RecordEvent {
        if (self.stage == .await_client_finished) {
            const c_hs = &(self.client_hs orelse return error.TlsUnexpectedMessage);
            const dec = try c_hs.openRecord(allocator, record);

            defer allocator.free(dec.plaintext);

            if (dec.content_type != .handshake or dec.plaintext.len != 4 + self.suite.digestLen()) {
                return error.TlsUnexpectedMessage;
            }

            if (dec.plaintext[0] != @intFromEnum(tls.HandshakeType.finished)) return error.TlsUnexpectedMessage;

            const dlen = self.suite.digestLen();

            if (!crypto.timing_safe.eql([MAX_DIGEST_LEN]u8, blk: {
                var a: [MAX_DIGEST_LEN]u8 = @splat(0);

                @memcpy(a[0..dlen], dec.plaintext[4..]);

                break :blk a;
            }, self.client_fin_expected)) {
                return error.TlsBadRecordMac;
            }

            c_hs.zeroize();

            self.client_hs = null;

            if (self.server_hs) |*shs| shs.zeroize();

            self.server_hs = null;
            self.stage = .established;

            return .established;
        }

        if (self.stage != .established) return error.TlsUnexpectedMessage;

        const c_app = &(self.client_app orelse return error.TlsUnexpectedMessage);
        const dec = try c_app.openRecord(allocator, record);

        errdefer allocator.free(dec.plaintext);

        switch (dec.content_type) {
            .application_data => return .{ .application_data = dec.plaintext },
            .alert => {
                defer allocator.free(dec.plaintext);

                if (dec.plaintext.len >= 2 and dec.plaintext[1] == @intFromEnum(tls.Alert.Description.close_notify)) {
                    self.stage = .closed;

                    return .close_notify;
                }

                return error.TlsUnexpectedMessage;
            },
            .handshake => {
                defer allocator.free(dec.plaintext);

                if (dec.plaintext.len != 5 or dec.plaintext[0] != @intFromEnum(tls.HandshakeType.key_update)) {
                    return error.TlsUnexpectedMessage;
                }

                const req_update = dec.plaintext[4];

                c_app.ratchetKeyUpdate();

                if (req_update == 1) {
                    const s_app = &(self.server_app orelse return error.TlsUnexpectedMessage);
                    const reply_msg = [_]u8{ @intFromEnum(tls.HandshakeType.key_update), 0x00, 0x00, 0x01, 0x00 };
                    const rec = try s_app.sealRecord(allocator, .handshake, &reply_msg);

                    s_app.ratchetKeyUpdate();

                    return .{ .key_update_reply = rec };
                }

                return .none;
            },
            else => {
                allocator.free(dec.plaintext);

                return error.TlsUnexpectedMessage;
            },
        }
    }
    pub fn sealApplicationData(self: *ServerSession, allocator: mem.Allocator, data: []const u8) ![]u8 {
        if (self.stage != .established) return error.TlsUnexpectedMessage;

        const s_app = &(self.server_app orelse return error.TlsUnexpectedMessage);

        return s_app.sealRecord(allocator, .application_data, data);
    }
    pub fn sealCloseNotify(self: *ServerSession, allocator: mem.Allocator) ![]u8 {
        if (self.server_app) |*s_app| {
            return s_app.sealRecord(allocator, .alert, &tls.close_notify_alert);
        }

        return allocator.dupe(u8, &FATAL_UNEXPECTED_MESSAGE);
    }
};

pub const TlsPqcClient = struct {
    preferred_suite: TlsCipherSuite,
    client_kp: ?pqc.TlsX25519MlKem768.ClientKeyPair = null,
    transcript: TranscriptHash = TranscriptHash.init(.aegis_256_sha512),
    client_hs: ?TrafficCipher = null,
    server_hs: ?TrafficCipher = null,
    client_app: ?TrafficCipher = null,
    server_app: ?TrafficCipher = null,
    ready: bool = false,
    pub fn init(preferred_suite: TlsCipherSuite) TlsPqcClient {
        return .{ .preferred_suite = preferred_suite };
    }
    pub fn deinit(self: *TlsPqcClient) void {
        if (self.client_kp) |*kp| kp.zeroize();
        if (self.client_hs) |*c| c.zeroize();
        if (self.server_hs) |*c| c.zeroize();
        if (self.client_app) |*c| c.zeroize();
        if (self.server_app) |*c| c.zeroize();

        self.client_kp = null;
        self.client_hs = null;
        self.server_hs = null;
        self.client_app = null;
        self.server_app = null;
        self.ready = false;
    }
    pub fn buildClientHello(self: *TlsPqcClient, io: std.Io, allocator: mem.Allocator) ![]u8 {
        const kp = pqc.TlsX25519MlKem768.ClientKeyPair.generate(io);
        self.client_kp = kp;

        var random: [32]u8 = undefined;

        io.random(&random);

        const suites_bytes: [4]u8 = switch (self.preferred_suite) {
            .aegis_256_sha512 => .{ 0x13, 0x06, 0x13, 0x02 },
            .aes_256_gcm_sha384 => .{ 0x13, 0x02, 0x13, 0x06 },
        };

        const ks_entry_len: usize = 4 + pqc.TlsX25519MlKem768.client_share_length;
        const ks_ext_data_len: usize = 2 + ks_entry_len;
        const exts_len: usize = (4 + 3) + (4 + 4) + (4 + ks_ext_data_len);
        const body_len: usize = 2 + 32 + 1 + 2 + suites_bytes.len + 2 + 2 + exts_len;
        const rec_len: usize = TLS_RECORD_HEADER_LEN + 4 + body_len;
        const out = try allocator.alloc(u8, rec_len);
        out[0] = @intFromEnum(tls.ContentType.handshake);
        out[1] = 0x03;
        out[2] = 0x01;

        mem.writeInt(u16, out[3..5], @intCast(4 + body_len), .big);

        var p: usize = TLS_RECORD_HEADER_LEN;
        out[p] = @intFromEnum(tls.HandshakeType.client_hello);

        mem.writeInt(u24, out[p + 1 ..][0..3], @intCast(body_len), .big);

        p += 4;

        mem.writeInt(u16, out[p..][0..2], 0x0303, .big);

        p += 2;

        @memcpy(out[p..][0..32], &random);

        p += 32;
        out[p] = 0; // empty legacy session_id
        p += 1;

        mem.writeInt(u16, out[p..][0..2], suites_bytes.len, .big);

        p += 2;

        @memcpy(out[p..][0..suites_bytes.len], &suites_bytes);

        p += suites_bytes.len;
        out[p] = 1; // comp methods len
        out[p + 1] = 0; // null
        p += 2;

        mem.writeInt(u16, out[p..][0..2], @intCast(exts_len), .big);

        p += 2;

        // supported_versions (0x0304)
        mem.writeInt(u16, out[p..][0..2], @intFromEnum(tls.ExtensionType.supported_versions), .big);
        mem.writeInt(u16, out[p + 2 ..][0..2], 3, .big);

        out[p + 4] = 2;

        mem.writeInt(u16, out[p + 5 ..][0..2], 0x0304, .big);

        p += 7;

        // supported_groups (0x11EC)
        mem.writeInt(u16, out[p..][0..2], @intFromEnum(tls.ExtensionType.supported_groups), .big);
        mem.writeInt(u16, out[p + 2 ..][0..2], 4, .big);
        mem.writeInt(u16, out[p + 4 ..][0..2], 2, .big);
        mem.writeInt(u16, out[p + 6 ..][0..2], pqc.TLS_X25519MLKEM768_GROUP, .big);

        p += 8;

        // key_share (0x11EC, 1216B)
        mem.writeInt(u16, out[p..][0..2], @intFromEnum(tls.ExtensionType.key_share), .big);
        mem.writeInt(u16, out[p + 2 ..][0..2], @intCast(ks_ext_data_len), .big);
        mem.writeInt(u16, out[p + 4 ..][0..2], @intCast(ks_entry_len), .big);
        mem.writeInt(u16, out[p + 6 ..][0..2], pqc.TLS_X25519MLKEM768_GROUP, .big);
        mem.writeInt(u16, out[p + 8 ..][0..2], @intCast(pqc.TlsX25519MlKem768.client_share_length), .big);
        @memcpy(out[p + 10 ..], &kp.client_share);

        self.transcript = TranscriptHash.init(self.preferred_suite);

        self.transcript.update(out[TLS_RECORD_HEADER_LEN..]);

        return out;
    }
    pub fn processServerFlight(
        self: *TlsPqcClient,
        allocator: mem.Allocator,
        flight: []const u8,
        expected_pk: ?*const pqc.MlDsa65.PublicKey,
    ) ![]u8 {
        if (flight.len < TLS_RECORD_HEADER_LEN + 4 or flight[0] != @intFromEnum(tls.ContentType.handshake)) {
            return error.TlsDecodeError;
        }

        const sh_rec_len = mem.readInt(u16, flight[3..5], .big);

        if (flight.len < TLS_RECORD_HEADER_LEN + sh_rec_len) return error.TlsDecodeError;

        const sh_msg = flight[TLS_RECORD_HEADER_LEN .. TLS_RECORD_HEADER_LEN + sh_rec_len];

        if (sh_msg[0] != @intFromEnum(tls.HandshakeType.server_hello)) return error.TlsUnexpectedMessage;

        var pos: usize = 4 + 2 + 32;
        const sid_len = sh_msg[pos];

        pos += 1 + sid_len;

        if (pos + 5 > sh_msg.len) return error.TlsDecodeError;

        const suite_raw = mem.readInt(u16, sh_msg[pos..][0..2], .big);

        const chosen_suite: TlsCipherSuite = switch (suite_raw) {
            @intFromEnum(TlsCipherSuite.aes_256_gcm_sha384) => .aes_256_gcm_sha384,
            @intFromEnum(TlsCipherSuite.aegis_256_sha512) => .aegis_256_sha512,
            else => return error.TlsHandshakeFailure,
        };

        if (chosen_suite != self.preferred_suite) {
            // Re-hash wasn't done separately if suite differs, require matching suite or fail cleanly.
            return error.TlsHandshakeFailure;
        }

        pos += 3; // suite + compression

        const ext_len = mem.readInt(u16, sh_msg[pos..][0..2], .big);
        pos += 2;

        if (pos + ext_len != sh_msg.len) return error.TlsDecodeError;

        var server_share: ?*const [pqc.TlsX25519MlKem768.server_share_length]u8 = null;
        const ext_end = pos + ext_len;

        while (pos + 4 <= ext_end) {
            const etype = mem.readInt(u16, sh_msg[pos..][0..2], .big);
            const elen = mem.readInt(u16, sh_msg[pos + 2 ..][0..2], .big);

            pos += 4;

            if (pos + elen > ext_end) return error.TlsDecodeError;

            if (etype == @intFromEnum(tls.ExtensionType.key_share) and elen == 4 + pqc.TlsX25519MlKem768.server_share_length) {
                const grp = mem.readInt(u16, sh_msg[pos..][0..2], .big);
                const klen = mem.readInt(u16, sh_msg[pos + 2 ..][0..2], .big);

                if (grp == pqc.TLS_X25519MLKEM768_GROUP and klen == pqc.TlsX25519MlKem768.server_share_length) {
                    server_share = sh_msg[pos + 4 ..][0..pqc.TlsX25519MlKem768.server_share_length];
                }
            }

            pos += elen;
        }

        if (server_share == null) return error.TlsHandshakeFailure;

        var kp = self.client_kp orelse return error.TlsUnexpectedMessage;

        self.client_kp = null;

        defer kp.zeroize();

        var ss = try kp.decapsulate(server_share.?);

        defer crypto.secureZero(u8, &ss);
        self.transcript.update(sh_msg);

        const dlen = chosen_suite.digestLen();
        const zeros: [MAX_DIGEST_LEN]u8 = @splat(0);
        var digest_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var empty_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const empty_d = emptyDigest(chosen_suite, &empty_buf);
        var early_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var derived_early_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var hs_sec_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var c_hs_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var s_hs_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var derived_hs_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var master_buf: [MAX_DIGEST_LEN]u8 = undefined;

        defer {
            crypto.secureZero(u8, &early_buf);
            crypto.secureZero(u8, &derived_early_buf);
            crypto.secureZero(u8, &hs_sec_buf);
            crypto.secureZero(u8, &c_hs_buf);
            crypto.secureZero(u8, &s_hs_buf);
            crypto.secureZero(u8, &derived_hs_buf);
            crypto.secureZero(u8, &master_buf);
        }

        const early_sec = hkdfExtract(chosen_suite, zeros[0..dlen], zeros[0..dlen], &early_buf);
        const derived_early = deriveSecret(chosen_suite, &derived_early_buf, early_sec, "derived", empty_d);
        const hs_sec = hkdfExtract(chosen_suite, derived_early, &ss, &hs_sec_buf);
        const ch_sh_d = self.transcript.peek(&digest_buf);
        const c_hs_sec = deriveSecret(chosen_suite, &c_hs_buf, hs_sec, "c hs traffic", ch_sh_d);
        const s_hs_sec = deriveSecret(chosen_suite, &s_hs_buf, hs_sec, "s hs traffic", ch_sh_d);
        var server_hs = TrafficCipher.fromTrafficSecret(chosen_suite, s_hs_sec);

        defer server_hs.zeroize();

        var client_hs = TrafficCipher.fromTrafficSecret(chosen_suite, c_hs_sec);

        defer client_hs.zeroize();

        const enc_rec = flight[TLS_RECORD_HEADER_LEN + sh_rec_len ..];
        const dec = try server_hs.openRecord(allocator, enc_rec);

        defer allocator.free(dec.plaintext);

        if (dec.content_type != .handshake) return error.TlsUnexpectedMessage;

        const bundle = dec.plaintext;
        var bp: usize = 0;
        var got_ee = false;
        var got_cert = false;
        var got_cv = false;
        var got_fin = false;
        var server_pk: ?pqc.MlDsa65.PublicKey = null;

        while (bp + 4 <= bundle.len) {
            const htype = bundle[bp];
            const hlen = mem.readInt(u24, bundle[bp + 1 ..][0..3], .big);

            if (bp + 4 + hlen > bundle.len) return error.TlsDecodeError;

            const msg = bundle[bp .. bp + 4 + hlen];

            bp += 4 + hlen;

            if (htype == @intFromEnum(tls.HandshakeType.encrypted_extensions)) {
                self.transcript.update(msg);

                got_ee = true;
            } else if (htype == @intFromEnum(tls.HandshakeType.certificate)) {
                self.transcript.update(msg);

                if (hlen < 1 + 3 + 3 + pqc.MlDsa65.public_key_length + 2) return error.TlsDecodeError;

                const pk_slice = msg[11..][0..pqc.MlDsa65.public_key_length];
                const decoded_pk = try pqc.MlDsa65.PublicKey.fromBytes(pk_slice);

                if (expected_pk) |epk| {
                    if (!mem.eql(u8, &epk.toBytes(), &decoded_pk.toBytes())) return error.TlsAlertBadCertificate;
                }

                server_pk = decoded_pk;
                got_cert = true;
            } else if (htype == @intFromEnum(tls.HandshakeType.certificate_verify)) {
                const sig_len = mem.readInt(u16, msg[6..8], .big);

                if (sig_len != pqc.MlDsa65.signature_length or msg.len != 8 + sig_len) return error.TlsDecodeError;

                const pk = server_pk orelse return error.TlsUnexpectedMessage;
                var cv_d_buf: [MAX_DIGEST_LEN]u8 = undefined;
                const cv_d = self.transcript.peek(&cv_d_buf);
                var cv_in_buf: [64 + CERT_VERIFY_SERVER_CTX.len + MAX_DIGEST_LEN]u8 = undefined;
                const cv_in = buildCertVerifyInput(cv_d, &cv_in_buf);
                const sig = try pqc.MlDsa65.Signature.fromBytes(msg[8..][0..pqc.MlDsa65.signature_length]);

                sig.verify(cv_in, pk, &.{}) catch return error.TlsBadRecordMac;
                self.transcript.update(msg);

                got_cv = true;
            } else if (htype == @intFromEnum(tls.HandshakeType.finished)) {
                if (hlen != dlen) return error.TlsDecodeError;

                var sfin_d_buf: [MAX_DIGEST_LEN]u8 = undefined;
                const sfin_d = self.transcript.peek(&sfin_d_buf);
                var exp_buf: [MAX_DIGEST_LEN]u8 = undefined;
                const exp = computeFinishedVerifyData(chosen_suite, &exp_buf, s_hs_sec, sfin_d);

                if (!mem.eql(u8, msg[4..], exp)) return error.TlsBadRecordMac;

                self.transcript.update(msg);

                got_fin = true;
            } else {
                return error.TlsUnexpectedMessage;
            }
        }

        if (bp != bundle.len or !got_ee or !got_cert or !got_cv or !got_fin) return error.TlsDecodeError;

        const post_sfin_d = self.transcript.peek(&digest_buf);
        const derived_hs = deriveSecret(chosen_suite, &derived_hs_buf, hs_sec, "derived", empty_d);
        const master_sec = hkdfExtract(chosen_suite, derived_hs, zeros[0..dlen], &master_buf);
        var c_app_buf: [MAX_DIGEST_LEN]u8 = undefined;
        var s_app_buf: [MAX_DIGEST_LEN]u8 = undefined;

        defer {
            crypto.secureZero(u8, &c_app_buf);
            crypto.secureZero(u8, &s_app_buf);
        }

        const c_app_sec = deriveSecret(chosen_suite, &c_app_buf, master_sec, "c ap traffic", post_sfin_d);
        const s_app_sec = deriveSecret(chosen_suite, &s_app_buf, master_sec, "s ap traffic", post_sfin_d);

        self.client_app = TrafficCipher.fromTrafficSecret(chosen_suite, c_app_sec);
        self.server_app = TrafficCipher.fromTrafficSecret(chosen_suite, s_app_sec);

        var cfin_buf: [MAX_DIGEST_LEN]u8 = undefined;
        const cfin = computeFinishedVerifyData(chosen_suite, &cfin_buf, c_hs_sec, post_sfin_d);
        const cfin_msg = try allocator.alloc(u8, 4 + dlen);

        defer allocator.free(cfin_msg);

        cfin_msg[0] = @intFromEnum(tls.HandshakeType.finished);

        mem.writeInt(u24, cfin_msg[1..4], @intCast(dlen), .big);
        @memcpy(cfin_msg[4..], cfin);

        const cfin_rec = try client_hs.sealRecord(allocator, .handshake, cfin_msg);

        self.ready = true;

        return cfin_rec;
    }
    pub fn sealApplicationData(self: *TlsPqcClient, allocator: mem.Allocator, data: []const u8) ![]u8 {
        if (!self.ready) return error.TlsUnexpectedMessage;

        return self.client_app.?.sealRecord(allocator, .application_data, data);
    }
    pub fn openRecord(self: *TlsPqcClient, allocator: mem.Allocator, record: []const u8) !TrafficCipher.DecryptedRecord {
        if (!self.ready) return error.TlsUnexpectedMessage;

        const dec = try self.server_app.?.openRecord(allocator, record);

        if (dec.content_type == .handshake and dec.plaintext.len == 5 and dec.plaintext[0] == @intFromEnum(tls.HandshakeType.key_update)) {
            self.server_app.?.ratchetKeyUpdate();
        }

        return dec;
    }
    pub fn buildKeyUpdate(self: *TlsPqcClient, allocator: mem.Allocator, request_peer_update: bool) ![]u8 {
        if (!self.ready) return error.TlsUnexpectedMessage;

        const msg = [_]u8{
            @intFromEnum(tls.HandshakeType.key_update),
            0x00,
            0x00,
            0x01,
            if (request_peer_update) 0x01 else 0x00,
        };

        const rec = try self.client_app.?.sealRecord(allocator, .handshake, &msg);

        self.client_app.?.ratchetKeyUpdate();

        return rec;
    }
};

const CaptureSink = struct {
    status_code: u16 = 200,
    status_text: []const u8 = "OK",
    body: []u8 = &.{},
    gpa: mem.Allocator,
    has_response: bool = false,
    fn send(raw_ctx: ?*anyopaque, status_code: u16, status_text: []const u8, body: []const u8) anyerror!void {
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

pub const TlsContext = struct {
    http_cfg: http1.Http1Config,
    io: std.Io,
    preferred_suite: TlsCipherSuite,
    id_kp: *const pqc.MlDsa65.KeyPair,
};

pub const TlsPqcHandler = struct {
    pub const Context = TlsContext;

    pub const ConnState = struct {
        session: ServerSession = .{},
        rx_buf: std.ArrayList(u8) = .empty,
        plain_rx: std.ArrayList(u8) = .empty,
    };

    pub fn onAccept(_: Context, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }

    pub fn onClose(_: Context, gpa: std.mem.Allocator, _: *pool.Conn, state: *ConnState) void {
        state.session.zeroize();
        crypto.secureZero(u8, state.rx_buf.items);
        crypto.secureZero(u8, state.plain_rx.items);
        state.rx_buf.deinit(gpa);
        state.plain_rx.deinit(gpa);

        state.* = .{};
    }
    pub fn onWrite(
        _: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        _: *ConnState,
        bytes_written: usize,
        _: *pool.WorkerScratch,
    ) types.WriteAction {
        conn.advanceWrite(gpa, bytes_written);

        if (conn.hasPendingWrite()) return .continue_write;
        if (conn.close_after_write or conn.peer_eof) return .close_now;

        return .need_read;
    }

    pub fn onRead(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        bytes_read: usize,
        scratch: *pool.WorkerScratch,
        is_fixed_buf: bool,
    ) types.ReadAction {
        _ = is_fixed_buf;

        if (bytes_read == 0) {
            conn.peer_eof = true;

            if (conn.hasPendingWrite()) return .send_ready;

            return .close_now;
        }

        const start = conn.read_len;

        state.rx_buf.appendSlice(gpa, conn.read_buf[start..][0..bytes_read]) catch {
            conn.close_after_write = true;

            return .close_now;
        };

        conn.read_len = 0;

        if (state.rx_buf.items.len > 128 * 1024) {
            http1.queueRawBytes(conn, gpa, &FATAL_UNEXPECTED_MESSAGE, &.{}) catch {};

            conn.close_after_write = true;

            return .send_ready;
        }

        processTlsStream(ctx, gpa, conn, state, scratch);

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write or conn.peer_eof) return .close_now;

        return .need_more_read;
    }
    fn processTlsStream(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        while (state.rx_buf.items.len >= TLS_RECORD_HEADER_LEN) {
            const first = state.rx_buf.items[0];
            const rec_len = mem.readInt(u16, state.rx_buf.items[3..5], .big);

            if (state.session.stage == .await_client_hello) {
                if (first != @intFromEnum(tls.ContentType.handshake)) {
                    http1.queueRawBytes(conn, gpa, &FATAL_UNEXPECTED_MESSAGE, &.{}) catch {};

                    conn.close_after_write = true;

                    state.rx_buf.clearRetainingCapacity();

                    return;
                }

                if (state.rx_buf.items.len < TLS_RECORD_HEADER_LEN + rec_len) return;

                const rec = state.rx_buf.items[0 .. TLS_RECORD_HEADER_LEN + rec_len];

                const flight = state.session.onClientHelloRecord(gpa, ctx.io, rec, ctx.preferred_suite, ctx.id_kp) catch {
                    http1.queueRawBytes(conn, gpa, &FATAL_HANDSHAKE_FAILURE, &.{}) catch {};

                    conn.close_after_write = true;

                    state.rx_buf.clearRetainingCapacity();

                    return;
                };

                defer gpa.free(flight);

                http1.queueRawBytes(conn, gpa, flight, &.{}) catch {
                    conn.close_after_write = true;

                    return;
                };

                consumePrefix(&state.rx_buf, TLS_RECORD_HEADER_LEN + rec_len);

                continue;
            }

            if (first == @intFromEnum(tls.ContentType.change_cipher_spec)) {
                if (state.rx_buf.items.len < TLS_RECORD_HEADER_LEN + rec_len) return;

                consumePrefix(&state.rx_buf, TLS_RECORD_HEADER_LEN + rec_len);

                continue;
            }

            if (first != @intFromEnum(tls.ContentType.application_data)) {
                http1.queueRawBytes(conn, gpa, &FATAL_UNEXPECTED_MESSAGE, &.{}) catch {};

                conn.close_after_write = true;

                state.rx_buf.clearRetainingCapacity();

                return;
            }

            if (state.rx_buf.items.len < TLS_RECORD_HEADER_LEN + rec_len) return;

            const rec = state.rx_buf.items[0 .. TLS_RECORD_HEADER_LEN + rec_len];

            const ev = state.session.onEncryptedRecord(gpa, rec) catch |err| {
                const alert = if (err == error.TlsBadRecordMac) &FATAL_BAD_RECORD_MAC else &FATAL_UNEXPECTED_MESSAGE;

                http1.queueRawBytes(conn, gpa, alert, &.{}) catch {};

                conn.close_after_write = true;

                state.rx_buf.clearRetainingCapacity();

                return;
            };

            consumePrefix(&state.rx_buf, TLS_RECORD_HEADER_LEN + rec_len);

            switch (ev) {
                .none, .established => {},
                .close_notify => {
                    const cn = state.session.sealCloseNotify(gpa) catch {
                        conn.close_after_write = true;

                        return;
                    };

                    defer gpa.free(cn);
                    http1.queueRawBytes(conn, gpa, cn, &.{}) catch {};

                    conn.close_after_write = true;

                    return;
                },
                .key_update_reply => |reply| {
                    defer gpa.free(reply);

                    http1.queueRawBytes(conn, gpa, reply, &.{}) catch {
                        conn.close_after_write = true;

                        return;
                    };
                },
                .application_data => |pt| {
                    defer gpa.free(pt);

                    state.plain_rx.appendSlice(gpa, pt) catch {
                        conn.close_after_write = true;

                        return;
                    };

                    dispatchDecryptedHttp(ctx, gpa, conn, state, scratch);
                },
            }
        }
    }
    fn dispatchDecryptedHttp(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        while (state.plain_rx.items.len > 0) {
            const head = parse.parseHead(state.plain_rx.items, ctx.http_cfg.max_header_bytes) catch |err| {
                if (err == error.Incomplete) return;

                conn.close_after_write = true;

                return;
            };

            const cl = head.content_length orelse 0;

            if (head.chunked or cl > ctx.http_cfg.max_body_bytes) {
                conn.close_after_write = true;

                return;
            }

            const head_end = head.head_end;
            const total_len = head_end + cl;

            if (state.plain_rx.items.len < total_len) return;

            const body = state.plain_rx.items[head_end..total_len];

            const req = http1.HttpRequest{
                .method = head.method,
                .target = head.target,
                .path = head.path,
                .query = head.query,
                .raw_head = head.raw_head,
                .body = body,
                .socket_handle = conn.os_handle,
                .keep_alive = head.keep_alive,
            };

            var dummy_conn = pool.Conn{};
            var capture = CaptureSink{ .gpa = gpa };

            defer capture.deinit();

            var inner_res = http1.HttpResponse{
                .conn = &dummy_conn,
                .gpa = gpa,
                .scratch = scratch,
                .keep_alive = head.keep_alive,
                .is_head = (head.method == .HEAD),
                .datagram_sink = CaptureSink.send,
                .datagram_ctx = &capture,
            };

            ctx.http_cfg.dispatch(ctx.http_cfg.user_ctx, scratch.allocator(), &req, &inner_res) catch {
                conn.close_after_write = true;

                consumePrefix(&state.plain_rx, total_len);

                return;
            };

            const status_code: u16 = if (capture.has_response) capture.status_code else 200;
            const status_text: []const u8 = if (capture.has_response) capture.status_text else "OK";
            const resp_body: []const u8 = if (capture.has_response and head.method != .HEAD) capture.body else &.{};
            const close_line = if (!head.keep_alive or dummy_conn.close_after_write) "connection: close\r\n" else "";

            const http_wire = std.fmt.allocPrint(
                gpa,
                "HTTP/1.1 {d} {s}\r\n{s}content-length: {d}\r\n\r\n{s}",
                .{ status_code, status_text, close_line, resp_body.len, resp_body },
            ) catch {
                conn.close_after_write = true;

                return;
            };

            defer gpa.free(http_wire);

            var off: usize = 0;

            while (off < http_wire.len or off == 0) {
                const chunk_len = @min(http_wire.len - off, TLS_MAX_PLAINTEXT_LEN);

                const rec = state.session.sealApplicationData(gpa, http_wire[off..][0..chunk_len]) catch {
                    conn.close_after_write = true;

                    return;
                };

                defer gpa.free(rec);

                http1.queueRawBytes(conn, gpa, rec, &.{}) catch {
                    conn.close_after_write = true;

                    return;
                };

                off += chunk_len;

                if (http_wire.len == 0) break;
            }

            if (!head.keep_alive or dummy_conn.close_after_write) {
                conn.close_after_write = true;
            }

            consumePrefix(&state.plain_rx, total_len);
        }
    }
};

fn consumePrefix(list: *std.ArrayList(u8), count: usize) void {
    if (count >= list.items.len) {
        crypto.secureZero(u8, list.items);
        list.clearRetainingCapacity();

        return;
    }

    const rem = list.items.len - count;

    mem.copyForwards(u8, list.items[0..rem], list.items[count..]);

    list.items.len = rem;
}

pub fn serveTlsHttp(
    gpa: mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
    tls_cfg: TlsServerConfig,
) !void {
    var owned_kp: ?pqc.MlDsa65.KeyPair = if (tls_cfg.mldsa65_kp == null)
        pqc.MlDsa65.KeyPair.generate(tls_cfg.io)
    else
        null;

    defer if (owned_kp) |*kp| kp.zeroize();

    const kp_ptr: *const pqc.MlDsa65.KeyPair = if (tls_cfg.mldsa65_kp) |*ext_kp|
        ext_kp
    else
        &(owned_kp.?);

    return reactor.Reactor(TlsPqcHandler).serve(gpa, listen_cfg, .{
        .http_cfg = http_cfg,
        .io = tls_cfg.io,
        .preferred_suite = tls_cfg.preferred_suite,
        .id_kp = kp_ptr,
    });
}
