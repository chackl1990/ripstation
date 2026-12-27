---
aliases:
  - Dolby Vision
  - Dolby Vision on UHD Blu-ray
  - UHD-Blu-ray
tags:
  - ripstation/medien/video
---
# Dolby Vision on UHD Blu-ray

[Documentation](README.md) · [Video · DE](projektgedaechtnis/video.md) · [Fehlersuche · DE](projektgedaechtnis/fehlersuche.md)

Use **MKV · FFmpeg (Lossless)** to keep both HEVC layers and the dynamic metadata of a Dolby Vision Profile 7 title. RipStation tries the original playlist first. **If mkvmerge recognizes the complete playlist, no temporary video copy is needed.**

## Set up the destination

1. Open **Settings → Destinations → UHD Blu-ray** and select **MKV · FFmpeg (Lossless)**.
2. Choose a local folder or network share under **UHD Blu-ray · MKV**. Use **Test write** to check access.
3. Leave **Automatically prepare a temporary copy if mkvmerge cannot identify a Dolby Vision playlist** enabled to let RipStation retry with a temporary copy. This is the default.

Turn the option off if the destination only has room for the MKV. RipStation will still try the original playlist. If mkvmerge cannot identify it, that title fails. RipStation never drops the enhancement layer to produce an HDR10-only file.

## How much space does a job need?

| What mkvmerge can read | Free space to plan for in the MKV destination |
| --- | --- |
| Original playlist | The new MKV plus some headroom |
| Temporary playlist | All clips for the selected title plus the new MKV and some headroom |

For example, if the clips total 60 GiB and the MKV will be 58 GiB, allow **more than 118 GiB free** during the merge. The job log shows the clip count and total bytes when preparation starts. Completed titles keep their space. If several jobs run at once, add their space requirements or reduce **Settings → Automation → Maximum concurrent copy jobs**.

On a NAS, preparing a title writes the temporary clips to the share and mkvmerge reads them back. Both paths also write the MKV and read it back for verification. To keep this traffic local, choose an SSD as the UHD MKV destination and move the finished folder to the NAS after the job completes. RipStation uses the same destination for the temporary clips and the MKV. It has no separate setting for a temporary drive.

## What happens during the rip?

| Dashboard phase | What RipStation does |
| --- | --- |
| **Preparing Dolby Vision** | If mkvmerge cannot identify the original playlist, FFmpeg copies the selected title's transport packets into separate `.m2ts` files. RipStation checks the clip sizes and asks mkvmerge to identify the temporary playlist. |
| **Merging Dolby Vision** | RipStation checks the clip order against the original playlist. mkvmerge combines the base layer (BL), enhancement layer (EL) and dynamic metadata (RPU) into one video track without re-encoding. |
| **Verifying Dolby Vision** | After FFprobe checks the Profile 7 flags and finds RPU data in the opening frames, FFmpeg reads the entire MKV. RipStation checks for matching BL, EL and RPU timestamps throughout the title. |

Temporary preparation requires complete, distinct clips. RipStation creates a folder beginning with `DV-` inside the job's `.partial` folder. It removes the `DV-` folder after the merge, on cancellation or on a handled error. A power loss or a disconnected share can interrupt cleanup. Check that the job has stopped before inspecting any leftovers. The parent folder may contain verified MKVs.

### Why a pipe cannot replace the temporary files

RipStation runs `mkvmerge -J` to identify the playlist, then opens it again to write the MKV. The transport stream reader checks file sizes and seeks back to earlier positions while examining each clip. A direct `ffmpeg | mkvmerge` pipe or a Windows named pipe only supplies bytes in sequence.

Clip boundaries also matter. For example, a three-second intro and the main feature can each start their timestamps at zero. Keeping the original `.mpls` playlist and separate clips lets mkvmerge follow the intended timing across that transition.

## Reading the job log

Open **Job log** and look for the affected playlist name, such as `00000.mpls`. A failed first identification can be followed by a successful merge.

| Message or fragment | Meaning and next step |
| --- | --- |
| `recognized=false` or `supported=false` followed by `Preparing` | RipStation is trying the temporary copy. Wait for the second identification result. |
| `Temporary copy disabled` | Enable the option under **UHD Blu-ray** if there is enough free space, then retry. |
| `Dolby Vision needs mkvmerge` | On the station PC, use **Settings → Tools & processes → MKVToolNix → Retry**. |
| `Temporary UHD copy needs distinct, complete Blu-ray clips` | The playlist repeats a clip or the source clip sizes do not meet the requirements. Check the selected playlist and source files. |
| `mkvmerge did not recognize the temporary copy` | Both attempts failed. Check the mkvmerge warnings for this playlist and confirm that the source clips are readable. |
| `mkvmerge clip sequence differs` | A clip is missing or out of order. Check that all referenced files are available under `BDMV/STREAM`. RipStation rejects an incomplete sequence. |
| `Verified Dolby Vision Profile 7 · BL + EL + RPU` | The packet checks passed. The log also shows the frame count. Playback support still depends on the player and display. |

RipStation also checks duration, audio tracks, selectable subtitles and chapters. If a title fails verification, RipStation removes its incomplete MKV, keeps verified titles and continues with the next selected title. See [FFmpeg for 2D MKV](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/README.md#ffmpeg-for-2d-mkv) for the other checks and supported layouts.
