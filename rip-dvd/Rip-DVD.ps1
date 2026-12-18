<#
.SYNOPSIS
  DVD -> Plex pipeline for Windows:
  MakeMKV (lossless rip) -> HandBrakeCLI (H.264/AAC MP4) -> your Plex library folder -> Plex refresh -> eject.

  Settings live in config.json next to this script (copy config.example.json to start).
  Any folder works as a destination: a local drive (D:\Plex\Movies) or a network share (\\nas\Plex\Movies).

.EXAMPLES
  .\Rip-DVD.ps1 -Doctor                                 # check tools, drive, folders and Plex connection
  .\Rip-DVD.ps1 -Info                                   # list the titles on the disc
  .\Rip-DVD.ps1 -Find "Monster"                         # search your Plex libraries (duplicate check / verify)
  .\Rip-DVD.ps1 -Title "Monster House" -Year 2006       # rip the main feature
  .\Rip-DVD.ps1 -Title "Monster House" -Year 2006 -Titles 3   # force disc title 3 (decoy-playlist discs)
  .\Rip-DVD.ps1 -Show "The Office" -Year 2005 -Season 2 -StartEpisode 7 -Titles 1,2,3
  .\Rip-DVD.ps1 -Title "X" -Year 1999 -FromMkv "<work dir>\X (1999)\title_t00.mkv"   # resume: encode an existing rip
  .\Rip-DVD.ps1 -Publish "C:\path\Some Movie (1999).mp4"   # copy an already-encoded movie into the library
#>
[CmdletBinding(DefaultParameterSetName = 'Movie')]
param(
    [Parameter(ParameterSetName = 'Doctor', Mandatory)]  [switch]$Doctor,
    [Parameter(ParameterSetName = 'Info', Mandatory)]    [switch]$Info,
    [Parameter(ParameterSetName = 'Find', Mandatory)]    [string]$Find,
    [Parameter(ParameterSetName = 'Publish', Mandatory)] [string]$Publish,

    [Parameter(ParameterSetName = 'Movie', Mandatory)] [string]$Title,
    [Parameter(ParameterSetName = 'TV', Mandatory)]    [string]$Show,
    [Parameter(ParameterSetName = 'TV', Mandatory)]    [int]$Season,
    [Parameter(ParameterSetName = 'TV')]               [int]$StartEpisode = 1,
    [Parameter(ParameterSetName = 'TV')]               [int]$MinEpisodeMinutes = 15,
    [Parameter(ParameterSetName = 'TV')]               [int]$MaxEpisodeMinutes = 70,

    [Parameter(ParameterSetName = 'Movie')]
    [Parameter(ParameterSetName = 'TV')]               [int]$Year,
    [Parameter(ParameterSetName = 'Movie')]
    [Parameter(ParameterSetName = 'TV')]               [int[]]$Titles,
    [Parameter(ParameterSetName = 'Movie')]            [string]$FromMkv,
    [Parameter(ParameterSetName = 'Movie')]
    [Parameter(ParameterSetName = 'TV')]               [switch]$KeepMkv,
    [Parameter(ParameterSetName = 'Movie')]
    [Parameter(ParameterSetName = 'TV')]               [switch]$NoEject,

    [string]$Drive,
    [string]$Config = (Join-Path $PSScriptRoot 'config.json')
)

$ErrorActionPreference = 'Stop'

# ---------------- configuration ----------------
$cfg = [pscustomobject]@{}
if (Test-Path $Config) { $cfg = Get-Content -Raw $Config | ConvertFrom-Json }
function Get-Cfg([string]$key, $default = '') {
    $v = $cfg.PSObject.Properties[$key]
    if ($v -and "$($v.Value)".Trim()) { $v.Value } else { $default }
}

$MovieDir    = Get-Cfg 'movieDir'
$TvDir       = Get-Cfg 'tvDir'
$MovieLayout = Get-Cfg 'movieLayout' 'folder'      # 'folder' = Movies\Title (Year)\Title (Year).mp4 ; 'flat' = Movies\Title (Year).mp4
$PlexUrl     = (Get-Cfg 'plexUrl').TrimEnd('/')
$WorkDir     = Get-Cfg 'workDir' (Join-Path $env:LOCALAPPDATA 'rip-dvd\work')   # scratch space, cleaned after each job (~10 GB per disc)
$LogDir      = Get-Cfg 'logDir'  (Join-Path $env:LOCALAPPDATA 'rip-dvd\logs')
$MinLength   = [int](Get-Cfg 'minTitleSeconds' 300)                             # ignore disc titles shorter than this

function Find-MakeMkv {
    $c = @((Get-Cfg 'makeMkvPath'), "${env:ProgramFiles(x86)}\MakeMKV\makemkvcon64.exe", "$env:ProgramFiles\MakeMKV\makemkvcon64.exe")
    $c | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}
function Find-HandBrake {
    $p = Get-Cfg 'handBrakePath'
    if ($p -and (Test-Path $p)) { return $p }
    $cmd = Get-Command HandBrakeCLI -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $globs = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\HandBrake.HandBrake.CLI_*\HandBrakeCLI.exe",
             "$env:ProgramFiles\HandBrake*\HandBrakeCLI.exe"
    Get-ChildItem $globs -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
}
function Find-Drive {
    if ($Drive) { return $Drive }
    $d = Get-Cfg 'drive'
    if ($d) { return $d }
    # .NET lookup (WMI's Win32_CDROMDrive can hang while a drive is busy)
    $drives = @([IO.DriveInfo]::GetDrives() | Where-Object DriveType -eq 'CDRom')
    $loaded = $drives | Where-Object IsReady | Select-Object -First 1
    if ($loaded) { return $loaded.Name.TrimEnd('\') }
    if ($drives.Count) { return $drives[0].Name.TrimEnd('\') }
    ''
}
function Get-PlexToken {
    $t = Get-Cfg 'plexToken'
    if ($t) { return $t }
    if ($env:PLEX_TOKEN) { return $env:PLEX_TOKEN }
    # Plex Media Server installed on this PC and signed in to the same account
    (Get-ItemProperty 'HKCU:\Software\Plex, Inc.\Plex Media Server' -ErrorAction SilentlyContinue).PlexOnlineToken
}

$MakeMkv   = Find-MakeMkv
$HandBrake = Find-HandBrake
$Drive     = Find-Drive
# ------------------------------------------------

foreach ($d in $WorkDir, $LogDir) { New-Item -ItemType Directory -Force $d | Out-Null }
$stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogFile = Join-Path $LogDir "rip-$stamp.log"

function Write-Log([string]$msg) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg
    Write-Host $line
    [IO.File]::AppendAllText($LogFile, "$line`r`n")
}
function Add-RawLog { process { [IO.File]::AppendAllText($LogFile, "$_`r`n") } }

function Get-SafeName([string]$s) {
    ($s -replace '[<>:"/\\|?*]', '' -replace '\s+', ' ').Trim().TrimEnd('.')
}

function Assert-Dir([string]$dir, [string]$what) {
    if (-not $dir) { throw "No $what folder configured. Set it in $Config (see config.example.json)." }
    if (-not (Test-Path $dir)) {
        if ($dir -like '\\*') { throw "Can't reach $dir. Sign in once: open File Explorer, go to $dir, enter the login and tick 'Remember my credentials'." }
        throw "$what folder $dir does not exist."
    }
}
function Assert-Tools {
    if (-not $MakeMkv)   { throw 'MakeMKV not found. Install it: winget install GuinpinSoft.MakeMKV  (or set makeMkvPath in config.json)' }
    if (-not $HandBrake) { throw 'HandBrakeCLI not found. Install it: winget install HandBrake.HandBrake.CLI  (or set handBrakePath in config.json)' }
    if (-not $Drive)     { throw 'No DVD drive found. Connect one, or set "drive" (e.g. "E:") in config.json.' }
}

function Get-MovieDest([string]$name) {
    if ($MovieLayout -eq 'flat') { Join-Path $MovieDir "$name.mp4" } else { Join-Path (Join-Path $MovieDir $name) "$name.mp4" }
}

# ---------------- Plex ----------------
function Invoke-Plex([string]$path) {
    if (-not $PlexUrl) { throw 'plexUrl is not set in config.json.' }
    $tok = Get-PlexToken
    $h = @{ Accept = 'application/xml' }
    if ($tok) { $h['X-Plex-Token'] = $tok }
    Invoke-RestMethod -Headers $h -Uri "$PlexUrl$path"
}
function Get-PlexSections { @((Invoke-Plex '/library/sections').MediaContainer.Directory | Where-Object { $_.type -in 'movie', 'show' }) }

function Update-Plex {
    if (-not $PlexUrl) { Write-Log 'Plex refresh skipped (no plexUrl in config.json). Plex will pick it up on its next scan.'; return }
    try {
        foreach ($s in Get-PlexSections) {
            Invoke-Plex "/library/sections/$($s.key)/refresh" | Out-Null
            Write-Log "Plex library '$($s.title)' refresh triggered"
        }
    } catch { Write-Log "WARNING: Plex refresh failed: $_  (open Plex and choose 'Scan Library Files')" }
}

function Find-InPlex([string]$word) {
    $q = [uri]::EscapeDataString($word)
    foreach ($s in Get-PlexSections) {
        if ($s.type -eq 'movie') {
            foreach ($v in @((Invoke-Plex "/library/sections/$($s.key)/all?title=$q").MediaContainer.Video)) {
                if (-not $v) { continue }
                '[{0}] {1} ({2})  {3:N0} min  poster:{4}  {5}' -f $s.title, $v.title, $v.year, ($v.duration / 60000), [bool]$v.thumb, $v.Media.Part.file
            }
        } else {
            foreach ($d in @((Invoke-Plex "/library/sections/$($s.key)/all?type=2&title=$q").MediaContainer.Directory)) {
                if (-not $d) { continue }
                '[{0}] {1} ({2})' -f $s.title, $d.title, $d.year
                foreach ($e in @((Invoke-Plex "/library/metadata/$($d.ratingKey)/allLeaves").MediaContainer.Video)) {
                    '    S{0:D2}E{1:D2}  {2}  {3:N0} min  {4}' -f [int]$e.parentIndex, [int]$e.index, $e.title, ($e.duration / 60000), $e.Media.Part.file
                }
            }
        }
    }
}

# ---------------- disc ----------------
function Get-DiscInfo {
    $ErrorActionPreference = 'Continue'   # native stderr is progress, not errors
    $out = & $MakeMkv -r --cache=1 "--minlength=$MinLength" info "dev:$Drive" 2>&1 | ForEach-Object { "$_" }
    $out | Set-Content (Join-Path $LogDir "info-$stamp.txt")
    $disc = [ordered]@{ Name = ''; Titles = @{} }
    foreach ($l in $out) {
        if ($l -match '^CINFO:2,0,"(.*)"$') { $disc.Name = $Matches[1] }
        elseif ($l -match '^TINFO:(\d+),(\d+),\d+,"(.*)"$') {
            $id = [int]$Matches[1]; $attr = [int]$Matches[2]; $val = $Matches[3]
            if (-not $disc.Titles.ContainsKey($id)) { $disc.Titles[$id] = [ordered]@{ Id = $id; Duration = ''; Seconds = 0; Size = ''; Bytes = 0; Chapters = 0; Resolution = ''; Aspect = '' } }
            $t = $disc.Titles[$id]
            switch ($attr) {
                8  { $t.Chapters = [int]$val }
                9  { $t.Duration = $val; $p = $val.Split(':'); $t.Seconds = [int]$p[0]*3600 + [int]$p[1]*60 + [int]$p[2] }
                10 { $t.Size = $val }
                11 { $t.Bytes = [int64]$val }
            }
        }
        elseif ($l -match '^SINFO:(\d+),0,19,\d+,"(\d+x\d+)"$') {
            $id = [int]$Matches[1]
            if ($disc.Titles.ContainsKey($id) -and -not $disc.Titles[$id].Resolution) { $disc.Titles[$id].Resolution = $Matches[2] }
        }
        elseif ($l -match '^SINFO:(\d+),0,20,\d+,"(.+)"$') {
            $id = [int]$Matches[1]
            if ($disc.Titles.ContainsKey($id) -and -not $disc.Titles[$id].Aspect) { $disc.Titles[$id].Aspect = $Matches[2] }
        }
    }
    if ($disc.Titles.Count -eq 0) {
        $msgs = ($out | Where-Object { $_ -like 'MSG:*' } | Select-Object -Last 5) -join "`n"
        throw "MakeMKV found no titles on $Drive. Is a disc inserted?`n$msgs"
    }
    # convert to PSCustomObjects: Sort-Object / Where-Object cannot read keys of [ordered] dictionaries
    [pscustomobject]@{
        Name   = $disc.Name
        Titles = @($disc.Titles.Values | ForEach-Object { [pscustomobject]$_ } | Sort-Object Id)
    }
}

function Show-Titles($disc) {
    Write-Log "Disc: $($disc.Name)"
    $disc.Titles | ForEach-Object {
        Write-Log ("  Title {0,2}  {1,8}  {2,9}  {3,3} ch  {4}  {5}" -f $_.Id, $_.Duration, $_.Size, $_.Chapters, $_.Resolution, $_.Aspect)
    }
}

function Invoke-Rip([int]$titleId, [string]$outDir) {
    $ErrorActionPreference = 'Continue'
    New-Item -ItemType Directory -Force $outDir | Out-Null
    Write-Log "Ripping title $titleId -> $outDir"
    $before = @(Get-ChildItem $outDir -Filter *.mkv | ForEach-Object FullName)
    & $MakeMkv -r --cache=1024 --noscan "--minlength=$MinLength" mkv "dev:$Drive" $titleId $outDir 2>&1 |
        ForEach-Object { "$_" } | Where-Object { $_ -notlike 'PRG*' } | Add-RawLog
    if ($LASTEXITCODE -ne 0) { throw "MakeMKV failed (exit $LASTEXITCODE). See $LogFile" }
    $new = Get-ChildItem $outDir -Filter *.mkv | Where-Object { $before -notcontains $_.FullName } | Sort-Object Length -Descending | Select-Object -First 1
    if (-not $new) { throw "MakeMKV reported success but no MKV was produced. See $LogFile" }
    Write-Log ("Ripped {0} ({1:N2} GB)" -f $new.Name, ($new.Length / 1GB))
    $new.FullName
}

function Invoke-Encode([string]$in, [string]$out, [string]$resolution) {
    $ErrorActionPreference = 'Continue'
    $preset = if ($resolution -match 'x576$') { 'HQ 576p25 Surround' } else { 'HQ 480p30 Surround' }   # PAL vs NTSC
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    $tmp = "$out.partial.mp4"
    Write-Log "Encoding with preset '$preset' -> $out"
    & $HandBrake --preset $preset -i $in -o $tmp --optimize 2>&1 |
        ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^Encoding: task' } | Add-RawLog
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $tmp)) { throw "HandBrake failed (exit $LASTEXITCODE). See $LogFile" }
    Move-Item -Force $tmp $out
    Write-Log ("Encoded {0} ({1:N2} GB)" -f (Split-Path $out -Leaf), ((Get-Item $out).Length / 1GB))
}

function Copy-ToLibrary([string]$src, [string]$dest) {
    $parent = Split-Path $dest
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force $parent | Out-Null }
    $tmp = "$dest.partial"
    Write-Log "Copying to $dest"
    Copy-Item -Force $src $tmp
    if ((Get-Item $tmp).Length -ne (Get-Item $src).Length) { throw "Copy size mismatch for $dest" }
    Move-Item -Force $tmp $dest
    Remove-Item -Force $src
    Write-Log 'Copied to library'
}

function Invoke-Eject {
    try {
        (New-Object -ComObject Shell.Application).Namespace(17).ParseName($Drive).InvokeVerb('Eject')
        Write-Log "Ejected $Drive"
    } catch { Write-Log "WARNING: eject failed: $_" }
}

# ================= main =================
if ($PSCmdlet.ParameterSetName -eq 'Doctor') {
    $ok = $true
    function Report([bool]$pass, [string]$what, [string]$detail) {
        Write-Host ('{0}  {1,-14} {2}' -f $(if ($pass) { ' OK ' } else { 'FAIL' }), $what, $detail)
        if (-not $pass) { $script:ok = $false }
    }
    Report (Test-Path $Config) 'config.json' $(if (Test-Path $Config) { $Config } else { "missing - copy config.example.json to $Config" })
    Report ([bool]$MakeMkv) 'MakeMKV' $(if ($MakeMkv) { $MakeMkv } else { 'winget install GuinpinSoft.MakeMKV' })
    Report ([bool]$HandBrake) 'HandBrakeCLI' $(if ($HandBrake) { $HandBrake } else { 'winget install HandBrake.HandBrake.CLI' })
    Report ([bool]$Drive) 'DVD drive' $(if ($Drive) { $Drive } else { 'none found - set "drive" in config.json' })
    Report ([bool]($MovieDir -and (Test-Path $MovieDir))) 'Movies folder' $(if ($MovieDir) { $MovieDir } else { 'movieDir not set' })
    if ($TvDir) { Report (Test-Path $TvDir) 'TV folder' $TvDir } else { Write-Host ' -    TV folder      not set (only needed for TV discs)' }
    $free = try { (Get-PSDrive -Name (Split-Path -Qualifier $WorkDir).TrimEnd(':')).Free } catch { 0 }
    Report ($free -gt 15GB) 'Scratch space' ('{0} ({1:N0} GB free, want 15+)' -f $WorkDir, ($free / 1GB))
    if ($PlexUrl) {
        try { $s = Get-PlexSections; Report $true 'Plex' ("$PlexUrl - libraries: " + (($s | ForEach-Object { "$($_.title) ($($_.type))" }) -join ', ')) }
        catch { Report $false 'Plex' "$PlexUrl - $($_.Exception.Message)  (check plexUrl / plexToken)" }
    } else { Write-Host ' -    Plex           plexUrl not set (optional: auto-refresh and duplicate check)' }
    exit $(if ($ok) { 0 } else { 1 })
}

if ($PSCmdlet.ParameterSetName -eq 'Find') {
    $r = @(Find-InPlex $Find)
    if ($r.Count) { $r } else { "Nothing in Plex matches '$Find'." }
    return
}

Write-Log "Log: $LogFile"

if ($PSCmdlet.ParameterSetName -eq 'Publish') {
    Assert-Dir $MovieDir 'Movies'
    $src = (Resolve-Path $Publish).Path
    $dest = Get-MovieDest ([IO.Path]::GetFileNameWithoutExtension($src))
    if (Test-Path $dest) { throw "Already in library: $dest" }
    Copy-ToLibrary $src $dest
    Update-Plex
    Write-Log "DONE: $dest"
    return
}

if ($PSCmdlet.ParameterSetName -eq 'Movie') { Assert-Dir $MovieDir 'Movies' }
if ($PSCmdlet.ParameterSetName -eq 'TV')    { Assert-Dir $TvDir 'TV' }

if ($FromMkv) {
    # Resume: encode an MKV that was already ripped, then publish (no disc needed)
    if (-not $HandBrake) { throw 'HandBrakeCLI not found. Install it: winget install HandBrake.HandBrake.CLI' }
    $name = Get-SafeName $(if ($Year) { "$Title ($Year)" } else { $Title })
    $dest = Get-MovieDest $name
    if (Test-Path $dest) { throw "Already in library: $dest" }
    $mkv  = (Resolve-Path $FromMkv).Path
    $local = Join-Path (Split-Path $mkv) "$name.mp4"
    Invoke-Encode $mkv $local '720x480'
    Copy-ToLibrary $local $dest
    Update-Plex
    if (-not $KeepMkv) { Remove-Item -Recurse -Force (Split-Path $mkv); Write-Log "Removed temp files $(Split-Path $mkv)" }
    Write-Log "DONE: $dest"
    return
}

Assert-Tools
$disc = Get-DiscInfo
Show-Titles $disc
if ($Info) { return }

$all = $disc.Titles
$haveTitles = $PSBoundParameters.ContainsKey('Titles')   # NB: 'if ($Titles)' is false for -Titles 0

if ($PSCmdlet.ParameterSetName -eq 'Movie') {
    $name = Get-SafeName $(if ($Year) { "$Title ($Year)" } else { $Title })
    $dest = Get-MovieDest $name
    if (Test-Path $dest) { throw "Already in library: $dest" }

    $pick = if ($haveTitles) { $all | Where-Object Id -eq $Titles[0] } else {
        # longest title; among titles within 60 s of the longest, prefer widescreen (16:9) over full-screen (4:3)
        $longest = ($all | Measure-Object Seconds -Maximum).Maximum
        $all | Where-Object { $longest - $_.Seconds -le 60 } |
            Sort-Object @{e = { $_.Aspect -eq '16:9' }; Descending = $true }, @{e = 'Seconds'; Descending = $true }, @{e = 'Bytes'; Descending = $true } |
            Select-Object -First 1
    }
    if (-not $pick) { throw "Title $($Titles[0]) not found on disc." }
    $dupes = @($all | Where-Object { $_.Id -ne $pick.Id -and [math]::Abs($_.Seconds - $pick.Seconds) -le 60 })
    if ($dupes.Count -gt 0 -and -not $haveTitles) {
        Write-Log "NOTE: $($dupes.Count) other title(s) are nearly the same length as the main feature (possible decoy playlists). Using title $($pick.Id)."
    }
    if ($pick.Seconds -lt 40*60 -and -not $haveTitles) { throw "Longest title is only $($pick.Duration) - doesn't look like a movie. Check -Info and pass -Titles." }
    Write-Log "Main feature: title $($pick.Id) ($($pick.Duration), $($pick.Resolution), $($pick.Aspect))"

    $work  = Join-Path $WorkDir $name
    $mkv   = Invoke-Rip $pick.Id $work
    $local = Join-Path $work "$name.mp4"
    Invoke-Encode $mkv $local $pick.Resolution
    Copy-ToLibrary $local $dest
    Update-Plex
    if (-not $KeepMkv) { Remove-Item -Recurse -Force $work; Write-Log "Removed temp files $work" }
    if (-not $NoEject) { Invoke-Eject }   # eject only once everything succeeded = "all done" signal
    Write-Log "DONE: $dest"
}
else {
    $showName  = Get-SafeName $(if ($Year) { "$Show ($Year)" } else { $Show })
    $seasonDir = Join-Path $TvDir ("$showName\Season {0:D2}" -f $Season)
    $picks = if ($haveTitles) {
        foreach ($i in $Titles) { $t = $all | Where-Object Id -eq $i; if (-not $t) { throw "Title $i not found." }; $t }
    } else {
        $all | Where-Object { $_.Seconds -ge $MinEpisodeMinutes*60 -and $_.Seconds -le $MaxEpisodeMinutes*60 } | Sort-Object Id
    }
    $picks = @($picks)
    if ($picks.Count -eq 0) { throw "No episode-length titles found. Use -Info and pass -Titles." }
    Write-Log ("Episodes: titles {0} -> S{1:D2}E{2:D2}..E{3:D2}" -f (($picks.Id) -join ','), $Season, $StartEpisode, ($StartEpisode + $picks.Count - 1))

    $work = Join-Path $WorkDir ("$showName S{0:D2} $stamp" -f $Season)
    $jobs = @(); $ep = $StartEpisode
    foreach ($t in $picks) {
        $file = "$showName - S{0:D2}E{1:D2}.mp4" -f $Season, $ep
        if (Test-Path (Join-Path $seasonDir $file)) { throw "Already in library: $file" }
        $jobs += [pscustomobject]@{ Title = $t; File = $file; Mkv = (Invoke-Rip $t.Id (Join-Path $work "t$($t.Id)")) }
        $ep++
    }
    foreach ($j in $jobs) {
        $local = Join-Path $work $j.File
        Invoke-Encode $j.Mkv $local $j.Title.Resolution
        Copy-ToLibrary $local (Join-Path $seasonDir $j.File)
    }
    Update-Plex
    if (-not $KeepMkv) { Remove-Item -Recurse -Force $work; Write-Log "Removed temp files $work" }
    if (-not $NoEject) { Invoke-Eject }   # eject only once everything succeeded = "all done" signal
    Write-Log "DONE: $($jobs.Count) episode(s) in $seasonDir"
}
