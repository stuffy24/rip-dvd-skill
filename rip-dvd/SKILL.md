---
name: rip-dvd
description: Rip the DVD in the drive into the user's Plex library (movies or TV seasons) on Windows, using MakeMKV and HandBrake. Use when the user types /rip-dvd, says they put a DVD in, inserted a disc, or wants a disc added to Plex.
---

# Rip a DVD into Plex

Everything runs through `Rip-DVD.ps1` in **this skill's folder** (below, `<skill>` means that folder). The script:

1. rips the disc losslessly with MakeMKV,
2. encodes it with HandBrakeCLI to an MP4 (H.264 + AAC; preset "HQ 480p30 Surround" for NTSC, "HQ 576p25 Surround" for PAL),
3. copies it into the Plex library folder (local or network share),
4. asks Plex to refresh, deletes the temporary files,
5. **ejects the disc as the very last step.** The eject is the user's signal that everything is finished. If anything fails, the disc stays in the drive on purpose.

Settings live in `<skill>\config.json`. Logs go to `%LOCALAPPDATA%\rip-dvd\logs` unless the config says otherwise.

## First-time setup (do this if `<skill>\config.json` doesn't exist)

1. Run `& "<skill>\Rip-DVD.ps1" -Doctor`. It reports which pieces are missing.
2. Missing tools: offer to install them with `winget install GuinpinSoft.MakeMKV HandBrake.HandBrake.CLI`. (MakeMKV reads DVDs for free; no key is needed.)
3. Ask the user, in one message:
   - Where their Plex **Movies** folder is, as Windows sees it (e.g. `D:\Plex\Movies` or `\\NAS\Plex\Movies`), and the **TV Shows** folder if they want to rip TV.
   - Their Plex server address (e.g. `http://192.168.1.20:32400`, or `http://localhost:32400` if Plex runs on this PC). Optional: without it the script can't refresh Plex or check for duplicates, but ripping still works.
   - Whether existing movies are stored one folder per movie (`Movies\Title (Year)\Title (Year).mp4`, Plex's recommendation) or flat (`Movies\Title (Year).mp4`). If they don't know, look at the folder yourself and match it.
4. Copy `config.example.json` to `config.json` and fill in `movieDir`, `tvDir`, `plexUrl` and `movieLayout` (`folder` or `flat`). Leave the rest blank: the drive and tool paths are auto-detected.
5. **Plex token:** if Plex Media Server runs on this PC, the script reads the token automatically. Otherwise the user must supply one. Point them to Plex's support article "Finding an authentication token / X-Plex-Token", and have them paste it into `config.json` themselves (or set the `PLEX_TOKEN` environment variable). **Never ask for the token or any password in chat.**
6. Re-run `-Doctor` until everything says OK.

## Movie discs

1. **Inspect the disc** (about 2 minutes):
   `& "<skill>\Rip-DVD.ps1" -Info`
   This prints the volume label, then each title's length, size, chapter count, resolution and aspect ratio.

2. **Identify the movie.** Work out the official title and release year from the volume label (e.g. `MONSTER_HOUSE` is Monster House (2006)) together with the main title's runtime. Use web search if unsure. If the label is generic (`DVD_VIDEO`, `DISC1`) or the name matches several films, ask the user before ripping. Use Plex-friendly titles: write a colon as " - " (e.g. `Ace Ventura - Pet Detective`).

3. **Check it isn't already in the library:** `& "<skill>\Rip-DVD.ps1" -Find "<a word from the title>"`. If it's already there, tell the user and ask whether to continue. (The script also refuses to overwrite an existing file.)

4. **Pick the title.** By default the script rips the longest title.
   - If several titles are within about a minute of each other (decoy playlists, common on Disney and Sony discs), pick the one with a sensible chapter count (roughly 12–40) and pass it with `-Titles N`. Ignore short extras.
   - **Widescreen vs full-screen:** older discs often carry two versions of the same length, one 4:3 (pan-and-scan) and one 16:9. Use the **16:9** one. The script prefers it automatically among titles within 60 s of the longest. Say which you picked when you report back.

5. **Run the job in the background** (about 10–15 min to rip and 10–30 min to encode):
   `& "<skill>\Rip-DVD.ps1" -Title "Name" -Year YYYY [-Titles N]`
   Tell the user it's running and that the disc will eject when everything is done (about 20–40 min). If it fails, report the error and the log path, and explain that the disc was left in the drive on purpose.

   **Several movies on one disc:** run the script once per movie in a single background command. Pass `-NoEject` on every run except the last, so the disc ejects only when all are done:
   `& "<skill>\Rip-DVD.ps1" -Title "A" -Year Y -Titles 0 -NoEject; if ($?) { & "<skill>\Rip-DVD.ps1" -Title "B" -Year Y -Titles 1 }`

6. **Verify** after a successful run: `-Find` again. Confirm that it matched the right movie, that it has a poster, and that **its runtime matches the main feature from step 1**. Check the log's "Main feature: title N" line too. If an extra got ripped by mistake (runtime far too short), delete the file, let Plex rescan, tell the user and ask them to reinsert the disc. If Plex matched the wrong movie, tell the user to use *Fix Match* in Plex.

**Several discs in a row:** one at a time. The drive is busy until the disc ejects.

## TV season discs

Requires `tvDir` in the config, pointing at the folder of a Plex **TV Shows** library. Files land as `TV Shows\Show (Year)\Season 01\Show (Year) - S01E01.mp4`.

`& "<skill>\Rip-DVD.ps1" -Show "Name" -Year YYYY -Season N -StartEpisode E -Titles 1,2,3`

- **Always pass `-Titles` explicitly.** Discs usually include a "play all" title whose length is the sum of the episodes. Leave it out.
- **The season usually isn't on the label** (e.g. `SHOW_NAME_D1`). Ask the user which season if they didn't say. Look up the episodes per season so you know how they split across discs.
- **Packaging may number episodes across the whole series** (e.g. "episodes 11–13" on season 2 disc 2, when season 1 had 6 episodes, means S02E05–E07). Plex numbers within each season, so convert.
- **Multi-disc sets:** the next disc's `-StartEpisode` continues where the last ended. If you have a memory system, save progress (show, season, last episode ripped) so the next disc continues correctly in a new session.
- **Verify** with `-Find "<show name>"`. It lists every episode with its title and length; check that they line up.
- If the TV folder sits *inside* the Movies folder, Plex's Movies library will also see the episodes. Fix this with a `.plexignore` file in the Movies folder containing the line `TV Shows/*`.

## Troubleshooting

- **"Can't reach \\server\share"**: Windows has lost the network login. Ask the user to open that path in File Explorer, sign in, and tick *Remember my credentials*. Never ask for the password in chat.
- **A job failed and the disc is still in the drive**: expected. Fix the cause using the items below. If you resume with `-FromMkv` or `-Publish`, eject by hand afterwards: `(New-Object -ComObject Shell.Application).Namespace(17).ParseName('E:').InvokeVerb('Eject')` (use the drive letter `-Doctor` shows).
- **Rip finished but encode failed**: the MKV is still in the work folder (`%LOCALAPPDATA%\rip-dvd\work\<name>\` by default). Don't re-rip: `Rip-DVD.ps1 -Title "Name" -Year YYYY -FromMkv "<that mkv>"`.
- **Encode finished but copy failed**: the MP4 is still in the work folder. Once the destination works: `Rip-DVD.ps1 -Publish "<that mp4>"`.
- **MakeMKV finds no titles**: the disc isn't in, hasn't spun up yet (wait about 20 s), or is scratched. See the `info-*.txt` file in the log folder.
- **Read errors while ripping**: tell the user, suggest cleaning the disc, and retry.
- **Wrong drive** (more than one optical drive): set `"drive": "E:"` in the config.
- **Update the tools:** `winget upgrade GuinpinSoft.MakeMKV HandBrake.HandBrake.CLI`.
