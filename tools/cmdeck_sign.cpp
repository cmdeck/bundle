#include "cmdeck/kernel/driver_loader.h"
#include "keel/array.h"
#include "keel/core.h"
#include "keel/crypto/curve25519.h"
#include "keel/format.h"
#include "keel/fs.h"
#include "keel/static_array.h"
#include "keel/string.h"

namespace {

using namespace cmdeck;

// Deterministic development Ed25519 seed (paired with kernel/include/cmdeck/kernel/drv_dev_key.h).
// Pass `--key-hex <64hex>` in production builds to sign with an external key.
constexpr StaticArray<u8, 32> kDevSeed = {
    0xC3u, 0x4Du, 0x44u, 0x45u, 0x43u, 0x4Bu, 0x53u, 0x49u,
    0x47u, 0x4Eu, 0x4Bu, 0x45u, 0x59u, 0x30u, 0x30u, 0x31u,
    0x11u, 0x22u, 0x33u, 0x44u, 0x55u, 0x66u, 0x77u, 0x88u,
    0x99u, 0xAAu, 0xBBu, 0xCCu, 0xDDu, 0xEEu, 0xF0u, 0x0Du,
};

void ed25519_sign_cb(const StaticArray<u8, 32>& seed, ByteRef msg, StaticArray<u8, 64>& out_sig) noexcept {
    keel::crypto::ed25519_sign(seed, msg, out_sig);
}

bool ed25519_verify_cb(const StaticArray<u8, 32>& pub, ByteRef msg, const StaticArray<u8, 64>& sig) noexcept {
    return keel::crypto::ed25519_verify(pub, msg, sig).is_ok();
}

[[nodiscard]] bool parse_hex_nibble(char c, u8& out) noexcept {
    if (c >= '0' && c <= '9') { out = as<u8>(c - '0'); return true; }
    if (c >= 'a' && c <= 'f') { out = as<u8>(10 + (c - 'a')); return true; }
    if (c >= 'A' && c <= 'F') { out = as<u8>(10 + (c - 'A')); return true; }
    return false;
}

[[nodiscard]] bool parse_seed_hex(StringRef hex, StaticArray<u8, 32>& out) noexcept {
    if (hex.size() != 64u) return false;
    for (usize i = 0u; i < 32u; ++i) {
        u8 hi = 0u;
        u8 lo = 0u;
        if (!parse_hex_nibble(hex[i * 2u], hi) || !parse_hex_nibble(hex[i * 2u + 1u], lo)) {
            return false;
        }
        out[i] = as<u8>((hi << 4u) | lo);
    }
    return true;
}

} // namespace

int main(int argc, char* argv[]) {
    StringRef in_path{};
    StringRef out_path{};
    bool print_pubkey = false;
    u32 key_id = 1u;
    StaticArray<u8, 32> seed = kDevSeed;

    for (i32 i = 1; i < argc; ++i) {
        const StringRef arg(argv[i]);
        if (arg == "--print-pubkey") {
            print_pubkey = true;
        } else if (arg == "--in" && i + 1 < argc) {
            in_path = StringRef(argv[++i]);
        } else if (arg == "--out" && i + 1 < argc) {
            out_path = StringRef(argv[++i]);
        } else if (arg == "--key-hex" && i + 1 < argc) {
            if (!parse_seed_hex(StringRef(argv[++i]), seed)) {
                keel::println("error: --key-hex must be 64 hex chars");
                return 2;
            }
        } else {
            keel::println("usage: cmdeck_sign --print-pubkey | --in <raw.elf> --out <out.drv> [--key-hex <64hex>]");
            return 2;
        }
    }

    const StaticArray<u8, 32> pub = keel::crypto::ed25519_public_key(seed);
    if (print_pubkey) {
        keel::println("inline constexpr StaticArray<u8, 32> kCmdeckDevPubKey = {{");
        for (usize row = 0u; row < 4u; ++row) {
            keel::println("    0x{:02x}u, 0x{:02x}u, 0x{:02x}u, 0x{:02x}u, 0x{:02x}u, 0x{:02x}u, 0x{:02x}u, 0x{:02x}u,",
                          pub[row * 8u + 0u], pub[row * 8u + 1u], pub[row * 8u + 2u], pub[row * 8u + 3u],
                          pub[row * 8u + 4u], pub[row * 8u + 5u], pub[row * 8u + 6u], pub[row * 8u + 7u]);
        }
        keel::println("}};");
        return 0;
    }

    if (in_path.empty() || out_path.empty()) {
        keel::println("error: --in and --out are required");
        return 2;
    }

    auto raw_r = keel::fs_read_file(in_path);
    if (raw_r.is_err()) {
        keel::println("error: failed to read {}", in_path);
        return 1;
    }
    auto signed_r = drv_sign_image_with(raw_r.value().as_ref(), key_id, &ed25519_sign_cb, seed);
    if (signed_r.is_err()) {
        keel::println("error: drv_sign_image_with failed");
        return 1;
    }

    drv_clear_trusted_keys();
    drv_set_ed25519_verifier(&ed25519_verify_cb);
    keel::discard(drv_add_trusted_key(key_id, pub));
    auto ver = drv_verify_signed_image(signed_r.value().as_ref());
    if (ver.is_err()) {
        keel::println("error: self-verification failed");
        return 1;
    }

    auto wf = keel::File::open(out_path, keel::FileMode::Write);
    if (wf.is_err()) {
        keel::println("error: failed to open {} for write", out_path);
        return 1;
    }
    const ByteRef out_bytes = signed_r.value().as_ref();
    usize written = 0u;
    Error we = Error::ok();
    while (written < out_bytes.size()) {
        auto wr = wf.value().pwrite(as<u64>(written), ByteRef(out_bytes.data() + written, out_bytes.size() - written));
        if (wr.is_err() || wr.value() == 0u) {
            we = wr.is_err() ? wr.error() : Error{ErrorCode::IoError, 0};
            break;
        }
        written += wr.value();
    }
    keel::discard(wf.value().close());
    if (we.is_err()) {
        keel::println("error: write failed");
        return 1;
    }
    keel::println("cmdeck_sign: signed {} -> {} ({} bytes, key_id={})",
                  in_path, out_path, signed_r.value().size(), key_id);
    return 0;
}
