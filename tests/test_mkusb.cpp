#include "usb_image_builder.hpp"
#include "cmdeck/abi/extensions.h"
#include "cmdeck/kernel/exfat.h"
#include "cmdeck/kernel/fat32.h"
#include "cmdeck/kernel/driver_loader.h"
#include "cmdeck/kernel/drv_dev_key.h"
#include "cmdeck/kernel/partition.h"
#include "keel/core.h"
#include "keel/crypto/curve25519.h"
#include "keel/format.h"

namespace {

using namespace cmdeck;
using namespace cmdeck::tools;

constexpr StaticArray<u8, 32> kDevSeed = {
    0xC3u, 0x4Du, 0x44u, 0x45u, 0x43u, 0x4Bu, 0x53u, 0x49u,
    0x47u, 0x4Eu, 0x4Bu, 0x45u, 0x59u, 0x30u, 0x30u, 0x31u,
    0x11u, 0x22u, 0x33u, 0x44u, 0x55u, 0x66u, 0x77u, 0x88u,
    0x99u, 0xAAu, 0xBBu, 0xCCu, 0xDDu, 0xEEu, 0xF0u, 0x0Du,
};

void sign_cb(const StaticArray<u8, 32>& seed, ByteRef msg, StaticArray<u8, 64>& out) noexcept {
    keel::crypto::ed25519_sign(seed, msg, out);
}

bool verify_cb(const StaticArray<u8, 32>& pub, ByteRef msg, const StaticArray<u8, 64>& sig) noexcept {
    return keel::crypto::ed25519_verify(pub, msg, sig).is_ok();
}

} // namespace

keel::i32 main() {
    u32 passed = 0u;
    u32 failed = 0u;
    auto check = [&](bool cond, const char* name) {
        if (cond) ++passed;
        else { ++failed; keel::println("[FAIL] {}", name); }
    };

    // 1. Build in-memory GPT USB image with BOOTX64.EFI + signed .drv + .app + .m.
    CmdeckUsbImageSpec spec{};
    check(spec.esp_size_mib == 256u, "spec.default_esp_256_mib");
    spec.esp_size_mib = 40u;
    spec.data_size_mib = 16u;
    spec.cmdline.assign("ip=192.168.1.77/24");
    spec.boot_efi.resize(512u, 0u);
    spec.boot_efi[0] = 'M'; spec.boot_efi[1] = 'Z';

    Array<u8> raw_elf;
    raw_elf.resize(128u, 0u);
    raw_elf[0] = 0x7Fu; raw_elf[1] = 'E'; raw_elf[2] = 'L'; raw_elf[3] = 'F';
    auto signed_drv = drv_sign_image_with(raw_elf.as_ref(), kCmdeckDevKeyId, &sign_cb, kDevSeed);
    check(signed_drv.is_ok(), "sign.drv_ok");

    const StaticArray<u8, 32> pub = keel::crypto::ed25519_public_key(kDevSeed);
    bool key_matches = true;
    for (usize i = 0u; i < 32u; ++i) {
        if (pub[i] != kCmdeckDevPubKey[i]) { key_matches = false; break; }
    }
    check(key_matches, "sign.dev_pubkey_matches_header");
    drv_clear_trusted_keys();
    drv_set_ed25519_verifier(&verify_cb);
    check(drv_add_trusted_key(kCmdeckDevKeyId, pub).is_ok(), "sign.add_pub");
    check(drv_verify_signed_image(signed_drv.value().as_ref()).is_ok(), "sign.verify_ed25519_ok");

    ExtraFileEntry e_drv{};
    e_drv.dest_path.assign("/drivers/diag.drv");
    e_drv.bytes = keel::move(signed_drv.value());
    spec.data_files.push_back(keel::move(e_drv));

    ExtraFileEntry e_app{};
    e_app.dest_path.assign("/apps/hello.app");
    e_app.bytes.resize(64u, 0x41u);
    spec.data_files.push_back(keel::move(e_app));

    const u64 total_bytes = compute_cmdeck_usb_image_bytes(spec);
    Array<u8> img_buf;
    img_buf.resize(as<usize>(total_bytes), 0u);
    RamBlockDevice ram{};
    check(ram.init(img_buf.as_mut_ref(), 512u).is_ok(), "img.ram_init");
    check(build_cmdeck_usb_image(ram, spec).is_ok(), "img.build_ok");

    auto pt = parse_partitions(ram);
    check(pt.is_ok() && pt.value().count == 2u, "img.gpt_two_parts");
    if (pt.is_ok() && pt.value().count == 2u) {
        check(pt.value().entries[0].name.as_ref() == "EFI SYSTEM", "img.part0_esp");
        check(pt.value().entries[1].name.as_ref() == "CMDECK_DATA", "img.part1_data");

        PartitionBlockDevice esp_p{};
        check(esp_p.init(ram, pt.value().entries[0].first_lba, pt.value().entries[0].block_count).is_ok(), "img.esp_part");
        auto fat = Fat32Filesystem::mount(esp_p);
        check(fat.is_ok(), "img.fat32_mount");
        if (fat.is_ok()) {
            check(fat.value()->stat("/EFI/BOOT/BOOTX64.EFI").is_ok(), "img.efi_present");
            check(fat.value()->stat("/cmdline.txt").is_ok(), "img.cmdline_present");
        }

        PartitionBlockDevice data_p{};
        check(data_p.init(ram, pt.value().entries[1].first_lba, pt.value().entries[1].block_count).is_ok(), "img.data_part");
        auto ex = ExfatFilesystem::mount(data_p);
        check(ex.is_ok(), "img.exfat_mount");
        if (ex.is_ok()) {
            check(ex.value()->stat("/drivers/diag.drv").is_ok(), "img.drv_present");
            check(ex.value()->stat("/apps/hello.app").is_ok(), "img.app_present");
            check(ex.value()->stat("/scripts/welcome.m").is_ok(), "img.m_present");
            check(ex.value()->stat("/etc/system.json").is_ok(), "img.sysjson_present");
        }
    }

    keel::println("cmdeck test_mkusb: passed={} failed={}", passed, failed);
    return (failed == 0u) ? 0 : 1;
}
