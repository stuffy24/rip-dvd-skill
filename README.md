# rip-dvd: a Claude Code skill that puts your DVDs on Plex

Put a disc in and tell Claude **"I put a DVD in."** Claude works out which movie it is, checks you don't already have it, picks the right title on the disc (skipping decoy playlists and full-screen versions), rips it, compresses it, files it in your Plex library with the right name, and refreshes Plex. **The disc ejects when it's done.** That's your signal it's on Plex.

It handles TV season discs too (`Show (Year)/Season 01/Show (Year) - S01E01.mp4`).

## Requirements

- Windows 10/11 with a DVD drive
- [Claude Code](https://claude.com/claude-code)
- [MakeMKV](https://www.makemkv.com/) and [HandBrakeCLI](https://handbrake.fr/) (Claude offers to install them, or: `winget install GuinpinSoft.MakeMKV HandBrake.HandBrake.CLI`)
- A Plex Media Server whose library folder this PC can write to (a local folder or a network share)

## Install

Copy the `rip-dvd` folder into your Claude Code skills folder:

```powershell
git clone https://github.com/stuffy24/rip-dvd-skill
Copy-Item -Recurse rip-dvd-skill\rip-dvd "$env:USERPROFILE\.claude\skills\"
```

Then start Claude Code and say **"set up rip-dvd"** (or just put in a disc). On first run Claude asks where your Plex folders are and writes `config.json` for you.

## Configure by hand (optional)

Copy `rip-dvd\config.example.json` to `rip-dvd\config.json`:

| Key | What it is |
|---|---|
| `movieDir` | Folder of your Plex Movies library, e.g. `D:\Plex\Movies` or `\\NAS\Plex\Movies` (in JSON, double every backslash) |
| `tvDir` | Folder of your Plex TV Shows library (only for TV discs) |
| `movieLayout` | `folder` (`Movies\Title (Year)\Title (Year).mp4`, Plex's recommendation) or `flat` (`Movies\Title (Year).mp4`) |
| `plexUrl` | e.g. `http://192.168.1.20:32400`. Optional; used to refresh Plex and check for duplicates |
| `plexToken` | Only needed if Plex doesn't run on this PC. See Plex's "Finding an authentication token" article. You can use the `PLEX_TOKEN` environment variable instead |
| `drive`, `workDir`, `logDir`, `makeMkvPath`, `handBrakePath` | Leave blank to auto-detect |

`config.json` is in `.gitignore`, so your addresses and token never get committed.

Check everything with:

```powershell
& "$env:USERPROFILE\.claude\skills\rip-dvd\Rip-DVD.ps1" -Doctor
```

## Using the script without Claude

```powershell
.\Rip-DVD.ps1 -Info                                   # what's on the disc
.\Rip-DVD.ps1 -Find "Monster"                         # search your Plex
.\Rip-DVD.ps1 -Title "Monster House" -Year 2006       # rip a movie
.\Rip-DVD.ps1 -Show "The Office" -Year 2005 -Season 2 -StartEpisode 1 -Titles 1,2,3,4
```

## Legal

This is for making personal copies of discs you own. Copying copy-protected discs is restricted in some countries (including under the US DMCA). Check the law where you live. Don't share the files.

## License

MIT
