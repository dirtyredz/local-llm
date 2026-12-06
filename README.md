# local-llm

Sets up and runs the household local-LLM host: the GPU box **gpubox-os** (192.0.2.10).
It serves the local coding model and Command Deck's local voice brain (see command-deck dk-dcfec30a,
docs/plans/2026-12-05-local-voice-stack.md).

- Hardware: i9-13900K, 128 GB RAM, RTX 4080 16 GB (driver 560.94), Samsung 990 PRO 2 TB, Windows 10 Home, Wi-Fi.
- Access from devpc: `ssh user@192.0.2.10` (admin, PowerShell shell).
- Working directory on the box: `C:\local-llm\` (everything this project installs or stores lives there).
- Power: sleep, hibernate and hybrid sleep off; Wi-Fi power saving off (2026-12-06).

## Network pin and Tailscale (S1f, 2026-12-06)

- **Wi-Fi MAC `00:00:00:00:00:02`** is the address to reserve at 192.0.2.10 in the UniFi main router
  (fixed-IP DHCP reservation, name "gpubox"; Windows stays on DHCP). The Ethernet NIC
  (`00:00:00:00:00:01`) is disconnected with no IP, so it is not reserved. Reservation DONE 2026-12-06 (UniFi fixed IP, network Default, read-back verified, no conflict). UniFi API notes: use curl.exe -k (PS 5.1 Invoke-RestMethod fails TLS); the hostname secret already includes https://. To pin the Ethernet NIC later, ask Skippy. Removal:
  remove it in UniFi (Client Devices > gpubox > Settings > Fixed IP Address off).
- **Tailscale** installed by `scripts/network/tailscale.ps1` (run on the box, `-DryRun` first): signed MSI
  from pkgs.tailscale.com, kept in `C:\local-llm\downloads\tailscale\`; the install itself lands in
  `C:\Program Files\Tailscale\` (unavoidable). The service starts automatically at boot; node name
  `gpubox`; `tailscale up --unattended` ran in the background (output `C:\local-llm\logs\tailscale-up.log`,
  login approved by the owner 2026-12-06; tailnet IP 192.0.2.30, direct 16 ms from devpc). No exit node, no subnet routing. winget's source was
  broken on this box (0x8a15000f), hence the direct MSI.
- **Firewall:** one extra rule, `local-llm tailnet`: inbound TCP 8080, 8081, 8082 from `100.64.0.0/10`
  (all profiles). The LAN rules `local-llm TCP <port>` are unchanged.
- **Rollback:** `tailscale logout` (then uninstall "Tailscale" in Apps, or `msiexec /x` the MSI);
  `Remove-NetFirewallRule -DisplayName 'local-llm tailnet'`; delete the node in the Tailscale admin console.
