#include "usb_image_builder.hpp"

#include "cmdeck/kernel/crc32.h"
#include "cmdeck/kernel/exfat.h"
#include "cmdeck/kernel/fat32.h"
#include "cmdeck/kernel/partition.h"
#include "keel/memory.h"
#include "keel/static_array.h"

namespace cmdeck::tools {

namespace {

constexpr u32 kSectorSize = 512u;
constexpr u64 kAlignLbas = 2048u;
constexpr u32 kGptNumEntries = 128u;
constexpr u32 kGptEntrySize = 128u;
constexpr u64 kGptTableBytes = as<u64>(kGptNumEntries) * as<u64>(kGptEntrySize);
constexpr u64 kGptTableBlocks = kGptTableBytes / kSectorSize;

constexpr StaticArray<u8, 16> kDiskGuid = {
    0x43u, 0x4Du, 0x44u, 0x45u, 0x43u, 0x4Bu, 0x55u, 0x53u,
    0x42u, 0x44u, 0x49u, 0x53u, 0x4Bu, 0x30u, 0x30u, 0x31u,
};
constexpr StaticArray<u8, 16> kEspUniqueGuid = {
    0x43u, 0x4Du, 0x44u, 0x45u, 0x43u, 0x4Bu, 0x45u, 0x53u,
    0x50u, 0x01u, 0x22u, 0x33u, 0x44u, 0x55u, 0x66u, 0x77u,
};
constexpr StaticArray<u8, 16> kDataUniqueGuid = {
    0x43u, 0x4Du, 0x44u, 0x45u, 0x43u, 0x4Bu, 0x44u, 0x41u,
    0x54u, 0x41u, 0x33u, 0x44u, 0x55u, 0x66u, 0x77u, 0x88u,
};

void write_le32(u8* p, u32 v) noexcept {
    p[0] = as<u8>(v & 0xFFu);
    p[1] = as<u8>((v >> 8u) & 0xFFu);
    p[2] = as<u8>((v >> 16u) & 0xFFu);
    p[3] = as<u8>((v >> 24u) & 0xFFu);
}

void write_le64(u8* p, u64 v) noexcept {
    write_le32(p, as<u32>(v & 0xFFFFFFFFULL));
    write_le32(p + 4u, as<u32>(v >> 32u));
}

void encode_utf16le_name(StringRef name, u8* dst, usize max_units) noexcept {
    mem_zero(dst, max_units * 2u);
    const usize n = (name.size() < max_units) ? name.size() : max_units;
    for (usize i = 0u; i < n; ++i) {
        dst[i * 2u] = as<u8>(name[i]);
        dst[i * 2u + 1u] = 0u;
    }
}

[[nodiscard]] Error ensure_parent_dirs(cmdeck::Filesystem& fs, StringRef path) noexcept {
    usize pos = 1u;
    while (pos < path.size()) {
        const usize slash = path.find('/', pos);
        if (slash == kInvalidIndex) break;
        const StringRef dir = path.substr(0u, slash);
        if (!dir.empty() && fs.stat(dir).is_err()) {
            const Error e = fs.create_dir(dir);
            if (e.is_err()) return e;
        }
        pos = slash + 1u;
    }
    return Error::ok();
}

[[nodiscard]] Error write_whole_file(cmdeck::Filesystem& fs, StringRef path, ByteRef data) noexcept {
    const Error pe = ensure_parent_dirs(fs, path);
    if (pe.is_err()) return pe;
    cmdeck::FsNodeInfo info{};
    auto h = fs.open_file(path, cmdeck::FsOpenFlags{.write = true, .create = true, .truncate = true}, info);
    if (h.is_err()) return h.error();
    u64 off = 0u;
    while (off < data.size()) {
        const usize chunk = min<usize>(data.size() - as<usize>(off), 65536u);
        auto w = fs.pwrite_file(h.value(), off, ByteRef(data.data() + off, chunk));
        if (w.is_err() || w.value() == 0u) {
            keel::discard(fs.close_file(h.value()));
            return w.is_err() ? w.error() : Error{ErrorCode::IoError, 0};
        }
        off += w.value();
    }
    return fs.close_file(h.value());
}

[[nodiscard]] Error write_whole_text(cmdeck::Filesystem& fs, StringRef path, StringRef text) noexcept {
    return write_whole_file(fs, path, ByteRef(reinterpret_cast<const u8*>(text.data()), text.size()));
}

} // namespace

Error HostFileBlockDevice::create(StringRef path, u64 total_bytes, u32 block_size) noexcept {
    if (block_size < 512u || (block_size % 512u) != 0u || (total_bytes % block_size) != 0u) {
        return Error{ErrorCode::InvalidArgument, 0};
    }
    auto f = keel::File::open(path, keel::FileMode::Write);
    if (f.is_err()) return f.error();
    keel::discard(f.value().close());
    auto rw = keel::File::open(path, keel::FileMode::ReadWrite);
    if (rw.is_err()) return rw.error();
    m_file = keel::move(rw.value());
    const Error re = m_file.resize(total_bytes);
    if (re.is_err()) {
        keel::discard(m_file.close());
        return re;
    }
    m_block_size = block_size;
    m_block_count = total_bytes / block_size;
    return Error::ok();
}

Error HostFileBlockDevice::open_existing(StringRef path, u32 block_size) noexcept {
    auto rw = keel::File::open(path, keel::FileMode::ReadWrite);
    if (rw.is_err()) return rw.error();
    auto sz = rw.value().size();
    if (sz.is_err() || sz.value() <= 0) {
        keel::discard(rw.value().close());
        return Error{ErrorCode::InvalidArgument, 0};
    }
    m_file = keel::move(rw.value());
    m_block_size = block_size;
    m_block_count = as<u64>(sz.value()) / block_size;
    return Error::ok();
}

Error HostFileBlockDevice::close() noexcept {
    m_block_count = 0u;
    return m_file.is_open() ? m_file.close() : Error::ok();
}

Error HostFileBlockDevice::read_blocks(u64 lba, MutByteRef dst) noexcept {
    if (!m_file.is_open() || (dst.size() % m_block_size) != 0u) return Error{ErrorCode::InvalidArgument, 0};
    const u64 cnt = as<u64>(dst.size() / m_block_size);
    if (lba >= m_block_count || cnt > m_block_count - lba) return Error{ErrorCode::OutOfRange, 0};
    usize done = 0u;
    while (done < dst.size()) {
        auto r = m_file.pread(lba * m_block_size + done, MutByteRef(dst.data() + done, dst.size() - done));
        if (r.is_err() || r.value() == 0u) return r.is_err() ? r.error() : Error{ErrorCode::EndOfFile, 0};
        done += r.value();
    }
    return Error::ok();
}

Error HostFileBlockDevice::write_blocks(u64 lba, ByteRef src) noexcept {
    if (!m_file.is_open() || (src.size() % m_block_size) != 0u) return Error{ErrorCode::InvalidArgument, 0};
    const u64 cnt = as<u64>(src.size() / m_block_size);
    if (lba >= m_block_count || cnt > m_block_count - lba) return Error{ErrorCode::OutOfRange, 0};
    usize done = 0u;
    while (done < src.size()) {
        auto w = m_file.pwrite(lba * m_block_size + done, ByteRef(src.data() + done, src.size() - done));
        if (w.is_err() || w.value() == 0u) return w.is_err() ? w.error() : Error{ErrorCode::IoError, 0};
        done += w.value();
    }
    return Error::ok();
}

Error HostFileBlockDevice::flush() noexcept {
    return m_file.is_open() ? m_file.flush() : Error::ok();
}

u64 compute_cmdeck_usb_image_bytes(const CmdeckUsbImageSpec& spec) noexcept {
    const u64 esp_mib = max<u64>(40u, spec.esp_size_mib);
    const u64 data_mib = max<u64>(16u, spec.data_size_mib);
    return (1u + esp_mib + data_mib + 1u) * (1024ULL * 1024ULL);
}

Error build_cmdeck_usb_image(cmdeck::BlockDevice& disk, const CmdeckUsbImageSpec& spec) noexcept {
    if (disk.block_size() != kSectorSize) return Error{ErrorCode::InvalidArgument, 0};
    const u64 total_blocks = disk.block_count();
    const u64 esp_blocks = max<u64>(40u, spec.esp_size_mib) * 2048ULL;
    const u64 backup_hdr_lba = total_blocks - 1u;
    const u64 backup_tbl_lba = backup_hdr_lba - kGptTableBlocks;
    const u64 last_usable = backup_tbl_lba - 1u;
    const u64 esp_first = kAlignLbas;
    const u64 esp_last = esp_first + esp_blocks - 1u;
    const u64 data_first = esp_last + 1u;
    if (total_blocks < data_first + 8192ULL + kGptTableBlocks + 2u || data_first > last_usable) {
        return Error{ErrorCode::OutOfRange, 0};
    }
    const u64 data_last = last_usable;
    const u64 data_blocks = (data_last - data_first) + 1u;

    // 1. Protective MBR.
    StaticArray<u8, kSectorSize> sector{};
    u8* pmbr = sector.data() + 446u;
    pmbr[1] = 0x00u; pmbr[2] = 0x02u; pmbr[3] = 0x00u;
    pmbr[4] = 0xEEu;
    pmbr[5] = 0xFFu; pmbr[6] = 0xFFu; pmbr[7] = 0xFFu;
    write_le32(pmbr + 8u, 1u);
    write_le32(pmbr + 12u, as<u32>(min<u64>(total_blocks - 1u, 0xFFFFFFFFULL)));
    sector[510] = 0x55u;
    sector[511] = 0xAAu;
    Error err = disk.write_blocks(0u, ByteRef(sector.data(), sector.size()));
    if (err.is_err()) return err;

    // 2. GPT Entries: Partition 0 = EFI SYSTEM, Partition 1 = CMDECK_DATA.
    Array<u8> table;
    table.resize(as<usize>(kGptTableBytes), u8{0});
    {
        u8* e0 = table.data();
        mem_copy(e0 + 0u, cmdeck::kGptEfiSystemTypeGuid.data(), 16u);
        mem_copy(e0 + 16u, kEspUniqueGuid.data(), 16u);
        write_le64(e0 + 32u, esp_first);
        write_le64(e0 + 40u, esp_last);
        encode_utf16le_name("EFI SYSTEM", e0 + 56u, 36u);

        u8* e1 = table.data() + kGptEntrySize;
        mem_copy(e1 + 0u, cmdeck::kGptBasicDataTypeGuid.data(), 16u);
        mem_copy(e1 + 16u, kDataUniqueGuid.data(), 16u);
        write_le64(e1 + 32u, data_first);
        write_le64(e1 + 40u, data_last);
        encode_utf16le_name("CMDECK_DATA", e1 + 56u, 36u);
    }
    const u32 entries_crc = cmdeck::crc32_ieee(table.as_ref());
    if ((err = disk.write_blocks(2u, table.as_ref())).is_err()) return err;
    if ((err = disk.write_blocks(backup_tbl_lba, table.as_ref())).is_err()) return err;

    // 3. Primary & Backup GPT headers.
    const u64 first_usable = 2u + kGptTableBlocks;
    auto write_hdr = [&](u64 my_lba, u64 alt_lba, u64 tbl_lba) noexcept -> Error {
        mem_zero(sector.data(), sector.size());
        mem_copy(sector.data(), "EFI PART", 8u);
        write_le32(sector.data() + 8u, 0x00010000u);
        write_le32(sector.data() + 12u, 92u);
        write_le64(sector.data() + 24u, my_lba);
        write_le64(sector.data() + 32u, alt_lba);
        write_le64(sector.data() + 40u, first_usable);
        write_le64(sector.data() + 48u, last_usable);
        mem_copy(sector.data() + 56u, kDiskGuid.data(), 16u);
        write_le64(sector.data() + 72u, tbl_lba);
        write_le32(sector.data() + 80u, kGptNumEntries);
        write_le32(sector.data() + 84u, kGptEntrySize);
        write_le32(sector.data() + 88u, entries_crc);
        write_le32(sector.data() + 16u, cmdeck::crc32_ieee(ByteRef(sector.data(), 92u)));
        return disk.write_blocks(my_lba, ByteRef(sector.data(), sector.size()));
    };
    if ((err = write_hdr(1u, backup_hdr_lba, 2u)).is_err()) return err;
    if ((err = write_hdr(backup_hdr_lba, 1u, backup_tbl_lba)).is_err()) return err;

    // 4. Populate Partition 1 (FAT32 ESP).
    cmdeck::PartitionBlockDevice esp_part{};
    if ((err = esp_part.init(disk, esp_first, esp_blocks)).is_err()) return err;
    if ((err = cmdeck::Fat32Filesystem::mkfs(esp_part, "CMDECKEFI")).is_err()) return err;
    auto fat_r = cmdeck::Fat32Filesystem::mount(esp_part);
    if (fat_r.is_err()) return fat_r.error();
    auto& fat = *fat_r.value();
    if (!spec.boot_efi.empty()) {
        if ((err = write_whole_file(fat, "/EFI/BOOT/BOOTX64.EFI", spec.boot_efi.as_ref())).is_err()) return err;
    }
    if (!spec.cmdline.empty()) {
        if ((err = write_whole_text(fat, "/cmdline.txt", spec.cmdline.as_ref())).is_err()) return err;
    }

    // 5. Populate Partition 2 (exFAT CMDECK_DATA).
    cmdeck::PartitionBlockDevice data_part{};
    if ((err = data_part.init(disk, data_first, data_blocks)).is_err()) return err;
    if ((err = cmdeck::ExfatFilesystem::mkfs(data_part, "CMDECKDATA", 8u)).is_err()) return err;
    auto ex_r = cmdeck::ExfatFilesystem::mount(data_part);
    if (ex_r.is_err()) return ex_r.error();
    auto& ex = *ex_r.value();
    keel::discard(ex.create_dir("/drivers"));
    keel::discard(ex.create_dir("/apps"));
    keel::discard(ex.create_dir("/scripts"));
    keel::discard(ex.create_dir("/etc"));
    keel::discard(write_whole_text(ex, "/etc/system.json",
                                   "{\n  \"os\": \"cmdeck\",\n  \"version\": \"0.1.0\",\n  \"port\": 7777\n}\n"));
    keel::discard(write_whole_text(ex, "/scripts/welcome.nk",
                                   "# cmdeck NumKit welcome script (*.nk)\n# VM runtime attaches in Stage 4.\n"));
    for (usize i = 0u; i < spec.data_files.size(); ++i) {
        const auto& ef = spec.data_files[i];
        if ((err = write_whole_file(ex, ef.dest_path.as_ref(), ef.bytes.as_ref())).is_err()) return err;
    }
    return disk.flush();
}

} // namespace cmdeck::tools
