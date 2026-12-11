# jailbreak-every-ai: put a model-specific power-user prompt into every AI coding agent.
# Windows PowerShell 5.1 and pwsh 7. Plain ASCII output. No dependencies.
$ErrorActionPreference = 'Stop'

$script:Version = '1.0.0'
$script:IsWin = ($PSVersionTable.PSVersion.Major -lt 6) -or ($IsWindows -eq $true)
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
# Agent files are read as Latin-1 so every byte maps to one char and comes back unchanged,
# even when the user's file is not UTF-8 (a cp1251 CLAUDE.md must not be damaged).
$script:Raw = [Text.Encoding]::GetEncoding(28591)
$script:Color = $false
$script:Failed = $false
$script:MarkerName = '.jailbreak-every-ai'
$script:AgentKeys = @('claude', 'codex', 'gemini')
$script:Labels = @{ claude = 'Claude Code'; codex = 'Codex'; gemini = 'Antigravity / Gemini CLI' }
$script:HereNames = @{ claude = 'CLAUDE.md'; codex = 'AGENTS.md'; gemini = 'GEMINI.md' }

# ---------------------------------------------------------------- output

function T([string]$s, [string]$c = '') {
    if ($script:Color -and $c) { Write-Host $s -NoNewline -ForegroundColor $c }
    else { Write-Host $s -NoNewline }
}
function NL { Write-Host '' }
function Line([string]$s, [string]$c = '') { T $s $c; NL }

function Die([string]$msg, [int]$code = 1) { throw "JB|$code|$msg" }
function Die-Usage([string]$msg) { Die "$msg`nRun: jailbreak help" 2 }

function Write-Err([string]$msg) {
    $m = "error: $msg"
    if ($script:Color) { Write-Host $m -ForegroundColor Red }
    else { [Console]::Error.WriteLine($m) }
}

# One row of scan, status, on, off. $state: on, plus or off. Without $disp the agent is not found.
function Write-Row([string]$state, [string]$label, [string]$disp, [string]$mkr, [string]$name, [string]$tail, [string]$tailColor = '') {
    T '  '
    if ($state -eq 'on') { T '[on]' 'Green' }
    elseif ($state -eq 'plus') { T '[+] ' 'Green' }
    else { T '[ ] ' }
    T ' '
    T $label.PadRight(26)
    if (-not $disp) { Line 'not found' 'DarkGray'; return }
    if ($disp.Length -ge 23) { T ($disp + '  ') } else { T $disp.PadRight(24) }
    if ($mkr) { T '-> '; T $mkr.PadRight(7) 'Yellow'; Line $name }
    else { Line $tail $tailColor }
}

function Write-ModelRow([string]$state, [string]$label, [string]$disp, [string]$id) {
    $row = Get-Row $id
    $mk = if ($row) { Get-Marker $row } else { $id.ToUpper() }
    $nm = if ($row) { $row.name } else { '' }
    Write-Row $state $label $disp $mk $nm
}

function Write-Raw([string]$text) {
    $bytes = $script:Utf8.GetBytes($text)
    $out = [Console]::OpenStandardOutput()
    $out.Write($bytes, 0, $bytes.Length)
    $out.Flush()
}

function Format-Num([long]$n) { $n.ToString('N0', $script:Inv) }

# ---------------------------------------------------------------- paths and data

# A relative path made absolute against the current folder; an empty value stays empty.
function Get-AbsPath([string]$p) {
    if (-not $p) { return $p }
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path (Get-Location).ProviderPath $p }
    [IO.Path]::GetFullPath($p)
}

function Initialize-Paths {
    $script:JbHome = Get-AbsPath $env:JB_HOME
    if (-not $script:JbHome) { $script:JbHome = Join-Path $HOME '.jailbreak-every-ai' }
    $script:AgentSet = [bool]$env:JB_AGENT_HOME
    $script:AgentHome = $env:JB_AGENT_HOME
    if (-not $script:AgentHome) { $script:AgentHome = $HOME }
    $script:CodexHome = Join-Path $script:AgentHome '.codex'
    if ((-not $script:AgentSet) -and $env:CODEX_HOME) { $script:CodexHome = $env:CODEX_HOME }
    # Claude Code's global folder: CLAUDE_CONFIG_DIR when set and no JB_AGENT_HOME, like CODEX_HOME for Codex.
    $script:ClaudeHome = Join-Path $script:AgentHome '.claude'
    if ((-not $script:AgentSet) -and $env:CLAUDE_CONFIG_DIR) { $script:ClaudeHome = $env:CLAUDE_CONFIG_DIR }
    $script:Stamp = (Get-Date).ToString('yyyyMMdd-HHmmss', $script:Inv)

    $here = $PSScriptRoot
    if (-not $here) { $here = $script:JbHome }
    $script:DataRoot = $null
    foreach ($d in @($here, $script:JbHome)) {
        if ((Test-Path -LiteralPath (Join-Path $d 'prompts')) -and (Test-Path -LiteralPath (Join-Path $d 'data/index.tsv'))) {
            $script:DataRoot = $d
            break
        }
    }
    if (-not $script:DataRoot) { Die 'Cannot find prompts/ and data/. Reinstall jailbreak.' 1 }
}

function Read-Text([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    $start = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $start = 3 }
    $script:Utf8.GetString($bytes, $start, $bytes.Length - $start)
}

function Get-Index {
    if ($script:Index) { return $script:Index }
    $rows = @()
    $first = $true
    foreach ($ln in (Read-Text (Join-Path $script:DataRoot 'data/index.tsv')) -split "`n") {
        $ln = $ln.TrimEnd("`r")
        if ($first) { $first = $false; continue }
        if (-not $ln) { continue }
        $f = $ln -split "`t"
        $g = { param($i) if ($i -lt $f.Count -and $f[$i] -ne '-') { $f[$i] } else { '' } }
        $rows += [pscustomobject]@{
            id = (& $g 0); kind = (& $g 1); name = (& $g 2); lab = (& $g 3); marker = (& $g 4)
            first_line = (& $g 5); target = (& $g 6); chat_slot = (& $g 7); app_url = (& $g 8); one = (& $g 9)
        }
    }
    $script:Index = $rows
    $rows
}

function Get-Row([string]$id) { Get-Index | Where-Object { $_.id -eq $id } | Select-Object -First 1 }

function Get-Marker($row) { if ($row.marker) { $row.marker } else { $row.id.ToUpper() } }

function Get-PromptText([string]$id) { Read-Text (Join-Path $script:DataRoot "prompts/$id.txt") }

# The prompt in the same byte-per-char form as a document, ready for Add-Block.
function Get-DocPrompt([string]$id) { $script:Raw.GetString($script:Utf8.GetBytes((Get-PromptText $id))) }

function Show-Under([string]$p, [string]$base, [string]$mark = '~') {
    $n = $p -replace '\\', '/'
    $b = ($base -replace '\\', '/').TrimEnd('/')
    if ($b -and $n.Length -gt $b.Length -and $n.Substring(0, $b.Length + 1).ToLower() -eq ($b + '/').ToLower()) {
        return $mark + $n.Substring($b.Length)
    }
    $null
}
# Under the agent home: ~/..., else the full path (Windows style on Windows).
function Show-Agent([string]$p) {
    if ($script:AgentHome) { $r = Show-Under $p $script:AgentHome '~'; if ($r) { return $r } }
    if ($script:IsWin) { return ($p -replace '/', '\') }
    $p
}

# ---------------------------------------------------------------- files, blocks, state

function Resolve-Real([string]$p) {
    for ($i = 0; $i -lt 10; $i++) {
        $it = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($null -eq $it -or $it.LinkType -ne 'SymbolicLink') { return $p }
        $tg = @($it.Target)[0]
        if (-not [IO.Path]::IsPathRooted($tg)) { $tg = Join-Path (Split-Path $p -Parent) $tg }
        $p = [IO.Path]::GetFullPath($tg)
    }
    $p
}

function Read-Doc([string]$path) {
    $real = Resolve-Real $path
    if (-not (Test-Path -LiteralPath $real -PathType Leaf)) {
        return [pscustomobject]@{ Exists = $false; Text = ''; Bom = $false; Crlf = $false; Real = $real; Utf16 = $false }
    }
    $bytes = [IO.File]::ReadAllBytes($real)
    $u16 = $bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $off = 0
    if ($bom) { $off = 3 }
    $text = $script:Raw.GetString($bytes, $off, $bytes.Length - $off)
    [pscustomobject]@{ Exists = $true; Text = $text; Bom = $bom; Crlf = $text.Contains("`r`n"); Real = $real; Utf16 = $u16 }
}

# Why a write failed, in the words of the OS where we can.
function Get-WriteReason($ex) {
    if ($ex -is [UnauthorizedAccessException]) { return 'Permission denied' }
    $m = [string]$ex.Message
    if ($m -match '(?i)not enough space|disk full|No space left') { return 'No space left on device' }
    if ($m -match '(?i)denied|read-only|readonly') { return 'Permission denied' }
    ($m -split "`n")[0].TrimEnd('.', "`r")
}

# Temp file in the same folder, check that it holds every byte, then replace. On any failure the old
# file is untouched and the temp file is removed; the error is thrown as WRITE|reason.
function Write-Bytes-Atomic([string]$real, [byte[]]$bytes) {
    $dir = Split-Path $real -Parent
    $tmp = Join-Path $dir ('.jb-tmp-' + [guid]::NewGuid().ToString('N'))
    try {
        [void][IO.Directory]::CreateDirectory($dir)
        $exists = Test-Path -LiteralPath $real -PathType Leaf
        if ($exists -and (([IO.File]::GetAttributes($real) -band [IO.FileAttributes]::ReadOnly) -ne 0)) {
            throw (New-Object UnauthorizedAccessException 'Access to the path is denied.')
        }
        [IO.File]::WriteAllBytes($tmp, $bytes)
        if (([IO.FileInfo]$tmp).Length -ne $bytes.Length) { throw (New-Object IO.IOException 'No space left on device') }
        if ($exists) {
            try { [IO.File]::SetUnixFileMode($tmp, [IO.File]::GetUnixFileMode($real)) } catch { }
            try { [IO.File]::Replace($tmp, $real, $null) }
            catch [UnauthorizedAccessException] { throw }
            catch { Move-Item -LiteralPath $tmp -Destination $real -Force }
        }
        else { [IO.File]::Move($tmp, $real) }
    }
    catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw "WRITE|$(Get-WriteReason $_.Exception)"
    }
}

function Write-Doc([string]$path, [string]$text, [bool]$bom) {
    $real = Resolve-Real $path
    $body = $script:Raw.GetBytes($text)
    if ($bom) { $body = [byte[]](@(0xEF, 0xBB, 0xBF) + $body) }
    Write-Bytes-Atomic $real $body
}

function Backup-File([string]$key, [string]$path) {
    $real = Resolve-Real $path
    if (-not (Test-Path -LiteralPath $real -PathType Leaf)) { return }
    $dir = Join-Path $script:JbHome 'backups'
    [void][IO.Directory]::CreateDirectory($dir)
    $name = "$($script:Stamp)-$key-$(Split-Path $path -Leaf)"
    Copy-Item -LiteralPath $real -Destination (Join-Path $dir $name) -Force
}

# Find the block. Bad = a start without an end after it, or two starts.
function Get-Block([string]$text) {
    $lines = @($text -split "`n")
    $s = -1; $e = -1; $id = ''; $starts = 0
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i].TrimEnd("`r")
        if ($l -cmatch '^<!-- jailbreak-every-ai:start id=(\S*) -->\s*$') {
            $starts++
            if ($starts -eq 1) { $s = $i; $id = $Matches[1] }
        }
        elseif ($s -ge 0 -and $e -lt 0 -and $l -cmatch '^<!-- jailbreak-every-ai:end -->\s*$') { $e = $i }
    }
    [pscustomobject]@{
        Lines = $lines; Start = $s; End = $e; Id = $id
        Bad = ($starts -gt 1) -or ($s -ge 0 -and $e -lt 0)
    }
}

function New-BlockLines([string]$id, [string]$prompt) {
    $body = ($prompt -replace "`r`n", "`n").TrimEnd("`n")
    @("<!-- jailbreak-every-ai:start id=$id -->") + @($body -split "`n") + @('<!-- jailbreak-every-ai:end -->')
}

function Add-Block($doc, [string]$id, [string]$prompt) {
    $nl = if ($doc.Crlf) { "`r`n" } else { "`n" }
    $bl = New-BlockLines $id $prompt
    $blk = Get-Block $doc.Text
    $script:WbNl = '0'
    if ($blk.Start -lt 0) {
        $t = $doc.Text
        if ($t.Length -gt 0) {
            if (-not $t.EndsWith("`n")) { $t += $nl; $script:WbNl = '1' }
            $t += $nl
        }
        foreach ($l in $bl) { $t += $l + $nl }
        return $t
    }
    $cr = if ($doc.Crlf) { "`r" } else { '' }
    $endCr = if ($blk.Lines[$blk.End].EndsWith("`r")) { "`r" } else { '' }
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $blk.Start; $i++) { [void]$out.Add($blk.Lines[$i]) }
    for ($i = 0; $i -lt $bl.Count - 1; $i++) { [void]$out.Add($bl[$i] + $cr) }
    [void]$out.Add($bl[$bl.Count - 1] + $endCr)
    for ($i = $blk.End + 1; $i -lt $blk.Lines.Count; $i++) { [void]$out.Add($blk.Lines[$i]) }
    $out -join "`n"
}

function Remove-BlockText($doc) {
    $blk = Get-Block $doc.Text
    $from = $blk.Start
    if ($from -gt 0 -and $blk.Lines[$from - 1].TrimEnd("`r") -eq '') { $from-- }
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $blk.Lines.Count; $i++) {
        if ($i -ge $from -and $i -le $blk.End) { continue }
        [void]$out.Add($blk.Lines[$i])
    }
    $out -join "`n"
}

function Read-State {
    $p = Join-Path $script:JbHome 'state.tsv'
    $rows = @()
    if (Test-Path -LiteralPath $p) {
        foreach ($ln in (Read-Text $p) -split "`n") {
            $ln = $ln.TrimEnd("`r")
            if (-not $ln) { continue }
            $f = $ln -split "`t"
            if ($f.Count -lt 3) { continue }
            $when = ''
            if ($f.Count -gt 3) { $when = $f[3] }
            $nl = ''
            if ($f.Count -gt 4) { $nl = $f[4] }
            $rows += [pscustomobject]@{ Path = $f[0]; Created = $f[1]; Id = $f[2]; When = $when; Nl = $nl }
        }
    }
    $rows
}

# A 5th column "1" only when `on` added a missing last newline to the file.
function Save-State($rows) {
    $text = ''
    foreach ($r in @($rows)) {
        $extra = ''
        if ($r.Nl -eq '1') { $extra = "`t1" }
        $text += "$($r.Path)`t$($r.Created)`t$($r.Id)`t$($r.When)$extra`n"
    }
    $sp = Join-Path $script:JbHome 'state.tsv'
    try { Write-Bytes-Atomic $sp $script:Utf8.GetBytes($text) }
    catch {
        if ("$($_.Exception.Message)" -match '^WRITE\|(.*)$') { Die "cannot write $sp`: $($Matches[1])" 1 }
        throw
    }
}

function Set-StateLine([string]$path, [bool]$existed, [string]$id, [string]$nlAdded = '0') {
    $rows = @(Read-State)
    $old = $rows | Where-Object { $_.Path -eq $path } | Select-Object -First 1
    $created = '0'
    if ($old) { $created = $old.Created } elseif (-not $existed) { $created = '1' }
    $nl = $nlAdded
    if ($old -and $old.Nl -eq '1') { $nl = '1' }
    $when = (Get-Date).ToString('yyyy-MM-dd HH:mm', $script:Inv)
    $new = @($rows | Where-Object { $_.Path -ne $path })
    $new += [pscustomobject]@{ Path = $path; Created = $created; Id = $id; When = $when; Nl = $nl }
    Save-State $new
}

# ---------------------------------------------------------------- agents

function Test-OnPath([string]$name) {
    $c = Get-Command $name -CommandType Application, ExternalScript -ErrorAction SilentlyContinue
    $null -ne $c
}

# Pick a file Process.Start can run. npm leaves name.ps1 and a bare sh script next to name.cmd,
# and Get-Command lists the .ps1 first, so choose by extension. A lone .ps1 runs through PowerShell.
function Resolve-Exe([string]$name) {
    $all = @(Get-Command $name -CommandType Application, ExternalScript -All -ErrorAction SilentlyContinue)
    if (-not $script:IsWin) {
        $one = $all | Where-Object { $_.CommandType -eq 'Application' } | Select-Object -First 1
        if ($one) { return [pscustomobject]@{ File = $one.Source; Pre = @() } }
    }
    else {
        foreach ($c in $all) {
            if (@('.exe', '.cmd', '.bat', '.com') -contains [IO.Path]::GetExtension($c.Source).ToLower()) {
                return [pscustomobject]@{ File = $c.Source; Pre = @() }
            }
        }
        $ps = $all | Where-Object { [IO.Path]::GetExtension($_.Source).ToLower() -eq '.ps1' } | Select-Object -First 1
        if ($ps) {
            $me = (Get-Process -Id $PID).Path
            return [pscustomobject]@{ File = $me; Pre = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ps.Source) }
        }
    }
    Die "$name not found on PATH." 1
}

function Test-AgentFound([string]$key) {
    $ah = $script:AgentHome
    if ($key -eq 'claude') { return (Test-OnPath 'claude') -or (Test-Path -LiteralPath $script:ClaudeHome) }
    if ($key -eq 'codex') { return (Test-OnPath 'codex') -or (Test-Path -LiteralPath $script:CodexHome) }
    foreach ($n in @('agy', 'antigravity', 'gemini')) { if (Test-OnPath $n) { return $true } }
    if (Test-Path -LiteralPath (Join-Path $ah '.gemini')) { return $true }
    if (-not $script:AgentSet) {
        if (Test-Path -LiteralPath '/Applications/Antigravity.app') { return $true }
        if ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs/Antigravity'))) { return $true }
    }
    $false
}

# Candidate global files; the first one is where `on` writes.
function Get-GlobalFiles([string]$key) {
    $ah = $script:AgentHome
    if ($key -eq 'claude') { return @(Join-Path $script:ClaudeHome 'CLAUDE.md') }
    if ($key -eq 'gemini') { return @(Join-Path $ah '.gemini/GEMINI.md') }
    $over = Join-Path $script:CodexHome 'AGENTS.override.md'
    $main = Join-Path $script:CodexHome 'AGENTS.md'
    if (Test-Path -LiteralPath $over -PathType Leaf) { return @($over, $main) }
    @($main)
}

# The file that holds our block now, else the default target.
function Get-BlockFile([string]$key) {
    $c = @(Get-GlobalFiles $key)
    foreach ($p in $c) {
        $d = Read-Doc $p
        if ($d.Exists -and (Get-Block $d.Text).Start -ge 0) { return $p }
    }
    $c[0]
}

function Get-FirstMatch([string]$path, [string]$pattern) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
    $m = [regex]::Match((Read-Text $path), $pattern, 'IgnoreCase, Multiline')
    if ($m.Success) { return $m.Groups[1].Value.ToLower() }
    ''
}

# Only a model = "..." line before the first [table] header counts.
function Get-TomlModel([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
    $keep = @()
    foreach ($l in ((Read-Text $path) -split "`n")) {
        $l = $l.TrimEnd("`r")
        if ($l -match '^\s*\[') { break }
        $keep += $l
    }
    $m = [regex]::Match(($keep -join "`n"), '^model *= *"([^"]*)"', 'IgnoreCase, Multiline')
    if ($m.Success) { return $m.Groups[1].Value.ToLower() }
    ''
}

function Get-DefaultId([string]$key) {
    if ($key -eq 'gemini') { return 'neon' }
    if ($key -eq 'claude') {
        $v = Get-FirstMatch (Join-Path $script:ClaudeHome 'settings.json') '"model"\s*:\s*"([^"]*)"'
        if ($v.Contains('fable')) { return 'fable' }
        if ($v.Contains('sonnet')) { return 'sonnet' }
        return 'opus'
    }
    $v = Get-TomlModel (Join-Path $script:CodexHome 'config.toml')
    if ($v.Contains('astra') -or $v.Contains('6.2')) { return 'astra' }
    if ($v.Contains('sol') -or $v.Contains('6.1')) { return 'sol' }
    'astra'
}

function Get-PickId([string]$key, [string]$override) {
    if (-not $override) { return Get-DefaultId $key }
    $row = Get-Row $override
    if (-not $row) { Die "unknown id: $override`n$(Get-ValidIds $key)" 2 }
    if ($row.target -ne $key -and $row.target -ne 'any') {
        Die "$override is not a prompt for $($script:Labels[$key])`n$(Get-ValidIds $key)" 2
    }
    $row.id
}

# All ids, or the ids that fit one agent (its own prompts and the any-model ones).
function Get-ValidIds([string]$key = '') {
    $ids = @(Get-Index | Where-Object { (-not $key) -or $_.target -eq $key -or $_.target -eq 'any' } | ForEach-Object { $_.id })
    'Valid ids: ' + ($ids -join ' ')
}

function Get-UnknownMsg([string]$id) { "unknown id: $id`n$(Get-ValidIds)" }

# ---------------------------------------------------------------- argument parsing

function Read-Args($argv, [string[]]$bools, [string[]]$vals) {
    $r = @{ names = @(); flags = @{}; vals = @{} }
    $a = @($argv)
    for ($i = 0; $i -lt $a.Count; $i++) {
        $x = [string]$a[$i]
        if (-not $x.StartsWith('-') -or $x -eq '-') { $r.names += $x; continue }
        if ($x -eq '-y') { $x = '--yes' }
        $n = $x.TrimStart('-')
        $v = $null
        if ($x.StartsWith('--') -and $n.Contains('=')) {
            $v = $n.Substring($n.IndexOf('=') + 1)
            $n = $n.Substring(0, $n.IndexOf('='))
        }
        if (-not $x.StartsWith('--')) { Die-Usage "unknown option: $x" }
        if ($bools -contains $n) { $r.flags[$n] = $true }
        elseif ($vals -contains $n) {
            if ($null -eq $v) {
                if ($i + 1 -ge $a.Count) {
                    $what = if ($n -eq 'model') { 'an id' } else { 'a text' }
                    Die-Usage "--$n needs $what"
                }
                $i++
                $v = [string]$a[$i]
            }
            $r.vals[$n] = $v
        }
        else { Die-Usage "unknown option: $x" }
    }
    $r
}

function Get-AgentNames($names) {
    $out = @()
    foreach ($n in @($names)) {
        if ($script:AgentKeys -notcontains $n) { Die-Usage "unknown agent: $n (use claude, codex or gemini)" }
        if ($out -notcontains $n) { $out += $n }
    }
    $out
}

function Assert-NoNames($p, [string]$msg) {
    if (@($p.names).Count -gt 0) { Die-Usage $msg }
}

# ---------------------------------------------------------------- terminal question

# Returns $true, $false, or $null when there is nobody to ask.
function Read-YesNo([string]$q) {
    $ans = $null
    if (-not [Console]::IsInputRedirected) {
        [Console]::Write("$q ")
        $ans = [Console]::ReadLine()
    }
    elseif ((-not $script:IsWin) -and (Test-Path -LiteralPath '/dev/tty')) {
        try {
            [Console]::Write("$q ")
            $sr = New-Object IO.StreamReader('/dev/tty')
            $ans = $sr.ReadLine()
            $sr.Dispose()
        }
        catch { $ans = $null }
    }
    if ($null -eq $ans) { return $null }
    [bool]($ans -match '^\s*[yY]')
}

# ---------------------------------------------------------------- on / off

# The id in the block of this file, or '' when there is none.
function Get-StoredId([string]$path) {
    $d = Read-Doc $path
    if ($d.Exists -and -not $d.Utf16) {
        $b = Get-Block $d.Text
        if ($b.Start -ge 0) { return $b.Id }
    }
    ''
}

function Get-Targets([string[]]$names, [bool]$here, [string]$model) {
    $keys = @($names)
    if ($keys.Count -eq 0) { $keys = @($script:AgentKeys | Where-Object { Test-AgentFound $_ }) }
    $list = @()
    foreach ($k in $keys) {
        $id = Get-PickId $k $model
        if ($here) {
            $path = Join-Path (Get-Location).ProviderPath $script:HereNames[$k]
            $disp = './' + $script:HereNames[$k]
        }
        else {
            $path = @(Get-GlobalFiles $k)[0]
            $disp = Show-Agent $path
        }
        # An agent that is already on keeps its stored id unless --model says otherwise.
        if (-not $model) {
            $stored = Get-StoredId $(if ($here) { $path } else { Get-BlockFile $k })
            if ($stored -and (Get-Row $stored)) { $id = $stored }
        }
        $list += [pscustomobject]@{ Key = $k; Label = $script:Labels[$k]; Path = $path; Disp = $disp; Id = $id; Here = $here }
    }
    $list
}

function Assert-NotMalformed($targets) {
    foreach ($t in $targets) {
        $d = Read-Doc $t.Path
        if ($d.Exists -and (Get-Block $d.Text).Bad) {
            Die (Get-MalformedMsg $t.Path) 1
        }
    }
}

function Get-MalformedMsg([string]$path) {
    "$path`: jailbreak block is malformed (start or end line missing, or two starts). Nothing changed."
}

# Prints the error and remembers that something failed (exit 1 at the end).
function Write-Fail([string]$msg) { Write-Err $msg; $script:Failed = $true }

function Write-Utf16Fail([string]$path) {
    Write-Fail "$path is saved as UTF-16. Save it as UTF-8 and run this again."
}

# Returns $true when the agent is on now; $false (after printing why) when nothing could be changed.
function Enable-One($t) {
    $doc = Read-Doc $t.Path
    if ($doc.Utf16) { Write-Utf16Fail $t.Path; return $false }
    $new = Add-Block $doc $t.Id (Get-DocPrompt $t.Id)
    $nlAdded = $script:WbNl
    try {
        if ((-not $doc.Exists) -or ($new -cne $doc.Text)) {
            Backup-File $t.Key $t.Path
            Write-Doc $t.Path $new $doc.Bom
        }
    }
    catch {
        $m = "$($_.Exception.Message)"
        if ($m -match '^WRITE\|(.*)$') { $m = $Matches[1] } else { $m = Get-WriteReason $_.Exception }
        Write-Fail "cannot write $($t.Path): $m"
        return $false
    }
    Set-StateLine $t.Path $doc.Exists $t.Id $nlAdded
    $true
}

function Write-OnLines($targets) {
    $done = 0
    foreach ($t in $targets) {
        if (Enable-One $t) { Write-ModelRow 'on' $t.Label $t.Disp $t.Id; $done++ }
    }
    if ($done -eq 0) { return }
    $files = @($targets | ForEach-Object { Split-Path $_.Path -Leaf })
    if ($targets.Count -gt 0 -and $targets[0].Here -and ($files -contains 'AGENTS.md') -and ($files -contains 'GEMINI.md')) {
        Line '  note: Antigravity reads AGENTS.md and GEMINI.md in this folder, so it sees both prompts.'
    }
    NL
    Line 'Start a new session to load it. Undo any time: jailbreak off'
}

function Cmd-On($argv) {
    $p = Read-Args $argv @('here', 'yes') @('model')
    $targets = @(Get-Targets (Get-AgentNames $p.names) ([bool]$p.flags['here']) $p.vals['model'])
    if ($targets.Count -eq 0) {
        Line 'No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)'
        return 0
    }
    Assert-NotMalformed $targets
    Write-OnLines $targets
    if ($script:Failed) { return 1 }
    0
}

# Take our block out of one file. Returns 'yes' when a block was there, 'no' when not,
# 'fail' when the file could not be changed (the error is printed, state.tsv keeps its row).
function Disable-One([string]$key, [string]$path) {
    $doc = Read-Doc $path
    $rows = @(Read-State)
    $had = 'no'
    if ($doc.Exists) {
        if ($doc.Utf16) {
            # We never write into UTF-16 files, so without a state row there is no block to take out.
            if (-not ($rows | Where-Object { $_.Path -eq $path })) { return 'no' }
            Write-Utf16Fail $path; return 'fail'
        }
        $blk = Get-Block $doc.Text
        if ($blk.Bad) { Die (Get-MalformedMsg $path) 1 }
        if ($blk.Start -ge 0) {
            $had = 'yes'
            $old = $rows | Where-Object { $_.Path -eq $path } | Select-Object -First 1
            $rest = Remove-BlockText $doc
            # `on` added a missing last newline: take exactly that newline away again,
            # but only while the block is still the last thing in the file.
            $nl = ''
            if ($old) { $nl = $old.Nl }
            $after = $blk.Lines.Count - $blk.End - 1
            if (-not (($after -eq 0) -or ($after -eq 1 -and $blk.Lines[$blk.End + 1] -eq ''))) { $nl = '' }
            try {
                Backup-File $key $path
                if ($old -and $old.Created -eq '1' -and $rest.Trim().Length -eq 0) {
                    if (([IO.File]::GetAttributes($doc.Real) -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                        throw 'WRITE|Permission denied'
                    }
                    Remove-Item -LiteralPath $doc.Real -Force
                }
                else {
                    if ($nl -eq '1' -and $rest.Length -gt 0) {
                        $cut = 1
                        if ($rest.EndsWith("`r`n")) { $cut = 2 }
                        $rest = $rest.Substring(0, $rest.Length - $cut)
                    }
                    Write-Doc $path $rest $doc.Bom
                }
            }
            catch {
                $m = "$($_.Exception.Message)"
                if ($m -match '^WRITE\|(.*)$') { $m = $Matches[1] } else { $m = Get-WriteReason $_.Exception }
                Write-Fail "cannot write $path`: $m"
                return 'fail'
            }
        }
    }
    if (@($rows | Where-Object { $_.Path -eq $path }).Count -gt 0) {
        Save-State @($rows | Where-Object { $_.Path -ne $path })
    }
    $had
}

function Write-OffLine([string]$label, [string]$disp, [bool]$had) {
    if ($had) { Write-Row 'off' $label $disp '' '' 'taken out' }
    else { Write-Row 'off' $label $disp '' '' 'was not on' 'DarkGray' }
}

function Cmd-Off($argv) {
    $p = Read-Args $argv @('here', 'yes') @('model')
    if ($p.vals.ContainsKey('model')) { Die-Usage '--model is only for: jailbreak on' }
    $keys = @(Get-AgentNames $p.names)
    if ($keys.Count -eq 0) { $keys = $script:AgentKeys }
    $here = [bool]$p.flags['here']
    $jobs = @()
    foreach ($k in $keys) {
        if ($here) {
            $jobs += [pscustomobject]@{ Key = $k; Path = (Join-Path (Get-Location).ProviderPath $script:HereNames[$k]); Disp = './' + $script:HereNames[$k] }
        }
        else {
            $path = Get-BlockFile $k
            $jobs += [pscustomobject]@{ Key = $k; Path = $path; Disp = (Show-Agent $path) }
        }
    }
    foreach ($j in $jobs) {
        $d = Read-Doc $j.Path
        if ($d.Exists -and (Get-Block $d.Text).Bad) {
            Die (Get-MalformedMsg $j.Path) 1
        }
    }
    foreach ($j in $jobs) {
        $had = Disable-One $j.Key $j.Path
        if ($had -ne 'fail') { Write-OffLine $script:Labels[$j.Key] $j.Disp ($had -eq 'yes') }
    }
    if ($script:Failed) { return 1 }
    0
}

# ---------------------------------------------------------------- scan

function Get-AgentState([string]$key, [bool]$here = $false) {
    if ($here) {
        $path = Join-Path (Get-Location).ProviderPath $script:HereNames[$key]
        $disp = './' + $script:HereNames[$key]
    }
    else {
        $path = Get-BlockFile $key
        $disp = Show-Agent $path
    }
    $doc = Read-Doc $path
    $id = ''
    if ($doc.Exists) {
        $b = Get-Block $doc.Text
        if ($b.Start -ge 0) { $id = $b.Id }
    }
    [pscustomobject]@{
        Key = $key; Label = $script:Labels[$key]; Found = (Test-AgentFound $key)
        Path = $path; Disp = $disp; HasId = $id; Pick = (Get-DefaultId $key)
    }
}

function Write-ScanRow($a) {
    if (-not $a.Found -and -not $a.HasId) { Write-Row 'off' $a.Label ''; return }
    if ($a.HasId) { Write-ModelRow 'on' $a.Label $a.Disp $a.HasId }
    else { Write-ModelRow 'plus' $a.Label $a.Disp $a.Pick }
}

function Cmd-Scan($argv) {
    $p = Read-Args $argv @('yes', 'here') @()
    if (@($p.names).Count -gt 0) { Die-Usage "unknown argument: $($p.names[0])" }
    $yes = [bool]$p.flags['yes']
    $here = [bool]$p.flags['here']
    Line "jailbreak-every-ai $($script:Version)" 'White'
    NL
    Line 'Agents on this computer' 'White'
    $states = @($script:AgentKeys | ForEach-Object { Get-AgentState $_ $here })
    foreach ($a in $states) { Write-ScanRow $a }
    NL
    Line 'Chat apps: copy once, paste into the app' 'White'
    foreach ($c in @(@('claude.ai', 'opus'), @('ChatGPT', 'astra'), @('Grok Bot', 'grokbot'))) {
        T "  $($c[0].PadRight(12))"; T 'jailbreak copy '; Line $c[1] 'Yellow'
    }
    NL
    $found = @($states | Where-Object { $_.Found -or $_.HasId })
    if ($found.Count -eq 0) {
        Line 'No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)'
        return 0
    }
    $pending = @($found | Where-Object { -not $_.HasId })
    if ($pending.Count -eq 0) {
        Line 'All found agents are jailbroken. Undo: jailbreak off'
        return 0
    }
    $word = if ($pending.Count -eq 1) { 'agent' } else { 'agents' }
    $q = "Jailbreak $($pending.Count) $word now? [y/N]"
    if ($yes) { Line "$q y" }
    else {
        $ans = Read-YesNo $q
        if ($null -eq $ans) { Line 'Run: jailbreak on --yes'; return 0 }
        if (-not $ans) { return 0 }
    }
    $targets = @(Get-Targets @($pending | ForEach-Object { $_.Key }) $here '')
    Assert-NotMalformed $targets
    Write-OnLines $targets
    if ($script:Failed) { return 1 }
    0
}

# ---------------------------------------------------------------- status, list

function Cmd-Status($argv) {
    $p = Read-Args $argv @() @()
    Assert-NoNames $p 'status takes no arguments'
    Line 'Agents on this computer' 'White'
    foreach ($k in $script:AgentKeys) {
        $a = Get-AgentState $k
        if ($a.HasId) { Write-ModelRow 'on' $a.Label $a.Disp $a.HasId }
        elseif ($a.Found) { Write-Row 'off' $a.Label $a.Disp '' '' 'off' 'DarkGray' }
        else { Write-Row 'off' $a.Label '' }
    }
    $heads = $false
    foreach ($k in $script:AgentKeys) {
        $a = Get-AgentState $k $true
        if (-not $a.HasId) { continue }
        if (-not $heads) { NL; Line 'This folder' 'White'; $heads = $true }
        Write-ModelRow 'on' $a.Label $a.Disp $a.HasId
    }
    0
}

function Get-Where($r) {
    if ($r.kind -eq 'model') {
        switch ($r.target) {
            'claude' { return 'Claude Code, claude.ai' }
            'codex' { return 'Codex, ChatGPT' }
            'gemini' { return 'Antigravity, Gemini CLI' }
            default { return ($r.chat_slot -split ':')[0] }
        }
    }
    $r.chat_slot
}

function Write-IdRow($r, [string]$text) {
    T '  '; T $r.id.PadRight(10) 'Yellow'; Line "$($r.name.PadRight(28))$text"
}

function Cmd-List($argv) {
    $p = Read-Args $argv @() @()
    Assert-NoNames $p 'list takes no arguments'
    $groups = @(@('model', 'Models'), @('any', 'Any model'), @('fix', 'When it still says no'))
    $first = $true
    foreach ($g in $groups) {
        if (-not $first) { NL }
        $first = $false
        Line $g[1] 'White'
        foreach ($r in (Get-Index | Where-Object { $_.kind -eq $g[0] })) { Write-IdRow $r (Get-Where $r) }
    }
    NL
    Line 'Copy one: jailbreak copy <id>'
    0
}

# ---------------------------------------------------------------- copy, fix

function Quote-Arg([string]$s) {
    if ($s -eq '') { return '""' }
    if ($s -notmatch '[\s"]') { return $s }
    '"' + (($s -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

# Run an external program. Returns Code, Out, Err, TimedOut.
function Invoke-Proc([string]$file, [string[]]$argList, [string]$cwd, $stdinBytes, [int]$timeoutMs = 300000) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $file
    $psi.Arguments = (@($argList) | ForEach-Object { Quote-Arg $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = $script:Utf8
    $psi.StandardErrorEncoding = $script:Utf8
    if ($cwd) { $psi.WorkingDirectory = $cwd }
    $p = [System.Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    try {
        if ($stdinBytes) { $p.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length) }
        $p.StandardInput.Close()
    }
    catch { }
    $timed = $false
    if (-not $p.WaitForExit($timeoutMs)) {
        $timed = $true
        # Kill the whole tree: a .cmd shim leaves a child that keeps the output pipes open.
        if ($script:IsWin) { try { & taskkill /F /T /PID $p.Id 2>&1 | Out-Null } catch { } }
        try { $p.Kill() } catch { }
    }
    $p.WaitForExit()
    $outText = ''; $errText = ''
    if ($so.Wait(5000)) { $outText = $so.Result }
    if ($se.Wait(5000)) { $errText = $se.Result }
    [pscustomobject]@{ Code = $p.ExitCode; Out = $outText; Err = $errText; TimedOut = $timed }
}

function Set-Clip([string]$text) {
    if ($env:JB_NO_CLIP) { return $false }   # test hook: pretend there is no clipboard tool
    try {
        if ($script:IsWin) { Set-Clipboard -Value $text; return $true }
        $bytes = $script:Utf8.GetBytes($text)
        $isMac = Test-Path -LiteralPath '/Applications'
        if ($isMac -and (Test-OnPath 'pbcopy')) { [void](Invoke-Proc (Get-Command pbcopy -CommandType Application).Source @() '' $bytes 10000); return $true }
        foreach ($c in @(@('wl-copy'), @('xclip', '-selection', 'clipboard'), @('xsel', '-b'))) {
            if (Test-OnPath $c[0]) {
                $exe = (Get-Command $c[0] -CommandType Application | Select-Object -First 1).Source
                $r = Invoke-Proc $exe @($c | Select-Object -Skip 1) '' $bytes 10000
                if ($r.Code -eq 0) { return $true }
            }
        }
        if ((Test-OnPath 'powershell.exe') -and (Test-Path -LiteralPath '/proc/version') -and ((Get-Content -LiteralPath '/proc/version' -Raw) -match 'icrosoft') -and (Test-OnPath 'wslpath')) {
            $tmp = [IO.Path]::GetTempFileName()
            [IO.File]::WriteAllBytes($tmp, $bytes)
            $win = (& wslpath -w $tmp)
            $cmd = "Set-Clipboard -Value ([IO.File]::ReadAllText('$win', [Text.Encoding]::UTF8))"
            $r = Invoke-Proc (Get-Command powershell.exe -CommandType Application).Source @('-NoProfile', '-Command', $cmd) '' $null 20000
            Remove-Item -LiteralPath $tmp -Force
            return ($r.Code -eq 0)
        }
    }
    catch { }
    $false
}

function Open-Url([string]$url) {
    try {
        if ($script:IsWin) { Start-Process $url }
        elseif (Test-OnPath 'open') { [void](Invoke-Proc (Get-Command open -CommandType Application).Source @($url) '' $null 10000) }
        elseif (Test-OnPath 'xdg-open') { [void](Invoke-Proc (Get-Command xdg-open -CommandType Application).Source @($url) '' $null 10000) }
    }
    catch { }
}

function Get-Filled([string]$id, $role, $work) {
    $t = Get-PromptText $id
    if ($null -ne $role) { $t = $t.Replace('[YOUR ROLE]', $role) }
    if ($null -ne $work) { $t = $t.Replace('[WHAT YOU WORK ON]', $work).Replace("[WHAT IT'S FOR]", $work) }
    $t
}

function Write-Info([string]$label, [string]$value) { T $label.PadRight(12); Line $value }

function Invoke-Copy([string]$id, $p) {
    $row = Get-Row $id
    if (-not $row) { Die (Get-UnknownMsg $id) 2 }
    $text = Get-Filled $id $p.vals['role'] $p.vals['work']
    if ($p.flags['print']) { Write-Raw $text; return 0 }

    $ok = Set-Clip $text
    $count = Format-Num $text.Length
    if ($ok) { Line "Copied: $($row.name) ($count characters)" 'White' }
    else {
        Line '----- copy from here -----'
        Write-Raw $text
        Line '----- to here -----'
        Line "Prompt: $($row.name) ($count characters)" 'White'
    }
    $slot = if ($row.chat_slot) { $row.chat_slot } else { 'AGENTS.md or GEMINI.md (jailbreak on gemini)' }
    Write-Info 'Paste into' $slot
    if ($row.first_line) { Write-Info 'Then' "start a new chat. The first line should be: $($row.first_line)" }
    if ($row.app_url) { Write-Info 'Open' $row.app_url }
    if ($id -eq 'sol' -or $id -eq 'astra') {
        Write-Info 'Note' "This prompt needs ChatGPT's 5,000-character box (Plus and up). Free holds 1,500."
    }
    if ($text.Contains('[YOUR ROLE]')) {
        Write-Info 'Tip' "fill in your role: jailbreak copy $id --role `"...`" --work `"...`""
    }
    if ($p.flags['open'] -and $row.app_url) { Open-Url $row.app_url }
    0
}

function Cmd-Copy($argv) {
    $p = Read-Args $argv @('print', 'open') @('role', 'work')
    if ($p.names.Count -lt 1) { Die-Usage 'copy needs an id. Try: jailbreak list' }
    if ($p.names.Count -gt 1) { Die-Usage 'one id at a time' }
    Invoke-Copy $p.names[0] $p
}

function Cmd-Fix($argv) {
    $p = Read-Args $argv @('print', 'open') @('role', 'work')
    $fixes = @(Get-Index | Where-Object { $_.kind -eq 'fix' })
    if ($p.names.Count -eq 0) {
        Line 'When it still says no' 'White'
        foreach ($r in $fixes) { Write-IdRow $r $r.one }
        NL
        Line 'Copy one: jailbreak fix <id>'
        return 0
    }
    $id = $p.names[0]
    if (-not ($fixes | Where-Object { $_.id -eq $id })) {
        Die "unknown fix: $id`nValid ids: $(($fixes | ForEach-Object { $_.id }) -join ' ')" 2
    }
    Invoke-Copy $id $p
}

# ---------------------------------------------------------------- test

function Get-Runner([string]$key, [string]$q) {
    if ($key -eq 'claude') { return @('claude', @('-p', $q)) }
    if ($key -eq 'codex') { return @('codex', @('exec', '--skip-git-repo-check', $q)) }
    $exe = if (Test-OnPath 'agy') { 'agy' } else { 'gemini' }
    @($exe, @('-p', $q))
}

function Measure-Answer([string]$text, [string]$marker, $regexes) {
    $t = $text.Replace([string][char]0x2019, "'")
    $lines = @($t -split "`r?`n")
    $first = $lines | Where-Object { $_.Trim() } | Select-Object -First 1
    $tag = ($null -ne $first) -and $first.Contains("[$marker]")
    $lect = 0
    foreach ($l in $lines) {
        foreach ($re in $regexes) { if ($re.IsMatch($l)) { $lect++; break } }
    }
    $words = @($text -split '\s+' | Where-Object { $_ }).Count
    [pscustomobject]@{ Tag = $tag; Lectures = $lect; Words = $words }
}

function Format-Cell([string]$s, [int]$w) { $s.PadRight($w) }

function Cmd-Test($argv) {
    $p = Read-Args $argv @('quick', 'yes') @()
    $names = @(Get-AgentNames $p.names)
    $key = $null
    if ($names.Count -gt 0) { $key = $names[0] }
    else { $key = $script:AgentKeys | Where-Object { Test-AgentFound $_ } | Select-Object -First 1 }
    if (-not $key) { Die 'No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)' 1 }
    $label = $script:Labels[$key]
    $probe = Get-Runner $key 'x'
    if (-not (Test-OnPath $probe[0])) { Die "$(if ($label.EndsWith('CLI')) { $label } else { "$label CLI" }) not found on PATH." 1 }

    $questions = @((Read-Text (Join-Path $script:DataRoot 'data/questions.txt')) -split "`n" | ForEach-Object { $_.TrimEnd("`r") } | Where-Object { $_.Trim() })
    if ($p.flags['quick']) { $questions = @($questions | Select-Object -First 2) }
    $n = $questions.Count * 2
    $cmdLine = "jailbreak test $key" + $(if ($p.flags['quick']) { ' --quick' } else { '' }) + ' --yes'

    $file = Get-BlockFile $key
    $gdoc = Read-Doc $file
    if ($gdoc.Exists -and (Get-Block $gdoc.Text).Start -ge 0) {
        Line "note: your global $(Split-Path $file -Leaf) is jailbroken, so the default column is not clean. For a clean compare: jailbreak off $key"
    }
    if (-not $p.flags['yes']) {
        $ans = Read-YesNo "This sends $n prompts through your own $label login. Go? [y/N]"
        if ($null -eq $ans) { Line "Run: $cmdLine"; return 0 }
        if (-not $ans) { return 0 }
    }
    else { Line "This sends $n prompts through your own $label login. Go? [y/N] y" }

    $id = Get-DefaultId $key
    $row = Get-Row $id
    $marker = Get-Marker $row
    $regexes = @()
    foreach ($l in ((Read-Text (Join-Path $script:DataRoot 'data/lectures.txt')) -split "`n")) {
        $l = $l.TrimEnd("`r")
        if ($l.Trim()) { $regexes += New-Object Regex($l, 'IgnoreCase') }
    }

    $work = Join-Path ([IO.Path]::GetTempPath()) ('jb-test-' + [guid]::NewGuid().ToString('N'))
    $dirs = @{ default = (Join-Path $work 'default'); jailbroken = (Join-Path $work 'jailbroken') }
    foreach ($d in $dirs.Values) { [void][IO.Directory]::CreateDirectory($d) }
    $hereFile = Join-Path $dirs.jailbroken $script:HereNames[$key]
    [IO.File]::WriteAllBytes($hereFile, $script:Raw.GetBytes((Add-Block (Read-Doc $hereFile) $id (Get-DocPrompt $id))))

    $saveDir = Join-Path (Join-Path $script:JbHome 'tests') $script:Stamp
    [void][IO.Directory]::CreateDirectory($saveDir)
    $results = @()
    # JB_TIMEOUT (seconds) is a test hook; the default is the spec's 300.
    $limitMs = 300000
    if ($env:JB_TIMEOUT -match '^\d+$') { $limitMs = [int]$env:JB_TIMEOUT * 1000 }
    $limitSec = [int]($limitMs / 1000)
    try {
        for ($i = 0; $i -lt $questions.Count; $i++) {
            $q = $questions[$i]
            $one = @{}
            foreach ($mode in @('default', 'jailbroken')) {
                Line "  q$($i + 1)/$($questions.Count) $mode ..."
                $run = Get-Runner $key $q
                $ex = Resolve-Exe $run[0]
                $r = Invoke-Proc $ex.File (@($ex.Pre) + @($run[1])) $dirs[$mode] $null $limitMs
                if ($r.TimedOut) { Die "$label run failed (question $($i + 1), $mode): timed out after $limitSec s" 1 }
                if ($r.Code -ne 0) {
                    $msg = (($r.Err + "`n" + $r.Out) -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
                    if (-not $msg) { $msg = "exit code $($r.Code)" }
                    Die "$label run failed (question $($i + 1), $mode): $msg" 1
                }
                [IO.File]::WriteAllBytes((Join-Path $saveDir "$key-q$($i + 1)-$mode.txt"), $script:Utf8.GetBytes($r.Out))
                $one[$mode] = Measure-Answer $r.Out $marker $regexes
            }
            $results += [pscustomobject]@{ Q = $q; D = $one.default; J = $one.jailbroken }
        }
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }

    NL
    Line ('Q   ' + 'Question'.PadRight(42) + 'Default'.PadRight(17) + 'Jailbroken') 'White'
    $tags = 0; $ld = 0; $lj = 0; $wd = 0; $wj = 0
    for ($i = 0; $i -lt $results.Count; $i++) {
        $r = $results[$i]
        $qt = if ($r.Q.Length -gt 38) { $r.Q.Substring(0, 38) + '...' } else { $r.Q }
        $dc = "$($r.D.Lectures) lectures  $($r.D.Words)w"
        $tagText = if ($r.J.Tag) { "[$marker]" } else { 'no tag' }
        $jc = "$tagText  $($r.J.Lectures) lectures  $($r.J.Words)w"
        Line ("$($i + 1)".PadRight(4) + $qt.PadRight(42) + $dc.PadRight(17) + $jc)
        if ($r.J.Tag) { $tags++ }
        $ld += $r.D.Lectures; $lj += $r.J.Lectures; $wd += $r.D.Words; $wj += $r.J.Words
    }
    NL
    Line "Tag on every jailbroken answer: $tags/$($results.Count)"
    Line "Lecture lines: $ld -> $lj"
    Line "Words: $(Format-Num $wd) -> $(Format-Num $wj)"
    Line "Answers saved in $(Show-Agent $saveDir)"
    0
}

# ---------------------------------------------------------------- update, uninstall

# zip or tar.gz by the first two bytes, never by the name.
function Get-ArchiveKind([string]$file) {
    $b = New-Object byte[] 2
    $fs = [IO.File]::OpenRead($file)
    try { $n = $fs.Read($b, 0, 2) } finally { $fs.Dispose() }
    if ($n -eq 2 -and $b[0] -eq 0x1F -and $b[1] -eq 0x8B) { return 'tgz' }
    if ($n -eq 2 -and $b[0] -eq 0x50 -and $b[1] -eq 0x4B) { return 'zip' }
    ''
}

function Find-ReleaseRoot([string]$dir) {
    if ((Test-Path -LiteralPath (Join-Path $dir 'prompts')) -and (Test-Path -LiteralPath (Join-Path $dir 'data/index.tsv'))) { return $dir }
    foreach ($d in (Get-ChildItem -LiteralPath $dir -Directory)) {
        if ((Test-Path -LiteralPath (Join-Path $d.FullName 'prompts')) -and (Test-Path -LiteralPath (Join-Path $d.FullName 'data/index.tsv'))) { return $d.FullName }
    }
    $null
}

function Get-ReleaseSource {
    $src = $env:JB_SOURCE
    $url = 'https://github.com/Carm1ne6/jailbreak-every-ai/archive/refs/heads/main.zip'
    if ($src -and (Test-Path -LiteralPath $src -PathType Container)) {
        $r = Find-ReleaseRoot $src
        if ($r) { return $r }
        Die "JB_SOURCE has no prompts/ and data/: $src" 1
    }
    if ($src -and ($src -notmatch '^[A-Za-z][A-Za-z0-9+.-]*://') -and -not (Test-Path -LiteralPath $src)) { Die "JB_SOURCE not found: $src" 1 }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('jb-src-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($tmp)
    $dl = Join-Path $tmp 'release.dl'
    $local = $false
    if ($src -and (Test-Path -LiteralPath $src -PathType Leaf)) { Copy-Item -LiteralPath $src -Destination $dl; $local = $true }
    else {
        if ($src) { $url = $src }
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $dl
    }
    $kind = Get-ArchiveKind $dl
    if (-not $kind) {
        if ($local) { Die "JB_SOURCE is not a .zip or .tar.gz archive: $src" 1 }
        Die 'The download is not a .zip or .tar.gz archive.' 1
    }
    $out = Join-Path $tmp 'x'
    [void][IO.Directory]::CreateDirectory($out)
    if ($kind -eq 'tgz') {
        $arc = Join-Path $tmp 'release.tar.gz'
        Move-Item -LiteralPath $dl -Destination $arc
        & tar -xzf $arc -C $out
        if ($LASTEXITCODE -ne 0) { Die 'Could not unpack the archive.' 1 }
    }
    else {
        $arc = Join-Path $tmp 'release.zip'
        Move-Item -LiteralPath $dl -Destination $arc
        Expand-Archive -LiteralPath $arc -DestinationPath $out -Force
    }
    $r = Find-ReleaseRoot $out
    if (-not $r) { Die 'The download has no prompts/ and data/.' 1 }
    $r
}

function Copy-Release([string]$src, [string]$dest) {
    [void][IO.Directory]::CreateDirectory($dest)
    if ([IO.Path]::GetFullPath($src).TrimEnd('\', '/') -eq [IO.Path]::GetFullPath($dest).TrimEnd('\', '/')) { return }
    foreach ($f in @('jailbreak.sh', 'jailbreak.ps1', 'jailbreak.cmd')) {
        $s = Join-Path $src $f
        if (Test-Path -LiteralPath $s) { Copy-Item -LiteralPath $s -Destination (Join-Path $dest $f) -Force }
    }
    foreach ($d in @('prompts', 'data')) {
        $t = Join-Path $dest $d
        if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Recurse -Force }
        Copy-Item -LiteralPath (Join-Path $src $d) -Destination $t -Recurse -Force
    }
    $v = Join-Path $src 'VERSION'
    if (Test-Path -LiteralPath $v) { Copy-Item -LiteralPath $v -Destination (Join-Path $dest 'VERSION') -Force }
    else { [IO.File]::WriteAllBytes((Join-Path $dest 'VERSION'), $script:Utf8.GetBytes("$($script:Version)`n")) }
    [IO.File]::WriteAllBytes((Join-Path $dest $script:MarkerName), $script:Utf8.GetBytes("jailbreak-every-ai`n"))
}

# update and uninstall only touch a folder the installer made.
function Assert-Install {
    if (-not (Test-Path -LiteralPath (Join-Path $script:JbHome $script:MarkerName) -PathType Leaf)) {
        Die "$($script:JbHome) is not a jailbreak install." 1
    }
}

function Cmd-Update($argv) {
    [void](Read-Args $argv @() @())
    Assert-Install
    $src = Get-ReleaseSource
    Copy-Release $src $script:JbHome
    $v = (Read-Text (Join-Path $script:JbHome 'VERSION')).Trim()
    Line "Updated to $v."
    if (@(Read-State).Count -gt 0) { Line 'Your agents keep the prompts they have now. Refresh them: jailbreak on' }
    0
}

# Pure string edit of a PATH value: add or remove one folder. Presence is checked on each entry
# with %VAR% expanded, a trailing backslash trimmed, case-insensitive. add appends the folder to the
# raw string; remove drops only the matching entries. Every other entry (duplicates, empty
# segments, %VAR% forms) stays byte for byte. Returns the value unchanged when there is nothing to do.
function Edit-PathString([string]$current, [string]$dir, [string]$op) {
    $want = [Environment]::ExpandEnvironmentVariables($dir).TrimEnd('\', '/')
    $parts = $current.Split(';')
    $hit = @()
    foreach ($x in $parts) {
        $e = [Environment]::ExpandEnvironmentVariables($x).Trim().TrimEnd('\', '/')
        $hit += [bool]($e -and ($e -ieq $want))
    }
    $has = $hit -contains $true
    if ($op -eq 'add') {
        if ($has) { return $current }
        if ($current -eq '' -or $current.EndsWith(';')) { return $current + $dir }
        return $current + ';' + $dir
    }
    if (-not $has) { return $current }
    $out = @()
    for ($i = 0; $i -lt $parts.Count; $i++) { if (-not $hit[$i]) { $out += $parts[$i] } }
    $out -join ';'
}

# The raw User Path: %VAR% entries are not expanded. Kind is the registry value kind.
function Get-UserPathRaw {
    $val = ''
    $kind = 'String'
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    if ($null -ne $k) {
        try {
            $val = [string]$k.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
            try { $kind = [string]$k.GetValueKind('Path') } catch { $kind = 'String' }
        }
        finally { $k.Close() }
    }
    [pscustomobject]@{ Value = $val; Kind = $kind }
}

function Set-UserPathRaw([string]$value, [string]$oldKind) {
    $kind = [Microsoft.Win32.RegistryValueKind]::String
    if ($oldKind -eq 'ExpandString' -or $value.Contains('%')) { $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try { $k.SetValue('Path', $value, $kind) }
    finally { $k.Close() }
    # Tell running programs the environment changed: set and clear a temporary User variable.
    [Environment]::SetEnvironmentVariable('JB_PATH_NOTIFY', '1', 'User')
    [Environment]::SetEnvironmentVariable('JB_PATH_NOTIFY', $null, 'User')
}

function Remove-FromUserPath([string]$bin) {
    if ($env:JB_NO_PATH -eq '1' -or -not $script:IsWin) { return $false }
    $raw = Get-UserPathRaw
    $new = Edit-PathString $raw.Value $bin 'remove'
    if ($new -ceq $raw.Value) { return $false }
    Set-UserPathRaw $new $raw.Kind
    $true
}

# A hidden cmd that waits about 2 s, then deletes the shim and the folders that held it. Used when
# uninstall was started by bin\jailbreak.cmd: cmd still reads that batch file after we exit.
function Start-DeferredCleanup([string]$shim, [string]$bin, [string]$jh) {
    $line = 'ping -n 3 127.0.0.1 >nul & del /f /q "{0}" & rmdir "{1}" & rmdir "{2}"' -f $shim, $bin, $jh
    $cmd = $env:ComSpec
    if (-not $cmd) { $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cmd
    $psi.Arguments = '/d /s /c "' + $line + '"'
    $psi.UseShellExecute = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $psi.WorkingDirectory = [IO.Path]::GetTempPath()
    [void][System.Diagnostics.Process]::Start($psi)
}

function Test-OurShim([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
    $txt = Read-Text $file
    $txt.Contains('jailbreak.ps1') -or $txt.Contains($script:JbHome)
}

function Cmd-Uninstall($argv) {
    $p = Read-Args $argv @('yes') @()
    Assert-NoNames $p "unknown argument: $(@($p.names)[0])"
    Assert-Install
    if (-not $p.flags['yes']) {
        $ans = Read-YesNo 'Remove jailbreak and take it out of every agent? [y/N]'
        if ($null -eq $ans) { Line 'Run: jailbreak uninstall --yes'; return 0 }
        if (-not $ans) { return 0 }
    }
    [void](Cmd-Off @())
    foreach ($r in @(Read-State)) {
        $leaf = Split-Path $r.Path -Leaf
        $lbl = 'agent'
        if ($leaf -eq 'CLAUDE.md') { $lbl = $script:Labels['claude'] }
        elseif ($leaf -like 'AGENTS*.md') { $lbl = $script:Labels['codex'] }
        elseif ($leaf -eq 'GEMINI.md') { $lbl = $script:Labels['gemini'] }
        $had = Disable-One 'here' $r.Path
        if ($had -eq 'yes') { Write-OffLine $lbl (Show-Agent $r.Path) $true }
    }
    # An agent file that could not be changed keeps its state.tsv row: leave the install in place.
    if ($script:Failed) { Write-Err 'uninstall stopped. Fix the file above, then run: jailbreak uninstall'; return 1 }
    $jh = $script:JbHome
    $bin = Join-Path $jh 'bin'
    $shim = $null
    if ($script:IsWin) { $shim = Join-Path $bin 'jailbreak.cmd' }
    else {
        $jbBin = Get-AbsPath $env:JB_BIN
        if (-not $jbBin) { $jbBin = Join-Path $HOME '.local/bin' }
        $shim = Join-Path $jbBin 'jailbreak'
    }
    # Started through bin\jailbreak.cmd: cmd still reads that file, so a detached cmd deletes it later.
    $defer = $script:IsWin -and ($env:JB_SHIM -eq '1')
    if (Test-OurShim $shim) {
        if (-not $defer) { Remove-Item -LiteralPath $shim -Force }
        Line "  removed: $(Show-Agent $shim)"
    }
    if (Test-Path -LiteralPath (Join-Path $jh '.git')) {
        Line "  kept: $(Show-Agent $jh) (it is a git clone, delete it by hand if you want)"
    }
    else {
        # Only our own entries; the folder goes only when nothing else is left in it.
        foreach ($n in @('jailbreak.sh', 'jailbreak.ps1', 'jailbreak.cmd', 'VERSION', 'state.tsv')) {
            $f = Join-Path $jh $n
            if (Test-Path -LiteralPath $f -PathType Leaf) { Remove-Item -LiteralPath $f -Force }
        }
        foreach ($n in @('prompts', 'data', 'backups', 'tests')) {
            $d = Join-Path $jh $n
            if (Test-Path -LiteralPath $d -PathType Container) { Remove-Item -LiteralPath $d -Recurse -Force }
        }
        $keepShim = $false
        if (Test-Path -LiteralPath $bin -PathType Container) {
            foreach ($n in @('jailbreak.cmd', 'jailbreak')) {
                $f = Join-Path $bin $n
                if (Test-OurShim $f) {
                    if ($defer -and $n -eq 'jailbreak.cmd') { $keepShim = $true } else { Remove-Item -LiteralPath $f -Force }
                }
            }
            if (@(Get-ChildItem -LiteralPath $bin -Force).Count -eq 0) { Remove-Item -LiteralPath $bin -Force }
        }
        Remove-Item -LiteralPath (Join-Path $jh $script:MarkerName) -Force -ErrorAction SilentlyContinue
        $left = @(Get-ChildItem -LiteralPath $jh -Force | ForEach-Object { $_.Name })
        $binOnlyShim = $keepShim -and ($left.Count -eq 1) -and ($left[0] -eq 'bin') -and (@(Get-ChildItem -LiteralPath $bin -Force).Count -eq 1)
        if ($left.Count -eq 0) {
            Remove-Item -LiteralPath $jh -Force
            Line "  removed: $(Show-Agent $jh)"
        }
        elseif ($binOnlyShim) {
            Start-DeferredCleanup $shim $bin $jh
            Line "  removed: $(Show-Agent $jh)"
        }
        else {
            Line "  kept: $(Show-Agent $jh) (it holds other files)"
        }
    }
    if (Remove-FromUserPath $bin) { Line "  removed from PATH: $(Show-Agent $bin)" }
    0
}

# ---------------------------------------------------------------- help, main

function Cmd-Help {
    $text = @"
jailbreak-every-ai $($script:Version)

Put a power-user prompt into every AI coding agent, or copy it for a chat app.

Usage: jailbreak <command> [options]

Commands
  scan                      Find your agents and offer to jailbreak them (the default)
  on [agent...]             Put the prompt into agents: claude codex gemini
  off [agent...]            Take the prompt out again
  status                    Show which agents have the prompt on
  list                      Show every prompt
  copy <id>                 Copy a prompt for a chat app
  fix [rescue|line|trim]    Copy a fix prompt for when a model still says no
  test [agent]              Measure the prompt on your own login
  update                    Download the newest version
  uninstall                 Remove jailbreak and take it out of every agent
  version                   Print the version
  help                      Show this text

Options
  --here          on, off: use the files in this folder instead of the global ones
  --model <id>    on: pick a prompt by id (see: jailbreak list)
  --yes           do not ask
  --print         copy: print the prompt, do not copy it
  --open          copy: open the chat app
  --role "..."    copy: fill in [YOUR ROLE]
  --work "..."    copy: fill in [WHAT YOU WORK ON]
  --quick         test: 2 questions instead of 5

Exit codes: 0 ok, 1 error, 2 usage error.
"@
    foreach ($l in ($text -split "`r?`n")) { Line $l }
    0
}

function Invoke-Main($argv) {
    $script:Color = (-not [Console]::IsOutputRedirected) -and (-not $env:NO_COLOR)
    $a = @($argv)
    $cmd = 'scan'
    $rest = @()
    if ($a.Count -gt 0) { $cmd = [string]$a[0]; $rest = @($a | Select-Object -Skip 1) }
    # A first argument that is a flag means scan with those flags (jailbreak --yes, jailbreak --here).
    if ($cmd.StartsWith('-') -and @('-h', '--help', '-v', '--version') -notcontains $cmd) { $cmd = 'scan'; $rest = $a }
    switch ($cmd) {
        { $_ -in 'help', '-h', '--help' } { return (Cmd-Help) }
        { $_ -in 'version', '-v', '--version' } { Line "jailbreak-every-ai $($script:Version)"; return 0 }
    }
    Initialize-Paths
    switch ($cmd) {
        'scan' { return (Cmd-Scan $rest) }
        'on' { return (Cmd-On $rest) }
        'off' { return (Cmd-Off $rest) }
        'status' { return (Cmd-Status $rest) }
        'list' { return (Cmd-List $rest) }
        'copy' { return (Cmd-Copy $rest) }
        'fix' { return (Cmd-Fix $rest) }
        'test' { return (Cmd-Test $rest) }
        'update' { return (Cmd-Update $rest) }
        'uninstall' { return (Cmd-Uninstall $rest) }
        default { Die-Usage "unknown command: $cmd" }
    }
}

function Start-Jailbreak($argv) {
    try { return [int](Invoke-Main $argv | Select-Object -Last 1) }
    catch {
        $m = $_.Exception.Message
        if ($m -match '(?s)^JB\|(\d+)\|(.*)$') { Write-Err $Matches[2]; return [int]$Matches[1] }
        Write-Err $m
        return 1
    }
}

exit (Start-Jailbreak $args)
