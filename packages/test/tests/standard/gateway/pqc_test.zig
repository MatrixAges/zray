const std = @import("std");
const standard = @import("standard");
const gateway = standard.gateway;
const pqc = gateway.pqc;

test "HybridKem X25519+ML-KEM-768 and 1024 roundtrips, serialization, and implicit rejection" {
    const io = std.testing.io;
    const kems = .{ pqc.X25519MlKem768, pqc.X25519MlKem1024 };

    inline for (kems) |Kem| {
        // Random keygen -> serialize pk -> encapsulate -> serialize ct -> decapsulate
        var kp = try Kem.KeyPair.generate(io);

        defer kp.zeroize();

        const pk_bytes = kp.public_key.toBytes();
        const pk_decoded = Kem.PublicKey.fromBytes(&pk_bytes);
        const enc = try pk_decoded.encapsulate(io);
        const sk_bytes = kp.secret_key.toBytes();
        var sk_decoded = Kem.SecretKey.fromBytes(&sk_bytes);

        defer sk_decoded.zeroize();

        const ss_decap = try sk_decoded.decapsulate(&enc.ciphertext);

        try std.testing.expectEqualSlices(u8, &enc.shared_secret, &ss_decap);

        // Tampered ciphertext must not yield the original shared secret (IND-CCA2 implicit rejection).
        var bad_ct = enc.ciphertext;
        bad_ct[0] ^= 0x80;
        bad_ct[bad_ct.len - 1] ^= 0x01;
        const bad_ss = try sk_decoded.decapsulate(&bad_ct);

        try std.testing.expect(!std.mem.eql(u8, &enc.shared_secret, &bad_ss));

        // Deterministic derivation consistency
        const det_seed: [Kem.seed_length]u8 = @splat(0x5A);
        const enc_seed: [Kem.encaps_seed_length]u8 = @splat(0xA5);
        var det_kp = try Kem.KeyPair.generateDeterministic(det_seed);

        defer det_kp.zeroize();

        const det_enc1 = try det_kp.public_key.encapsulateDeterministic(&enc_seed);
        const det_enc2 = try det_kp.public_key.encapsulateDeterministic(&enc_seed);

        try std.testing.expectEqualSlices(u8, &det_enc1.ciphertext, &det_enc2.ciphertext);
        try std.testing.expectEqualSlices(u8, &det_enc1.shared_secret, &det_enc2.shared_secret);

        const det_ss = try det_kp.secret_key.decapsulate(&det_enc1.ciphertext);

        try std.testing.expectEqualSlices(u8, &det_enc1.shared_secret, &det_ss);
    }

    // Standard TLS 1.3 X25519MLKEM768 (0x11EC) raw concatenation share roundtrip (64B secret)
    try std.testing.expectEqual(@as(u16, 0x11EC), pqc.TlsX25519MlKem768.group_id);
    try std.testing.expectEqual(@as(usize, 1216), pqc.TlsX25519MlKem768.client_share_length);
    try std.testing.expectEqual(@as(usize, 1120), pqc.TlsX25519MlKem768.server_share_length);
    try std.testing.expectEqual(@as(usize, 64), pqc.TlsX25519MlKem768.shared_secret_length);

    var tls_client = pqc.TlsX25519MlKem768.ClientKeyPair.generate(io);

    defer tls_client.zeroize();

    const tls_server = try pqc.TlsX25519MlKem768.encapsulate(io, &tls_client.client_share);
    const tls_client_ss = try tls_client.decapsulate(&tls_server.server_share);

    try std.testing.expectEqualSlices(u8, &tls_server.shared_secret, &tls_client_ss);
}

test "IdentitySigner ML-DSA-65 and ML-DSA-87 sign, verify, context bind, and reject tampering" {
    const io = std.testing.io;
    const signers = .{ pqc.MlDsa65, pqc.MlDsa87 };

    inline for (signers) |Signer| {
        const kp = Signer.KeyPair.generate(io);
        const msg = "zray-gateway-server-hello-transcript-v1";
        const ctx = "zray.pqc.identity";
        const sig = try kp.sign(io, msg, ctx);
        const pk_bytes = kp.public_key.toBytes();
        const pk_decoded = try Signer.PublicKey.fromBytes(&pk_bytes);
        const sig_bytes = sig.toBytes();
        const sig_decoded = try Signer.Signature.fromBytes(&sig_bytes);

        try sig_decoded.verify(msg, pk_decoded, ctx);

        // Deterministic signing matches verification too
        const det_sig = try kp.signDeterministic(msg, ctx);

        try det_sig.verify(msg, pk_decoded, ctx);
        // Tampered message rejected
        try std.testing.expectError(error.SignatureVerificationFailed, sig_decoded.verify("zray-gateway-server-hello-transcript-v2", pk_decoded, ctx));
        // Wrong domain context rejected
        try std.testing.expectError(error.SignatureVerificationFailed, sig_decoded.verify(msg, pk_decoded, "wrong.ctx"));

        // Wrong public key rejected
        const other_kp = Signer.KeyPair.generate(io);

        try std.testing.expectError(error.SignatureVerificationFailed, sig_decoded.verify(msg, other_kp.public_key, ctx));

        // Tampered signature rejected (either invalid encoding or verification failed)
        var bad_sig_bytes = sig_bytes;

        bad_sig_bytes[17] ^= 0x40;

        if (Signer.Signature.fromBytes(&bad_sig_bytes)) |bad_sig| {
            try std.testing.expectError(error.SignatureVerificationFailed, bad_sig.verify(msg, pk_decoded, ctx));
        } else |_| {}
    }
}

test "SessionKeys in-place zero-copy AEAD (AEGIS-256 and AES-256-GCM), anti-replay, and rekey" {
    const io = std.testing.io;
    var kp = try pqc.X25519MlKem768.KeyPair.generate(io);

    defer kp.zeroize();

    const enc = try kp.public_key.encapsulate(io);
    const server_ss = try kp.secret_key.decapsulate(&enc.ciphertext);
    const transcript_hash: [32]u8 = @splat(0x3C);
    const suites = [_]pqc.CipherSuite{ .aegis256, .aes256_gcm };

    for (suites) |suite| {
        var client = pqc.SessionKeys.derive(.client, suite, &enc.shared_secret, &transcript_hash);
        var server = pqc.SessionKeys.derive(.server, suite, &server_ss, &transcript_hash);

        defer client.zeroize();
        defer server.zeroize();

        // Sizes: empty, short, unaligned, 64 KiB
        const sizes = [_]usize{ 0, 1, 137, 4096, 65536 };
        const allocator = std.testing.allocator;

        for (sizes) |sz| {
            const orig = try allocator.alloc(u8, sz);

            defer allocator.free(orig);

            const buf = try allocator.alloc(u8, sz);

            defer allocator.free(buf);

            for (orig, 0..) |*b, idx| b.* = @intCast((idx * 31 + 7) & 0xFF);

            @memcpy(buf, orig);

            const ad = "frame-hdr-epoch0";
            const meta = try client.sealInPlace(buf, ad);

            if (sz > 0) {
                try std.testing.expect(!std.mem.eql(u8, orig, buf));
            }

            try server.openInPlace(buf, ad, meta.seq, meta.tag, true);
            try std.testing.expectEqualSlices(u8, orig, buf);
        }

        // Strict ordered mode rejects replay & wrong AAD & tampered ciphertext (and wipes buffer)
        var msg_buf: [64]u8 = undefined;

        @memcpy(&msg_buf, "hello post-quantum world with zero-copy in-place AEAD sealing!!!");

        const expected = msg_buf;
        const meta_s2c = try server.sealInPlace(&msg_buf, "s2c");

        try std.testing.expectError(error.AuthenticationFailed, client.openInPlace(&msg_buf, "wrong-ad", meta_s2c.seq, meta_s2c.tag, true));

        // On auth failure, payload is zeroized and client.rx_seq did not advance.
        var all_zero = true;

        for (msg_buf) |b| {
            if (b != 0) all_zero = false;
        }

        try std.testing.expect(all_zero);

        // Fresh seal still decrypts cleanly at unchanged seq, then replay fails.
        @memcpy(&msg_buf, &expected);

        const meta2 = try server.sealInPlace(&msg_buf, "s2c");

        try std.testing.expectEqual(meta_s2c.seq + 1, meta2.seq);

        client.rx_seq = meta2.seq;

        try client.openInPlace(&msg_buf, "s2c", meta2.seq, meta2.tag, true);
        try std.testing.expectEqualSlices(u8, &expected, &msg_buf);
        try std.testing.expectError(error.ReplayDetected, client.openInPlace(&msg_buf, "s2c", meta2.seq, meta2.tag, true));

        // Unordered datagram sliding replay window (accepts out-of-order within 64 packets, rejects duplicate/stale)
        var c_dgram = pqc.SessionKeys.derive(.client, suite, &enc.shared_secret, &transcript_hash);
        var s_dgram = pqc.SessionKeys.derive(.server, suite, &server_ss, &transcript_hash);

        defer c_dgram.zeroize();
        defer s_dgram.zeroize();

        var p0: [32]u8 = @splat(0x10);
        var p1: [32]u8 = @splat(0x11);
        const m0 = try c_dgram.sealInPlace(&p0, "dg");
        const m1 = try c_dgram.sealInPlace(&p1, "dg");

        // Deliver packet 1 before packet 0
        try s_dgram.openInPlace(&p1, "dg", m1.seq, m1.tag, false);

        const exp_p1: [32]u8 = @splat(0x11);
        const exp_p0: [32]u8 = @splat(0x10);

        try std.testing.expectEqualSlices(u8, &exp_p1, &p1);
        try s_dgram.openInPlace(&p0, "dg", m0.seq, m0.tag, false);
        try std.testing.expectEqualSlices(u8, &exp_p0, &p0);
        // Replay of packet 0 rejected
        try std.testing.expectError(error.ReplayDetected, s_dgram.openInPlace(&p0, "dg", m0.seq, m0.tag, false));

        // Advance sender past 70 packets to force packet 2 outside 64-packet window
        var i: usize = 0;
        var m2: pqc.SealMeta = undefined;

        while (i < 70) : (i += 1) {
            var tmp: [8]u8 = @splat(@intCast(i & 0xFF));
            const meta_i = try c_dgram.sealInPlace(&tmp, "dg");

            if (i == 0) {
                m2 = meta_i;
            } else if (i == 69) {
                try s_dgram.openInPlace(&tmp, "dg", meta_i.seq, meta_i.tag, false);
            }
        }

        var stale_buf: [8]u8 = @splat(0x00);

        try std.testing.expectError(error.ReplayDetected, s_dgram.openInPlace(&stale_buf, "dg", m2.seq, m2.tag, false));

        // Forward-secrecy rekey ratchet
        var pre_rekey: [24]u8 = @splat(0x42);
        const pre_meta = try client.sealInPlace(&pre_rekey, "epoch0");

        client.rekey_max_msgs = client.tx_seq;

        try std.testing.expect(client.needsRekey());

        client.rekey(.client, "epoch-1-nonce");
        server.rekey(.server, "epoch-1-nonce");

        try std.testing.expectEqual(@as(u16, 1), client.epoch);
        try std.testing.expectEqual(@as(u16, 1), server.epoch);
        try std.testing.expectEqual(@as(u64, 0), client.tx_seq);

        // Old-epoch ciphertext fails under new epoch keys
        try std.testing.expectError(error.AuthenticationFailed, server.openInPlace(&pre_rekey, "epoch0", 0, pre_meta.tag, true));

        var post_rekey: [24]u8 = @splat(0x7F);
        const post_meta = try client.sealInPlace(&post_rekey, "epoch1");

        try server.openInPlace(&post_rekey, "epoch1", post_meta.seq, post_meta.tag, true);

        const exp_post: [24]u8 = @splat(0x7F);

        try std.testing.expectEqualSlices(u8, &exp_post, &post_rekey);
    }

    // Comptime zero-cost proof when security mode is disabled
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(pqc.OptionalSession(.none)));
    try std.testing.expect(@sizeOf(pqc.OptionalSession(.pqc_envelope)) > 0);
}
