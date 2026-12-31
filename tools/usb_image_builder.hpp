#pragma once

#include "cmdeck/abi/prelude.h"
#include "cmdeck/kernel/block_device.h"
#include "keel/array.h"
#include "keel/core.h"
#include "keel/error.h"
#include "keel/fs.h"
#include "keel/ref.h"
#include "keel/string.h"

namespace cmdeck::tools {

struct ExtraFileEntry {
    String dest_path{};
    Array<u8> bytes{};
};

struct CmdeckUsbImageSpec {
    u64 esp_size_mib = 256u;
    u64 data_size_mib = 32u;
    String cmdline{};
    Array<u8> boot_efi{};
    Array<ExtraFileEntry> data_files{};
};

class HostFileBlockDevice final : public cmdeck::BlockDevice {
public:
    HostFileBlockDevice() noexcept = default;
    ~HostFileBlockDevice() noexcept override { keel::discard(close()); }

    [[nodiscard]] Error create(StringRef path, u64 total_bytes, u32 block_size = 512u) noexcept;
    [[nodiscard]] Error open_existing(StringRef path, u32 block_size = 512u) noexcept;
    [[nodiscard]] Error close() noexcept;

    [[nodiscard]] u32 block_size() const noexcept override { return m_block_size; }
    [[nodiscard]] u64 block_count() const noexcept override { return m_block_count; }
    [[nodiscard]] bool is_removable() const noexcept override { return true; }
    [[nodiscard]] Error read_blocks(u64 lba, MutByteRef dst) noexcept override;
    [[nodiscard]] Error write_blocks(u64 lba, ByteRef src) noexcept override;
    [[nodiscard]] Error flush() noexcept override;

private:
    keel::File m_file{};
    u32 m_block_size = 512u;
    u64 m_block_count = 0u;
};

[[nodiscard]] u64 compute_cmdeck_usb_image_bytes(const CmdeckUsbImageSpec& spec) noexcept;
[[nodiscard]] Error build_cmdeck_usb_image(cmdeck::BlockDevice& disk, const CmdeckUsbImageSpec& spec) noexcept;

} // namespace cmdeck::tools
