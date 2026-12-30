#include "remote_tcp_host.hpp"
#include "guikit/app/automation.hpp"
#include "keel/format.h"
#include "keel/fs.h"
#include "keel/json.h"
#include "keel/number.h"
#include "keel/string.h"

namespace {

using namespace keel;
using guikit::remote::RemoteTcpClient;

constexpr usize kInlineDrvMaxBytes = 256u * 1024u;

[[nodiscard]] StringRef json_escape_append(StringRef s, String& out) {
    for (usize i = 0u; i < s.size(); ++i) {
        const char c = s[i];
        if (c == '"' || c == '\\') { out.push_back('\\'); out.push_back(c); }
        else if (c == '\n') out.append("\\n");
        else if (c == '\r') out.append("\\r");
        else if (c == '\t') out.append("\\t");
        else out.push_back(c);
    }
    return out.as_ref();
}

[[nodiscard]] StringRef basename_of(StringRef path) noexcept {
    usize sep = kInvalidIndex;
    for (usize i = 0u; i < path.size(); ++i) {
        if (path[i] == '/' || path[i] == '\\') sep = i;
    }
    return (sep == kInvalidIndex) ? path : path.substr(sep + 1u);
}

[[nodiscard]] bool rpc_call(StringRef host, u16 port, StringRef method, StringRef params_raw, String& out_resp) {
    RemoteTcpClient cli{};
    if (!cli.Connect(host, port, 3000u)) {
        keel::println("error: failed to connect to {}:{}", host, port);
        return false;
    }
    if (!cli.Call(method, params_raw.empty() ? StringRef("{}") : params_raw, out_resp, 15000u)) {
        keel::println("error: rpc failed or timed out");
        return false;
    }
    return true;
}

[[nodiscard]] bool write_file_bytes(StringRef path, ByteRef data) {
    auto f_res = File::open(path, FileMode::Write);
    if (f_res.is_err()) {
        return false;
    }
    File f = keel::move(f_res.value());
    usize off = 0u;
    bool ok = true;
    while (off < data.size()) {
        const usize take = min<usize>(65536u, data.size() - off);
        const auto wr = f.pwrite(as<u64>(off), ByteRef(data.data() + off, take));
        if (wr.is_err() || wr.value() == 0u) {
            ok = false;
            break;
        }
        off += wr.value();
    }
    keel::discard(f.close());
    return ok;
}

} // namespace

int main(int argc, char* argv[]) {
    StringRef host = "192.168.1.77";
    u16 port = 7777u;
    i32 argi = 1;
    while (argi < argc) {
        const StringRef a(argv[argi]);
        if (a == "--host" && argi + 1 < argc) {
            host = StringRef(argv[argi + 1]);
            argi += 2;
        } else if (a == "--port" && argi + 1 < argc) {
            auto pv = parse_u64(StringRef(argv[argi + 1]), 10);
            if (pv.is_ok()) port = as<u16>(pv.value());
            argi += 2;
        } else {
            break;
        }
    }
    if (argi >= argc) {
        keel::println(
            "usage: cmdeck_ctl [--host <ip>] [--port <p>] <cmd> [args]\n"
            "commands: discover | ping | info | hw [all|telemetry|pcie|usb|usb_rescan|i2c|audio|net|storage|edid] |\n"
            "          mtu [<bytes>] | logs | state | screenshot <out.png> | ls [path] | cat <remote> |\n"
            "          push <local> <remote> | pull <remote> <local> | ps | run <remote.app> | spawn <remote.app> | kill <pid> |\n"
            "          lsdrv | loaddrv <file.drv> | deploy-efi <EFI> [--reboot] |\n"
            "          bootnext [status|arm|clear] | bootwin | reboot | poweroff"
        );
        return 2;
    }

    const StringRef cmd(argv[argi++]);
    String resp;

    if (cmd == "discover") {
        const auto targets = RemoteTcpClient::Discover(port, 1200u);
        if (targets.empty()) {
            keel::println("no cmdeck targets discovered");
            return 1;
        }
        for (usize i = 0u; i < targets.size(); ++i) {
            keel::println("{}", targets[i].rawJson.as_ref());
        }
        return 0;
    }

    if (cmd == "ping") {
        if (!rpc_call(host, port, "sys.ping", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "mtu") {
        if (argi >= argc) {
            if (!rpc_call(host, port, "hw.net", "{}", resp)) return 1;
            keel::println("{}", resp.as_ref());
            return 0;
        }
        auto mv = parse_u64(StringRef(argv[argi]), 10);
        if (mv.is_err()) {
            keel::println("error: invalid mtu '{}'", argv[argi]);
            return 2;
        }
        char pbuf[64]{};
        if (!rpc_call(host, port, "hw.set_mtu", format_buf(pbuf, "{{\"mtu\":{}}}", mv.value()), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "info") {
        if (!rpc_call(host, port, "sys.info", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "logs") {
        if (!rpc_call(host, port, "sys.logs", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "state") {
        if (!rpc_call(host, port, "app.get_state", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "screenshot" && argi < argc) {
        const StringRef out_path(argv[argi]);
        if (!rpc_call(host, port, "ui.screenshot", "{}", resp)) return 1;
        auto parsed = json::parse_value(resp.as_ref());
        if (parsed.is_err() || !parsed.value().is_object()) {
            keel::println("error: invalid screenshot response");
            return 1;
        }
        const auto* res = parsed.value().find("result");
        if (!res || !res->is_object()) {
            keel::println("error: {}", resp.as_ref());
            return 1;
        }
        const auto* b64 = res->find("pngBase64");
        if (!b64 || !b64->is_string()) {
            keel::println("error: missing pngBase64 field in response");
            return 1;
        }
        Array<u8> png_bytes;
        if (!guikit::AutomationBase64Decode(b64->str_or(), png_bytes)) {
            keel::println("error: failed to decode pngBase64");
            return 1;
        }
        if (!write_file_bytes(out_path, png_bytes.as_ref())) {
            keel::println("error: failed to write {}", out_path);
            return 1;
        }
        const u32 w = res->find("width") ? res->find("width")->u32_or(0u) : 0u;
        const u32 h = res->find("height") ? res->find("height")->u32_or(0u) : 0u;
        keel::println("saved screenshot {} ({}x{}, {} bytes)", out_path, w, h, png_bytes.size());
        return 0;
    }
    if (cmd == "lsdrv") {
        if (!rpc_call(host, port, "drv.list", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "reboot") {
        if (!rpc_call(host, port, "sys.reboot", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "bootwin") {
        if (!rpc_call(host, port, "sys.reboot_host", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "bootnext") {
        const StringRef action = (argi < argc) ? StringRef(argv[argi]) : StringRef("status");
        String params("{\"action\":\"");
        keel::discard(json_escape_append(action, params));
        params.append("\"}");
        if (!rpc_call(host, port, "sys.bootnext", params.as_ref(), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "ps") {
        if (!rpc_call(host, port, "proc.list", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "kill" && argi < argc) {
        auto pv = parse_u64(StringRef(argv[argi]), 10);
        if (pv.is_err()) {
            keel::println("error: invalid pid '{}'", argv[argi]);
            return 2;
        }
        char pbuf[64]{};
        if (!rpc_call(host, port, "proc.kill", format_buf(pbuf, "{{\"pid\":{}}}", pv.value()), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "spawn" && argi < argc) {
        String params("{\"path\":\"");
        keel::discard(json_escape_append(StringRef(argv[argi]), params));
        params.append("\"}");
        if (!rpc_call(host, port, "proc.spawn", params.as_ref(), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "run" && argi < argc) {
        String params("{\"path\":\"");
        keel::discard(json_escape_append(StringRef(argv[argi]), params));
        params.append("\"}");
        if (!rpc_call(host, port, "proc.run", params.as_ref(), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "poweroff") {
        if (!rpc_call(host, port, "sys.power_off", "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "hw") {
        const StringRef sub = (argi < argc) ? StringRef(argv[argi]) : StringRef("all");
        String method("hw.");
        method.append(sub);
        if (!rpc_call(host, port, method.as_ref(), "{}", resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "ls") {
        const StringRef path = (argi < argc) ? StringRef(argv[argi]) : StringRef("/data");
        String params("{\"path\":\"");
        keel::discard(json_escape_append(path, params));
        params.append("\"}");
        if (!rpc_call(host, port, "fs.list", params.as_ref(), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "cat" && argi < argc) {
        const StringRef remote_path(argv[argi]);
        RemoteTcpClient cli{};
        if (!cli.Connect(host, port, 3000u)) {
            keel::println("error: failed to connect to {}:{}", host, port);
            return 1;
        }
        u64 offset = 0u;
        for (;;) {
            String params;
            params.append("{\"path\":\"");
            keel::discard(json_escape_append(remote_path, params));
            char tail[64]{};
            params.append(format_buf(tail, "\",\"offset\":{},\"length\":16384}}", offset));
            if (!cli.Call("fs.read_chunk", params.as_ref(), resp, 15000u)) {
                keel::println("error: fs.read_chunk failed");
                return 1;
            }
            auto parsed = json::parse_value(resp.as_ref());
            if (parsed.is_err() || !parsed.value().is_object()) {
                keel::println("error: invalid JSON response");
                return 1;
            }
            const auto* res = parsed.value().find("result");
            if (!res || !res->is_object()) {
                keel::println("error: {}", resp.as_ref());
                return 1;
            }
            const auto* b64 = res->find("dataBase64");
            if (b64 && b64->is_string() && !b64->str_or().empty()) {
                Array<u8> chunk;
                if (!guikit::AutomationBase64Decode(b64->str_or(), chunk)) {
                    keel::println("error: invalid base64 chunk");
                    return 1;
                }
                stdout_write(StringRef(reinterpret_cast<const char*>(chunk.data()), chunk.size()));
                offset += as<u64>(chunk.size());
            }
            const bool eof = res->find("eof") ? res->find("eof")->bool_or(true) : true;
            if (eof) break;
        }
        stdout_flush();
        return 0;
    }
    if (cmd == "push" && argi + 1 < argc) {
        const StringRef local_path(argv[argi]);
        const StringRef remote_path(argv[argi + 1]);
        RemoteTcpClient cli{};
        if (!cli.Connect(host, port, 3000u)) {
            keel::println("error: failed to connect to {}:{}", host, port);
            return 1;
        }
        u32 crc = 0u;
        u64 bytes = 0u;
        String err;
        if (!cli.PushFile(local_path, remote_path, crc, bytes, err)) {
            keel::println("error: push failed: {}", err.as_ref());
            return 1;
        }
        keel::println("pushed {} -> {} ({} bytes, crc32=0x{:08x})", local_path, remote_path, bytes, crc);
        return 0;
    }
    if (cmd == "pull" && argi + 1 < argc) {
        const StringRef remote_path(argv[argi]);
        const StringRef local_path(argv[argi + 1]);
        RemoteTcpClient cli{};
        if (!cli.Connect(host, port, 3000u)) {
            keel::println("error: failed to connect to {}:{}", host, port);
            return 1;
        }
        u64 bytes = 0u;
        String err;
        if (!cli.PullFile(remote_path, local_path, bytes, err)) {
            keel::println("error: pull failed: {}", err.as_ref());
            return 1;
        }
        keel::println("pulled {} -> {} ({} bytes)", remote_path, local_path, bytes);
        return 0;
    }
    if (cmd == "loaddrv" && argi < argc) {
        const StringRef drv_path(argv[argi]);
        auto fr = fs_read_file(drv_path);
        if (fr.is_err()) {
            keel::println("error: failed to read {}", drv_path);
            return 1;
        }
        if (fr.value().size() > kInlineDrvMaxBytes) {
            RemoteTcpClient cli{};
            if (!cli.Connect(host, port, 3000u)) {
                keel::println("error: failed to connect to {}:{}", host, port);
                return 1;
            }
            String dummy;
            keel::discard(cli.Call("fs.mkdir", "{\"path\":\"/data/staging\"}", dummy, 5000u));
            String staged("/data/staging/");
            staged.append(basename_of(drv_path));
            u32 crc = 0u;
            u64 bytes = 0u;
            String err;
            if (!cli.PushFile(drv_path, staged.as_ref(), crc, bytes, err)) {
                keel::println("error: failed to stage driver: {}", err.as_ref());
                return 1;
            }
            String params("{\"path\":\"");
            keel::discard(json_escape_append(staged.as_ref(), params));
            params.append("\"}");
            if (!cli.Call("drv.load", params.as_ref(), resp, 15000u)) {
                keel::println("error: drv.load failed");
                return 1;
            }
            keel::println("{}", resp.as_ref());
            return 0;
        }
        String b64;
        guikit::AutomationBase64Encode(fr.value().as_ref(), b64);
        String params("{\"path\":\"");
        keel::discard(json_escape_append(drv_path, params));
        params.append("\",\"dataBase64\":\"");
        params.append(b64.as_ref());
        params.append("\"}");
        if (!rpc_call(host, port, "drv.load", params.as_ref(), resp)) return 1;
        keel::println("{}", resp.as_ref());
        return 0;
    }
    if (cmd == "deploy-efi" && argi < argc) {
        const StringRef efi_path(argv[argi++]);
        bool do_reboot = false;
        if (argi < argc && StringRef(argv[argi]) == "--reboot") {
            do_reboot = true;
        }
        RemoteTcpClient cli{};
        if (!cli.Connect(host, port, 3000u)) {
            keel::println("error: failed to connect to {}:{}", host, port);
            return 1;
        }
        String dummy;
        keel::discard(cli.Call("fs.mkdir", "{\"path\":\"/data/staging\"}", dummy, 5000u));
        StringRef staged_path = "/data/staging/update.efi";
        u32 crc = 0u;
        u64 bytes = 0u;
        String push_err;
        if (!cli.PushFile(efi_path, staged_path, crc, bytes, push_err)) {
            // Fallback when only /boot ESP is mounted.
            staged_path = "/boot/EFI/BOOT/STAGE.EFI";
            push_err.clear();
            if (!cli.PushFile(efi_path, staged_path, crc, bytes, push_err)) {
                keel::println("error: failed to upload EFI payload: {}", push_err.as_ref());
                return 1;
            }
        }
        keel::println("uploaded {} ({} bytes, crc32=0x{:08x}) -> {}", efi_path, bytes, crc, staged_path);
        String params("{\"srcPath\":\"");
        keel::discard(json_escape_append(staged_path, params));
        char tail[96]{};
        params.append(format_buf(tail, "\",\"crc32\":{},\"reboot\":{}}}", crc, do_reboot ? "true" : "false"));
        if (!cli.Call("ota.deploy_efi", params.as_ref(), resp, 120000u)) {
            keel::println("error: ota.deploy_efi rpc failed or timed out");
            return 1;
        }
        keel::println("{}", resp.as_ref());
        return 0;
    }

    keel::println("error: unknown or incomplete command '{}'", cmd);
    return 2;
}
