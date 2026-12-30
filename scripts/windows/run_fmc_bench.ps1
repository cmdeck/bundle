param(
    [string]$HostIp = "192.168.1.77",
    [int]$UdpPort = 50000,
    [int]$Mtu = 9000,
    [int]$Packets = 20000,
    [int]$PayloadBytes = 0,
    [int]$StallMs = 0,
    [int]$StallAtPkt = 5000
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..\..")
$CtlExe = Join-Path $RepoRoot "bundle\build\Release\cmdeck_ctl.exe"

if (-not (Test-Path $CtlExe)) {
    throw "cmdeck_ctl.exe not found at $CtlExe"
}

if ($PayloadBytes -le 0) {
    # Max unfragmented UDP payload: MTU - 20 (IPv4) - 8 (UDP)
    $PayloadBytes = $Mtu - 28
}

Write-Host "=== [1/5] Checking link & switching cmdeck MTU to $Mtu ===" -ForegroundColor Cyan
& $CtlExe --host $HostIp mtu $Mtu
& $CtlExe --host $HostIp hw net

if ($Mtu -ge 9000) {
    Write-Host "=== [2/5] Verifying unfragmented Jumbo ICMP (DF, 8972 B payload = 9000 IP = 9014 L2) ===" -ForegroundColor Cyan
    & ping.exe -n 4 -f -l 8972 $HostIp
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Jumbo ping failed! Ensure Windows Ethernet adapter has '*JumboPacket = 9014 Bytes' enabled in Administrator PowerShell:"
        Write-Host '  Set-NetAdapterAdvancedProperty -Name "Ethernet" -RegistryKeyword "*JumboPacket" -DisplayValue "9014 Bytes"' -ForegroundColor Yellow
        exit 1
    }
} else {
    Write-Host "=== [2/5] Verifying ICMP ping (1472 B DF) ===" -ForegroundColor Cyan
    & ping.exe -n 4 -f -l 1472 $HostIp
}

Write-Host "=== [3/5] Spawning /data/apps/fmc_bench.app (SO_RCVBUF = 25 MiB) on cmdeck ===" -ForegroundColor Cyan
& $CtlExe --host $HostIp spawn /data/apps/fmc_bench.app

if (-not ("FmcBurstSender" -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public static class FmcBurstSender {
    private static void WriteLe32(byte[] b, int off, uint v) {
        b[off + 0] = (byte)(v & 0xFF);
        b[off + 1] = (byte)((v >> 8) & 0xFF);
        b[off + 2] = (byte)((v >> 16) & 0xFF);
        b[off + 3] = (byte)((v >> 24) & 0xFF);
    }

    private static void WriteLe64(byte[] b, int off, ulong v) {
        WriteLe32(b, off, (uint)(v & 0xFFFFFFFFUL));
        WriteLe32(b, off + 4, (uint)(v >> 32));
    }

    public static string RunBurst(string hostIp, int port, int packets, int payloadBytes, int stallMs, int stallAtPkt) {
        using (Socket s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp)) {
            s.SendBufferSize = 16 * 1024 * 1024;
            s.ReceiveTimeout = 2000;
            IPEndPoint dst = new IPEndPoint(IPAddress.Parse(hostIp), port);
            s.Connect(dst);

            byte[] ctrl = new byte[16];
            ctrl[0] = (byte)'F'; ctrl[1] = (byte)'M'; ctrl[2] = (byte)'C'; ctrl[3] = (byte)'1';
            WriteLe32(ctrl, 4, 0u); // RESET
            WriteLe32(ctrl, 8, (uint)stallMs);
            WriteLe32(ctrl, 12, (uint)stallAtPkt);

            byte[] rx = new byte[512];
            string readyJson = null;
            for (int attempt = 0; attempt < 25; ++attempt) {
                s.Send(ctrl);
                try {
                    s.ReceiveTimeout = 200;
                    int got = s.Receive(rx);
                    if (got > 0) {
                        readyJson = Encoding.ASCII.GetString(rx, 0, got).Trim();
                        break;
                    }
                } catch (SocketException) {
                    Thread.Sleep(50);
                }
            }
            if (readyJson == null) {
                throw new Exception("Timed out waiting for fmc_bench.app READY handshake on UDP :" + port);
            }
            Console.WriteLine("Receiver ready: " + readyJson);

            byte[] pkt = new byte[payloadBytes];
            for (int i = 16; i < payloadBytes; ++i) pkt[i] = (byte)((i * 31 + 7) & 0xFF);
            pkt[0] = (byte)'F'; pkt[1] = (byte)'M'; pkt[2] = (byte)'C'; pkt[3] = (byte)'1';
            WriteLe32(pkt, 4, 1u); // DATA

            Stopwatch sw = Stopwatch.StartNew();
            for (ulong seq = 0; seq < (ulong)packets; ++seq) {
                WriteLe64(pkt, 8, seq);
                s.Send(pkt);
            }
            sw.Stop();
            double elapsedUs = sw.Elapsed.TotalMilliseconds * 1000.0;
            double txMbps = ((double)packets * payloadBytes * 8.0) / (elapsedUs > 1.0 ? elapsedUs : 1.0);
            Console.WriteLine(string.Format("Host TX burst complete: {0} pkts x {1} B ({2:F2} MiB) in {3:F2} ms ({4:F1} Mbps)",
                packets, payloadBytes, (packets * (double)payloadBytes) / (1024.0 * 1024.0), sw.Elapsed.TotalMilliseconds, txMbps));

            Thread.Sleep(50);
            WriteLe32(ctrl, 4, 2u); // STOP & REPORT
            WriteLe64(ctrl, 8, (ulong)packets);
            s.ReceiveTimeout = 2000;
            for (int attempt = 0; attempt < 5; ++attempt) {
                s.Send(ctrl);
                try {
                    int got = s.Receive(rx);
                    if (got > 0) {
                        return Encoding.ASCII.GetString(rx, 0, got).Trim();
                    }
                } catch (SocketException) { }
            }
            throw new Exception("Timed out waiting for STOP report from fmc_bench.app");
        }
    }
}
"@
}

Write-Host "=== [4/5] Running FMC burst ($Packets pkts x $PayloadBytes B, stall=${StallMs}ms @ pkt $StallAtPkt) ===" -ForegroundColor Cyan
$Report = [FmcBurstSender]::RunBurst($HostIp, $UdpPort, $Packets, $PayloadBytes, $StallMs, $StallAtPkt)
Write-Host "cmdeck fmc_bench.app report:" -ForegroundColor Green
Write-Host "  $Report" -ForegroundColor Green

Write-Host "=== [5/5] Post-burst hardware NIC & NetStack telemetry ===" -ForegroundColor Cyan
& $CtlExe --host $HostIp hw net
