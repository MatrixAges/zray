const std = @import("std");
const crypto = std.crypto;
const mem = std.mem;
const X25519 = crypto.dh.X25519;
const ml_kem = crypto.kem.ml_kem;
const hybrid_kem = crypto.kem.hybrid;
const mldsa = crypto.sign.mldsa;
const hkdf = crypto.kdf.hkdf;
const Aegis256 = crypto.aead.aegis.Aegis256;
const Aes256Gcm = crypto.aead.aes_gcm.Aes256Gcm;

pub const SecurityMode = enum(u8) {
    none = 0,
    pqc_envelope = 1,
    tls_pqc_hybrid = 2,
};

pub const KemAlgorithm = enum(u8) {
    x25519_mlkem768 = 1,
    x25519_mlkem1024 = 2,
};

pub const SignatureAlgorithm = enum(u8) {
    mldsa65 = 1,
    mldsa87 = 2,
};

pub const CipherSuite = enum(u8) {
    aegis256 = 1,
    aes256_gcm = 2,
};

pub const Role = enum(u8) {
    client = 0,
    server = 1,
};

pub const TAG_LEN: usize = 16;
pub const SHARED_SECRET_LEN: usize = 32;
pub const TLS_X25519MLKEM768_GROUP: u16 = 0x11EC;

pub fn isEnabled(comptime mode: SecurityMode) bool {
    return mode != .none;
}

const X25519Group = struct {
    pub const seed_length = 32;
    pub const element_length = 32;
    pub const scalar_length = 32;

    pub fn randomScalar(seed: *const [seed_length]u8) ![scalar_length]u8 {
        return seed.*;
    }

    pub fn mulBase(scalar: [scalar_length]u8) ![element_length]u8 {
        return X25519.recoverPublicKey(scalar);
    }

    pub fn mul(point: [element_length]u8, scalar: [scalar_length]u8) ![scalar_length]u8 {
        return X25519.scalarmult(scalar, point);
    }

    pub fn elementToSharedSecret(ss: [scalar_length]u8) [scalar_length]u8 {
        return ss;
    }

    pub fn encodePoint(p: [element_length]u8) [element_length]u8 {
        return p;
    }

    pub fn decodePoint(bytes: *const [element_length]u8) ![element_length]u8 {
        return bytes.*;
    }
};

const MlKem1024X25519Inner = hybrid_kem.HybridKem(.{
    .name = "MLKEM1024-X25519",
    .label = "MLKEM1024-X25519",
    .PqKem = ml_kem.MLKem1024,
    .Group = X25519Group,
    .Nseed = 32,
    .Nek = ml_kem.MLKem1024.PublicKey.encoded_length + X25519Group.element_length,
    .Ndk = 32,
    .Nct = ml_kem.MLKem1024.ciphertext_length + X25519Group.element_length,
    .Nss = SHARED_SECRET_LEN,
});

pub fn HybridKem(comptime alg: KemAlgorithm) type {
    const Inner = switch (alg) {
        .x25519_mlkem768 => hybrid_kem.MlKem768X25519,
        .x25519_mlkem1024 => MlKem1024X25519Inner,
    };

    return struct {
        pub const algorithm = alg;
        pub const public_key_length: usize = Inner.PublicKey.encoded_length;
        pub const secret_key_length: usize = Inner.SecretKey.encoded_length;
        pub const ciphertext_length: usize = Inner.EncapsulatedSecret.ciphertext_length;
        pub const shared_secret_length: usize = Inner.EncapsulatedSecret.shared_length;
        pub const seed_length: usize = Inner.SecretKey.encoded_length;
        pub const encaps_seed_length: usize = Inner.encaps_seed_length;
        pub const Encapsulation = struct {
            shared_secret: [shared_secret_length]u8,
            ciphertext: [ciphertext_length]u8,
        };
        pub const PublicKey = struct {
            inner: Inner.PublicKey,
            pub fn fromBytes(buf: *const [public_key_length]u8) PublicKey {
                return .{ .inner = Inner.PublicKey.fromBytes(buf) };
            }
            pub fn toBytes(self: PublicKey) [public_key_length]u8 {
                return self.inner.toBytes();
            }
            pub fn encapsulate(self: PublicKey, io: std.Io) !Encapsulation {
                const res = try self.inner.encaps(io);

                return .{
                    .shared_secret = res.shared_secret,
                    .ciphertext = res.ciphertext,
                };
            }

            pub fn encapsulateDeterministic(self: PublicKey, seed: *const [encaps_seed_length]u8) !Encapsulation {
                const res = try self.inner.encapsDeterministic(seed);

                return .{
                    .shared_secret = res.shared_secret,
                    .ciphertext = res.ciphertext,
                };
            }
        };
        pub const SecretKey = struct {
            inner: Inner.SecretKey,
            pub fn fromBytes(buf: *const [secret_key_length]u8) SecretKey {
                return .{ .inner = Inner.SecretKey.fromBytes(buf) };
            }
            pub fn toBytes(self: SecretKey) [secret_key_length]u8 {
                return self.inner.toBytes();
            }
            pub fn decapsulate(self: SecretKey, ct: *const [ciphertext_length]u8) ![shared_secret_length]u8 {
                return self.inner.decaps(ct);
            }
            pub fn zeroize(self: *SecretKey) void {
                crypto.secureZero(u8, &self.inner.seed);
            }
        };
        pub const KeyPair = struct {
            public_key: PublicKey,
            secret_key: SecretKey,
            pub fn generate(io: std.Io) !KeyPair {
                const kp = try Inner.KeyPair.generate(io);

                return .{
                    .public_key = .{ .inner = kp.public_key },
                    .secret_key = .{ .inner = kp.secret_key },
                };
            }
            pub fn generateDeterministic(seed: [seed_length]u8) !KeyPair {
                const kp = try Inner.KeyPair.generateDeterministic(seed);

                return .{
                    .public_key = .{ .inner = kp.public_key },
                    .secret_key = .{ .inner = kp.secret_key },
                };
            }

            pub fn zeroize(self: *KeyPair) void {
                self.secret_key.zeroize();
            }
        };
    };
}

pub const X25519MlKem768 = HybridKem(.x25519_mlkem768);
pub const X25519MlKem1024 = HybridKem(.x25519_mlkem1024);

/// Standard TLS 1.3 `X25519MLKEM768` (group `0x11EC`, draft-ietf-tls-ecdhe-mlkem)
/// raw concatenation key share helper:
/// - Client key share = `ML-KEM-768 ek (1184B) || X25519 pk (32B)` = 1216B
/// - Server key share = `ML-KEM-768 ct (1088B) || X25519 pk (32B)` = 1120B
/// - Shared secret = `ss_mlkem768 (32B) || ss_x25519 (32B)` = 64B
pub const TlsX25519MlKem768 = struct {
    const PqKem = ml_kem.MLKem768;
    pub const group_id: u16 = TLS_X25519MLKEM768_GROUP;
    pub const client_share_length: usize = PqKem.PublicKey.encoded_length + X25519.public_length;
    pub const server_share_length: usize = PqKem.ciphertext_length + X25519.public_length;
    pub const shared_secret_length: usize = PqKem.shared_length + X25519.shared_length;
    pub const ServerEncapsulation = struct {
        server_share: [server_share_length]u8,
        shared_secret: [shared_secret_length]u8,
    };
    pub const ClientKeyPair = struct {
        pq_kp: PqKem.KeyPair,
        x25519_kp: X25519.KeyPair,
        client_share: [client_share_length]u8,
        pub fn generate(io: std.Io) ClientKeyPair {
            const pq_kp = PqKem.KeyPair.generate(io);
            const x25519_kp = X25519.KeyPair.generate(io);
            var share: [client_share_length]u8 = undefined;
            const pq_ek = pq_kp.public_key.toBytes();

            @memcpy(share[0..PqKem.PublicKey.encoded_length], &pq_ek);
            @memcpy(share[PqKem.PublicKey.encoded_length..], &x25519_kp.public_key);

            return .{
                .pq_kp = pq_kp,
                .x25519_kp = x25519_kp,
                .client_share = share,
            };
        }
        pub fn decapsulate(self: *const ClientKeyPair, server_share: *const [server_share_length]u8) ![shared_secret_length]u8 {
            const pq_ct = server_share[0..PqKem.ciphertext_length];
            const peer_x25519_pk = server_share[PqKem.ciphertext_length..][0..X25519.public_length].*;
            const ss_pq = try self.pq_kp.secret_key.decaps(pq_ct);
            const ss_x25519 = try X25519.scalarmult(self.x25519_kp.secret_key, peer_x25519_pk);
            var out: [shared_secret_length]u8 = undefined;

            @memcpy(out[0..PqKem.shared_length], &ss_pq);
            @memcpy(out[PqKem.shared_length..], &ss_x25519);

            return out;
        }
        pub fn zeroize(self: *ClientKeyPair) void {
            crypto.secureZero(u8, &self.x25519_kp.secret_key);
            crypto.secureZero(u8, &self.pq_kp.secret_key.z);
            crypto.secureZero(u8, mem.asBytes(&self.pq_kp.secret_key.sk.sh));
        }
    };
    pub fn encapsulate(io: std.Io, client_share: *const [client_share_length]u8) !ServerEncapsulation {
        const pq_pk_bytes = client_share[0..PqKem.PublicKey.encoded_length];
        const peer_x25519_pk = client_share[PqKem.PublicKey.encoded_length..][0..X25519.public_length].*;
        const pq_pk = try PqKem.PublicKey.fromBytes(pq_pk_bytes);
        const pq_enc = pq_pk.encaps(io);
        var eph_kp = X25519.KeyPair.generate(io);

        defer crypto.secureZero(u8, &eph_kp.secret_key);

        const ss_x25519 = try X25519.scalarmult(eph_kp.secret_key, peer_x25519_pk);
        var res: ServerEncapsulation = undefined;

        @memcpy(res.server_share[0..PqKem.ciphertext_length], &pq_enc.ciphertext);
        @memcpy(res.server_share[PqKem.ciphertext_length..], &eph_kp.public_key);
        @memcpy(res.shared_secret[0..PqKem.shared_length], &pq_enc.shared_secret);
        @memcpy(res.shared_secret[PqKem.shared_length..], &ss_x25519);

        return res;
    }
};

pub fn IdentitySigner(comptime alg: SignatureAlgorithm) type {
    const Inner = switch (alg) {
        .mldsa65 => mldsa.MLDSA65,
        .mldsa87 => mldsa.MLDSA87,
    };

    return struct {
        pub const algorithm = alg;
        pub const public_key_length: usize = Inner.PublicKey.encoded_length;
        pub const secret_key_length: usize = Inner.SecretKey.encoded_length;
        pub const signature_length: usize = Inner.Signature.encoded_length;
        pub const seed_length: usize = Inner.KeyPair.seed_length;
        pub const noise_length: usize = Inner.noise_length;
        pub const PublicKey = struct {
            inner: Inner.PublicKey,
            pub fn fromBytes(buf: *const [public_key_length]u8) !PublicKey {
                return .{ .inner = try Inner.PublicKey.fromBytes(buf.*) };
            }
            pub fn toBytes(self: PublicKey) [public_key_length]u8 {
                return self.inner.toBytes();
            }
        };
        pub const Signature = struct {
            inner: Inner.Signature,
            pub fn fromBytes(buf: *const [signature_length]u8) !Signature {
                return .{ .inner = try Inner.Signature.fromBytes(buf.*) };
            }
            pub fn toBytes(self: Signature) [signature_length]u8 {
                return self.inner.toBytes();
            }
            pub fn verify(self: Signature, msg: []const u8, pk: PublicKey, context: []const u8) !void {
                return self.inner.verifyWithContext(msg, pk.inner, context);
            }
        };
        pub const KeyPair = struct {
            public_key: PublicKey,
            inner: Inner.KeyPair,
            pub fn generate(io: std.Io) KeyPair {
                const kp = Inner.KeyPair.generate(io);

                return .{
                    .public_key = .{ .inner = kp.public_key },
                    .inner = kp,
                };
            }
            pub fn generateDeterministic(seed: [seed_length]u8) !KeyPair {
                const kp = try Inner.KeyPair.generateDeterministic(seed);

                return .{
                    .public_key = .{ .inner = kp.public_key },
                    .inner = kp,
                };
            }
            pub fn sign(self: *const KeyPair, io: std.Io, msg: []const u8, context: []const u8) !Signature {
                var noise: [noise_length]u8 = undefined;

                io.random(&noise);
                defer crypto.secureZero(u8, &noise);

                return .{ .inner = try self.inner.signWithContext(msg, noise, context) };
            }
            pub fn signDeterministic(self: *const KeyPair, msg: []const u8, context: []const u8) !Signature {
                return .{ .inner = try self.inner.signWithContext(msg, null, context) };
            }
            pub fn zeroize(self: *KeyPair) void {
                crypto.secureZero(u8, &self.inner.secret_key.key);
                crypto.secureZero(u8, mem.asBytes(&self.inner.secret_key.s1));
                crypto.secureZero(u8, mem.asBytes(&self.inner.secret_key.s2));
                crypto.secureZero(u8, mem.asBytes(&self.inner.secret_key.s1_hat));
                crypto.secureZero(u8, mem.asBytes(&self.inner.secret_key.s2_hat));
            }
        };
    };
}

pub const MlDsa65 = IdentitySigner(.mldsa65);
pub const MlDsa87 = IdentitySigner(.mldsa87);

pub const KeyScheduleError = error{
    AuthenticationFailed,
    SequenceExhausted,
    ReplayDetected,
    RekeyRequired,
    InvalidEpoch,
};

/// 64-packet sliding anti-replay window for unordered datagrams (UDP/KCP/QUIC).
pub const ReplayWindow = struct {
    highest: u64 = 0,
    bitmap: u64 = 0,
    initialized: bool = false,
    pub fn check(self: *const ReplayWindow, seq: u64) KeyScheduleError!void {
        if (!self.initialized) return;
        if (seq > self.highest) return;

        const diff = self.highest - seq;

        if (diff >= 64) return error.ReplayDetected;

        const mask: u64 = @as(u64, 1) << @intCast(diff);

        if ((self.bitmap & mask) != 0) return error.ReplayDetected;
    }
    pub fn accept(self: *ReplayWindow, seq: u64) void {
        if (!self.initialized) {
            self.highest = seq;
            self.bitmap = 1;
            self.initialized = true;

            return;
        }

        if (seq > self.highest) {
            const shift = seq - self.highest;

            self.bitmap = if (shift >= 64) 1 else (self.bitmap << @intCast(shift)) | 1;
            self.highest = seq;

            return;
        }

        const diff = self.highest - seq;

        if (diff < 64) {
            self.bitmap |= @as(u64, 1) << @intCast(diff);
        }
    }

    pub fn reset(self: *ReplayWindow) void {
        self.highest = 0;
        self.bitmap = 0;
        self.initialized = false;
    }
};

pub const SealMeta = struct {
    epoch: u16,
    seq: u64,
    tag: [TAG_LEN]u8,
};

pub const SessionKeys = struct {
    cipher: CipherSuite,
    epoch: u16 = 0,
    root_secret: [32]u8,
    tx_key: [32]u8,
    rx_key: [32]u8,
    tx_iv: [32]u8,
    rx_iv: [32]u8,
    tx_seq: u64 = 0,
    rx_seq: u64 = 0,
    tx_bytes: u64 = 0,
    rekey_max_bytes: u64 = 1 << 30,
    rekey_max_msgs: u64 = 1 << 24,
    replay_window: ReplayWindow = .{},
    const Hkdf = hkdf.HkdfSha256;

    pub fn derive(
        role: Role,
        cipher: CipherSuite,
        shared_secret: []const u8,
        transcript_hash: *const [32]u8,
    ) SessionKeys {
        var prk = Hkdf.extract(transcript_hash, shared_secret);

        defer crypto.secureZero(u8, &prk);

        return deriveFromPrk(role, cipher, 0, &prk);
    }
    fn deriveFromPrk(role: Role, cipher: CipherSuite, epoch: u16, prk: *const [Hkdf.prk_length]u8) SessionKeys {
        var c2s_key: [32]u8 = undefined;
        var s2c_key: [32]u8 = undefined;
        var c2s_iv: [32]u8 = undefined;
        var s2c_iv: [32]u8 = undefined;
        var root_secret: [32]u8 = undefined;

        Hkdf.expand(&c2s_key, "zray-pqc-v1-c2s-key", prk.*);
        Hkdf.expand(&s2c_key, "zray-pqc-v1-s2c-key", prk.*);
        Hkdf.expand(&c2s_iv, "zray-pqc-v1-c2s-iv", prk.*);
        Hkdf.expand(&s2c_iv, "zray-pqc-v1-s2c-iv", prk.*);
        Hkdf.expand(&root_secret, "zray-pqc-v1-root", prk.*);

        const is_client = (role == .client);

        const res = SessionKeys{
            .cipher = cipher,
            .epoch = epoch,
            .root_secret = root_secret,
            .tx_key = if (is_client) c2s_key else s2c_key,
            .rx_key = if (is_client) s2c_key else c2s_key,
            .tx_iv = if (is_client) c2s_iv else s2c_iv,
            .rx_iv = if (is_client) s2c_iv else c2s_iv,
        };

        crypto.secureZero(u8, &c2s_key);
        crypto.secureZero(u8, &s2c_key);
        crypto.secureZero(u8, &c2s_iv);
        crypto.secureZero(u8, &s2c_iv);
        crypto.secureZero(u8, &root_secret);

        return res;
    }
    pub fn needsRekey(self: *const SessionKeys) bool {
        return self.tx_bytes >= self.rekey_max_bytes or self.tx_seq >= self.rekey_max_msgs;
    }
    pub fn rekey(self: *SessionKeys, role: Role, extra_entropy: []const u8) void {
        const next_epoch = self.epoch +% 1;
        var salt: [34]u8 = undefined;
        salt[0..32].* = self.root_secret;

        mem.writeInt(u16, salt[32..34], next_epoch, .little);
        defer crypto.secureZero(u8, &salt);

        var prk = Hkdf.extract(&salt, extra_entropy);

        defer crypto.secureZero(u8, &prk);

        const saved_max_bytes = self.rekey_max_bytes;
        const saved_max_msgs = self.rekey_max_msgs;

        self.zeroize();

        self.* = deriveFromPrk(role, self.cipher, next_epoch, &prk);
        self.rekey_max_bytes = saved_max_bytes;
        self.rekey_max_msgs = saved_max_msgs;
    }
    fn deriveNonce32(base_iv: *const [32]u8, seq: u64) [32]u8 {
        var nonce = base_iv.*;
        var seq_bytes: [8]u8 = undefined;

        mem.writeInt(u64, &seq_bytes, seq, .little);

        for (nonce[24..32], seq_bytes) |*dst, s| dst.* ^= s;

        return nonce;
    }
    fn deriveNonce12(base_iv: *const [32]u8, seq: u64) [12]u8 {
        var nonce = base_iv[0..12].*;
        var seq_bytes: [8]u8 = undefined;

        mem.writeInt(u64, &seq_bytes, seq, .little);

        for (nonce[4..12], seq_bytes) |*dst, s| dst.* ^= s;

        return nonce;
    }
    /// Zero-copy in-place encryption + 16-byte authentication tag generation.
    pub fn sealInPlace(self: *SessionKeys, payload: []u8, ad: []const u8) KeyScheduleError!SealMeta {
        const seq = self.tx_seq;

        if (seq == std.math.maxInt(u64)) return error.SequenceExhausted;

        var tag: [TAG_LEN]u8 = undefined;

        switch (self.cipher) {
            .aegis256 => {
                const nonce = deriveNonce32(&self.tx_iv, seq);

                Aegis256.encrypt(payload, &tag, payload, ad, nonce, self.tx_key);
            },
            .aes256_gcm => {
                const nonce = deriveNonce12(&self.tx_iv, seq);

                Aes256Gcm.encrypt(payload, &tag, payload, ad, nonce, self.tx_key);
            },
        }

        self.tx_seq = seq + 1;
        self.tx_bytes +|= payload.len;

        return .{
            .epoch = self.epoch,
            .seq = seq,
            .tag = tag,
        };
    }

    /// Zero-copy in-place AEAD verification + decryption.
    /// Zeroizes `payload` and preserves sequence/replay state if tag verification fails.
    pub fn openInPlace(
        self: *SessionKeys,
        payload: []u8,
        ad: []const u8,
        seq: u64,
        tag: [TAG_LEN]u8,
        ordered: bool,
    ) KeyScheduleError!void {
        if (ordered) {
            if (seq != self.rx_seq) return error.ReplayDetected;
        } else {
            try self.replay_window.check(seq);
        }

        const decrypt_res = switch (self.cipher) {
            .aegis256 => blk: {
                const nonce = deriveNonce32(&self.rx_iv, seq);

                break :blk Aegis256.decrypt(payload, payload, tag, ad, nonce, self.rx_key);
            },
            .aes256_gcm => blk: {
                const nonce = deriveNonce12(&self.rx_iv, seq);

                break :blk Aes256Gcm.decrypt(payload, payload, tag, ad, nonce, self.rx_key);
            },
        };

        decrypt_res catch {
            crypto.secureZero(u8, payload);

            return error.AuthenticationFailed;
        };

        if (ordered) {
            self.rx_seq +|= 1;
        } else {
            self.replay_window.accept(seq);
        }
    }

    pub fn zeroize(self: *SessionKeys) void {
        crypto.secureZero(u8, &self.root_secret);
        crypto.secureZero(u8, &self.tx_key);
        crypto.secureZero(u8, &self.rx_key);
        crypto.secureZero(u8, &self.tx_iv);
        crypto.secureZero(u8, &self.rx_iv);

        self.tx_seq = 0;
        self.rx_seq = 0;
        self.tx_bytes = 0;

        self.replay_window.reset();
    }
};

/// Comptime-gated session state: 0 bytes when `mode == .none`.
pub fn OptionalSession(comptime mode: SecurityMode) type {
    return if (comptime isEnabled(mode)) SessionKeys else void;
}
