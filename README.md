# RipStation

**0.0.1 · ALFA**

RipStation monitors optical drives on a Windows PC. Choose the output format and destination for each media type in a browser. Each drive runs independently, so you can copy a disc to a NAS while another drive extracts audio.

Ruby and Puma serve the dashboard. Settings, job history and logs live in local files.

## Private copies only

**RipStation is free of charge and exclusively for lawful private copying.** Use it to archive your own data discs, audio CDs, DVDs, Blu-rays and 4K Ultra HD Blu-rays. Only you may access your copies, including those on a private media server.

> [!WARNING]
> **Some discs can damage your hardware during ripping.** A cracked disc can shatter at high speed inside an optical drive. Inspect each disc before loading it, especially around the center hole. Never insert a disc with cracks, chips, warping or separating layers. Stop the rip immediately if you hear unusual noise or feel excessive vibration. Wait for the drive to stop before ejecting the disc.
>
> You are responsible for checking your discs and using your equipment safely. You rip at your own risk. RipStation’s authors give no guarantee against hardware damage. The [license](LICENSE) limits liability only to the extent permitted by law.

- **Keep the originals.** Keep each original even if it becomes unreadable. Before selling or giving it away, delete every copy you made with RipStation, including backups and converted files.
- **Keep the archive private.** Never make copies for others, upload them for others to access or share them in public, semi-public or invitation-only media libraries. Password protection does not make sharing permissible.
- **Respect copy protection.** Do not use RipStation to bypass copy protection or access controls. Check the law that applies to you before copying. The [EU Copyright Directive, Articles 5 and 6](https://eur-lex.europa.eu/eli/dir/2001/29/oj/eng) leaves the scope of private copying to national law within EU limits.

**The RipStation ZIP contains no disc decryption tools or keys.** The installer can download MakeMKV separately. At startup, RipStation can copy a library from an existing MakeMKV installation into the FFmpeg directory. The private-use and copy protection rules apply regardless of which third-party tools are installed.

### Software license

The [RipStation Private Copy License 1.5](LICENSE) governs RipStation. It permits free redistribution of the software under the same terms. Sales, paid installations, preconfigured hardware sales, ad-funded downloads, commercial use and donations to the project are prohibited.

**No advertising, public recommendations or product presentations.** Section 4.2 prohibits paid and unpaid promotion of RipStation and its forks, including public endorsements and product demonstrations. You may still share the software under the license and publish the required source code, notices, links and technical instructions without promoting it. Mandatory legal rights remain unaffected.

**You are responsible for your own use.** Check your rights before copying any media. Using RipStation to commit or assist a crime or infringe someone else’s rights is prohibited. Section 8.1 limits the authors’ liability to you for misuse to the extent allowed by law. Applicable law determines criminal responsibility.

**RipStation is provided “as is”.** The authors give no voluntary guarantee and exclude all warranties to the extent permitted by law. Mandatory legal rights remain unaffected. Verify your copies and keep independent backups.

**Published or distributed forks must use a different name and their own branding.** Publish the complete source code for each version, including build scripts and instructions, under the same license at or before distribution. Make it free to download without registration. Changes you keep entirely private may remain private.

**A breach ends your permissions immediately.** Stop using and distributing RipStation and its forks and [uninstall them](#updates-and-removal) from every system you control.

**Each individual breach carries a separate contractual penalty** under section 7.2 where agreed and legally enforceable, subject to the development test exception in section 7.3. For each breach, individuals owe one twelfth of their net income after taxes for the preceding calendar year. Organizations owe one twelfth of their total revenue for that year before expenses. Related breaches count separately.

Pay the penalty directly to a charity of your choice. The 30-day deadline starts when you receive a written demand from a copyright holder or its authorized representative identifying the breach. The charity must qualify for tax-deductible donations in your country of residence or the country of the organization’s registered office. The payment itself may be ineligible for a tax deduction. RipStation receives no money. Payment does not restore permission to use the software.

**Development tests.** Developers contributing to the original RipStation project owe no penalty for a breach arising solely from lawful testing necessary for that project. Work solely on an independent fork does not qualify. Only the charitable penalty is waived. All other rules apply, including removal and compensation for loss.

**Compensation for developers.** Under section 7.4, if you breach the license intentionally or negligently, you must compensate affected developers in full for proven losses caused by the breach, to the extent permitted by law. This covers third-party claims and necessary, reasonable expenses such as court fees, legal advice and representation, notary fees, travel in both directions and accommodation. Amounts already recovered for the same loss are deducted. Mandatory rules on liability and legal costs still apply.

**Severability.** If local law makes a term invalid or unenforceable, section 9.1 preserves the remaining terms wherever the law allows. A ruling in one country does not automatically invalidate the same term elsewhere.

The license also lists prohibited uses and sectors. Third-party components retain their own licenses. Read the [full terms on GitHub](https://github.com/chackl1990/ripstation/blob/main/LICENSE) before use or redistribution.

## Initial idea

The idea for RipStation came from trying both Zappiti and R_volution products. I liked being able to put a movie disc in a drive and let the NAS take care of the rest. I could infer a few things from the network settings and the way the devices behaved, but I didn’t know what software was running on the NAS. Even with some networking experience, I felt uneasy about putting a device on my home network when I couldn’t assess its security myself.

I wanted that same convenience for my movies, data discs and audio CDs, with control over what runs on my own PC. Optical discs don’t last forever. I’ve already had to replace several, and years after release a replacement can be hard to find. I wanted to play my private copies from my media server while keeping the originals safely on the shelf, away from daylight, in a dry place with stable temperature and humidity, ideally with climate control.

Audio CDs raised a question of their own. How could I tell whether every sample had been read correctly? Audio CDs have built-in error correction, but they don’t store a checksum for each complete track that I can compare with the extracted audio. That’s why [RipStation checks audio CDs](#audio-cds) against AccurateRip and the CUETools Database. When a single read leaves doubts, RipStation can read the disc several times, compare the results bit by bit and check the combined audio again.

<details open>
<summary>Dashboard · monitored processes, optical drives and a mounted image</summary>

![Dashboard with one process on and one off, a 3D Blu-ray in D, an audio CD in E and a mounted ISO on F](wwwroot/screenshots/dashboard.png)

</details>

## Feature overview

### Supported media and output formats

RipStation detects the disc type and uses the output you selected for it. A check mark shows an available output. You can also [mount an ISO](#mounted-isos) from a local drive or a network share and use the same settings.

| Source media | ISO | 2D MKV | 3D MKV | Audio tracks |
| --- | :---: | :---: | :---: | :---: |
| Audio CD | | | | ✅ |
| Mixed-mode CD | | | | ✅ |
| Data CD | ✅ | | | |
| Video CD (VCD) | ✅ | ✅ | | |
| Super Video CD (SVCD) | ✅ | ✅ | | |
| Data DVD | ✅ | | | |
| DVD-Video | ✅ | ✅ | | |
| Data Blu-ray | ✅ | | | |
| Blu-ray Video | ✅ | ✅ | | |
| 3D Blu-ray | ✅ | ✅ | ✅¹ | |
| Ultra HD Blu-ray (4K) | ✅ | ✅ | | |
| DVD folder (`VIDEO_TS`) | | ✅ | | |
| Blu-ray or UHD folder (`BDMV`) | | ✅ | | |
| 3D Blu-ray folder (`BDMV`) | | ✅ | ✅¹ | |

¹ RipStation can [encode full 3D titles automatically](#full-encode) with their audio, selectable PGS subtitles and chapters. A separate [test clip](#3d-test-clip) lets you check the layout and quality first.

### Video extraction

| Output | Tool | What you get |
| --- | --- | --- |
| [Disc image](#iso-size-checks-and-failed-copies) | Windows Reader (default) or dd | One ISO with a configurable size check and automatic resume after network interruptions |
| VCD or SVCD → MKV | FFmpeg | One MKV per video track, with the original audio and video |
| Blu-ray, UHD or 3D Blu-ray → 2D MKV | [MKVToolNix Direct](#mkvtoolnix-direct) | Copy qualifying playlists directly with mkvmerge, preserving supported audio, subtitles and chapters |
| DVD, Blu-ray or UHD Blu-ray → MKV | MakeMKV | One MKV per qualifying title, including episodes, without re-encoding |
| DVD, Blu-ray, UHD or 3D Blu-ray → 2D MKV | [FFmpeg (Lossless)](#ffmpeg-for-2d-mkv) | Original video, audio, selectable subtitles and chapters for each supported title |
| UHD Blu-ray with separate Dolby Vision layers → MKV | [FFmpeg (Lossless) and mkvmerge](docs/uhd-dolby-vision.md) | One Profile 7 video track with the base layer, enhancement layer and dynamic metadata |
| DVD, Blu-ray, UHD or 3D Blu-ray → 2D MKV | [FFmpeg (Compressed)](#ffmpeg-for-2d-mkv) | H.264 or H.265 video with the same audio, subtitles and chapters. Supports [test clips and quality comparisons](#compare-2d-and-3d-quality-settings) |
| 3D Blu-ray → 2D MKV | MakeMKV + FFmpeg | The original 2D view with the audio, subtitles and chapters extracted by MakeMKV |
| 3D Blu-ray → Half SBS MKV | AviSynth+ with MVCSource and FFmpeg | Side-by-side video at half the original width per eye |
| 3D Blu-ray → Full SBS MKV | AviSynth+ with MVCSource and FFmpeg | Side-by-side video at full width per eye |
| 3D Blu-ray → Test MKV | MVCSource + FFmpeg | A bounded excerpt with all audio tracks, PGS and chapters, 10 minutes by default |

The [minimum title length](#video-discs) for DVD and Blu-ray titles defaults to 10 minutes. Compressed 2D output and both [3D layouts](#3d-blu-ray) support H.264 and H.265 using the CPU, Intel Quick Sync, NVIDIA NVENC or AMD AMF.

### Audio extraction

RipStation saves one file per audio track. WAV is the default. On mixed-mode CDs, RipStation skips the data tracks.

| Lossless | Extension | Audio settings |
| --- | --- | --- |
| WAV | `.wav` | 16-bit stereo PCM, 44.1 kHz |
| FLAC | `.flac` | Compression 0–12, default 5 |
| ALAC (Apple Lossless) | `.m4a` | Compression 0–2, default 2 |
| WavPack | `.wv` | Compression 0–3, default 1 |
| AIFF | `.aiff` | 16-bit stereo PCM, 44.1 kHz |

| Lossy | Extension | Audio settings |
| --- | --- | --- |
| MP3 | `.mp3` | VBR V0–V9 (default V2) or CBR 64–320 kb/s |
| AAC-LC | `.m4a` | 64–320 kb/s, default 192 kb/s |
| Opus | `.opus` | 48–512 kb/s with VBR, constrained VBR or CBR, default 128 kb/s VBR at 48 kHz |
| Ogg Vorbis | `.ogg` | Quality −1 to 10, default 5 |
| Windows Media Audio 2 | `.wma` | 64–320 kb/s, default 192 kb/s |

### Audio quality and verification

- [Verify audio](#audio-cds) against AccurateRip and the CUETools Database (CTDB).
- Use Secure or Burst mode, compare 3, 5 or 7 reads by bit majority and [set repeat speeds](#audio-cd-speed-control) per drive.
- Choose between the majority WAV and a verified CTDB repair when they differ.
- [Identify albums](#album-tags-and-front-covers), embed track tags and cover art, and save the extraction report with the album.
- [Test an encoder](#test-an-encoder) and compare the original and the encoding error using RMS levels and a frequency spectrum.

### Additional features

- [Queue ISOs and disc folders](#iso-and-folder-jobs) from the station PC or a network share. Scan entire collections or add a movie again with different settings.
- [Monitor multiple drives](#quick-start-on-windows-11-x64), rip discs in parallel and track progress, CPU, RAM and [GPU usage](#cpu-ram-and-gpus).
- [Compare 2D and 3D quality settings](#compare-2d-and-3d-quality-settings) using a drive, ISO or disc folder. Download [text logs](#history-logs-and-counters) for individual jobs or drives.
- [Check system and tool versions](#system-and-ruby-console) and read the Ruby console for the current server session.
- [Choose local or network folders](#destinations-and-smb-credentials) by media type and output.
- [Identify movies](#output-names-and-movie-identification) with IMDb and optional TMDB, compare posters and edit names in the queue or during a rip.
- [Configure retries, ejection and shutdown](#changing-automation-during-a-rip) and [monitor third-party tools](#monitor-third-party-processes).
- [Review sign-ins and manage access rules](docs/network-login.md), [review logs and history](#history-logs-and-counters), [back up settings](#backup-and-restore) and [check for updates](#updates-and-removal).

[Settings](#settings-guide) · [Jobs and the queue](#jobs-and-the-queue) · [Troubleshooting](#troubleshooting-a-rip) · [Startup scripts](#local-startup-scripts)

## Quick start on Windows 11 x64

1. Extract the application ZIP to a writable local folder such as `C:\RipStation`. Sign in with the Windows account that will run the station.
2. In File Explorer, check that this account can create, rename and delete a test file in each destination.
3. Run `install\install.bat`. The installer registers a scheduled task named `RipStation-<user SID>`, starts it and opens [the local dashboard](http://127.0.0.1:8080/). On this PC, [set the admin password](#admin-password-and-reset) before using the dashboard or connecting from another device.
4. Open **Settings → Destinations**. Choose a format and enter a folder for each media type you plan to use. **Test write** creates the folder if needed and writes and removes a temporary file.
5. Review **Settings → Automation** before loading media. In particular, choose how to handle [short or failed ISO copies](#iso-size-checks-and-failed-copies).
6. In **Settings → Drives**, enable the drive letters you want to monitor and click **Save settings**. RipStation also detects discs already in the drive. A fresh installation starts with no drives selected.
7. Try a known readable disc. Watch **Dashboard**, then check the destination, file size and result in **History**. Test additional drives and network shares before leaving the station unattended.

The dashboard rearranges the cards whenever you add or remove a drive, including a mounted ISO. On a wide screen, one drive fills the row. Multiple drives share each row equally in groups of up to three. Four drives form a 2 × 2 grid and seven form rows of three, two and two. Narrow screens show one or two cards per row.

The scheduled task starts again at sign-in. Closing the browser or locking Windows leaves the session running. Signing out ends the session. Use `start.bat` and `stop.bat` to control the task manually.

## Settings guide

Open **Settings**, choose a tab and click **Save settings** after editing the form. Start with **Destinations** and **Automation** before enabling drives. The screenshots use simulated media, example paths and sample log entries.

<details>
<summary>General and Drives · naming, log retention and automatic detection</summary>

- **General** sets the station name, daily log retention and [movie identification](#choose-a-movie-before-or-during-a-rip). Select the metadata provider on the station PC. A manual title takes precedence.
- **Drives** controls which letters start a rip on disc insertion. Click **Refresh** after connecting a drive. Leave a drive unchecked for manual quality tests. For a single image, use [Mount ISO](#mounted-isos).

</details>

<details>
<summary>Destinations and Audio CDs · choose what to save and where</summary>

- **Destinations** sets a separate output format and folder for each video disc type. Select **Browse**, enter a local or UNC path and run **Test write**. A blank destination blocks that output. Set **Minimum title length** in minutes and turn **Test clip only** off before a full encode.
- **Audio CDs** sets the track format, compression or bitrate, total reads, repeat speeds and album lookup. **Test** uses a fixed sample and leaves the disc untouched. See [the encoder comparison](#test-an-encoder).

![Destinations showing a lossless Blu-ray copy and a ten-minute Intel QSV Full SBS test](wwwroot/screenshots/video-destinations.png)

</details>

<details>
<summary>Automation · parallel jobs, retries, ejection and ISO checks</summary>

The default allows **one encode and four copies** across all sources. **Additional attempts** sets the retry budget. Leave it at one or higher before starting a [resumable Blu-ray copy](#resuming-a-blu-ray-read). **Stall timeout** sets the maximum time without progress. Leave **Eject after a failed job** off to inspect a disc after an incomplete read.

The [size threshold](#iso-size-checks-and-failed-copies) applies only to ISO files. It cannot turn a short video into a complete MKV.

![Automation with separate encode and copy limits, additional attempts and ISO size checks](wwwroot/screenshots/automation.png)

</details>

<details>
<summary>Network &amp; power, Tools &amp; processes and System · manage the station</summary>

- **Network & power** controls LAN access, proxy trust, login rules and power controls. Configure the listener locally and [review proxy settings](docs/network-login.md) before allowing remote access.
- **Tools & processes** shows installed versions and missing dependencies. On the station PC, use **Retry** for a failed download. [Monitored programs](#monitor-third-party-processes) can start automatically when enabled.
- **System** shows Windows, Ruby, Puma, video encoder checks and the [Ruby console](#system-and-ruby-console). For FFmpeg output, open the [job log](#troubleshooting-a-rip).

</details>

<details>
<summary>Backup &amp; Restore and Updates · protect your configuration</summary>

- **Backup & Restore** exports settings and optionally history and logs. Review the import preview before replacing existing data. The queue and Windows credentials stay separate. See [backup and restore](#backup-and-restore).
- **Updates** lets you choose a RipStation update source and check Ruby separately. See [updates and removal](#updates-and-removal) for restart and rollback behavior.

</details>

## Installation and startup

### Installer and video tools

<details>
<summary>Check the required tools, packages and installer options</summary>

Windows 11 includes Windows PowerShell, curl and tar. The installer needs HTTPS access to GitHub and its download servers, RubyGems, and the providers of the selected video tools. If Windows blocks the installer, check the ZIP's origin and the local execution policy. The installer does not request your Windows password.

The installer checks the installed RubyInstaller build against the latest stable x64 release. It keeps a healthy runtime that is current or newer, and stages dependency repairs separately if needed. New Ruby downloads must match the SHA-256 digest published with the official RubyInstaller release. If the release lookup fails, the Windows installer warns you and uses the pinned package in [install/packages.json](install/packages.json) as its reference.

RipStation includes **Puma 8.2.0** and **nio4r 2.7.5** for RubyInstaller 4.0 x64 (UCRT). Updating the app on that runtime also updates the web server. The first restart uses the bundled files, so an existing station needs no compiler, separate gem installation or changes to its scheduled task. Ruby 4.0 patch updates stay compatible. Moving to a different Ruby series requires a RipStation update with a matching HTTP parser first.

The same manifest supplies SHA-256 values for the Puma build inputs, ffi, uutils dd, CUETools and FFmpeg. The installer checks the runtime, Windows bindings, both ISO readers and a temporary dashboard before switching versions. CUETools requires .NET Framework 4.7 or later.

| Tool | Setup and purpose |
| --- | --- |
| FFmpeg and FFprobe | The installer verifies that the Full build supports DVD-Video and Blu-ray input. Both direct FFmpeg modes work independently of MakeMKV. |
| MKVToolNix | The installer verifies the portable x64 archive with SHA-512 and installs `mkvmerge.exe` in `tools\mkvmerge`. RipStation uses it for separate Dolby Vision layers on UHD Blu-rays. |
| MakeMKV | The interactive setup installs MakeMKV for the MakeMKV output option. Use the default installation folder. Open it once as the station user to review licensing and track selection. |
| MVCSource | The installer verifies the plug-in and places it in `tools\mvc` for automatic 3D encodes and test clips. |
| AviSynth+ x64 | When missing, it installs silently without an automatic reboot. Windows may still ask for administrator approval. |

</details>

### Startup checks and repair

<details>
<summary>Understand startup checks and retry a missing download</summary>

Open **Settings → Tools & processes** to check installed tools. At each server start, RipStation checks the tools in this list. It retrieves missing or empty program files in the background and verifies downloads against the checksums in the local package manifest. The dashboard stays available. A drive waits for the tools needed by its job. Other drives can continue.

- RipStation restores dd, CUETools, FFmpeg, FFprobe, MKVToolNix and MVCSource directly. Updates reuse a verified MVCSource plug-in.
- On the first start after this update, RipStation upgrades the bundled FFmpeg 9.1 Essentials tools to the verified 9.1 Full build. Only files matching the old SHA-256 digests are replaced. If you use custom builds, check both tools for the `dvdvideo` demuxer and `bluray` protocol. To install the supplied versions manually, run `install\update.bat`.
- **Setup ready** means the verified AviSynth+ or MakeMKV installer is available under `tools\setup`. Run the installer on the station PC and restart RipStation. Windows may require confirmation.
- **Missing** after a repair means a tool is still unavailable. Open **Logs** for the failure reason. On the station PC, click **Retry** next to the tool to repeat just that download. Simulation skips all repairs.

</details>

### Local startup scripts

<details>
<summary>Run Ruby scripts in order and write to the station log</summary>

Place trusted Ruby scripts in `scripts\after_tools_ready\` under the RipStation installation folder. Once all required tools are installed and `after_tools_ready` returns successfully, RipStation runs the files once per server start. Simulation skips this step.

Only regular `.rb` files directly in that folder run, in alphabetical order ignoring case. Use names such as `01_prepare.rb` and `02_check.rb` to set the order. RipStation waits for each script to finish before starting the next one. Each runs in a separate process with the station's Ruby, Windows account and installation folder as its working directory. Use `__dir__` for files alongside a script.

Write to **History & logs → Logs** directly from a script. Search for the script filename or filter by level. The same output appears in **Settings → System → Ruby console**. RipStation flushes standard output immediately.

| Call | Log level | When to use it |
| --- | --- | --- |
| `puts "Starting"` | Info | Plain progress, including existing scripts |
| `info "Ready"` | Info | A named step or outcome |
| `warn "Missing optional file"` | Warning | Something to review |
| `error "Check failed"` | Error | Report a problem and continue |
| `debug "Checking the folder"` | Debug | Details for troubleshooting |

Save this example as `scripts\after_tools_ready\01_check.rb`. The three extra methods are available at the top level when RipStation starts the script.

```ruby
puts "Checking local settings"
path = File.join(__dir__, "settings.json")
debug "Checking #{File.basename(path)}"
if !File.exist?(path)
  warn "Optional settings file is missing"
elsif File.readable?(path)
  info "Settings file is readable"
else
  error "Cannot read the settings file"
end
```

An `error` message alone lets the script continue. Use `raise "Check failed"` to stop it with a backtrace or `exit 1` to return an error status. RipStation records the filename, exit status or signal and the last 16 KiB of standard error, then runs the next script. Ordinary stdout and stderr lines are logged as Info and Warning respectively. The event log limits ordinary messages to 1,000 characters.

Restrict write access to this folder to trusted users. Keep secrets out of script output and exceptions. Local scripts are ignored by Git and stay in place during application updates.

</details>

### System and Ruby console

<details>
<summary>Check system versions, encoder support and console output</summary>

Open **Settings → System** to see the running RipStation version and release stage, the installed release or main commit when available, and the station's Windows edition, release and build. The Ruby card shows the running version, executable path, platform and Puma version. **Installer Ruby** is the fallback version in the local manifest. Use **Settings → Updates** to look up the latest stable build.

The read-only **Ruby console** combines standard output and errors in the order Ruby writes them. It starts fresh with each server process. The visible System tab checks for changes every two seconds. **Auto-scroll** starts on. Turn it off to read or select earlier lines while new output arrives. Turn it back on to jump to the latest line.

The console keeps up to 10,000 lines or 2 MiB in memory, whichever comes first. The log deletion controls also clear the corresponding console entries. Importing old logs never adds them to this session. Use **Logs** for drive and job events.

**Settings → System → 3D video encoders** shows the results of short FFmpeg checks at startup. RipStation encodes eight generated frames per combination of encoder, codec and layout using High quality and the Balanced preset. The checks use 1920 × 1080 for Half SBS and 3840 × 1080 for Full SBS. Open **Check details** for driver messages. Restart RipStation to repeat the checks after changing drivers.

**Settings → System** and **Settings → Tools & processes** show installed tool versions. RipStation checks dd, FFmpeg and FFprobe with their version commands and reads Windows file versions for the other tools. It checks again after a tool file changes. **Version unavailable** means the file is present but did not report a usable version. The check leaves monitored third-party programs alone.

</details>

### CPU, RAM and GPUs

<details>
<summary>Read utilization and identify individual adapters</summary>

The header shows CPU, physical RAM and one meter per hardware GPU on the Windows station. RipStation filters out Remote Desktop displays and software renderers. With two GPUs, the four meters share one row or form a two-by-two grid when space is limited.

Hover over **RAM** for used and total memory in GiB or a GPU for its model. GPU load shows the busiest engine on that adapter across all processes. The station samples usage every two seconds for all connected browsers. **0%** indicates an idle or nearly idle GPU. A dash means a reading is unavailable or the first interval is still in progress. Simulation uses sample values.

</details>

### Monitor third-party processes

<details>
<summary>Enable a local program and control it from the dashboard</summary>

Some third-party programs needed for ripping cannot be distributed with RipStation. An admin can manage up to 32 programs under **Settings → Tools & processes** on the station PC or from the LAN.

1. Click **Choose process** to search the current Windows session by name or path, select programs and click **Apply selection**. Alternatively, click **Add path → Browse** or paste a local path such as `C:\Program Files\Example\Helper.exe`. The picker always shows the station PC, including when you access it over LAN or a reverse proxy. Program selection and launch require a local executable. UNC paths and mapped network drives are excluded.
2. Enter optional **Start arguments** separately. RipStation launches the EXE directly in its folder under the station account. Use only trusted programs. Arguments are visible in settings and backups, so keep secrets out of them.
3. Turn on **Enable** and click **Save settings**. Each enabled program has an **On/Off** switch below the navigation bar. Switches take effect immediately and persist across restarts.

The dashboard screenshot shows two sample programs. `3rdpartyprocess1.exe` is on and `3rdpartyprocess2.exe` is off. Both switches remain visible. These examples are only part of the screenshot.

| Control | Effect |
| --- | --- |
| **On** | Starts the program if missing. Checks again at station startup and every five seconds, even with no browser open. |
| **Off** | Closes matching instances and suspends automatic starts. The switch stays visible. |
| **Disable** in settings | Closes matching instances, stops monitoring and hides the switch. Re-enabling restores the saved On/Off choice. |

RipStation matches full paths without regard to case in its Windows session. **Off** and **Disable** also apply to instances you started manually. Save any work first. RipStation requests a normal close and forces remaining instances to stop after five seconds. Exiting RipStation itself leaves programs running.

If a program disappears during a rip, the job continues and a warning appears in the activity log. RipStation tries to start the program up to three times, five seconds apart. After three unsuccessful attempts it waits one minute before trying again. An unavailable process list never triggers a start. Older settings with just an EXE name migrate automatically when exactly one running path matches. Otherwise the entry stays disabled until you supply a full path and enable it.

</details>

## Destinations and SMB credentials

<details>
<summary>Choose local paths, sign in to a NAS and verify write access</summary>

Paths are relative to the station PC's view of the file system, even when you open the dashboard on another computer. Use absolute local paths such as `D:\Rips\DVD` or UNC paths such as `\\nas\Movies`. A relative path such as `D:Rips` is invalid. Keep media outside the installation folder.

You can mix local and network paths. A blank destination blocks that output. Folder templates support `{LABEL}`, `{DRIVE}`, `{TYPE}`, `{DATE}`, `{TIME}` and `{YEAR}`. RipStation replaces characters that Windows disallows in file names.

Use **Browse** next to any destination, including the folder in the job editor. **Mount ISO**, **Add jobs** and **Quality tests** use the same picker. Audio work files use the selected audio destination. Settings backup files still use your browser's upload and download controls.

The picker reads directories directly through Windows. Browsing local drives and UNC shares works independently of PowerShell and the Storage module. If **Discover** is unavailable, you can still enter a server or share path such as `\\NAS\Films`.

1. Choose **This PC**, select a server under **Network** or paste a path. Pasting opens a folder or selects a matching ISO or EXE. For a typed path, press Enter. Back, Forward, Up, Refresh and folder search work on the station PC.
2. **Discover** uses the Windows Explorer Network view. If the NAS is missing, enter `\\NAS` or `\\192.168.1.20` to list visible shares. If the server restricts enumeration, enter the full path, such as `\\NAS\Films`. Hidden shares can be entered directly.
3. Windows first uses the station account and its existing SMB sessions. If access is denied, check the displayed server and enter the username and password. **Connect…** also opens this prompt manually. **Test connection** opens a temporary Windows session. **Connect** continues the original operation.
4. Leave **Remember credentials in Windows** off for a temporary connection that ends by Windows sign-out. Turn it on to save credentials under **Control Panel → Credential Manager → Windows Credentials** for the station user. Use the same hostname or IP each time. RipStation passes credentials directly to Windows without storing passwords in settings, logs, backups or command lines.
5. Opening a server successfully adds a shortcut. Use the **…** menu to rename or remove it. Removing a shortcut leaves Windows credentials and open sessions intact. If Windows reports **1219**, another account is already connected. Resolve that connection in Windows when no job needs it. RipStation never disconnects other sessions.
6. Select a share or folder, optionally use **New folder**, then click **Test write**. The test creates a unique file, writes and flushes 1 MiB of random bytes, compares every byte on readback and deletes the file. The result includes write speed and available space. This short test can reflect caching. Testing a destination in Settings creates missing folders and expands templates with sample values.

</details>

### Example destinations

<details>
<summary>See suggested output paths and template variables</summary>

| Media | Example folder |
| --- | --- |
| Data CD | `\\nas\Archive\CD` |
| Data DVD | `\\nas\Archive\DVD` |
| Data Blu-ray | `\\nas\Archive\BD` |
| Video CD / SVCD | `\\nas\Movies\VCD` |
| DVD-Video | `\\nas\Movies\DVD` |
| Blu-ray Video | `\\nas\Movies\BD` |
| 3D Blu-ray | `\\nas\Movies\3D` |
| UHD Blu-ray | `\\nas\Movies\UHD` |
| Audio CD | `\\nas\Music` |
| Mixed-mode CD | `\\nas\Music\Mixed` |

**Settings → Destinations** remembers the ISO and MKV folders separately for each video type. **Test write** checks the visible folder. When upgrading an older configuration, missing 3D and UHD ISO paths inherit the Blu-ray path. Video CDs inherit the data CD path. Set MKV paths separately.

RipStation checks disc profiles, the CD table of contents and directories such as `VIDEO_TS` and `BDMV`. It uses capacity as a fallback for unidentified data media. Blu-ray index version 0300 identifies UHD discs. A 3D content flag or an SSIF file identifies 3D content, which can include bonus material.

</details>

## Jobs and the queue

Use **Dashboard → Mount ISO** for a single image. Use **Jobs** to schedule multiple sources or compare encoder settings. Open a section below for the steps and screenshots.

### Mounted ISOs

<details>
<summary>Mount a single image, rip it and eject the drive</summary>

1. In **Settings → Destinations**, check the format and folder for the source disc type. For example, choose **MKV** for Blu-ray to extract titles. Choosing **ISO** creates another ISO.
2. On the dashboard, click **Mount ISO**. Browse the station's drives or paste a path such as `C:\Images\Sample.iso` or `\\NAS\Films\Sample 3D (2024).iso`. Pasting a folder opens it. Use **Open folder** for a path entered by hand.
3. Click **Mount and rip**. Windows mounts the file read-only. RipStation adds a temporary drive to the dashboard, detects the disc type and queues the job. If the queue is paused, resume it to start.

![Mount ISO dialog showing Sample 3D (2024).iso selected on a NAS share and the Mount and rip button](wwwroot/screenshots/mount-iso.png)

The file browser runs on the RipStation PC. An administrator using the LAN or a reverse proxy sees folders and ISO files accessible to the station's Windows account. The file stays at its original location.

**Mount ISO**, **Add jobs** and **Quality tests** reopen the last folder you browsed in this browser. Only the folder is remembered. Choose **This PC** to return to the drive list. RipStation also returns there if the folder becomes unavailable.

| Situation | What happens to the drive |
| --- | --- |
| A new mount finishes successfully | RipStation ejects the image and removes the temporary drive. The result remains in **History**. |
| The rip fails or you cancel it | The image stays mounted. Retry the job or click **Eject ISO** and confirm the file name. |
| Windows already mounted the ISO | Under **Mount ISO → This PC**, use **Select ISO** to rip it or **Eject ISO** to unmount it. These images stay mounted after a successful rip. |

For a drive already monitored under **Settings → Drives**, use **Eject ISO** on its dashboard card. Confirming also removes that virtual drive from monitoring. During a rip, cancel the job or wait for it to finish before ejecting. **Eject idle drives** skips mounted images.

</details>

### ISO and folder jobs

<details>
<summary>Add sources, choose a format and name the movies</summary>

Use **Jobs → Add jobs** for ISO files and for readable Blu-ray, 3D Blu-ray, UHD and DVD folders. RipStation reads a folder in place without creating an ISO or assigning a Windows drive letter. Keep the complete disc structure together, including the playlists, clip information and streams needed for 3D.

| Source | Accepted paths to the same movie |
| --- | --- |
| Blu-ray, 3D or UHD | `\\NAS\Films\Example (2024)`, `\\NAS\Films\Example (2024)\BDMV` or `\\NAS\Films\Example (2024)\BDMV\index.bdmv` |
| DVD | `D:\Films\Example (2024)`, `D:\Films\Example (2024)\VIDEO_TS` or `D:\Films\Example (2024)\VIDEO_TS\VIDEO_TS.IFO` |
| ISO | `D:\Images\Example (2024).iso` or `\\NAS\Images\Example (2024).iso` |

![Add jobs with a Blu-ray folder, a DVD folder and two ISO images on a NAS](wwwroot/screenshots/add-jobs.png)

1. Browse or paste a path. Click **Add folder** to scan a collection. **Include subfolders** is on by default. The scan stops at each movie and skips directory junctions. You can also paste several paths, one per line. Each source appears once per selection. Open **Add jobs** again to queue another job for the same source.
2. Click **Next** to review the selection. **Saved by disc type** keeps the configured output for ISO files. For folders, a saved ISO setting uses **2D MKV · MakeMKV** and the corresponding MKV destination. You can override the format for this batch with **MKVToolNix Direct** for Blu-rays or either direct FFmpeg mode or choose **3D MKV · Automatic** for side-by-side output from 3D sources. An explicit ISO output is available only for selections containing ISO files alone.
3. Check the destination, minimum length and the 2D or 3D profile. Click **Add to queue**. For each job, use **Find movie** to [search IMDb](#choose-a-movie-before-or-during-a-rip) or **Edit title** to enter a name and preview it for Windows. The title stays with that job across restarts and requeues, even if several jobs use the same source.

![Job settings with a shared output format and minimum title length](wwwroot/screenshots/job-settings.png)

</details>

<details>
<summary>Order, start and pause jobs · understand which job runs next</summary>

1. Click **Start queue**. You can still change the movie or title in **Jobs** or on the dashboard while the rip runs. A running folder job has its own dashboard card with the source path, progress and remaining time. The card disappears when the job ends. The result and job log remain available under **Jobs** and **History & logs**.
2. Use **Up**, **Down**, **Edit** or **Remove** on waiting jobs. **Pause queue** holds new jobs while active rips continue. **Requeue** returns a finished job to the waiting list. Removing a job leaves its source and saved files intact.

![Three Intel QSV quality tests from drive D followed by an ISO, a Blu-ray folder and a DVD folder queued for 2D MKV output](wwwroot/screenshots/iso-jobs.png)

The queue can hold up to 1,000 entries. Each job remembers the format and destination settings from when you added it. RipStation saves the list, order and run state locally. A running queue continues after a restart. Interrupted rips start over. The queue is separate from History and settings backups.

RipStation starts the **first waiting job that can run**. If an earlier job needs a busy drive or all encode slots are taken, a later copy can start first. The **All sources** counts include physical discs. In this example, the audio CD on drive E uses a copy slot outside the batch. The next two tests wait for drive D.

![Running queue showing the active quality test, two waiting tests and three simultaneous copies](wwwroot/screenshots/queue-running.png)

**Pause queue** on the Jobs page controls the batch. If the status says **Station paused**, open **Dashboard → Resume queue**. **Cancel** stops one active job. **Requeue** schedules a fresh run from the beginning. An automatic [read retry](#resuming-a-blu-ray-read) happens inside the current job.

Different sources can run in parallel within the [configured limits](#changing-automation-during-a-rip). Jobs for the same path run one at a time. After each job, the queue waits five seconds before starting another, even if a job failed. In destination templates, `{DRIVE}` expands to `Folder1`, `Folder2` and so on for folder jobs.

Windows mounts queued ISO files read-only. After a failed or cancelled batch job, RipStation also ejects images it mounted itself. Images already mounted in Windows stay attached. If Windows refuses to eject a drive, use **Eject ISO** on its dashboard card.

</details>

### Compare 2D and 3D quality settings

<details>
<summary>Create a series of short tests from a drive, image or folder</summary>

Each test reads the same short excerpt of the longest supported title. You can compare the clips on your player before encoding a full movie.

1. If RipStation already monitors the drive, click **Dashboard → Pause queue** before inserting the disc. This prevents an automatic rip while you set up the tests.
2. Open **Jobs → Quality tests**. Choose **Drive** for a physical disc or an already mounted image. Select the drive by letter, disc label and model. Click **Refresh** after inserting a disc. Select an idle drive with a readable video DVD or Blu-ray. Alternatively, choose **ISO or folder** and select a single disc image or movie folder on the station PC or a share. Folder tests use the same encoder, quality and time limits as drive tests.

![Drive selection for a 3D quality test using the disc in drive D](wwwroot/screenshots/quality-drive.png)

3. Click **Next**. Choose **2D MKV · FFmpeg (Compressed)** or, for 3D sources, **3D MKV · Automatic**. Check the codec, encoder, preset and duration. For 3D, also set the layout and [filename suffix](#sbs-filename-suffix). The suggested values correspond to Normal, High and Very high. Enter at least two distinct whole numbers from 1 to 51, separated by spaces or commas. For example, try `25, 22, 19` for Intel QSV H.265.
4. Add the tests and click **Start queue**. If you paused the dashboard, click **Dashboard → Resume queue**. Editing or requeuing a test keeps it in test mode.

![Full SBS H.265 test series from drive D using Intel QSV at ICQ 25, 22 and 19 for two minutes each](wwwroot/screenshots/quality-tests.png)

For a drive test, leave the disc in place. Drive tests share the video encode limit and run one at a time on each drive. RipStation checks the disc identity for each test. If the disc is missing or has changed, the remaining tests for that disc fail. Select the drive again to create a new series. An unmonitored drive appears on the dashboard for the series only. The disc stays loaded, and an image selected through **Drive** stays mounted.

Each value creates a separate file. A 2D test at CRF 20 might produce `Sample.2D.H265.CPU.CRF20.Balanced.TEST.mkv`. For 3D, `Sample.FSBS.H265.QSV.ICQ19.Quality.TEST.3D.SBS.mkv` identifies Full SBS, Intel H.265, ICQ 19 and the Quality preset. Half SBS clips use `HSBS`. Enabling Intel compatibility mode adds `IDR2s` before `TEST`.

</details>

## Output names and movie identification

<details>
<summary>Rename files and folders and handle duplicate names</summary>

On the dashboard, click the **title or pencil** on a running drive. You can edit the title before a match arrives, after an exact match or when several releases match. The editor follows new results until you start typing. Later matches cannot overwrite your edits. **Details** keeps the original disc label and **History** records the displayed title.

- **Movies** — Edit the suggested title or type your own. **Save title** names the ISO, MKV folder or test clip. FFmpeg and MakeMKV DVD and Blu-ray jobs also use the title for [numbered MKV files](#video-discs).
- **Albums** — **Save title** sets the album folder and the album tag on every track. Punctuation stays in the tag. The preview shows the Windows-safe folder name. If you edit the title during encoding, RipStation encodes all tracks again from the same WAV without reading the CD again. Once the tracks are saved, you can still rename the folder.
- **Rename** — Change only the output file or folder name. To use a different folder name and album tag, save the album title first and then use **Rename**.

Click **Rename** on a running drive. Enter a name or paste a page title. Try the fictional title `Example Film: Chapter Two (2024) - IMDb`. The preview shows `Example Film - Chapter Two (2024).iso`. RipStation removes unsafe Windows characters, keeps accents and adds the ISO extension once. Enter a name without a path. You can change the name again until the last step of the job. In the name editor, the **Search IMDb** link opens the IMDb website in a new tab. You can copy a title back into the dialog.

RipStation finishes and verifies the copy before applying the name. A manual name takes priority over automatic identification and survives retries. If the name already exists, RipStation uses the first available number, such as `Movie (2).iso` or `Album (3)`. This also applies when two drives finish with the same title. Folder templates still use the original disc label for `{LABEL}`. Renaming a completed folder in History leaves the names of the files inside it unchanged.

**History → Rename** moves a completed ISO, audio folder, MKV folder or test clip within its original directory and updates its recorded path. This works over the LAN and through a proxy. This control is available for outputs with a local job ID. Imported records alone cannot grant permission to move files.

Choose **Settings → General → Identify movies** on the station PC. This affects new video jobs.

- **Local disc metadata** keeps automatic lookup on this PC. RipStation looks for an embedded Blu-ray title in `BDMV\META\DL`, preferring German. Disc labels supply search hints for video discs, including DVDs. A generic label such as `DVD_VIDEO` provides too little information. RipStation leaves the film year out when it is unknown.
- **Disc metadata and TMDB** sends the title and any known year to TMDB over HTTPS. In **Manage token**, save your [TMDB API Read Access Token](https://www.themoviedb.org/settings/api). RipStation prefers the German title and falls back to the original.
- **Disc metadata and IMDb** is the default for new installations. RipStation sends the movie title to IMDb’s public search suggestions over HTTPS. No token is required. RipStation filters out people and series, then checks the year locally. The suggestion service can return a limited selection or be unavailable.
- **Disc metadata, TMDB and IMDb** searches both services. When the first IMDb result and TMDB agree on a unique exact match, RipStation prefers TMDB’s German title. If a service is unavailable, the other search and local metadata remain available.
- **Off** keeps the original disc label for video jobs. Manual renaming remains available.

Click **Save settings** to apply the choice to new video jobs. Updates preserve your existing source. With IMDb enabled, RipStation selects the first film with a release year in IMDb’s result order. If the disc supplies a year, only films from that year qualify. Check the selection for remakes, box sets and discs with abbreviated labels.

</details>

### Choose a movie before or during a rip

<details>
<summary>Search IMDb, review matches and edit the selected title</summary>

1. In **Jobs** or on a dashboard card, click **Find movie** or **Change movie**. A waiting job starts with its saved title, ISO filename without the extension, movie folder name or disc label. You can search before mounting an ISO or reading a disc. Only the search text goes to IMDb.
2. Enter a title and click **Search IMDb**. This immediately selects the first dated film for the current job, even if automatic lookup is off. Enter `Sample Film (2024)` to filter by year. The list stays open. If nothing matches, the current name stays in place.
3. Compare the posters, release years and cast. Choose **Use this movie** on another result or **Edit title** to type a name. The station loads available poster thumbnails from IMDb’s image host. A manual title takes priority over automatic identification and any earlier search still in progress.

For an ISO queued with **Saved by disc type**, the preview shows the base name until RipStation identifies the disc. RipStation uses `Sample Film (2024).iso` for an ISO, `Sample Film (2024)` for an MKV folder and `Sample Film (2024).TEST.3D.HSBS.mkv` for a Half SBS test clip with the default suffix.

This product uses the TMDB API but is not endorsed or certified by TMDB.

</details>

## Remaining time

<details>
<summary>Read the estimate for a running job</summary>

The dashboard and **Jobs** show the same countdown, refreshed every two seconds. Each drive measures its own progress every ten seconds. The first estimate needs ten seconds of measurable work. The calculation uses up to 30 intervals from the last five minutes and gives recent intervals more weight.

The clock starts fresh when the operation changes. An ISO uses the copied fraction of the disc. MakeMKV reports overall progress. Direct 2D FFmpeg jobs use the processed playback time of each title. A 3D rip measures source bytes while reading and encoded frames while running FFmpeg. Audio CDs use the progress of each read, PCM data during comparison and verification, and track duration during encoding.

**Left in step** means a later operation has no reliable speed yet. Once available, rates from the same rip help estimate repeated work such as additional 3D titles. The station discards these measurements after the attempt. A retry or network wait clears the countdown. After 30 seconds without progress it disappears until fresh measurements are available. This display rule leaves the configured stall timeout unchanged.

</details>

## Changing automation during a rip

<details>
<summary>Which changes apply immediately and which wait for the next job?</summary>

**Settings → Automation** lets you run **one video encode and four copies at the same time** by default. Each limit accepts 1 to 10 jobs and applies across physical drives, mounted ISOs, folder jobs and the queue.

| Setting | Default | Jobs that share this limit |
| --- | ---: | --- |
| **Maximum concurrent encode jobs** | 1 | Compressed 2D video, 3D side-by-side video and their quality tests, on CPU or GPU |
| **Maximum concurrent copy jobs** | 4 | ISO imaging with either reader, MakeMKV, MKVToolNix Direct, FFmpeg lossless copies, VCD and SVCD, audio and mixed-mode CDs including track conversion |

**Jobs → All sources** shows active jobs against each limit, including work started outside the queue. Click the counts to edit the limits. With the defaults, a 3D encode can run alongside two ISO copies, a MakeMKV job and an audio CD. A compressed 2D job then waits for the 3D encode to finish. Raising a limit allows waiting work to start. Lowering a limit leaves active jobs running.

When upgrading or importing older settings, RipStation uses the smaller saved 2D and 3D limits for encodes and the smaller MakeMKV and lossless FFmpeg limits for copies.

When you save **Settings → Automation**, every active drive uses the new values at its next check. For example, turn on **Keep failed ISO files** before a copy fails to keep its partial file, or turn off **Eject after success** before the job finishes to leave the disc in the drive.

Saving preserves the number of retries already used and the time already spent waiting for progress or a network share. Lowering **Stall timeout** below that elapsed time can stop a stalled attempt at the next check. Changes cannot restore deleted files or undo an ejection.

Running jobs keep their original ISO reader, destination, video format and video encoding settings through automatic retries. The audio output format can change until the album is saved. Folder templates use the job's start time for dates and times.

</details>

## ISO size checks and failed copies

<details>
<summary>Choose a reader and decide when to keep a short ISO</summary>

Choose an **ISO reader** under **Settings → Automation → ISO files**. **Windows Reader** is the default, including after an upgrade. It reads the optical drive through the Windows API, counts the bytes written and flushes the destination before confirming the copy. Select **dd · uutils** to use the bundled `dd.exe` instead. The choice applies to new ISO jobs. RipStation never switches readers during a rip.

Both readers write to a uniquely named `.partial` file in the destination folder. RipStation checks the reader's exit code and compares the file size with the disc size reported by Windows. The size settings apply to running jobs at the next size check.

| Setting | Behavior |
| --- | --- |
| **Accept shorter ISOs above the threshold** | On by default. After a clean end of data, an image strictly above the threshold is saved as a normal `.iso` with a size warning. Turn this off to require an exact match. |
| **Size threshold (%)** | Defaults to 95. Enter 1 to 99.99 with up to two decimal places. At the default, exactly 95% fails. RipStation uses the byte counts before rounding the displayed percentage. |
| **Keep failed ISO files** | Off by default. Enable this to keep a failed copy as `<label>.iso.<id>.partial` in the destination. Check **History** for the last retained path and **Logs** for each attempt. |

**Size mismatch** means the file size differs from the size Windows reported for the disc. For example, the drive can signal the end after 6,840,147,968 of 6,840,150,016 bytes. That is one 2,048-byte sector short, or 99.99997% complete. At the default settings, a clean read of this size appears as **Completed · Size warning**. RipStation records the missing bytes and leaves the image unpadded. A shorter ISO may still play. Check it before discarding the disc.

The threshold never excuses a read or write error, a nonzero reader exit, an oversized file or a short file that disagrees with the reader's byte count. The general **Keep incomplete files for inspection** setting also retains cancelled jobs and incomplete output from other media types. Retained files can consume substantial space.

Existing files are never overwritten. A repeat job writes a new numbered copy even if the existing image has the expected byte count. Check free space before repeating a large copy.

</details>

### Network retries and queue controls

<details>
<summary>Understand drive detection and network copy checkpoints</summary>

RipStation gives a newly inserted CD, DVD or Blu-ray ten seconds to become ready. If the drive is still busy or temporarily unreadable, RipStation tries again up to ten times at ten-second intervals. The dashboard shows the countdown for each drive. You can eject the disc during detection or cancel a starting job. RipStation checks the original disc identity before starting the copy and stops if the disc has changed.

These initial access checks are independent of **Additional attempts**. Mounted ISOs and regular job retries keep their five-second delay. Folder jobs have no spin-up delay.

For UNC destinations, both readers write directly to the share in 512 MiB sections. Each section must finish and flush before the next one starts. Passing the size threshold during an active copy never ends the job early. The size tolerance applies to the whole disc after a short read.

RipStation checks the original disc before each network ISO section and again before publishing the file. If the drive cannot confirm the disc, copying pauses for five seconds before each of two further checks. A successful check resumes the job at the same position and resets the failure count. Three consecutive failed checks stop the job. You can cancel during the wait. These checks are independent of **Additional attempts**.

On a connection failure, RipStation waits for the share, checks the disc identity and partial file length, and retries the unconfirmed section. **Additional attempts** applies per section. The default is one retry and a 300-second stall timeout. Automatic resume works within the current job. A restart or manual **Retry** starts a fresh copy. RipStation never appends to a partial file from another job. An interrupted power supply can leave partial files behind.

**Pause queue** keeps current jobs running and holds new ones. By default, RipStation ejects a physical disc after a successful copy. Configure failed-job ejection separately. **Eject idle drives** skips busy drives.

</details>

## Audio and video extraction

<details>
<summary>Locate temporary work folders and understand cleanup</summary>

RipStation uses `Video-X-<id>.partial` for MKV titles and `Audio-X-<id>.partial` for audio extraction. The letter identifies the drive and the random ID identifies the attempt. After each attempt, RipStation removes its own empty work folder even when **Keep incomplete files for inspection** is enabled. That option keeps folders containing files or subfolders. Manual skips and cancellations remove the current unfinished MKV and preserve earlier saved titles. [Direct 2D FFmpeg rips](#ffmpeg-for-2d-mkv) can keep a readable partial title after an input error.

At startup, before monitoring begins, RipStation also removes empty work folders left in configured local and network destinations. It follows the configured folder templates and checks only names with a drive letter and a 12-digit hexadecimal ID. It skips files, nonempty folders, links and junctions. **Logs** shows the cleanup count and access errors. Simulation mode skips this cleanup.

</details>

### Audio CDs

<details>
<summary>Choose how many times to read a CD and compare the results</summary>

Under **Settings → Audio CDs**, choose an **Audio output format**, then select 3, 5 (default) or 7 total reads including the first. WAV is the default. Saving a new format or changing the active encoder settings applies to all audio jobs until the album is finalized. If a change arrives during encoding, RipStation starts the tracks over from the selected WAV. It keeps the tags, cover and verification results without reading the CD again. Read mode, count and speed settings apply to new jobs.

1. The first read requests maximum speed. By default CUETools uses **Secure** mode for each read. RipStation checks the first WAV against AccurateRip and the CUETools Database (CTDB). One read is enough when a service confirms the whole disc, neither service reports a mismatch and CUETools reports no failed sectors. Otherwise RipStation completes all selected reads in Secure mode.
2. With **Always read multiple times** enabled, every read including the first uses **Burst** with C2 pointers disabled (`-B -C 0`). CUETools skips secure re-reads and C2-based correction. The drive can still correct errors internally. AccurateRip compares checksums without modifying the audio. RipStation completes every selected read, even when the first three match.
3. RipStation checks disc identity, track layout, sample count and read offset before combining the WAVs. It chooses the most frequent value at each bit position in the audio. CUETools checks the combined WAV against both services. A single unambiguous CTDB repair is applied to a separate copy and checked again.
4. If that verified copy differs, **Choose version** on the dashboard lets you select **Use bit majority** or **Use CTDB repair**. **Decide later** leaves both WAVs in place. The drive stays busy until you choose or cancel. Other drives can continue. Closing the browser does not select a version. If there is no verified alternative, RipStation uses the combined WAV and flags any missing confirmation.
5. FFmpeg splits the selected WAV into tracks in the chosen format. Existing album folders remain untouched.

If moving the finished album fails, RipStation waits five seconds and retries only the move according to **Automation → Additional attempts**. It reuses the encoded tracks without reading the disc again. After the last failed attempt, **Details**, **History** and **Logs** show the recovery folder `Audio-X-<id>.partial\tracks`. Move that folder to its final location when the destination is available. The finished tracks, cover if available and report are kept even when **Keep incomplete files for inspection** is off. That setting still controls retention of the temporary reads.

**Reading the comparison.** The dashboard shows how many bits and 16-bit samples differ across reads, how many the majority changed from read 1, and how many CTDB changed from the majority WAV. A sample is one value in one channel. The two sets of changes have different starting points. Fewer changes alone do not prove which version is correct. A verified result means the audio matched a reference. Both a reference and repeated reads can contain errors.

**Audio report** on the drive card or in **History** shows the read mode, decision, affected tracks, speeds, failed sectors and verification results. In Burst mode, zero reported failures cannot rule out read errors. Use the selector to inspect each CUETools log. The album contains one `AudioRipCorrectionReport.txt` with the complete extraction logs appended in read order. History backups include these reports and logs. Clearing history leaves the album report intact.

Temporary WAVs stay in the audio destination, including when it is a NAS share. Allow up to 7.7 GB per 80-minute disc for seven reads, the combined WAV and a repair copy, plus space for the final tracks. Verification uses the installed CUETools libraries through Windows PowerShell. Online lookups send disc identifiers and request metadata and verification data.

</details>

#### Audio output formats

<details>
<summary>Choose lossless or lossy output and encoder settings</summary>

The [audio format tables](#audio-extraction) list the available encoders and their defaults. RipStation remembers each format's parameters and includes them in settings backups. The album report records the settings used for the final tracks.

Higher lossless compression can reduce file size at the cost of more processing time. Sound quality remains identical. Noisy input usually compresses less than music.

For MP3, choose a constant bitrate (CBR) or variable bitrate (VBR). V0 gives the highest VBR quality. For Ogg Vorbis, higher values improve quality. WMA 2 uses a silent 2,048-frame lead-in to compensate for the first block skipped by the decoder.

</details>

#### Test an encoder

<details>
<summary>Run an audio comparison and read the frequency plot</summary>

Choose a format and click **Test** before saving. The test uses the values currently shown, leaves active rips and saved settings alone, and requires no disc. One test runs at a time on the station. Temporary files under `tmp/` are removed after the test. The browser receives the measurements only.

![MP3 encoder test at 256 kb/s showing the original spectrum in blue and the difference after RMS matching in orange](wwwroot/screenshots/encoder-test.png)

**How the reference was made.** The creator of [normaliced_noise_5s.wav](app/audio-reference.wav) overlaid more than 17,000 songs, measured the combined frequency spectrum in 1/12-octave bands and digitally generated noise to match that spectrum. According to the creator, the noise contains no copyrighted material.

1. The reference contains exactly five seconds of 16-bit mono PCM at 44,100 Hz (220,500 samples, −14.998 dBFS RMS). RipStation checks the file's SHA-256 before every run and copies each sample to both channels at unity gain. Results can differ for music with distinct left and right channels.
2. FFmpeg uses the same encoder settings as a rip and decodes to 44.1 kHz stereo Float64 PCM, including a return from 48 kHz for Opus. Opus tests add 147 silent frames at each end before encoding so the full five seconds remain available even if the waveform shifts slightly earlier. The size comparison uses five seconds of stereo PCM. The displayed file bitrate includes the container and any padding. Test files have no album tags or artwork.
3. If the samples differ, RipStation uses cross-correlation to find the frame offset and verifies alignment on a second segment. It removes codec padding and rejects incomplete or unaligned audio. **Bit-exact** means every aligned sample matched before any level adjustment.
4. RipStation calculates `gain = RMS(original) / RMS(decoded)` over all five seconds, combining both channels. It displays both input levels in dBFS and the applied gain in dB. For each sample it computes `difference = original − gain × decoded` in Float64, without clipping. One constant gain preserves differences between channels and changes in level over time. The difference stays in memory and feeds both the meters and the graph.
5. **Min RMS** and **Max RMS** are the lowest and highest difference levels in 50 non-overlapping 100 ms windows. **Avg RMS** covers all samples on both channels. **Peak** is the largest absolute sample difference. The scale is dBFS, with full-scale sample amplitude equal to 1. **Signal / error** is `20 × log10(original RMS / difference RMS)` in dB. Higher values mean a smaller relative error.
6. The graph shows the original in blue and the difference in amber. Both use a common dBFS scale and a logarithmic frequency axis from 20 Hz to 20 kHz. RipStation averages the power in three overlapping 131,072-point Hann-windowed FFTs across both channels. At each of 361 frequencies it sums power over a 1/12-octave band from `f × 2^(-1/24)` to `f × 2^(1/24)`, weighting partially covered bins. The original spectrum is reused while the station runs. Point at the plot or use the arrow keys to inspect a band.

If the difference is digital silence (−∞ dBFS), only the original curve is drawn. **Level difference only** means the samples matched exactly after RMS adjustment. A nonzero difference includes both missing content and added artifacts. Its level alone cannot predict whether you will hear it.

</details>

#### Audio CD speed control

<details>
<summary>Request repeat speeds and compare actual drive performance</summary>

Under **Settings → Audio CDs → Repeat speeds**, select the drive by letter and model. Each drive can use a fixed speed or a different speed per repeat. The default sequence is 4×, 8×, 2×, 4×, 8×, 2×. RipStation requests a separate sector read between passes to displace cached data. Drive firmware controls caching and actual speed. Changes apply to the next job.

| Speed command | Behavior |
| --- | --- |
| Automatic (default) | Start with SET CD SPEED. If the driver rejects the command, try SET STREAMING for the same read. If Windows accepts SET CD SPEED but the average is more than 20% above the limit, try SET STREAMING from the next limited read. |
| SET CD SPEED | Use this command for a drive known to respond to it. |
| SET STREAMING | Ask the drive for a transfer rate over time. Try this if the original command appears to have no effect. |

RipStation uses the [Windows CD-ROM speed commands](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/ntddcdrm/ne-ntddcdrm-_cdrom_speed_request). It changes speed between reads, requests maximum speed for the first read and tries to restore defaults after a limited read sequence, including on cancellation. Failure to set the speed does not stop extraction. Some drives support only certain speeds or ignore both commands.

To check a drive, choose **Always read multiple times**, **3 reads** and **Fixed speed** at 4×. Compare the first read with reads 2 and 3 of the same CD in **Audio report**. The report shows the drive model, requested limit, accepted command or Windows error, and the average CUETools read rate. The 20% tolerance is a diagnostic threshold. Secure reads and retries affect throughput. A low average alone cannot confirm the spindle speed.

</details>

#### Album tags and front covers

<details>
<summary>Select an album and embed its metadata</summary>

**Look up album tags and front cover** is on by default under **Settings → Audio CDs**. During extraction RipStation sends a disc ID to [MusicBrainz](https://musicbrainz.org/) and requests the chosen release's front image from the [Cover Art Archive](https://coverartarchive.org/). Neither service needs an API key. The audio stays on the station and its configured destination.

- If one release matches the disc ID and audio track list, RipStation selects it and shows its title while the cover loads. For a multi-disc release it checks which disc matches. Click **Change album** to review even a single match or switch back to CUETools.
- When several releases match, click **Find album** on the drive card. Compare available front covers from the Cover Art Archive and filter the matching releases by artist, album, song, year, label or barcode. Loading a preview leaves the selection unchanged. Inspect the track list and choose **Use this album**. You can change your choice or select **Keep CUETools tags** until encoding starts.
- The rip continues during the search. If you leave conflicting results undecided, the lookup fails or the result arrives too late, RipStation keeps the CUETools tags. A manually chosen folder name takes precedence over the album title.

RipStation saves each track as `NN - Artist - Title.ext`, for example `01 - Artist 1 - Über uns.flac`. The two-digit number comes from the disc. Each song uses its own artist, falling back to the album artist and then `Unknown Artist`. Missing titles use `Track NN`. Windows filename restrictions and NAS length limits apply only to filenames. Existing albums keep their names.

Each track receives available title, artist, album artist, album, track and disc numbers, date, genre, identifiers supported by its container and front artwork. All ten output formats support embedded front covers. A downloaded cover is also saved as `cover.jpg` for players that ignore embedded artwork. The audio report lists the source, cover status and saved track titles.

</details>

### Video discs

<details>
<summary>Review supported titles and tracks for MakeMKV and video CDs</summary>

Under **Settings → Destinations**, choose ISO, MakeMKV, FFmpeg (Lossless) or FFmpeg (Compressed) separately for DVD-Video, Blu-ray and UHD. For MKV output, RipStation saves qualifying titles in one folder per disc. The minimum title length defaults to 10 minutes. Lower the threshold for short episodes. Longer extras may also qualify. History and Logs show the verified number of saved titles or the exit code and readable error message.

**MakeMKV playlist selection.** Once MakeMKV finishes scanning, open **Dashboard → Playlists** on the drive. The first qualifying title starts automatically. Clear pending titles or use **Skip** to stop the current title. Each selected title runs in a separate MakeMKV invocation, so rescanning can take extra time. RipStation shows the MPLS filename where available and uses MakeMKV's own title ID to distinguish repeated names and titles without a playlist. Already verified titles survive a later failure.

RipStation replaces MakeMKV's placeholder prefix with the final movie name. For example, `title_t00.mkv` and `title_t03.mkv` become `Sample Film (2024)_t00.mkv` and `Sample Film (2024)_t03.mkv`. The numbers stay intact even when there are gaps. The suffix uses the MakeMKV title ID. Existing destination folders stay untouched.

**Why two files can look like the same movie.** A 3D Blu-ray contains left- and right-eye views. Some discs also expose separate versions or playlists for individual views. Other playlists use different languages in the opening titles or end credits. Two files of similar length can therefore differ. The numbers alone cannot identify the eyes or language. MakeMKV keeps qualifying titles. Compare both versions before deleting one.

**Video CD and SVCD** use FFmpeg to copy the audio and video from each AVSEQ file in `MPEGAV` or `MPEG2` to its own MKV without re-encoding. The MakeMKV duration threshold does not apply.

For MakeMKV and video CD jobs, RipStation checks the exit code, title count and MakeMKV completion report where applicable. FFprobe checks each container, video stream and duration. RipStation publishes verified titles and reports failures separately. These checks do not establish that every frame plays correctly.

</details>

#### MKVToolNix Direct

<details>
<summary>Copy Blu-ray playlists directly to MKV</summary>

Choose **MKVToolNix Direct** under **Settings → Destinations** or override the format in **Jobs**. This option uses a copy slot and works with readable Blu-ray and UHD sources, including mounted images and BDMV folders. On 3D Blu-rays it saves the 2D base view. DVDs use the other output modes.

RipStation applies the minimum title length and playlist selection, then checks the clip sequence and tracks with `mkvmerge -J`. FFprobe reads only the resulting MKV. Verification compares available playlist and track metadata, duration, chapters and timing. Source HDR metadata unavailable through mkvmerge cannot be compared. It passes the selected MPLS directly to mkvmerge without re-encoding. A rejected playlist or muxing warning stops that title. Direct mode never switches readers or stages a second copy. For repeated reads of damaged areas or temporary Dolby Vision playlist preparation, choose **FFmpeg (Lossless)** instead.

</details>

#### Video timing report

<details>
<summary>Check audio timing and investigate missing or unusually long frames</summary>

After a full MKV job, FFprobe reads each saved MKV once more, including over the network for NAS destinations. This applies to all MKV extraction modes except test clips. Open **Video report** from the drive, **Jobs** or **History**. The report remains available through the history after ejecting the disc. The destination folder also contains `VideoRipVerificationReport.txt`.

- Compare **Audio minus video** at the start and end of each title. A positive offset means the audio starts or ends later. **Change** measures how much the offset shifted over the title.
- **Review** flags offsets or changes over 80 ms, missing timing data and discontinuities over 8 ms. The report lists gaps and overlaps above 2.5 ms, plus frames lasting more than 1.5 times the nominal frame duration. It gives the first 200 events per track, the total count and the largest deviation.
- Play the title around the reported times and check the job log. Intentional edits, still frames and audio padding can explain warnings. A smooth timeline cannot prove lip sync or rule out lost content. Timing warnings alone do not discard the MKV.

</details>

#### FFmpeg for 2D MKV

<details>
<summary>Select lossless or compressed video and understand verification</summary>

Choose **MKV · FFmpeg (Lossless)** to copy the original video without re-encoding. Video compression is opt-in. Updating keeps existing ISO and MakeMKV selections. Direct FFmpeg reads a supported disc, mounted ISO or disc folder in place. The MKVs are staged in the destination, including on network shares.

Choose **MKV · FFmpeg (Compressed)** to re-encode only the video. Under **FFmpeg · 2D compression**, set H.264 or H.265, CPU, Intel QSV, NVIDIA NVENC or AMD AMF, the preset, quality and GPU memory limit. This profile is independent of 3D and starts with H.264, CPU, Balanced and High. Select **Custom** for CRF, ICQ, CQ or QVBR. The encoder keeps the source frame size and frame rate and deinterlaces flagged interlaced video. An unavailable encoder fails the title. RipStation never switches encoders automatically.

- **Titles.** RipStation adds up the play intervals of each Blu-ray playlist and applies the minimum length before checking its tracks. A title exactly at the minimum qualifies. Exact duplicates are processed once. Different cuts or chapter lists can produce separate files. On the dashboard, open **Playlists** to deselect pending titles. To stop the current one, choose **Skip → Skip title**. RipStation deletes that unfinished MKV, keeps earlier files and proceeds to the next selected title. **Cancel** stops the whole job.
- **Main feature.** For full FFmpeg jobs on Blu-ray, UHD and 3D Blu-ray, **Playlists** marks the main feature suggested by libbluray. This is an estimate based on playlist metadata. **Review** flags a disagreement with RipStation. Check the duration and chapters before deselecting a title. Other qualifying episodes and alternate cuts stay selected. **Too short**, **Duplicate** and **Menu loop** explain why a playlist is excluded. The job log records the recommendation. A main feature can still fail when FFprobe opens the actual streams.
- **How the check works.** RipStation passes temporary local copies of the MPLS files it has already read to [libbluray’s title scanner](app/vendor/libbluray/README.md). The scanner reads no video. If it is unavailable, takes more than 15 seconds or the playlist data exceeds 32 MiB, RipStation logs the issue and continues with its own checks. MakeMKV and quality tests keep their existing title selection.
- **Menu loops.** RipStation skips three or more identical passes through a title. Some Blu-ray menus use a different clip for the first pass, sometimes preceded by a shorter intro. With at most one chapter and matching first and repeat cuts, three identical repeats through the end qualify. A different opening length requires stronger evidence. There must be a single opening clip, a different clip with the same start time repeated at least ten times through the end, and no chapter after the start. Each clip must be at most two minutes long and the repetitions must account for at least 90% of the total duration. **Playlists** shows the duration per pass.
- **Tracks.** Both modes keep the title's audio and selectable subtitles, available language codes and chapter positions. Disc LPCM is repacked as lossless PCM. After writing each MKV, RipStation uses FFprobe to verify the video, duration, frame rate, tracks, chapter positions and packet order in the opening seconds.
- **Late tracks.** A Blu-ray intro or ending may omit some tracks. RipStation checks the combined track list and retries the scan with a limit of 30 seconds or 128 MiB if FFprobe misses a declared track. A missing track or a conflicting format or language on the same stream ID (PID) fails that title. **Job log** shows the affected PID.
- **Packet order.** For multiple audio tracks without subtitles, FFmpeg can buffer up to 120 seconds to put packets in order. If FFmpeg still reports a backward Matroska timestamp jump on a 2D MKV, RipStation makes one attempt to reorder the staged file without re-encoding or reading the disc again. This can temporarily require space for **two copies of that title** in the destination. A second backward jump or a failed verification rejects the title.
- **10-bit and HDR.** Choose H.265 for 10-bit compression. The selected encoder and driver must support the source resolution and bit depth. RipStation checks color tags and compares static mastering and light-level metadata detected in the stream and opening frames. Compression rejects detected dynamic HDR, Dolby Vision and extra UHD video tracks.
- **Dolby Vision on UHD Blu-ray.** Choose **MKV · FFmpeg (Lossless)**. For separate HEVC layers, mkvmerge first tries to read the original playlist directly. It combines the base layer, enhancement layer and dynamic metadata (RPU) into one Profile 7 video track without re-encoding. RipStation reads the entire MKV back to check that all three components stay in sync.
- **Temporary storage.** If mkvmerge cannot identify a readable Dolby Vision playlist, RipStation prepares the selected title’s clips in the MKV destination by default. Allow space for **the clips and the MKV at the same time**, including on a NAS. A pipe cannot provide the random access mkvmerge needs. RipStation removes the temporary clips after the merge, on cancellation or on a handled error. See the [Dolby Vision guide](docs/uhd-dolby-vision.md) for settings, a disk space example and job log messages.
- **Additional UHD video streams.** Lossless mode keeps recognized H.264 picture-in-picture streams as separate, selectable video tracks. The disc's interactive overlay controls are unavailable in MKV. If mkvmerge is missing, the streams cannot be paired or verification fails, the affected title fails without an HDR10 fallback. See **Job log** for stream IDs, codecs and resolutions. For a missing tool, use **Settings → Tools & processes → MKVToolNix → Retry** on the station PC.
- **Test clip only.** Set a duration from 1 to 240 minutes. The default is 10. FFmpeg reads the beginning of the longest supported 2D title with a time limit and writes a single `Sample Film (2024).TEST.mkv`. A short title ends sooner. Use [Quality tests](#compare-2d-and-3d-quality-settings) to compare several values.
- **Damaged packets.** For full 2D rips in either FFmpeg mode, FFmpeg discards packets flagged as corrupt and continues reading the same title. A full-length MKV that passes the remaining checks keeps its normal filename. **Completed with errors** shows the first reported error, the saved duration and the expected duration. A tilde marks an estimated position. Check playback near that time. A dropped packet may leave a brief glitch even at 100% duration.
- **Early end.** After a read failure or early end of input, RipStation keeps a title that falls short by at least one second as `Sample Film (2024)_t00.incomplete.mkv` if FFprobe can decode a video frame at the start and the other checks pass. The job shows **Incomplete**. See [automatic read retries](#resuming-a-blu-ray-read). **Job log** lists each affected title. Test clips and dual-layer Dolby Vision merges retain their stricter checks.
- **Other errors.** Multi-angle titles and DVD titles spanning several program chains are unsupported. For a short single-clip Blu-ray title, the clip must start at the playlist cut. A write failure or failed verification discards the affected MKV. RipStation continues with the next selected title. If some titles pass and others fail, the job shows **Completed with warnings** and includes the first failure in the summary. If the only feature fails and the rest are menus, the job fails without saving a menu as the movie.

</details>

## 3D Blu-ray

<details>
<summary>Choose an output for a 3D source</summary>

Under **Settings → Destinations → 3D Blu-ray**, choose **ISO**, **2D MKV · MakeMKV**, **2D MKV · MKVToolNix Direct**, either [2D FFmpeg mode](#ffmpeg-for-2d-mkv) or **3D MKV · Automatic**. All 2D choices use the base view and the regular **Blu-ray MKV** destination. Save the settings before inserting the disc or mounting the image.

Older settings, backups and waiting ISO jobs that used a separate desktop encoder now use automatic 3D MKV encoding with their saved destination, layout, codec and quality.

</details>

### 2D MKV · MakeMKV

<details>
<summary>Extract the 2D base view</summary>

RipStation saves all titles that meet the MakeMKV minimum duration in the **Blu-ray MKV** folder. This folder is shared with ordinary Blu-rays, even if their current output format is ISO. FFmpeg copies the H.264 base view without re-encoding and preserves the audio, subtitles and chapters that MakeMKV extracted. Allow temporary space for one additional title at a time in the destination folder.

</details>

### 3D MKV · Automatic

<details>
<summary>Set up automatic side-by-side video and choose an encoder</summary>

Enter a dedicated 3D destination and choose **Half SBS** or **Full SBS**, **H.264** or **H.265**, and a **Video encoder**. The default is Half SBS, H.264, CPU, Balanced and High. Older settings, backups and queued jobs keep their CPU encoding and CRF.

| Video encoder | Quality control | H.264 · Normal / High / Very high | H.265 · Normal / High / Very high |
| --- | --- | --- | --- |
| CPU · x264 / x265 | CRF | 21 / 18 / 16 | 23 / 20 / 18 |
| Intel QSV · Quick Sync Video | ICQ | 23 / 20 / 17 | 25 / 22 / 19 |
| NVIDIA NVENC | CQ | 22 / 19 / 16 | 24 / 21 / 18 |
| AMD AMF | QVBR | 24 / 21 / 18 | 26 / 23 / 20 |

**Hardware test status.** Intel Quick Sync has been tested on an Intel UHD Graphics 630 with H.265 Full SBS. NVIDIA NVENC and AMD AMF still need testing on real hardware. The maintainer does not have compatible NVIDIA or AMD hardware available.

- **Quality** sets the target. Select **Custom** to edit the encoder's value from 1 to 51. RipStation remembers a separate custom value for each encoder. Lower values generally increase quality and file size. The scales differ across encoders, so compare [test clips](#3d-test-clip) from the same title before committing to a full rip.
- **Encoding preset** controls how much work the encoder spends on compression. Choose **Speed**, **Balanced** or **Quality**. The dashboard shows the selected profile, frames per second and speed relative to playback during encoding.
- **MVC threads** stays on **Auto**. MVCSource uses the CPU to decode both views and sets the thread count from the available cores. Hardware acceleration applies to the H.264 or H.265 encode. The same choice applies to test clips and full titles. You can override it for each [ISO or folder job](#iso-and-folder-jobs).

For Intel QSV, enable a supported Intel integrated GPU or Arc graphics card. NVIDIA and AMD require hardware with the corresponding video encoder. Install the graphics driver on the station PC. AMD QVBR uses pre-analysis. The selectors show GPU combinations that pass the startup checks for the chosen codec and layout. If a saved choice becomes unavailable, select a replacement explicitly. See **Settings → System → 3D video encoders** for details.

**Intel H.265 compatibility mode** is optional and off by default. The packet ordering fix below applies with either setting. Leave this option off for normal playback. Try it if your player struggles to seek. It requests a closed group of pictures with an IDR frame at the start and about every two seconds, which may increase file size. When enabled, RipStation checks keyframe flags in the first 12 seconds and logs the longest gap. A missing initial keyframe or a gap over 2.25 seconds fails verification.

**Playback from the first frame.** For both full titles and tests, FFmpeg reads audio and PGS subtitles separately from the same temporary clips. A long wait for a subtitle can otherwise cause FFmpeg to write many seconds of audio before the first video frames. The disc is read once per view and the video is encoded once. Progress follows the encoded frame count.

RipStation checks packet order in the first four seconds of each 3D MKV with audio. It rejects the affected title if audio packets run more than one second ahead of the video in file order, if video is missing at startup, or if FFmpeg reports a backward Matroska timestamp jump in that title. See **Job log** for the measured lead. A PGS `unspecified size` warning alone can occur when the first subtitle appears late.

**The encoder selection is binding.** Before reading each title's video streams, RipStation checks the selected GPU encoder with the job's settings, nominal resolution and frame rate. If a check or an encode fails, a full rip continues with the next selected title using the same encoder. A single test clip fails immediately. Open **Details** or **Logs** for the error. To change encoders, choose one explicitly and retry the job. For a queued ISO, requeue it and edit the waiting job.

**GPU encode memory limit.** Under **Settings → Destinations → 3D Blu-ray → 3D MKV · Automatic**, the default is **8 GB per FFmpeg process**. You can also set the limit when adding or editing a job or creating quality tests. Choose a preset, **Custom** for 1–1024 whole GB, or **Unlimited** to remove the cap. Queued jobs keep their own setting. Two concurrent 8 GB jobs can together commit up to 16 GB for their two FFmpeg processes. Allow additional memory for Windows, RipStation and display drivers.

On Windows the limit applies to committed process memory, including AviSynth and MVCSource, during Intel QSV, NVIDIA NVENC and AMD AMF encodes. CPU encoding has no process memory limit. This setting cannot cap dedicated VRAM or all driver allocations. Windows may deny new allocations at the limit. A memory error can also occur if the system runs out of available commit.

During a 2D or 3D encode, **Job log** records FFmpeg's private committed memory, available physical RAM and remaining system commit at startup and every five seconds. Dedicated and shared GPU usage for that process appear separately when the driver exposes those counters. Shared GPU usage can overlap system memory.

</details>

### SBS filename suffix

<details>
<summary>Set the Half SBS and Full SBS player markers</summary>

Under **Settings → Destinations → 3D Blu-ray**, choose **3D MKV · Automatic**. RipStation remembers **Half SBS suffix** and **Full SBS suffix** separately. The filename preview follows the selected layout. The defaults use the following naming convention for R_volution and Zappiti players.

| Layout | Suffix before `.mkv` | First full title | Single test |
| --- | --- | --- | --- |
| Half SBS | `.3D.HSBS` | `Sample (2024)_t00.3D.HSBS.mkv` | `Sample (2024).TEST.3D.HSBS.mkv` |
| Full SBS | `.3D.SBS` | `Sample (2024)_t00.3D.SBS.mkv` | `Sample (2024).TEST.3D.SBS.mkv` |

Leave a field blank to omit that layout's marker. You can override the defaults for an individual job or an entire quality series. The suffix always follows the title number or test profile. The MKV retains its left/right stereo metadata. Existing files, 2D MKVs and ISOs keep their names.

[Kodi](https://github.com/xbmc/xbmc/blob/006bd4585835b5518296b8a63934da96e21d42cf/xbmc/settings/AdvancedSettings.cpp#L617-L618) and [Jellyfin](https://github.com/jellyfin/jellyfin/blob/c8635f98cac37ff11f35db4792d554e54716acd2/Emby.Naming/Common/NamingOptions.cs#L755-L761) also recognize these filename tokens. Check a short clip on your own player to confirm automatic detection with its firmware.

</details>

### 3D test clip

<details>
<summary>Limit the read and check playback before a full encode</summary>

1. Choose **3D MKV · Automatic** and enable **Test clip only**. Set **Test duration (minutes)** to a whole number from 1 to 240. The default is **10 minutes**. Save the settings before inserting the disc. You can also set the duration for individual [ISO and folder jobs](#iso-and-folder-jobs).
2. RipStation excludes detected loops and selects the longest supported 3D playlist that is at least as long as your test. The minimum length for full titles is independent of this setting. A single test creates one MKV. To compare several settings, use [Quality tests](#compare-2d-and-3d-quality-settings).
3. Before opening the video streams, RipStation uses the MPLS playlist and CLPI time indexes to limit how many packets it reads for each eye. Only that portion goes to the Windows temporary directory. The last safe cut can fall slightly before the requested time.
4. AviSynth+ and FFmpeg use the same video profile, original audio tracks, selectable PGS subtitles and chapter marks as a full encode, limited to the excerpt. A subtitle track may have no visible cues during the test. RipStation also passes an output limit to FFmpeg, for example `-t 600` for ten minutes. FFprobe verifies the saved duration and track list before publication.

A missing safe cut, incompatible timeline or overlong output stops the test. There is no automatic fallback to a full rip or ISO. Physical discs stay loaded. RipStation ejects newly mounted ISOs after a successful test. For a dashboard test, move or rename an existing test file before repeating it. Queued test jobs use numbered names when needed.

</details>

### Full encode

<details>
<summary>Review title selection, tracks, chapters and error handling</summary>

Select **3D MKV · Automatic**, turn off **Test clip only** and save. Insert a readable 3D Blu-ray, mount an ISO or start an [ISO or folder job](#iso-and-folder-jobs). After a test, click **Run again** if the physical disc is still loaded. No desktop interaction or manual video extraction is needed.

1. RipStation reads Blu-ray playlists (MPLS) and clip information (CLPI). It selects supported MVC titles at or above the minimum duration. Identical playlists are processed once. Different cuts, chapter lists, eye order or track languages can produce separate titles.
2. For each title, RipStation reads the AVC base view and the MVC dependent view from the paired M2TS clips. It extracts the two video streams and generates an AviSynth+ script. MVCSource decodes the pair in the indicated eye order. FFmpeg encodes both views together in Half SBS or Full SBS, with H.264 or H.265.
3. Each MKV gets all audio and PGS tracks from that title's main transport stream. FFmpeg copies compressed audio and PGS without re-encoding. Blu-ray LPCM is repacked as lossless PCM. PGS images remain selectable. Their apparent depth and placement depend on the player. RipStation applies available language codes and translates chapter marks to the joined title timeline.
4. FFprobe checks the video duration, dimensions, codec, stereo layout, track count, codecs, languages and chapter positions for each title. RipStation publishes the verified MKVs together after the last selected title. Each file keeps its title number before the [SBS filename suffix](#sbs-filename-suffix), for example `Sample Film (2024)_t01.3D.SBS.mkv`.

**Playlist selection.** On the dashboard, open **Playlists** on the active drive or folder. Each entry shows its MPLS filename, running time, chapter count, segment count and status. Clear a pending title to skip it, or select it again before the worker reaches it. To stop a running title, choose **Skip → Skip title**. RipStation removes its unfinished MKV and temporary files, then continues with the next selected title. Completed titles keep their files and title numbers.

RipStation skips a playlist automatically when its entire sequence consists of at least three exact repetitions of the same segment or group of segments. Both eye clip IDs and the start and end times must match on every pass. Equal chapter lengths alone leave the playlist eligible. The job log records each detected loop before RipStation reads its video streams.

| Result | What happens |
| --- | --- |
| **Completed** | All attempted titles passed. Skipping loops, skipping a running title or deselecting future titles adds no warning. A source containing only detected loops produces no output folder. |
| **Completed with warnings** | At least one title passed and at least one failed. The verified MKVs keep their title numbers, including gaps. History counts the job as completed. Check **Job log** for the failed MPLS filenames. |
| **Skipped** | You skipped or deselected every available title. No output folder is published. |
| **Failed** | Every attempted title failed, or the job could not start or publish its output. |

Before starting FFmpeg, RipStation checks the destination and can recreate its own missing work folder if no title has been verified yet. If the destination becomes unavailable before FFmpeg opens the MKV, RipStation waits five seconds and retries using the local video streams. **Automation → Additional attempts** sets the retry count for each title, including test clips. The job log keeps the full FFmpeg warnings and the reason each attempt failed.

After a read, encode or verification failure, RipStation deletes the affected incomplete MKV and tries the next selected title. Automatic retries never restart an entire disc over a failed encode. **Cancel** stops the whole job. If you cancel or the final folder move fails, verified MKVs remain in the job's `.partial` folder. Check the job log for its path before starting another rip. The same file cleanup applies to incomplete 3D test clips.

**Temporary storage.** Each active 3D job uses the Windows temporary directory for one title at a time, even when the destination is on a NAS. Allow space for the base transport stream plus both extracted video streams and index files. This can take tens of GB per job. RipStation removes these files after processing each title. The MKVs are staged in the destination.

**Supported layouts.** Both views must be separately readable as M2TS clips with matching timelines. Multi-angle or unpaired playlists, SSIF-only sources and changing track layouts are unsupported. Check Logs for skipped playlists. A missing required track or chapter fails verification for that title. If no supported playlist meets the minimum duration, the job reports a failure. The [test clip](#3d-test-clip) also requires compatible time indexes for both eyes.

</details>

## Admin password and reset

<details>
<summary>Set or reset the admin password and manage saved sessions</summary>

See the [network and sign-in guide](docs/network-login.md) for the login log, sessions, proxy configuration, whitelist and lockout recovery.

The dashboard and all station API operations require an admin session. On a new installation or the first start after upgrading, open [RipStation on the station PC](http://127.0.0.1:8080/) using the configured port. Set and confirm a password of at least 12 characters. Initial setup is available only through `127.0.0.1` or `localhost` on the PC itself. Then sign in with that password from other devices.

**To reset a forgotten password, delete `config/admin.json` on the station PC.** Reload the local page and set a new password. Deletion invalidates existing sessions. Settings, history and running jobs are unaffected. Protect the installation folder against changes by other users.

The file contains a random salt and a PBKDF2-HMAC-SHA256 password hash with 600,000 iterations.

By default, the session ends after 12 hours or when RipStation restarts. On a trusted device, check **Stay signed in** during setup or sign-in to keep access across browser and RipStation restarts. This option applies to the current browser profile. It expires after 90 days without activity. RipStation refreshes the expiry at most once an hour during use.

Use **Sign out** in the footer or **System controls** to revoke this browser's session immediately. A password reset revokes all sessions. Signing out leaves rips running. The browser stores a random token in an HttpOnly cookie. RipStation stores only a verifier and expiry for each remembered session. Settings exports, imports and recovery copies exclude both admin and session files.

</details>

## Network access and power

<details>
<summary>Configure the listener and station power controls</summary>

Puma listens on `127.0.0.1` by default. Open **Settings → Network & power** on `127.0.0.1` to allow private IPv4 clients, change the port or add hostnames without port numbers. Restart RipStation after network changes. Limit Windows Firewall access to the trusted LAN or reverse proxy. RipStation does not create firewall rules.

Puma runs inside the station process with up to 24 request threads. All browser sessions share the same drive monitors and job queue. The request thread limit is independent of the video job limits. For remote use, terminate HTTPS at your trusted reverse proxy and forward to the configured HTTP port. See [Network access and sign-in](docs/network-login.md) for client IP handling.

Only the local interface can enable or disable power controls. Once enabled, the dashboard offers shutdown, reboot and shutdown after current jobs, each with confirmation. Scheduled shutdown waits for jobs to finish even if some fail. The fullscreen button uses the browser's fullscreen mode.

If Windows refuses a power action, check the station log for the `shutdown.exe` exit code and Windows message. Direct requests also show the error in the dashboard. RipStation checks its own Windows session and reports whether its security token includes SeShutdownPrivilege. This check does not enable any privileges. For exit code 5 or 1314, run `whoami /priv | findstr /i SeShutdownPrivilege` in the same Windows account as RipStation. A listed but disabled privilege is normal. If the line is missing, check the **Shut down the system** user right with your administrator.

**Force shutdown or restart if Windows is locked** is enabled by default under **Settings → Network & power** on the station PC. RipStation tries a normal shutdown or restart first. Only if Windows reports a locked session (1271) does it log a warning and retry once with `/f`. This includes shutdown after jobs finish. **Applications may lose unsaved work.** Disable this option to leave the PC running when Windows refuses the normal request.

</details>

### Password transport and reverse proxies

<details>
<summary>Protect remote access and configure proxy headers</summary>

An admin can start or stop Windows programs and change their arguments. Keep the station off the public internet and use HTTPS through a trusted reverse proxy. Preserve the `Host` header, add the hostname in RipStation, set `X-Forwarded-Proto: https` and serve the app at `/`.

The browser encrypts admin setup, sign-in, SMB credentials and TMDB token requests on **both HTTP and HTTPS**. The proxy can terminate TLS and forward the encrypted request body over local HTTP. Each request uses a single-use X25519 key exchange, HKDF-SHA256 and AES-256-GCM. RipStation binds each 90-second challenge to the operation, client address and session cookie. It rejects plaintext and reused requests.

This extra layer protects these fields against passive inspection. Plain HTTP still exposes the session cookie and allows an active attacker to replace the page or its JavaScript. Keep the proxy-to-station link on a trusted network. Use HTTPS for the entire route if that link crosses an untrusted network.

</details>

### Client addresses and sign-in protection

<details>
<summary>Manage trusted addresses and login restrictions</summary>

Open **History & logs → Login log** to see successful and failed sign-ins with station time and client IP. Search by address, filter by result and select **Whitelist**, **Soft lock** or **Hard lock** on a row. Check **Your IP** before blocking an address.

Any signed-in admin can edit the full **IP whitelist** under **Settings → Network & power**, including over the LAN and through a proxy. Whitelisted clients still need the password and are exempt from both locks. Five consecutive wrong passwords trigger a soft lock. A hard lock closes connections and requires manual activation. Both locks persist until you remove them with **Unblock**.

Configure **Trusted reverse proxies** directly on the station PC. Verify **Your client IP** through the proxy before applying rules. Without a trusted proxy entry, clients behind it share a failure counter. See [proxy configuration](docs/network-login.md#reverse-proxy), [address formats and precedence](docs/network-login.md#access-rules) and [lockout recovery](docs/network-login.md#recovery).

</details>

## Maintenance

<details>
<summary>Find settings, logs, backups and local data files</summary>

| Location | Contents |
| --- | --- |
| `config/settings.json` | Station settings, including trusted proxies and the login whitelist |
| `config/login-attempts.json` | Failed sign-in counts and persistent soft and hard locks, excluded from settings backups |
| `config/nas.json` | Saved SMB server names and display aliases only, excluded from settings backups |
| `config/admin.json` | Salt and admin password hash. See [password reset](#admin-password-and-reset). |
| `config/sessions.json` | Verifiers and expiry times for browsers using **Stay signed in**. |
| `config/tmdb.token` | Optional TMDB read token in plain text. Restrict access to the station account. |
| `backups/before-import.json` | Latest pre-import recovery copy |
| `data/history.jsonl` | Job history |
| `data/iso-jobs.json` | Job queue, saved options and source paths |
| `data/updates.json` | Last 25 update events, kept separately from job history and settings exports |
| `logs/YYYY-MM-DD.jsonl` | Daily events |
| `logs/login-YYYY-MM-DD.jsonl` | Sign-in attempts with station time, client IP and result. Excluded from settings backups. |
| `logs/launcher.log`, `logs/startup.log` and `logs/stdout.log` | Launcher, startup and console diagnostics |
| `.releases` | Previous application or runtime files |

</details>

### Backup and restore

<details>
<summary>Export settings, preview imports and restore the previous configuration</summary>

1. Save any pending changes and open **Settings → Backup & Restore**. **Export JSON** includes all saved settings. **Include history** and **Include logs** independently add stored jobs and operational logs. The login log, lock rules and failed-attempt counts stay on the station. Both are off by default. Keep the file private. It can contain paths, hostnames and job details. Media, Windows credentials, admin credentials and the TMDB token are excluded.
2. With the station idle, select a trusted RipStation JSON file up to 64 MiB. Click **Preview changes**. Review the current and incoming settings and the record counts. Check EXE paths and arguments carefully. A restore can start or stop programs immediately. A remote import can replace the IP whitelist. The LAN switch, hostnames, port, trusted proxies, power and movie lookup settings require a local import.
3. Click **Import backup** and **Confirm import**. Each included section replaces its previous contents. Omitted sections stay unchanged. A preview expires after ten minutes or when the affected data changes. Restart after changing network settings.

Each import first saves the previous settings and affected records in `backups/before-import.json`. RipStation rolls back a failed replacement. To undo a successful import, select that recovery file and review it like any other backup. The next import replaces the recovery copy. Ordinary settings saves leave it untouched. When you import a compatible older backup, RipStation keeps the current values for settings introduced later, including audio options and monitored processes.

</details>

## Troubleshooting a rip

<details>
<summary>Find a short video, identify the affected title and check the saved duration</summary>

1. Open **History & logs → History**. Select the drive or folder and choose **Incomplete** in the results filter. For a running job, use **Dashboard → Details → Job log** or click **Job log** on its row in **Jobs**.
2. Compare **Reached** with the expected title length. In the example, playback ends at **00:08:04.276** out of **01:25:03.015**. The duration beside the drive name is the elapsed job time.
3. Check each affected playlist in **Job log**. A job with several titles shows **Incomplete** if any saved title is short. Other verified MKVs stay in the folder.

| Result | What to check |
| --- | --- |
| **Incomplete** | A readable title ended at least one second early. Look for `.incomplete.mkv`. The file is a partial copy. |
| **Completed with errors** | The title reached its expected duration within tolerance. Check playback near the first reported error. A dropped packet may affect picture or sound. |
| **Completed with warnings** | Review the summary for other titles that failed or were excluded. |
| **Failed** | Open the job log to see what prevented the job from finishing. |

![History for drive D comparing a short MKV with a full-length damaged title and a verified title](wwwroot/screenshots/history.png)

</details>

<details>
<summary>Open the job log, trace a retry and download diagnostics</summary>

1. In **History**, click **Job log** on the affected row. After ejection, **Jobs → Recent drive rips** and **Dashboard → Last rip** also link to retained logs.
2. Find the playlist number, then read the lines just before the first error. **Retrying 2D input** shows the attempt and byte count. **Resuming at byte** means the overlap matched. **Input stopped** means reading could not continue. An FFmpeg exit code of zero can still accompany an early end.
3. Click **Refresh** while the job runs. Use **Download full log** if the first error has scrolled out of the last 192 KiB. Check the file for private paths and names before sharing.
4. For recurring issues, select the drive in **History & logs** and open **Drive text log**. Compare the same position across attempts. **Logs** contains station events, including startup scripts. **Login log** covers sign-ins.

![Example job log with the retry position, overlap check and final incomplete duration](wwwroot/screenshots/job-log.png)

</details>

### Resuming a Blu-ray read

<details>
<summary>How automatic retries work and when a new rip is required</summary>

For a full **2D MKV · FFmpeg (Lossless)** Blu-ray copy, set **Settings → Automation → Additional attempts** to 1–10 before starting. The default is one. When FFprobe reports the input byte length, RipStation keeps the MKV writer open. If the reader ends before that byte count, RipStation waits five seconds, checks the source, then reopens it just before the interruption.

**Packet recovery during a lossless copy.** With the reader above enabled, RipStation checks the 192-byte M2TS packets before sending them to FFmpeg. It checks sync bytes, transport errors, packet continuity and declared PES lengths. On a fault it rereads the buffered region up to **10 times**, independently of the early-end retry count. Setting additional attempts to zero disables retries. For a physical Blu-ray drive, RipStation requests **1×** (4,500 kB/s) for the retries and restores the speed afterwards. Firmware may ignore this request. Folders and mounted ISOs use the same packet checks without drive speed commands.

RipStation checks alignment against surrounding bytes and rechecks the replacement before passing it on. If no attempt passes, it forwards the original bytes and marks the result for review. FFmpeg can discard damaged packets and continue. Packet checks cannot detect every payload error. A fault discovered only after FFmpeg has consumed the bytes cannot be repaired retroactively.

**Reading the final report.** Open **History → Job log** and look for **Packet recovery report** near the end. Each transport finding lists the playlist, byte offset, available track details, approximate time when available, retry count and outcome. Each FFmpeg discard is listed separately with the stream and time. A tilde indicates an estimate. Both checks can flag the same damage. Use the full log download for long reports.

The Blu-ray reader may land on an earlier access point. RipStation searches up to 32 MiB of lead-in for the exact join. It compares the last complete 192 KiB block and any partial block byte for byte. Only new bytes reach the writer. This keeps the original packet timing and avoids a second copy of the movie. A changed disc, a mismatched overlap or an exhausted retry budget stops recovery. A persistent read error can still leave a short file. RipStation never fills missing video with guesses.

The checkpoint lives only in the running job. **Run again**, **Requeue** and a server restart start from the beginning. They cannot extend a previously saved `.incomplete.mkv`. An input with unknown size, a short title whose entire source was already read, DVD, MakeMKV, dual-layer Dolby Vision merges, compression and test clips do not use this retry path. [Network ISO copies](#network-retries-and-queue-controls) have their own checkpoints.

An incomplete physical rip follows **Eject after a failed job**. A single ISO mounted through the dashboard stays available for inspection. Batch images follow the [queue ejection rules](#iso-and-folder-jobs).

</details>

### History, logs and counters

<details>
<summary>Find earlier drive jobs, export records and manage retention</summary>

Open **History & logs**. **History** and **Logs** each display up to 500 recent entries and export the filtered view as JSONL. The separate [Login log](docs/network-login.md#login-log) shows the latest 500 sign-in attempts to signed-in admins.

After you eject a disc, open **Last rip → Job log** on the drive card. The previous rip stays available while the next disc is being read and across restarts. For older jobs, choose **Details → Drive history** on that drive.

**Jobs → Recent drive rips** lists the ten most recent physical disc jobs in the displayed history, including failed and cancelled attempts. You can open a job log or an available audio report without putting the disc back in. These entries are read-only and never restart a rip. Deleting history removes the shortcuts. If a text log expires or you delete it, the entry shows **Log unavailable**.

- **Job log** in drive **Details**, **Jobs** or **History** opens the text log for one rip. It includes FFmpeg diagnostics, progress summaries, retries and the final outcome. All titles in that rip share one file under `logs\job-<drive>-<id>.txt`. The Ruby console stays separate.
- **Drive text log** in **Details** combines the retained job logs for that letter. After ejecting an ISO, select its former drive letter in **History & logs** to open the same view. A reused letter includes jobs from previous mounts.
- **Refresh** reads the latest 192 KiB. **Download full log** saves the full text as a `.txt` file. Logs may contain file names, metadata and network paths. Review them before sharing.

Choose **Delete … older than 24 hours** or **Delete all …** and confirm. Deletion covers the entire section, including rows hidden by filters. Deleting logs also removes matching login entries and job and drive text logs. Access rules and failed-attempt counts stay in place. The 24-hour window uses the entry time. Older console logs without timestamps use the file modification time when no previous timestamp is available. The configured log retention period applies to job files by their last modification date.

**Completed** and **Failed** count stored history records and update after deletion or import. The Completed counter includes saved partial videos. Use the **Incomplete** filter in History to review them separately. Clearing logs leaves the counters unchanged. Clearing history preserves media files and removes the corresponding rename controls. Saved backups are unaffected.

</details>

## Updates and removal

<details>
<summary>Update RipStation or Ruby, or remove the installation</summary>

Open **Settings → Updates**. By default **Check and notify** checks the latest public GitHub release at startup and every 24 hours. Choose **Disabled** to stop automatic checks. You can also follow pre-releases or `main`. Click **Save settings** to apply these preferences. A dashboard link announces a new build. Only an administrator can confirm an installation.

For a manual check, choose a target and click **Check for updates**. This works even when automatic checks are disabled.

| Target | Package |
| --- | --- |
| Latest Release | The release GitHub marks as latest. |
| Latest pre-Release | The most recently published GitHub pre-release. |
| Custom release | Choose a packaged version from the list. Review the warning before installing an older version. |
| main | The current commit after both Ruby and Windows checks and the ZIP verification have passed. A newer untested commit temporarily blocks this option. |

The station uses public GitHub endpoints for `chackl1990/ripstation`. A private repository or an unpublished release cannot be fetched anonymously. Release packages need a matching tag such as `v0.0.1`, a `RipStation.zip` asset and a GitHub SHA-256 digest. For `main`, the Test workflow requests a ZIP for the exact commit, verifies its contents and publishes its SHA-256 as a commit status. A push to `main` creates no release. If GitHub regenerates a different archive for that commit, verification stops the update. Rerun the Test workflow for the same commit to refresh its digest.

Click **Install update** and confirm **Install and restart**. RipStation pauses new jobs and downloads and verifies the package in the background. Active jobs continue. You can cancel an update while it waits. Once idle, the Windows launcher verifies the package again, backs up the old application in `.releases\app-old` and switches files. It checks the dashboard after restarting and restores the previous application if startup fails. Open **Update history** on the Updates tab to review checks, errors and installation results.

Updates keep your settings, admin password, remembered sessions, job history and media. A normal session requires a fresh login after restart.

**Ruby runtime** has its own update control in **Settings → Updates**. Click **Check Ruby version** to compare the installed build with the latest stable x64 release from RubyInstaller. **Update Ruby** appears for a newer verified build. After confirmation RipStation stages Ruby and ffi, waits for active jobs to finish and restarts. If startup fails, the launcher restores the previous runtime. If the old launcher is still active after updating RipStation, run `stop.bat` and `start.bat` once. Use `install\update.bat` for a full tool refresh. [Startup checks](#startup-checks-and-repair) handle missing tools and the bundled FFmpeg upgrade.

- **Manual update** — Finish active jobs and run `stop.bat`. Extract the new application files over the installation folder, keeping `config`, `data` and `logs`. Run `install\update.bat` if you need the runtime or tools specified in the new manifest. Start the station with `start.bat`. A manual update also works when a public release is unavailable.
- **Removal** — Run `install\remove.bat` to unregister the task. You can also remove the runtime and tools, and optionally confirm deletion of local data. Remove the remaining application files manually. NAS files stay in place.

If a drive cannot be opened, check device permissions in the station account. For destination errors, verify the path and permissions in File Explorer using that same account. If the HTTP port is in use, stop the station and edit the port in `config/settings.json`.

</details>

## Development and tests

<details>
<summary>Run the simulation and local test suites</summary>

On an installed Windows station run `runtime\bin\ruby.exe app\ripstation.rb --demo`. On Linux, install Puma with Ruby development headers and a C compiler available.

```sh
gem install puma -v 8.2.0
ruby app/ripstation.rb --demo
```

GitHub Actions runs `bash install/build-puma.sh` on Linux x86-64 to rebuild and compare the [Windows server package](app/vendor/windows) byte for byte. It checks each download against the [manifest](install/packages.json) and cross-compiles Puma's HTTP parser using LLVM-MinGW. The Windows job starts the bundled server and tests login, installation, updates and rollback. Maintainers can run the same script with `--write` to refresh the bundled files after reviewing dependency changes. The script needs Bash, curl, jq, 7-Zip, tar and xz.

Open [the simulation](http://127.0.0.1:3000/). Set a separate demo password on first use. The simulation keeps its own data in `demo/`. Drive letters in the screenshots are examples. Use **Mount ISO** to browse `D:\Images` or select the image already mounted on V. Open `\\Studio` to try the simulated SMB prompt with dummy credentials. Simulated rips never access physical media, external programs or network shares. The **Test** button runs the real audio comparison using the installed Windows FFmpeg or `ffmpeg` on the system path on other platforms.

```sh
# Linux with dd, FFmpeg, Ruby and Minitest 5 or 6
ruby test/station_test.rb
ruby test/rip_progress_test.rb
ruby test/admin_test.rb
ruby test/files_test.rb
ruby test/update_test.rb
ruby test/iso_test.rb
ruby test/process_test.rb
ruby test/preview_test.rb
ruby test/video_2d_test.rb
ruby test/backup_test.rb
ruby test/output_test.rb
ruby test/audio_test.rb

# Python with Playwright and Chromium
python test/browser.py

# PowerShell 7
pwsh -NoProfile -File test/swap.ps1
pwsh -NoProfile -File test/update.ps1
pwsh -NoProfile -File test/runtime.ps1
pwsh -NoProfile -File test/video.ps1
pwsh -NoProfile -File test/audio.ps1 -Libraries /path/to/CUETools_2.2.6
pwsh -NoProfile -File install/package.ps1
```

The tests use real dd, FFmpeg and FFprobe with sample files and simulate disc extraction, MakeMKV and network failures. The offline audio test uses the real CUETools libraries and a local reference to verify and repair deliberately altered audio. Override `DD`, `FFMPEG` or `FFPROBE` to test other binaries. The preview tests place invalid packets immediately beyond each eye's permitted read range.

GitHub Actions runs the Ruby tests and a Windows runtime check. The disposable Windows runner mounts a small ISO created by the test, reads its contents and checks that only the requested image can be ejected. It also checks the FFmpeg encoder list, runs the startup probes, installs AviSynth+ and tests both codecs with the MVCSource AVC/MVC fixture. Hosted runners can report unavailable GPUs. Verify hardware encoding on the station with a short test clip. A 2D test compares decoded video checksums for the lossless copy and checks tracks and chapters in both modes. A two-clip automatic 3D encode checks packet order, four audio tracks, three PGS tracks, chapter marks and MKV naming. Physical drive tests simulate driver responses. Verify physical hardware and NAS access on the station itself. Pushing a version tag matching `VERSION` runs the release workflow.

Tabler Core 1.8.4 and Tabler Icons 3.60.0 are bundled locally. Their MIT licenses are in [wwwroot/vendor](wwwroot/vendor). The password transport uses a local bundle of [Noble libraries and licenses](wwwroot/vendor/Noble-LICENSE.txt). No JavaScript runs from a CDN.

</details>
