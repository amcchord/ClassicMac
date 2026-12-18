# 9. Networking & Virtual Printing

ClassicMac connects your classic Macs to the modern Internet, your local physical LAN, host-only virtual networks, or multi-VM peer Ethernet LANs, and includes a built-in **Virtual Print System** (`LPD`, `IPP`, and `JetDirect`) that turns PostScript jobs from System 7, Mac OS 8/9, and Mac OS X Tiger into **searchable PDFs** or sends them straight to **any real printer** on your host computer.

---

## Networking Modes (`Get Info → Network`)

Networking is enabled by default (`"networking": true`, controlled by **Enable Ethernet networking** in **Get Info → Network** or **General Information**). Choose any of five QEMU network backends per machine:

<p align="center">
  <img src="../screenshots/manual/get-info-network.png" width="540" alt="Get Info Network pane showing Connection Mode, Host Interface discovery, Port Forwarding, Adapter model, and MAC Address controls">
</p>

| Mode (`networkMode`) | Host Mechanism | Use Case |
| :--- | :--- | :--- |
| **`user` (Shared NAT / SLIRP, Default)** | Zero-privilege QEMU user-mode stack (`10.0.2.0/24`) | General Internet access, **Port Forwarding** (`hostfwd`), and **Virtual Printing** (`10.0.2.4`). |
| **`bridged` (Bridged Network)** | macOS `vmnet` (`ClassicMacNetHelper` via `dgram`), Linux `-nic bridge`, Windows `-nic tap` | Guest receives its own LAN IP via your router’s DHCP server, visible directly to other devices on the network. |
| **`shared` (VMnet Shared NAT)** | macOS `vmnet` `VMNET_SHARED_MODE` (`ClassicMacNetHelper`) | Host-managed NAT subnet with optional custom IPv4 CIDR (`networkSubnetCIDR`, e.g. `192.168.64.1/24`). |
| **`host` (Host-Only Network)** | macOS `vmnet` `VMNET_HOST_MODE` (`ClassicMacNetHelper`) | Private isolated network reachable only between this Mac and guest VMs (with optional `networkSubnetCIDR`). |
| **`socket` (Virtual LAN)** | QEMU `-nic socket` (`mcast`, `listen`, `connect`) | Connects multiple ClassicMac VMs together over UDP multicast (default `230.0.0.1:1234` on macOS/Linux) or TCP `listen`/`connect` streams (default `127.0.0.1:4444` on Windows, where Winsock2 forbids direct multicast group `bind()`). |

### Bridged, VMnet Shared & Host-Only on macOS (`ClassicMacNetHelper`)

Apple restricts `vmnet` interface creation (`VMNET_BRIDGED_MODE`, `VMNET_SHARED_MODE`, `VMNET_HOST_MODE`) to privileged services or apps carrying the `com.apple.vm.networking` entitlement. To keep Standard/Shared NAT zero-config while supporting full LAN bridging:

1. ClassicMac discovers host BSD interfaces (such as `en0` Ethernet and Wi-Fi) via `vmnet_copy_shared_interface_list()` (`CVMNetInfo`) and `SCNetworkInterfaceCopyAll()`.
2. When you click **Install Helper** in **Get Info → Network**, ClassicMac registers its bundled LaunchDaemon (`Contents/Library/LaunchDaemons/com.classicmac.nethelper.plist` / `ClassicMacNetHelper`) with `SMAppService.daemon` (approve once in **System Settings → General → Login Items**).
3. At VM launch, `NetHelperSession` connects over `/var/run/com.classicmac.nethelper.sock` (or `CLASSICMAC_NETHELPER_SOCKET`), creates a private `AF_UNIX` datagram socket pair inside `/tmp/ClassicMac-<uid>/`, and connects QEMU via `-netdev dgram` + `-net nic,model=...,netdev=net0`.

```mermaid
flowchart LR
    VM["Guest Mac NIC (sungem / rtl8139 / e1000 / dp83932)"] -->|"AF_UNIX SOCK_DGRAM"| NETDEV["QEMU (-netdev dgram,id=net0)"]
    NETDEV -->|"Local Unix Datagram Socket"| HELPER["ClassicMacNetHelper (SMAppService LaunchDaemon)"]
    HELPER -->|"vmnet_read / vmnet_write"| VMNET["macOS vmnet.framework (Bridged en0 / Shared / Host-Only)"]
```

### Emulated Network Adapters & MAC Addresses

You can leave **Adapter** (`networkNICModel`) on **Automatic** or choose an explicit controller supported by your machine family:

| Machine Family | Emulated NIC (`networkNICModel`) | Notes |
| :--- | :--- | :--- |
| **Quadra 800** | `dp83932` | Onboard National Semiconductor SONIC Ethernet. Custom MACs (`networkMACAddress`) must start with Apple’s `08:00:07` OUI prefix. |
| **Power Mac G4, G5 & Mac OS X** | `sungem` *(default)* | Onboard Apple SunGEM Gigabit Ethernet (supported out of the box in Mac OS 9 & Mac OS X). |
| **Power Mac G4 (Legacy 8.5/8.6)** | `rtl8139` *(default with Virtio)* | Realtek 8139 (`rtl8139.romfile=`, `rtl8139.tx-delay-ns=1000000`) automatically selected when `useVirtioDisk` is enabled. |
| **Optional PCI NICs (Power Mac / OS X / G5)** | `ne2k_pci`, `pcnet`, `e1000` | Selectable for specialized guest driver compatibility (`e1000` on Intel/PPC Mac OS X extensions or Open Transport drivers). |

> [!NOTE]
> **Virtual Printing Requires SLIRP (`user`) or Offline Mode:** QEMU’s `guestfwd` rules (`10.0.2.4:515/631/9100`) only run on SLIRP (`"networkMode": "user"` or `"networking": false` with `"printingEnabled": true`). When a machine uses `bridged`, `shared`, `host`, or `socket` networking, the virtual `PrintServer` is automatically disabled (`Get Info → Printing` shows a status reminder).

### Port Forwarding in Shared NAT (`SLIRP`)

After adding a port forward, type a name in the row’s **Label** field and save with **OK**. Each label holds up to 64 characters. It identifies the rule locally and does not change the ports or bind address.

In **Shared NAT (SLIRP)** mode, use the **Port Forwarding** editor in **Get Info → Network** across **macOS**, **Windows**, and **Linux** (choosing **TCP** or **UDP**, Host IP defaulting to `127.0.0.1`, Host Port, and Guest Port, then clicking **Add** or **Remove**, persisted under `networkPortForwards`) to expose guest services—such as SSH on Mac OS X Tiger (`hostPort: 18022` → `guestPort: 22`) or an FTP/web server inside Mac OS 9—to `127.0.0.1` on the host.

### QEMU SLIRP User-Mode Networking Details (`10.0.2.0/24`)

When `networkMode` is omitted or `"user"`, QEMU's SLIRP router provides a built-in DHCP server and virtual subnet with zero host privileges required:

| Role | IP Address | Purpose |
| :--- | :--- | :--- |
| **Guest Mac (DHCP)** | `10.0.2.15` | Default IP assigned to your classic Mac (subnet mask `255.255.255.0`). |
| **Gateway / Router** | `10.0.2.2` | Virtual SLIRP router to your host's network/Internet. |
| **DNS Server** | `10.0.2.3` | Virtual DNS proxy forwarding lookups through your host OS. |
| **Virtual Print Host** | `10.0.2.4` | Forwarded via QEMU `guestfwd` to ClassicMac's host `PrintServer`. |
| **Retro Web Proxy (Explicit)** | `10.0.2.5:8080` | Optional explicit HTTP proxy address when **Retro Web Proxy** is enabled (outbound TCP `:80` is also intercepted transparently without guest configuration). |

### Classic Mac OS TCP/IP Setup

Ready-to-run Library editions come pre-configured for Ethernet DHCP. If you install Mac OS yourself:

1. Open **Apple Menu → Control Panels → TCP/IP**.
2. Set **Connect via:** to **Ethernet** (or **Ethernet built-in**).
3. Set **Configure:** to **Using DHCP Server** (or enter Manual values: IP `10.0.2.15`, Subnet Mask `255.255.255.0`, Router `10.0.2.2`, Name server `10.0.2.3`).
4. Close the window and click **Save** when prompted.

In **Mac OS X 10.4.11 Tiger**, **Built-in Ethernet** automatically receives `10.0.2.15` via DHCP out of the box.

### What Works & SLIRP Limitations

- **Web browsing & downloads:** Vintage HTTP/TLS clients such as **Classilla** (on Mac OS 8.6–9.2.2), **iCab**, **Internet Explorer**, **Netscape**, and **Safari** (on Mac OS X Tiger) connect seamlessly through your host's Internet connection. Because 1990s/2000s browsers lack modern TLS 1.2/1.3 ciphers and WebP/AVIF decoders, enable ClassicMac's built-in **[Retro Web Proxy](#built-in-retro-web-proxy-https-to-http)** below to browse modern HTTPS websites directly over HTTP.
- **FTP & AppleShare over TCP/IP:** **Transmit 1.6** (included on `ClassicMacTools.iso`) and **Chooser → AppleShare → Server IP Address…** connect cleanly to TCP/IP servers on your LAN or the Internet.
- **No raw ICMP `ping`:** QEMU SLIRP translates TCP and UDP sockets at user space without raw ICMP privileges, so `ping` from the guest to external hosts times out even when web browsing works normally.
- **No inbound LAN discovery or EtherTalk:** Guest Macs sit behind QEMU's NAT at `10.0.2.15` and cannot receive unsolicited inbound connections or broadcast AppleTalk DDP packets across your physical LAN.
- **Offline printing mode:** If you uncheck **Enable Ethernet networking** (`networking: false`) while **Enable virtual printer** is checked, ClassicMac passes `user,restrict=on` so the guest stays isolated from the Internet while still reaching the virtual printer at `10.0.2.4`.

---

## Built-In Retro Web Proxy (HTTPS to HTTP)

ClassicMac 5.6.0 includes an optional, built-in **Retro Web Proxy** (`"retroWebProxy": false` by default) that lets vintage browsers—including **Safari** (Mac OS X), **Classilla**, **iCab**, **Internet Explorer**, and **Netscape** across **Quadra 800**, **Power Mac G4**, **Power Mac G4 — Mac OS X**, and **Power Mac G5**—open today's HTTPS websites directly on **macOS**, **Windows**, and **Linux**.

### Enabling & Using the Retro Web Proxy

1. Shut down your Mac and open **Get Info… → Network**.
2. Keep **Enable Ethernet networking** checked and **Connection Mode** set to **Shared NAT (SLIRP)** (`"networkMode": "user"`).
3. Check **Retro Web Proxy (HTTPS → HTTP)** (`"retroWebProxy": true`) and click **OK**.
4. Start up the Mac and browse using plain **`http://`** URLs (for example `http://en.wikipedia.org` or `http://macintoshgarden.org`):
   - **Zero-config transparent mode (default):** ClassicMac's patched QEMU SLIRP (`net/slirp.c`) intercepts outbound non-private IPv4 TCP port **`80`** connections directly in-process (zero child forks) and redirects them to ClassicMac's loopback proxy (`127.0.0.1:<port>`). You do **not** need to change any proxy setting inside classic Mac OS or Mac OS X.
   - **Explicit proxy address (`10.0.2.5:8080`):** If you prefer setting an explicit HTTP proxy inside a browser or Mac OS X Network Preferences, point HTTP Proxy to **`10.0.2.5`** port **`8080`** (supported both directly by patched SLIRP and via Unix `guestfwd` fallback).
   - **Direct port `443`:** Outbound TCP port `443` stays direct SLIRP NAT so modern TLS-capable guest tools (such as `curl` or `InterWebPPC`) continue working unmodified. HTTP `CONNECT` tunneling is intentionally declined (`501` on macOS, `405` on Windows/Linux).

```mermaid
sequenceDiagram
    participant Browser as "Guest Browser (Safari / Classilla / IE / Netscape)"
    participant SLIRP as "QEMU SLIRP (Port 80 Transparent or 10.0.2.5:8080)"
    participant Proxy as "ClassicMac Retro Web Proxy (127.0.0.1:ephemeral)"
    participant Origin as "Modern HTTPS Web Server (TLS 1.2 / 1.3)"

    Browser->>SLIRP: "GET http://example.com/ (HTTP/1.0 or 1.1)"
    SLIRP->>Proxy: "Redirect directly to 127.0.0.1:<port> (no fork)"
    Proxy->>Proxy: "SSRF / Private-IP / DNS check & 64-conn cap"
    Proxy->>Origin: "Dial validated IP over TLS 1.2/1.3 (SNI + cert verify)"
    Origin-->>Proxy: "HTTPS response (HTML, CSS, JS, JSON, plist, WebP/AVIF)"
    Proxy->>Proxy: "Rewrite https:// -> http://, unwrap noscript/data-src, transcode WebP/AVIF"
    Proxy-->>Browser: "Plain HTTP response with stripped HSTS/CSP/Secure cookies"
```

### Compatibility Rewriting & Image Transcoding

To make modern websites readable in 20–30-year-old browsers, `RetroWebProxy` (`app/Sources/ClassicMac/RetroWebProxy.swift` on macOS, `native/src/web_proxy.cpp` on Windows/Linux) applies clean-room HTTP/1.0–1.1 translation:

- **TLS 1.2/1.3 termination with HTTP fallback:** Upgrades outbound fetches to HTTPS over your host OS's modern TLS stack (with SNI and strict system certificate validation), automatically falling back to plain HTTP for vintage servers that do not support HTTPS.
- **Header & cookie normalization:** Strips `Strict-Transport-Security`, `Content-Security-Policy`, `Upgrade-Insecure-Requests`, hop-by-hop `Transfer-Encoding`, and `Content-Encoding` (after decompressing gzip/deflate bodies, returning `502` if decompression fails), normalizes `308` redirects to `301`, rewrites `Location:` headers from `https://` to `http://`, and strips `Secure`, `SameSite`, and `Partitioned` cookie attributes so classic browsers can stay logged in.
- **Link, script & Software Update rewriting:** Rewrites `https://` and JSON-escaped `https:\/\/` URLs across HTML, CSS, JavaScript, JSON, XML, and **Apple Software Update** `.sucatalog`/`.dist` plists.
- **Legacy HTML & image compatibility:** Unwraps non-redirect `<noscript>` blocks (preserving `<meta http-equiv="refresh">`), promotes lazy `data-src` / `data-lazy-src` attributes on `<img>` tags, and transcodes modern **WebP** and **AVIF** images on the fly into **JPEG** (opaque) or **PNG** (alpha) with strict pre-decode dimension caps (`<= 8192 × 8192`, `<= 32 MP`).

### Security & Privacy Safeguards

Because the proxy bridges an untrusted retro guest to your host network stack, ClassicMac enforces defense-in-depth protections:

- **Loopback-only & bounded resources:** Listens exclusively on `127.0.0.1` (ephemeral port), enforces a **64-connection** limit (HTTP `503` when busy) and a **32 MiB** streaming response-body cap, and runs only while the VM is running.
- **Direct-IP dialing & strict SSRF blocklist:** Resolves hostnames first, validates every address, and dials the validated IP directly (blocking DNS rebinding and host proxy bypass). Requests targeting loopback (`127.0.0.0/8`, `::1`), RFC 1918 private LANs (`10/8`, `172.16/12`, `192.168/16`), CGNAT (`100.64/10`), link-local / cloud metadata (`169.254/16`, `fe80::/10`), IPv6 ULA (`fc00::/7`), deprecated `::/96`, IPv4-mapped / NAT64 addresses, obscure octal/hex/integer IPv4 forms, IPv6 `%zone` IDs, port `0`, or `localhost` / `.local` / `.internal` hostnames are blocked with **HTTP 403**.
- **Mode & family gating:** Retro Web Proxy requires **Shared NAT (SLIRP)** mode with Ethernet enabled; it is unavailable when networking is disabled, in `bridged` / `shared` / `host` / `socket` modes, or on **Apple / Bandai Pippin** and **Copland D11E4**.

---

## ClassicMac Virtual Print System

The virtual printer is **off by default** (`"printingEnabled": false`) and can be enabled per machine in **Get Info → Printing** (available on Quadra 800, Power Mac G4, and Mac OS X across macOS, Windows, and Linux; unavailable on Copland D11E4 and Pippin).

<p align="center">
  <img src="../screenshots/manual/get-info-printing.png" width="540" alt="Get Info Printing pane showing Enable virtual printer, Save as PDF (Printed PDFs), Refresh Printers, Print Test Page, and 10.0.2.4 connection details">
</p>

### How Print Jobs Travel from Guest to Host

When virtual printing is enabled, ClassicMac starts a local `PrintServer` (macOS Swift `PrintServer.swift` / Windows & Linux `native/src/printer.cpp`) listening on host loopback `127.0.0.1` across three protocols, and wires QEMU's SLIRP `guestfwd` rules to forward traffic aimed at **`10.0.2.4`**:

| Protocol | Guest Target (`10.0.2.4`) | Host Loopback Listener | Notes |
| :--- | :--- | :--- | :--- |
| **LPD / LPR** (RFC 1179) | `10.0.2.4:515` (queue `classicmac`) | `127.0.0.1:<lpdPort>` | Used by Classic Mac OS **LaserWriter 8** Desktop Printers; handles Mac OS 9 `Desktop PrintMonitor` leading NUL padding and duplicate subcommand headers. |
| **IPP** (RFC 8010/8011) | `ipp://10.0.2.4:631/printers/classicmac` | `127.0.0.1:<ippPort>` | HTTP/1.1 binary IPP supporting `Get-Printer-Attributes`, `Validate-Job`, `Create-Job`, `Send-Document`, `Print-Job`, `Cancel-Job`, `Get-Job-Attributes`, `Get-Jobs`, chunked bodies, and `100-continue`. |
| **AppSocket / HP JetDirect** | `10.0.2.4:9100` | `127.0.0.1:<rawPort>` | Accepts raw PostScript or PDF TCP streams (up to 64 MiB per job, stripping `0x04` EOT bytes). |

On macOS, QEMU bridges each `guestfwd` stream via `/usr/bin/nc 127.0.0.1 <port>`; on Windows and Linux, QEMU invokes ClassicMac's built-in `--tcp-bridge 127.0.0.1 <port>` helper (`native/src/machine.cpp`).

```mermaid
sequenceDiagram
    participant App as "Classic Mac App (SimpleText / Word)"
    participant LW as "LaserWriter 8 & Desktop PrintMonitor"
    participant SLIRP as "QEMU SLIRP (guestfwd 10.0.2.4:515/631/9100)"
    participant PS as "ClassicMac PrintServer (127.0.0.1)"
    participant Host as "Ghostscript (gs) or Host CUPS/WinSpool Printer"

    App->>LW: "File -> Print... (PostScript Job)"
    LW->>SLIRP: "Send LPR/IPP/JetDirect job to 10.0.2.4"
    SLIRP->>PS: "Forward TCP stream to loopback listener"
    PS->>PS: "Strip EOT (0x04), validate <= 64 MiB, extract %%Title / job-name"
    alt "Target = Save as PDF"
        PS->>Host: "gs -sDEVICE=pdfwrite -> Printed PDFs/YYYY-MM-DD HH.mm.ss - Title.pdf"
    else "Target = Host Printer"
        PS->>Host: "Convert PS to PDF via gs (if present) and submit via lp / WinSpool"
    end
```

### Output Destinations: Save as PDF vs. Host Printers

Use the **Printer:** pop-up in **Get Info → Printing** to choose where print jobs go:

- **Save as PDF (`"printerName": "pdf"`):**
  - Converts incoming PostScript jobs to searchable PDF using **Ghostscript** (`gs -q -dBATCH -dNOPAUSE -dSAFER -sDEVICE=pdfwrite` on macOS/Linux, or `gswin64c.exe` / `gswin32c.exe` on Windows; jobs already starting with `%PDF-` are saved directly).
  - **Output folder:** If the machine has a valid **Shared Folder** configured, PDFs are saved into **`<Shared Folder>/Printed PDFs/`** so they appear inside the guest too; otherwise they are saved into **`~/Documents/ClassicMac/Printed PDFs/`** (`HostPrinterManager.defaultPDFOutputDirectory`).
  - Filenames are timestamped and sanitized automatically: `YYYY-MM-DD HH.mm.ss - <Job Name>.pdf`.
- **System Default Printer (`"printerName": nil`) or Specific Host Printer:**
  - ClassicMac discovers local queues via `/usr/bin/lpstat -p -l` and `lpstat -d` on macOS/Linux (or `EnumPrintersW` on Windows). Click **Refresh Printers** to rescan queues.
  - When Ghostscript (`gs`) is installed (for example via `brew install ghostscript` on macOS), ClassicMac converts PostScript jobs to PDF before passing them to `/usr/bin/lp -d <queue>`, so modern **AirPrint** and raster inkjet/laser printers work without native PostScript hardware. Without Ghostscript, ClassicMac passes `document-format=application/postscript` directly to `lp` (requiring a PostScript-capable printer).
- **Print Test Page:** Click **Print Test Page** in **Get Info → Printing** at any time to verify your Ghostscript installation, PDF output folder, or physical printer without even booting a Mac.

---

## Zero-Config Offline Mac OS 9 Provisioning (`GuestPrinterProvisioner`)

On **macOS**, when you enable virtual printing for a **Power Mac G4** hard-disk boot (`GuestPrinterProvisioner.swift`), ClassicMac automatically provisions a ready-to-use **`ClassicMac Printer`** Desktop Printer before QEMU launches:

```mermaid
flowchart TD
    BOOT["Start Power Mac G4 (printingEnabled=true, macOS)"] --> CHECK{"Booting from Hard Disk and disk.img Exists?"}
    CHECK -->|"No"| LAUNCH["Launch QEMU Directly"]
    CHECK -->|"Yes"| ATTACH["hdiutil attach disk.img (CRawDiskImage, -nobrowse)"]
    ATTACH --> LW8{"System Folder:Extensions:LaserWriter 8 Exists?"}
    LW8 -->|"No"| DETACH["hdiutil detach and Launch QEMU"]
    LW8 -->|"Yes"| CUSTOM{"Non-ClassicMac Desktop Printer Already Exists?"}
    CUSTOM -->|"Yes (Preserve User Setup)"| DETACH
    CUSTOM -->|"No"| PROV["Enable Desktop Printing Extensions and Control Strip"]
    PROV --> WRITE["Write Desktop Folder:ClassicMac Printer (Configuration PAPA/alis, Spooler, DesktopPrinters DB)"]
    WRITE --> SYS["Update System STR/alis -8192 and LaserWriter 8 PAPA -8192 for 10.0.2.4"]
    SYS --> DETACH
```

Specifically, `GuestPrinterProvisioner`:
1. Mounts `disk.img` temporarily using `hdiutil attach -imagekey diskimage-class=CRawDiskImage -nobrowse`.
2. Checks `System Folder:Extensions:LaserWriter 8` and aborts cleanly (without overwriting) if you already created your own custom Desktop Printer on the Desktop.
3. Re-enables `Desktop Printer Spooler`, `Desktop PrintMonitor`, `Desktop Printer Menu` (from `Extensions (Disabled)`), and `Printer Selector` (from `Control Strip Modules (Disabled)`).
4. Selects the best available PPD (preferring `LaserWriter Color 12/600 PS`), builds `Desktop Folder/ClassicMac Printer/` (`Configuration` resource fork `dtpc`/`dcdc` with `PAPA -8192` pointing to `10.0.2.4`, queue `classicmac`, zone `=LPR`), registers `TheVolumeSettingsFolder/DesktopPrinters DB`, and sets `System` and `LaserWriter 8` default printer resources (`-8192`).
5. Detaches the disk cleanly before QEMU boots—so **ClassicMac Printer** is already selected and ready on first launch.

---

## Manual Guest Printer Setup

If you are running **Mac OS 8 / System 7.5.5**, **Mac OS X 10.4 Tiger**, or a Power Mac on **Windows/Linux** (where offline `hdiutil` provisioning does not run), set up the printer once inside the guest:

### Mac OS 8.1 – 9.2.2 (Desktop Printer Utility)

1. Open **Macintosh HD → Applications (Mac OS 9) → Utilities → Desktop Printer Utility** (or **Apple Extras → Apple LaserWriter Software → Desktop Printer Utility**).
2. Choose **LaserWriter 8** and select **Printer (LPR)**, then click **OK**.
3. Under **PostScript Printer Description (PPD) File**, click **Change…** and choose **LaserWriter Color 12/600 PS** (or **Generic** for black-and-white / universal PostScript).
4. Under **LPR Printer Selection**, click **Change…**:
   - **Printer Address:** `10.0.2.4`
   - **Queue:** `classicmac`
5. Click **Verify** (optional), click **Create…**, save as **ClassicMac Printer** on the Desktop, and verify it is selected as the default printer (**Printing → Set Default Printer** or via the Control Strip **Printer Selector**).

> [!TIP]
> **System 7.5.5 on Quadra 800:** Stock System 7.5.5 predates Mac OS 8's built-in LPR Desktop Printer Utility. To print from System 7.5.5, select **LaserWriter 8** in **Chooser**, choose **Print → Destination: File** to save a `.ps` PostScript file into your **Shared Folder** (see [Chapter 8](08-media-tools-and-sharing.md)), or print via an add-on MacTCP LPR spooler targeting `10.0.2.4` queue `classicmac`.

### Mac OS X 10.4.11 Tiger (Printer Setup Utility)

1. Open **Applications → Utilities → Printer Setup Utility** (visible in [Chapter 7's Tiger screenshot](07-display-3d-graphics-and-sound.md)).
2. Click **Add** in the Printer List window, then select **IP Printer** in the toolbar.
3. Configure the connection:
   - **Protocol:** **Line Printer Daemon - LPD** *(or **HP JetDirect - Socket** or **Internet Printing Protocol - IPP**)*
   - **Address:** `10.0.2.4`
   - **Queue:** `classicmac` *(leave blank for JetDirect Socket `9100`; use `printers/classicmac` for IPP)*
   - **Name:** `ClassicMac Printer`
   - **Print Using:** **Generic PostScript Printer** *(or **Apple Color LaserWriter 12/600** for color PostScript)*
4. Click **Add**. Any document you print in Mac OS X now flows directly to **Printed PDFs** or your host printer.

---

**Previous:** [8. Media Drawer, ClassicMac Tools CD & Shared Folders](08-media-tools-and-sharing.md) · **Next:** [10. Creating, Packaging & Serving Custom Images](10-creating-and-serving-images.md)
