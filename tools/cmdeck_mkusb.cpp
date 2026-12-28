#include "usb_image_builder.hpp"
#include "keel/format.h"
#include "keel/fs.h"
#include "keel/number.h"

namespace {

using namespace cmdeck;
using namespace cmdeck::tools;

[[nodiscard]] StringRef basename_of(StringRef path) noexcept {
    usize sep = kInvalidIndex;
    for (usize i = 0u; i < path.size(); ++i) {
        if (path[i] == '/' || path[i] == '\\') sep = i;
    }
    return (sep == kInvalidIndex) ? path : path.substr(sep + 1u);
}

bool append_file_to_spec(CmdeckUsbImageSpec& spec, StringRef local_path, StringRef dest_dir) {
    auto r = keel::fs_read_file(local_path);
    if (r.is_err()) {
        keel::println("error: failed to read {}", local_path);
        return false;
    }
    ExtraFileEntry entry{};
    entry.dest_path.assign(dest_dir);
    if (!dest_dir.empty() && dest_dir.back() != '/') entry.dest_path.push_back('/');
    entry.dest_path.append(basename_of(local_path));
    entry.bytes = keel::move(r.value());
    spec.data_files.push_back(keel::move(entry));
    return true;
}

} // namespace

int main(int argc, char* argv[]) {
    StringRef out_path{};
    StringRef efi_path{};
    CmdeckUsbImageSpec spec{};

    for (i32 i = 1; i < argc; ++i) {
        const StringRef arg(argv[i]);
        if (arg == "--out" && i + 1 < argc) {
            out_path = StringRef(argv[++i]);
        } else if (arg == "--efi" && i + 1 < argc) {
            efi_path = StringRef(argv[++i]);
        } else if (arg == "--cmdline" && i + 1 < argc) {
            spec.cmdline.assign(StringRef(argv[++i]));
        } else if (arg == "--kmod" && i + 1 < argc) {
            if (!append_file_to_spec(spec, StringRef(argv[++i]), "/modules")) return 1;
        } else if (arg == "--app" && i + 1 < argc) {
            if (!append_file_to_spec(spec, StringRef(argv[++i]), "/apps")) return 1;
        } else if (arg == "--script" && i + 1 < argc) {
            if (!append_file_to_spec(spec, StringRef(argv[++i]), "/scripts")) return 1;
        } else if (arg == "--esp-mib" && i + 1 < argc) {
            auto v = keel::parse_u64(StringRef(argv[++i]), 10);
            if (v.is_ok()) spec.esp_size_mib = v.value();
        } else if (arg == "--data-mib" && i + 1 < argc) {
            auto v = keel::parse_u64(StringRef(argv[++i]), 10);
            if (v.is_ok()) spec.data_size_mib = v.value();
        } else {
            keel::println("usage: cmdeck_mkusb --out <img> --efi <BOOTX64.EFI> [--cmdline <str>] [--kmod <f>] [--app <f>] [--script <f>]");
            return 2;
        }
    }

    if (out_path.empty() || efi_path.empty()) {
        keel::println("error: --out and --efi are required");
        return 2;
    }
    auto efi_r = keel::fs_read_file(efi_path);
    if (efi_r.is_err()) {
        keel::println("error: failed to read EFI {}", efi_path);
        return 1;
    }
    spec.boot_efi = keel::move(efi_r.value());

    const u64 total_bytes = compute_cmdeck_usb_image_bytes(spec);
    HostFileBlockDevice dev{};
    if (dev.create(out_path, total_bytes, 512u).is_err()) {
        keel::println("error: failed to create {}", out_path);
        return 1;
    }
    const Error be = build_cmdeck_usb_image(dev, spec);
    keel::discard(dev.close());
    if (be.is_err()) {
        keel::println("error: build_cmdeck_usb_image failed code={}", as<i32>(be.code));
        return 1;
    }
    keel::println("cmdeck_mkusb: created {} ({} MiB, {} extra files)",
                  out_path, total_bytes / (1024ULL * 1024ULL), spec.data_files.size());
    return 0;
}
