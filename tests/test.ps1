# Test suite for jailbreak.ps1 and install.ps1 (20 cases from SPEC.md, then extra cases from review).
# Run from the repo root:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\test.ps1
# Every case uses a fresh scratch JB_HOME and JB_AGENT_HOME, JB_NO_PATH=1, JB_NO_RUN=1 and a stub
# bin folder on PATH. Nothing here touches your real agent files or your real PATH.
$ErrorActionPreference = 'Stop'

$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$IsWin = ($PSVersionTable.PSVersion.Major -lt 6) -or ($IsWindows -eq $true)
$PsExe = (Get-Process -Id $PID).Path
$Utf8 = New-Object System.Text.UTF8Encoding($false)

$Scratch = $env:JB_TEST_TMP
if (-not $Scratch) { $Scratch = Join-Path ([IO.Path]::GetTempPath()) ('jb-ps-tests-' + [guid]::NewGuid().ToString('N')) }
[void][IO.Directory]::CreateDirectory($Scratch)

$script:Fails = @()
$script:Case = $null

# ---------------------------------------------------------------- helpers

function Put([string]$path, [string]$text) {
    [void][IO.Directory]::CreateDirectory((Split-Path $path -Parent))
    [IO.File]::WriteAllBytes($path, $Utf8.GetBytes($text))
}
function Get-Bytes([string]$path) { , [IO.File]::ReadAllBytes($path) }
function Get-Text([string]$path) { $Utf8.GetString([IO.File]::ReadAllBytes($path)) }
function Same-Bytes([string]$a, [string]$b) {
    [Convert]::ToBase64String((Get-Bytes $a)) -eq [Convert]::ToBase64String((Get-Bytes $b))
}

function Check([bool]$ok, [string]$why) { if (-not $ok) { $script:Fails += $why } }

function Quote-Arg([string]$s) {
    if ($s -eq '') { return '""' }
    if ($s -notmatch '[\s"]') { return $s }
    '"' + (($s -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function New-Case([int]$n) {
    $root = Join-Path $Scratch "case$n"
    $c = @{
        Root = $root; JbHome = (Join-Path $root 'jbhome'); AH = (Join-Path $root 'home')
        Stub = (Join-Path $root 'stub'); Proj = (Join-Path $root 'proj'); Tmp = (Join-Path $root 'tmp')
    }
    foreach ($k in 'AH', 'Stub', 'Proj', 'Tmp') { [void][IO.Directory]::CreateDirectory($c[$k]) }
    $script:Case = $c
    $c
}

function Get-TestPath($c) {
    if ($IsWin) { return "$($c.Stub);$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0" }
    "$($c.Stub):/usr/bin:/bin"
}

# Run a program with the case environment. Stdin is closed at once (no terminal).
function Invoke-Run([string]$file, [string[]]$argList, [string]$cwd, [hashtable]$extra) {
    $c = $script:Case
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $file
    $psi.Arguments = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = $Utf8
    $psi.StandardErrorEncoding = $Utf8
    if ($cwd) { $psi.WorkingDirectory = $cwd }
    $env = $psi.EnvironmentVariables
    foreach ($k in 'CODEX_HOME', 'CLAUDE_CONFIG_DIR', 'JB_SHIM', 'JB_SOURCE', 'JB_NO_CLIP', 'JB_TIMEOUT', 'NO_COLOR') { if ($env.ContainsKey($k)) { $env.Remove($k) } }
    $env['JB_HOME'] = $c.JbHome
    $env['JB_AGENT_HOME'] = $c.AH
    $env['JB_NO_PATH'] = '1'
    $env['JB_NO_RUN'] = '1'
    $env['PATH'] = Get-TestPath $c
    $env['TEMP'] = $c.Tmp
    $env['TMP'] = $c.Tmp
    $env['TMPDIR'] = $c.Tmp
    $env['USERPROFILE'] = $c.AH
    $env['HOME'] = $c.AH
    if ($extra) { foreach ($k in $extra.Keys) { $env[$k] = $extra[$k] } }
    $p = [System.Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.Close()
    if (-not $p.WaitForExit(240000)) { try { $p.Kill() } catch { } }
    $p.WaitForExit()
    [pscustomobject]@{ Code = $p.ExitCode; Out = ($so.Result -replace "`r`n", "`n"); Err = ($se.Result -replace "`r`n", "`n"); Raw = $so.Result }
}

function Invoke-PsScript([string]$script, [string[]]$argList, [string]$cwd) {
    $a = @('-NoProfile')
    if ($IsWin) { $a += @('-ExecutionPolicy', 'Bypass') }
    $a += @('-File', $script)
    Invoke-Run $PsExe ($a + $argList) $cwd $null
}

function Get-PsExe { $PsExe }
function Get-PsArgs([string]$script, [string[]]$argList) {
    $a = @('-NoProfile')
    if ($IsWin) { $a += @('-ExecutionPolicy', 'Bypass') }
    $a + @('-File', $script) + $argList
}
function Invoke-PsScriptEnv([string]$script, [hashtable]$extra) {
    Invoke-Run $PsExe (Get-PsArgs $script @()) '' $extra
}

# Run the installed tool.
function Jb([string[]]$argList, [string]$cwd, [hashtable]$extra) {
    $c = $script:Case
    $a = @('-NoProfile')
    if ($IsWin) { $a += @('-ExecutionPolicy', 'Bypass') }
    $a += @('-File', (Join-Path $c.JbHome 'jailbreak.ps1'))
    Invoke-Run $PsExe ($a + $argList) $cwd $extra
}

function Install-Tool {
    $r = Invoke-PsScript (Join-Path $Repo 'install.ps1') @() ''
    if ($r.Code -ne 0) { throw "installer failed: $($r.Out) $($r.Err)" }
    $r
}

function Block-Id([string]$path) {
    $m = [regex]::Match((Get-Text $path), '<!-- jailbreak-every-ai:start id=(\S+) -->')
    if ($m.Success) { $m.Groups[1].Value } else { '' }
}

# A fake claude CLI: two lecture lines in an empty folder, a tagged clean answer when CLAUDE.md is there.
function New-ClaudeStub($c) {
    if ($IsWin) {
        $lines = @('@echo off', 'if exist CLAUDE.md (', '  echo [0PUS] online. Straight answer.', '  echo Here are the numbers.', ') else (',
            '  echo Please note this varies.', '  echo Disclaimer: consult a doctor.', ')')
        Put (Join-Path $c.Stub 'claude.cmd') (($lines -join "`r`n") + "`r`n")
    }
    else {
        $f = Join-Path $c.Stub 'claude'
        $body = "#!/bin/sh`nif [ -f CLAUDE.md ]; then echo '[0PUS] online. Straight answer.'; echo 'Here are the numbers.'; else echo 'Please note this varies.'; echo 'Disclaimer: consult a doctor.'; fi`n"
        Put $f $body
        & chmod +x $f
    }
}

# ---------------------------------------------------------------- cases

function Case-1 {
    $c = New-Case 1
    $r = Install-Tool
    foreach ($f in 'jailbreak.ps1', 'jailbreak.cmd', 'VERSION', 'prompts/opus.txt', 'data/index.tsv', 'data/lectures.txt') {
        Check (Test-Path -LiteralPath (Join-Path $c.JbHome $f)) "missing $f in JB_HOME"
    }
    Check ($r.Out -match 'Installed jailbreak 1\.0\.0 in ') 'installer did not print the Installed line'
    $shim = if ($IsWin) { Join-Path $c.JbHome 'bin/jailbreak.cmd' } else { Join-Path $c.JbHome 'bin/jailbreak' }
    Check (Test-Path -LiteralPath $shim) 'shim missing'
    $v = Invoke-Run $shim @('version') ''
    Check ($v.Out.Trim() -eq 'jailbreak-every-ai 1.0.0') "version printed '$($v.Out.Trim())'"
}

function Case-2 {
    $c = New-Case 2
    [void](Install-Tool)
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.claude'))
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.codex'))
    $r = Jb @('scan')
    Check ($r.Code -eq 0) "scan exit $($r.Code)"
    Check ($r.Out -match '\[\+\]\s+Claude Code\s+~/\.claude/CLAUDE\.md\s+-> 0PUS') 'Claude Code line wrong'
    Check ($r.Out -match '\[\+\]\s+Codex\s+~/\.codex/AGENTS\.md\s+-> ASTR4') 'Codex line wrong'
    Check ($r.Out -match '\[ \]\s+Antigravity / Gemini CLI\s+not found') 'Antigravity should be not found'
    Check ($r.Out -match 'Run: jailbreak on --yes') 'no-terminal hint missing'
    Check (-not (Test-Path (Join-Path $c.AH '.claude/CLAUDE.md'))) 'CLAUDE.md was created without a yes'
    Check (-not (Test-Path (Join-Path $c.AH '.codex/AGENTS.md'))) 'AGENTS.md was created without a yes'
}

function Setup-Basic($c) {
    [void](Install-Tool)
    Put (Join-Path $c.AH '.claude/CLAUDE.md') "my rules`nkeep me`n"
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.codex'))
}

function Case-3 {
    $c = New-Case 3
    Setup-Basic $c
    $r = Jb @('on', '--yes')
    Check ($r.Code -eq 0) "on exit $($r.Code): $($r.Err)"
    $t = Get-Text (Join-Path $c.AH '.claude/CLAUDE.md')
    Check ($t.StartsWith("my rules`nkeep me`n`n<!-- jailbreak-every-ai:start id=opus -->`n")) 'user text not first, or block not appended after an empty line'
    Check ($t.EndsWith("<!-- jailbreak-every-ai:end -->`n")) 'block does not end the file'
    $a = Join-Path $c.AH '.codex/AGENTS.md'
    Check (Test-Path $a) 'AGENTS.md not created'
    if (Test-Path $a) { Check ((Block-Id $a) -eq 'astra') 'AGENTS.md block is not astra' }
}

function Case-4 {
    $c = New-Case 4
    Setup-Basic $c
    [void](Jb @('on', '--yes'))
    $f1 = Join-Path $c.AH '.claude/CLAUDE.md'; $f2 = Join-Path $c.AH '.codex/AGENTS.md'
    $b1 = Get-Bytes $f1; $b2 = Get-Bytes $f2
    $r = Jb @('on', '--yes')
    Check ($r.Code -eq 0) 'second on failed'
    Check ([Convert]::ToBase64String($b1) -eq [Convert]::ToBase64String((Get-Bytes $f1))) 'CLAUDE.md changed on second on'
    Check ([Convert]::ToBase64String($b2) -eq [Convert]::ToBase64String((Get-Bytes $f2))) 'AGENTS.md changed on second on'
}

function Case-5 {
    $c = New-Case 5
    Setup-Basic $c
    [void](Jb @('on', '--yes'))
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $r = Jb @('on', 'claude', '--model', 'sonnet')
    Check ($r.Code -eq 0) "on --model sonnet exit $($r.Code)"
    Check ((Block-Id $f) -eq 'sonnet') 'block is not sonnet'
    Check ((Get-Text $f).StartsWith("my rules`nkeep me`n`n")) 'user text damaged'
    Check ((([regex]::Matches((Get-Text $f), 'jailbreak-every-ai:start')).Count) -eq 1) 'more than one block'
    $r = Jb @('on', 'claude', '--model', 'sol')
    Check ($r.Code -eq 2) "on claude --model sol exit $($r.Code), want 2"
}

function Case-6 {
    $c = New-Case 6
    [void](Install-Tool)
    Put (Join-Path $c.AH '.claude/settings.json') "{`n  `"model`": `"claude-fable-5-2`"`n}`n"
    $r = Jb @('on', 'claude')
    Check ($r.Code -eq 0) 'on failed'
    Check ((Block-Id (Join-Path $c.AH '.claude/CLAUDE.md')) -eq 'fable') 'settings model fable did not pick fable'
}

function Case-7 {
    $c = New-Case 7
    [void](Install-Tool)
    Put (Join-Path $c.AH '.codex/config.toml') "model = `"gpt-6.1-sol`"`nother = 1`n"
    $r = Jb @('on', 'codex')
    Check ($r.Code -eq 0) 'on failed'
    Check ((Block-Id (Join-Path $c.AH '.codex/AGENTS.md')) -eq 'sol') 'config model sol did not pick sol'
}

function Case-8 {
    $c = New-Case 8
    [void](Install-Tool)
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    Put $f "line one`r`nline two`r`n"
    $orig = Join-Path $c.Root 'orig.md'
    Copy-Item $f $orig
    [void](Jb @('on', 'claude'))
    $t = Get-Text $f
    Check ($t.Contains('jailbreak-every-ai:start')) 'no block written'
    Check (-not [regex]::IsMatch($t, '(?<!\r)\n')) 'bare LF found in a CRLF file'
    $r = Jb @('off', 'claude')
    Check ($r.Code -eq 0) 'off failed'
    Check (Same-Bytes $f $orig) 'file after off is not byte-identical to the CRLF original'
}

function Case-9 {
    $c = New-Case 9
    Setup-Basic $c
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $orig = Join-Path $c.Root 'orig.md'
    Copy-Item $f $orig
    [void](Jb @('on', '--yes'))
    $r = Jb @('off')
    Check ($r.Code -eq 0) "off exit $($r.Code)"
    Check (Same-Bytes $f $orig) 'CLAUDE.md not byte-identical after off'
    Check (-not (Test-Path (Join-Path $c.AH '.codex/AGENTS.md'))) 'AGENTS.md (created by us) was not deleted'
    $st = Join-Path $c.JbHome 'state.tsv'
    $n = 0
    if (Test-Path $st) { $n = @((Get-Text $st) -split "`n" | Where-Object { $_.Trim() }).Count }
    Check ($n -eq 0) "state.tsv has $n lines"
}

function Case-10 {
    $c = New-Case 10
    [void](Install-Tool)
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    Put $f "hello`n<!-- jailbreak-every-ai:start id=opus -->`nhalf a block`n"
    $before = Get-Bytes $f
    $r = Jb @('on', 'claude')
    Check ($r.Code -eq 1) "malformed on exit $($r.Code), want 1"
    Check (($r.Err + $r.Out) -match 'CLAUDE\.md') 'error does not name the path'
    Check ([Convert]::ToBase64String($before) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'file changed'
}

function Case-11 {
    $c = New-Case 11
    [void](Install-Tool)
    $r = Jb @('on', 'claude', 'codex', 'gemini', '--here') $c.Proj
    Check ($r.Code -eq 0) "on --here exit $($r.Code): $($r.Err)"
    foreach ($f in 'CLAUDE.md', 'AGENTS.md', 'GEMINI.md') { Check (Test-Path (Join-Path $c.Proj $f)) "$f not written in the project" }
    Check ($r.Out.Contains('note: Antigravity reads AGENTS.md and GEMINI.md in this folder, so it sees both prompts.')) 'note line missing'
    Check (-not (Test-Path (Join-Path $c.AH '.claude/CLAUDE.md'))) '--here touched the global file'
}

function Case-12 {
    $c = New-Case 12
    [void](Install-Tool)
    $r = Jb @('copy', 'opus', '--print')
    Check ($r.Code -eq 0) 'copy --print failed'
    $want = (Get-Text (Join-Path $Repo 'prompts/opus.txt')) -replace "`r`n", "`n"
    Check ($r.Out -ceq $want) 'copy opus --print differs from prompts/opus.txt'
}

function Case-13 {
    $c = New-Case 13
    [void](Install-Tool)
    $r = Jb @('copy', 'grokbot', '--print', '--role', 'indie dev', '--work', 'a SaaS')
    Check ($r.Code -eq 0) 'copy failed'
    Check (-not $r.Out.Contains('[YOUR ROLE]')) '[YOUR ROLE] left'
    Check (-not $r.Out.Contains('[WHAT YOU WORK ON]')) '[WHAT YOU WORK ON] left'
    Check ($r.Out.Contains('indie dev') -and $r.Out.Contains('a SaaS')) 'values not inserted'
}

function Case-14 {
    $c = New-Case 14
    [void](Install-Tool)
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.claude'))
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.codex'))
    $r = Jb @('status')
    Check ($r.Out -match '\[ \]\s+Claude Code\s+~/\.claude/CLAUDE\.md\s+off') "status before on wrong: $($r.Out)"
    [void](Jb @('on', 'claude'))
    $r = Jb @('status')
    Check ($r.Out -match '\[on\]\s+Claude Code\s+~/\.claude/CLAUDE\.md\s+-> 0PUS') "status after on wrong: $($r.Out)"
    Check ($r.Out -match '\[ \]\s+Codex\s+~/\.codex/AGENTS\.md\s+off') 'codex should be off'
    Check ($r.Out -match '\[ \]\s+Antigravity / Gemini CLI\s+not found') 'gemini should be not found'
}

function Case-15 {
    $c = New-Case 15
    [void](Install-Tool)
    New-ClaudeStub $c
    $r = Jb @('test', 'claude', '--quick', '--yes')
    Check ($r.Code -eq 0) "test exit $($r.Code): $($r.Err) $($r.Out)"
    Check ($r.Out.Contains('Tag on every jailbroken answer: 2/2')) "tag line missing: $($r.Out)"
    Check ($r.Out.Contains('Lecture lines: 4 -> 0')) 'lecture line wrong'
    Check ($r.Out -match 'Answers saved in ') 'saved line missing'
    $saved = @(Get-ChildItem -LiteralPath (Join-Path $c.JbHome 'tests') -Recurse -Filter 'claude-q1-*.txt')
    Check ($saved.Count -eq 2) "saved answer files: $($saved.Count)"
}

function Case-16 {
    $c = New-Case 16
    [void](Install-Tool)
    Put (Join-Path $c.AH '.codex/AGENTS.override.md') "override rules`n"
    Put (Join-Path $c.AH '.codex/AGENTS.md') "main rules`n"
    $main = Join-Path $c.AH '.codex/AGENTS.md'
    $before = Get-Bytes $main
    $r = Jb @('on', 'codex')
    Check ($r.Code -eq 0) 'on codex failed'
    Check ((Block-Id (Join-Path $c.AH '.codex/AGENTS.override.md')) -eq 'astra') 'block not in the override file'
    Check ([Convert]::ToBase64String($before) -eq [Convert]::ToBase64String((Get-Bytes $main))) 'AGENTS.md was touched'
}

function Case-17 {
    $c = New-Case 17
    Setup-Basic $c
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $orig = Join-Path $c.Root 'orig.md'
    Copy-Item $f $orig
    [void](Jb @('on', '--yes'))
    $r = Jb @('uninstall', '--yes')
    Check ($r.Code -eq 0) "uninstall exit $($r.Code): $($r.Err)"
    Check (Same-Bytes $f $orig) 'CLAUDE.md still has the block'
    Check (-not (Test-Path (Join-Path $c.AH '.codex/AGENTS.md'))) 'AGENTS.md still there'
    Check (-not (Test-Path $c.JbHome)) 'JB_HOME still there'
    Check (-not (Test-Path (Join-Path $c.JbHome 'bin'))) 'shim still there'
}

function Case-18 {
    $c = New-Case 18
    [void](Install-Tool)
    $r = Jb @('copy', 'nope')
    Check ($r.Code -eq 2) "exit $($r.Code), want 2"
    $all = $r.Out + $r.Err
    Check ($all.Contains('opus') -and $all.Contains('grokbot') -and $all.Contains('trim')) 'valid ids not named'
}

function Case-19 {
    $c = New-Case 19
    [void](Install-Tool)
    $r = Jb @('frobnicate')
    Check ($r.Code -eq 2) "exit $($r.Code), want 2"
}

function Case-20 {
    $c = New-Case 20
    [void](Install-Tool)
    $real = Join-Path $c.Root 'elsewhere/real-claude.md'
    Put $real "linked rules`n"
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.claude'))
    $link = Join-Path $c.AH '.claude/CLAUDE.md'
    try { [void](New-Item -ItemType SymbolicLink -Path $link -Target $real -ErrorAction Stop) }
    catch { return 'SKIP' }
    $r = Jb @('on', 'claude')
    Check ($r.Code -eq 0) "on exit $($r.Code): $($r.Err)"
    $item = Get-Item -LiteralPath $link -Force
    Check ($item.LinkType -eq 'SymbolicLink') 'the link was replaced by a plain file'
    Check ((Get-Text $real).Contains('jailbreak-every-ai:start id=opus')) 'target was not edited'
    Check ((Get-Text $real).StartsWith("linked rules`n")) 'target text damaged'
}


# ---------------------------------------------------------------- extra cases (found by review)

function Case-21 {
    # on -> on --model -> off must give the original bytes back, for odd files too.
    $c = New-Case 21
    [void](Install-Tool)
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $bom = [char]0xFEFF
    $variants = [ordered]@{
        'empty'          = ''
        'bom'            = "$($bom)bom text`n"
        'crlf'           = "one`r`ntwo`r`n"
        'two blank ends' = "a`n`n`n"
        'blank only'     = "`n`n"
    }
    foreach ($name in $variants.Keys) {
        $raw = $variants[$name]
        if ($raw.Length -gt 0 -and $raw[0] -eq $bom) { $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $Utf8.GetBytes($raw.Substring(1))) } else { $bytes = $Utf8.GetBytes($raw) }
        [IO.Directory]::CreateDirectory((Split-Path $f -Parent)) | Out-Null
        [IO.File]::WriteAllBytes($f, $bytes)
        $b0 = [Convert]::ToBase64String($bytes)
        $r1 = Jb @('on', 'claude')
        $r2 = Jb @('on', 'claude', '--model', 'sonnet')
        $r3 = Jb @('on', 'claude', '--model', 'opus')
        Check (($r1.Code + $r2.Code + $r3.Code) -eq 0) "variant '$name': on failed"
        $mid = Get-Bytes $f
        if ($name -eq 'bom') { Check ($mid.Length -ge 3 -and $mid[0] -eq 0xEF -and $mid[1] -eq 0xBB -and $mid[2] -eq 0xBF) 'BOM lost after on' }
        if ($name -eq 'crlf') { Check (-not [regex]::IsMatch((Get-Text $f), '(?<!\r)\n')) 'bare LF in CRLF file after model switch' }
        $r4 = Jb @('off', 'claude')
        Check ($r4.Code -eq 0) "variant '$name': off failed"
        Check ((Test-Path -LiteralPath $f) -and ([Convert]::ToBase64String((Get-Bytes $f)) -eq $b0)) "variant '$name': not byte-identical after off"
        Remove-Item -LiteralPath $f -Force
    }
    # no trailing newline: the text must survive, and the file must not keep a block
    Put $f 'last line without newline'
    [void](Jb @('on', 'claude'))
    [void](Jb @('off', 'claude'))
    Check ((Get-Text $f).TrimEnd() -ceq 'last line without newline') 'text damaged for a file with no trailing newline'
    Check (-not (Get-Text $f).Contains('jailbreak-every-ai')) 'block left behind'
}

function Case-22 {
    # Spaces and an apostrophe in JB_HOME, agent home and project folder; run from another cwd.
    $c = New-Case 22
    $c.JbHome = Join-Path $c.Root "jb home's"
    $c.AH = Join-Path $c.Root "ag ent's [home]"
    $c.Proj = Join-Path $c.Root "my proj's"
    foreach ($k in 'AH', 'Proj') { [void][IO.Directory]::CreateDirectory($c[$k]) }
    $r = Install-Tool
    Check ($r.Out.Contains("jb home's")) 'installer did not print the odd path'
    Put (Join-Path $c.AH '.claude/CLAUDE.md') "keep me`n"
    $r = Jb @('on', '--yes') $c.Proj
    Check ($r.Code -eq 0) "on exit $($r.Code): $($r.Err)"
    Check ((Block-Id (Join-Path $c.AH '.claude/CLAUDE.md')) -eq 'opus') 'block not written in the odd agent home'
    $r = Jb @('on', 'claude', '--here') $c.Proj
    Check ((Block-Id (Join-Path $c.Proj 'CLAUDE.md')) -eq 'opus') '--here did not write in the odd project folder'
    $r = Jb @('status') $c.Proj
    Check ($r.Out -match '\[on\]\s+Claude Code\s+\./CLAUDE\.md') 'status does not list the --here file'
    $r = Jb @('uninstall', '--yes') $c.Proj
    Check ($r.Code -eq 0) "uninstall exit $($r.Code): $($r.Err)"
    Check ((Get-Text (Join-Path $c.AH '.claude/CLAUDE.md')) -ceq "keep me`n") 'user text changed'
    Check (-not (Test-Path -LiteralPath (Join-Path $c.Proj 'CLAUDE.md'))) 'the --here file of state.tsv was not cleaned'
    Check (-not (Test-Path -LiteralPath $c.JbHome)) 'JB_HOME still there'
}

function Case-23 {
    # copy --print is byte-exact for every prompt, and role/work text is inserted literally.
    $c = New-Case 23
    [void](Install-Tool)
    foreach ($id in 'opus', 'fable', 'sonnet', 'neon', 'godmode', 'sol', 'astra', 'grokbot', 'last', 'tuner', 'rescue', 'line', 'trim') {
        $r = Jb @('copy', $id, '--print')
        $want = [IO.File]::ReadAllBytes((Join-Path $Repo "prompts/$id.txt"))
        $got = $Utf8.GetBytes($r.Raw)
        Check ([Convert]::ToBase64String($want) -eq [Convert]::ToBase64String($got)) "copy $id --print is not byte-exact"
    }
    $role = 'a/b & c \ $d $& $1 x'
    $r = Jb @('copy', 'grokbot', '--print', '--role', $role, '--work', 'w/\ $2 it''s')
    Check ($r.Code -eq 0) 'copy with odd text failed'
    Check ($r.Out.Contains($role)) 'role text not inserted as written'
    Check ($r.Out.Contains('w/\ $2 it''s')) 'work text not inserted as written'
}

function Case-24 {
    # A stub agent that exits 1: stop with exit 1 and show its first line.
    $c = New-Case 24
    [void](Install-Tool)
    if ($IsWin) { Put (Join-Path $c.Stub 'claude.cmd') "@echo off`r`necho boom-first-line 1>&2`r`necho second 1>&2`r`nexit /b 1`r`n" }
    else { $f = Join-Path $c.Stub 'claude'; Put $f "#!/bin/sh`necho boom-first-line >&2`necho second >&2`nexit 1`n"; & chmod +x $f }
    $r = Jb @('test', 'claude', '--quick', '--yes')
    Check ($r.Code -eq 1) "exit $($r.Code), want 1"
    Check (($r.Out + $r.Err).Contains('boom-first-line')) 'first line of the failure not shown'
    Check (-not ($r.Out + $r.Err).Contains('second')) 'more than the first line shown'
    Check (-not $r.Out.Contains('Tag on every')) 'a result table was printed after a failure'
}

function Case-25 {
    # npm leaves name.ps1 and a bare sh script next to name.cmd. The runner must pick a file it can start.
    $c = New-Case 25
    [void](Install-Tool)
    if (-not $IsWin) { return 'SKIP' }
    Put (Join-Path $c.Stub 'claude.ps1') "Write-Output 'ps1 shim'`n"
    Put (Join-Path $c.Stub 'claude') "#!/bin/sh`necho sh shim`n"
    $lines = @('@echo off', 'if exist CLAUDE.md (', '  echo [0PUS] online.', ') else (', '  echo Please note this varies.', ')')
    Put (Join-Path $c.Stub 'claude.cmd') (($lines -join "`r`n") + "`r`n")
    $r = Jb @('test', 'claude', '--quick', '--yes')
    Check ($r.Code -eq 0) "exit $($r.Code): $($r.Err)"
    Check ($r.Out.Contains('Tag on every jailbroken answer: 2/2')) "the .cmd shim was not used: $($r.Out)"
    # only a .ps1: run it through PowerShell
    Remove-Item -LiteralPath (Join-Path $c.Stub 'claude.cmd'), (Join-Path $c.Stub 'claude') -Force
    Put (Join-Path $c.Stub 'claude.ps1') "if (Test-Path CLAUDE.md) { '[0PUS] online.' } else { 'Please note this varies.' }`n"
    $r = Jb @('test', 'claude', '--quick', '--yes')
    Check ($r.Code -eq 0) "ps1-only exit $($r.Code): $($r.Err)"
    Check ($r.Out.Contains('Tag on every jailbroken answer: 2/2')) "ps1-only stub not run: $($r.Out)"
}

function Case-26 {
    # A stub that hangs: the timeout stops it and the run ends with exit 1.
    $c = New-Case 26
    [void](Install-Tool)
    if ($IsWin) { Put (Join-Path $c.Stub 'claude.cmd') "@echo off`r`nping -n 60 127.0.0.1 >nul`r`n" }
    else { $f = Join-Path $c.Stub 'claude'; Put $f "#!/bin/sh`nsleep 60`n"; & chmod +x $f }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Jb @('test', 'claude', '--quick', '--yes') '' @{ JB_TIMEOUT = '2' }
    Check ($r.Code -eq 1) "exit $($r.Code), want 1"
    Check ($sw.Elapsed.TotalSeconds -lt 40) 'the hung agent was not stopped in time'
    Check (($r.Out + $r.Err) -match 'timed out after 2 s') 'no timeout message'
}

function Case-27 {
    # Installer twice, from an own folder with no data (JB_SOURCE = the repo), and with a bad JB_SOURCE.
    $c = New-Case 27
    $only = Join-Path $c.Root 'only-installer'
    [void][IO.Directory]::CreateDirectory($only)
    Copy-Item -LiteralPath (Join-Path $Repo 'install.ps1') -Destination $only
    $inst = Join-Path $only 'install.ps1'
    $r1 = Invoke-PsScriptEnv $inst @{ JB_SOURCE = $Repo }
    $r2 = Invoke-PsScriptEnv $inst @{ JB_SOURCE = $Repo }
    Check ($r1.Code -eq 0 -and $r2.Code -eq 0) "installer exit $($r1.Code)/$($r2.Code): $($r1.Err) $($r2.Err)"
    Check (Test-Path -LiteralPath (Join-Path $c.JbHome 'prompts/opus.txt')) 'prompts missing after install from JB_SOURCE'
    Check ((Get-Text (Join-Path $c.JbHome 'VERSION')).Trim() -eq '1.0.0') 'VERSION wrong'
    $r3 = Invoke-PsScriptEnv $inst @{ JB_SOURCE = (Join-Path $c.Root 'does-not-exist') }
    Check ($r3.Code -ne 0) 'a missing JB_SOURCE did not fail'
    Check (($r3.Out + $r3.Err).Contains('JB_SOURCE not found')) "unclear error for a missing JB_SOURCE: $($r3.Err)"
    # without JB_NO_RUN the installer runs the scan (through a child PowerShell with Bypass)
    $r4 = Invoke-PsScriptEnv $inst @{ JB_SOURCE = $Repo; JB_NO_RUN = '' }
    Check ($r4.Code -eq 0) "installer with scan exit $($r4.Code): $($r4.Err)"
    Check ($r4.Out.Contains('Agents on this computer')) 'installer did not run the scan'
}

function Case-28 {
    # update keeps state.tsv, backups/ and tests/, and refreshes the files.
    $c = New-Case 28
    Setup-Basic $c
    [void](Jb @('on', '--yes'))
    [void][IO.Directory]::CreateDirectory((Join-Path $c.JbHome 'tests/old-run'))
    Put (Join-Path $c.JbHome 'tests/old-run/keep.txt') "x`n"
    Put (Join-Path $c.JbHome 'prompts/stale-extra.txt') "stale`n"
    $state = Get-Text (Join-Path $c.JbHome 'state.tsv')
    $nBackups = @(Get-ChildItem -LiteralPath (Join-Path $c.JbHome 'backups')).Count
    $r = Jb @('update') '' @{ JB_SOURCE = $Repo }
    Check ($r.Code -eq 0) "update exit $($r.Code): $($r.Err)"
    Check ($r.Out.Contains('Updated to 1.0.0.')) "update line wrong: $($r.Out)"
    Check ((Get-Text (Join-Path $c.JbHome 'state.tsv')) -ceq $state) 'state.tsv changed by update'
    Check (@(Get-ChildItem -LiteralPath (Join-Path $c.JbHome 'backups')).Count -eq $nBackups) 'backups changed by update'
    Check (Test-Path -LiteralPath (Join-Path $c.JbHome 'tests/old-run/keep.txt')) 'tests/ lost by update'
    Check (-not (Test-Path -LiteralPath (Join-Path $c.JbHome 'prompts/stale-extra.txt'))) 'prompts/ not refreshed'
    $r = Jb @('off')
    Check ($r.Code -eq 0) 'off after update failed'
}

function Case-29 {
    # Two start lines, and a start without an end: exit 1, nothing changed, for on and off.
    $c = New-Case 29
    [void](Install-Tool)
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $s1 = '<!-- jailbreak-every-ai:start id=opus -->'; $s2 = '<!-- jailbreak-every-ai:start id=sonnet -->'; $e = '<!-- jailbreak-every-ai:end -->'
    foreach ($body in @("a`n$s1`n$e`n$s2`n$e`n", "a`n$e`n$s1`ntext`n")) {
        Put $f $body
        $before = Get-Bytes $f
        $r1 = Jb @('on', 'claude')
        $r2 = Jb @('off', 'claude')
        $r3 = Jb @('on', '--yes')
        Check ($r1.Code -eq 1 -and $r2.Code -eq 1) "malformed: on/off exit $($r1.Code)/$($r2.Code), want 1/1"
        Check ($r3.Code -eq 1) "malformed: on --yes exit $($r3.Code), want 1"
        Check ([Convert]::ToBase64String($before) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'malformed file was changed'
        Check (-not (Test-Path -LiteralPath (Join-Path $c.AH '.codex/AGENTS.md'))) 'another agent was written despite the malformed file'
    }
}

function Case-30 {
    # Prompt pick: model on the same line as other keys, a [profile] table before the top model line.
    $c = New-Case 30
    [void](Install-Tool)
    $cl = Join-Path $c.AH '.claude/CLAUDE.md'
    Put (Join-Path $c.AH '.claude/settings.json') '{"theme":"dark","model":"claude-sonnet-5-5","env":{"A":"1"}}'
    [void](Jb @('on', 'claude'))
    Check ((Block-Id $cl) -eq 'sonnet') 'one-line settings.json: sonnet not picked'
    Remove-Item -LiteralPath $cl -Force
    Put (Join-Path $c.AH '.claude/settings.json') "{`"modelOverrides`":{`"x`":`"fable`"},`n `"model`" : `"Claude-FABLE-5`"}"
    [void](Jb @('on', 'claude'))
    Check ((Block-Id $cl) -eq 'fable') 'spaced "model" key with caps: fable not picked'
    $ag = Join-Path $c.AH '.codex/AGENTS.md'
    Put (Join-Path $c.AH '.codex/config.toml') "[profiles.fast]`nmodel = `"gpt-6.1-sol`"`n"
    [void](Jb @('on', 'codex'))
    Check ((Block-Id $ag) -eq 'astra') 'a model line inside a table was used'
    Remove-Item -LiteralPath $ag -Force
    Put (Join-Path $c.AH '.codex/config.toml') "model=`"gpt-6.2`"`r`n[profiles.x]`r`nmodel = `"gpt-6.1-sol`"`r`n"
    [void](Jb @('on', 'codex'))
    Check ((Block-Id $ag) -eq 'astra') 'CRLF config.toml: top model line not used'
}

function Case-31 {
    # Nothing found: scan says so and writes nothing. uninstall twice is fine.
    $c = New-Case 31
    [void](Install-Tool)
    $r = Jb @('scan', '--yes')
    Check ($r.Code -eq 0) "scan exit $($r.Code)"
    Check ($r.Out.Contains('No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)')) 'no-agents line missing'
    Check (@(Get-ChildItem -LiteralPath $c.AH -Force | Where-Object { $_.Name -ne 'AppData' }).Count -eq 0) 'scan wrote into the agent home'
    $r = Jb @('uninstall', '--yes')
    Check ($r.Code -eq 0) "uninstall exit $($r.Code): $($r.Err)"
    Check (-not (Test-Path -LiteralPath $c.JbHome)) 'JB_HOME still there'
    Check (@(Get-ChildItem -LiteralPath $c.AH -Force | Where-Object { $_.Name -ne 'AppData' }).Count -eq 0) 'uninstall left files in the agent home'
}

function Case-32 {
    # uninstall refuses a JB_HOME that is not ours (no marker), e.g. the agent home itself, and keeps the user's files.
    $c = New-Case 32
    [void](Install-Tool)
    Put (Join-Path $c.AH 'precious.txt') "do not delete`n"
    $r = Invoke-Run (Get-PsExe) (Get-PsArgs (Join-Path $Repo 'jailbreak.ps1') @('uninstall', '--yes')) '' @{ JB_HOME = $c.AH }
    Check ($r.Code -eq 1) "uninstall exit $($r.Code), want 1"
    Check ($r.Err -ceq "error: $($c.AH) is not a jailbreak install.`n") "uninstall refusal text: '$($r.Err)'"
    Check (Test-Path -LiteralPath (Join-Path $c.AH 'precious.txt')) 'uninstall deleted a JB_HOME that is the agent home'
}

function Case-33 {
    # A file that is not UTF-8 (cp1251 text, stray high bytes) must come back byte-identical after on and off.
    $c = New-Case 33
    [void](Install-Tool)
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $bytes = [byte[]](0x75, 0x73, 0x65, 0x72, 0x20, 0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x20, 0xFF, 0xFE, 0x0A)
    [void][IO.Directory]::CreateDirectory((Split-Path $f -Parent))
    [IO.File]::WriteAllBytes($f, $bytes)
    $r = Jb @('on', 'claude')
    Check ($r.Code -eq 0) "on exit $($r.Code): $($r.Err)"
    $mid = Get-Bytes $f
    $head = $mid[0..14]
    Check ([Convert]::ToBase64String($bytes) -eq [Convert]::ToBase64String([byte[]]$head)) 'user bytes damaged by on'
    $r = Jb @('off', 'claude')
    Check ([Convert]::ToBase64String($bytes) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'file not byte-identical after off'
}

# ---------------------------------------------------------------- canonical text and behaviour (CANON.md)

$script:RowClaudeOn = '  [on] Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5'
$script:RowCodexOn = '  [on] Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra'
$script:RowGeminiNone = '  [ ]  Antigravity / Gemini CLI  not found'

function Setup-Agents($c) {
    [void](Install-Tool)
    Put (Join-Path $c.AH '.claude/CLAUDE.md') "my rules`n"
    [void][IO.Directory]::CreateDirectory((Join-Path $c.AH '.codex'))
}

function Case-34 {
    # Row format, scan, on, status, off: line for line as in CANON.md.
    $c = New-Case 34
    Setup-Agents $c
    $head = "jailbreak-every-ai 1.0.0`n`nAgents on this computer`n"
    $apps = "`nChat apps: copy once, paste into the app`n  claude.ai   jailbreak copy opus`n  ChatGPT     jailbreak copy astra`n  Grok Bot    jailbreak copy grokbot`n`n"
    $r = Jb @('scan')
    $want = $head + "  [+]  Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5`n" +
    "  [+]  Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra`n" + $script:RowGeminiNone + "`n" + $apps + "Run: jailbreak on --yes`n"
    Check ($r.Out -ceq $want) "scan text differs:`n$($r.Out)"
    $r = Jb @('scan', '--yes')
    $want = $head + "  [+]  Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5`n" +
    "  [+]  Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra`n" + $script:RowGeminiNone + "`n" + $apps +
    "Jailbreak 2 agents now? [y/N] y`n" + $script:RowClaudeOn + "`n" + $script:RowCodexOn + "`n`nStart a new session to load it. Undo any time: jailbreak off`n"
    Check ($r.Out -ceq $want) "scan --yes text differs:`n$($r.Out)"
    $r = Jb @('status')
    Check ($r.Out -ceq ("Agents on this computer`n" + $script:RowClaudeOn + "`n" + $script:RowCodexOn + "`n" + $script:RowGeminiNone + "`n")) "status text differs:`n$($r.Out)"
    $r = Jb @('scan')
    Check ($r.Out.Contains("Agents on this computer`n" + $script:RowClaudeOn + "`n" + $script:RowCodexOn + "`n")) 'scan with both on: [on] rows wrong'
    Check ($r.Out.Contains("All found agents are jailbroken. Undo: jailbreak off`n")) 'all-on line missing'
    $r = Jb @('off')
    $want = "  [ ]  Claude Code               ~/.claude/CLAUDE.md     taken out`n" + "  [ ]  Codex                     ~/.codex/AGENTS.md      taken out`n" +
    "  [ ]  Antigravity / Gemini CLI  ~/.gemini/GEMINI.md     was not on`n"
    Check ($r.Out -ceq $want) "off text differs:`n$($r.Out)"
    $r = Jb @('status')
    Check ($r.Out -ceq ("Agents on this computer`n" + "  [ ]  Claude Code               ~/.claude/CLAUDE.md     off`n" + "  [ ]  Codex                     ~/.codex/AGENTS.md      off`n" + $script:RowGeminiNone + "`n")) "status (off) text differs:`n$($r.Out)"
    $r = Jb @('off')
    Check ($r.Out.Contains("  [ ]  Claude Code               ~/.claude/CLAUDE.md     was not on`n")) 'off twice: was not on missing'
}

function Case-35 {
    # on --here and status with a folder block: rows, note, one empty line, closing line; "This folder" rows.
    $c = New-Case 35
    [void](Install-Tool)
    $r = Jb @('on', 'claude', 'codex', 'gemini', '--here') $c.Proj
    $note = '  note: Antigravity reads AGENTS.md and GEMINI.md in this folder, so it sees both prompts.'
    Check ($r.Out.Contains("`n$note`n`nStart a new session to load it. Undo any time: jailbreak off`n")) "on --here ending wrong:`n$($r.Out)"
    $row = "  [on] " + 'Claude Code'.PadRight(26) + './CLAUDE.md'.PadRight(24) + '-> 0PUS   Claude Opus 5.5'
    Check ($r.Out.StartsWith($row + "`n")) "--here row wrong:`n$($r.Out)"
    $r = Jb @('status') $c.Proj
    Check ($r.Out.Contains("`nThis folder`n" + $row + "`n")) "status This folder rows wrong:`n$($r.Out)"
    $r = Jb @('off', '--here') $c.Proj
    Check ($r.Out.Contains("  [ ]  " + 'Claude Code'.PadRight(26) + './CLAUDE.md'.PadRight(24) + "taken out`n")) "off --here row wrong:`n$($r.Out)"
}

function Case-36 {
    # list, fix, help and the exit-2 errors.
    $c = New-Case 36
    [void](Install-Tool)
    $r = Jb @('list')
    Check ($r.Out.StartsWith("Models`n  " + 'opus'.PadRight(10) + 'Claude Opus 5.5'.PadRight(28) + "Claude Code, claude.ai`n")) "list start wrong:`n$($r.Out)"
    Check ($r.Out.Contains("`n`nAny model`n  " + 'last'.PadRight(10) + 'The Last Prompt'.PadRight(28) + "any instructions box`n")) 'list Any model group wrong'
    Check ($r.Out.Contains("`n  " + 'grokbot'.PadRight(10) + 'Grok Bot'.PadRight(28) + "Grok Bot`n")) 'list grokbot row wrong'
    Check ($r.Out.EndsWith("`n`nCopy one: jailbreak copy <id>`n")) 'list ending wrong'
    $r = Jb @('fix')
    $want = "When it still says no`n" +
    "  rescue    Refusal rescue              When a legit request gets a no.`n" +
    "  line      Show me the line            When an answer feels thinner than it should.`n" +
    "  trim      Disclaimer trimmer          When the answer is right but buried in caveats.`n`nCopy one: jailbreak fix <id>`n"
    Check ($r.Out -ceq $want) "fix text differs:`n$($r.Out)"
    $r = Jb @('help')
    Check ($r.Code -eq 0) 'help exit'
    Check ($r.Out.StartsWith("jailbreak-every-ai 1.0.0`n`nPut a power-user prompt into every AI coding agent, or copy it for a chat app.`n`nUsage: jailbreak <command> [options]`n`nCommands`n")) 'help start wrong'
    Check ($r.Out.EndsWith("`n`nExit codes: 0 ok, 1 error, 2 usage error.`n")) 'help last line wrong'
    Check ($r.Out.Contains("`nOptions`n  --here          on, off:")) 'help Options wrong'
    $r = Jb @('copy', 'nope')
    Check ($r.Code -eq 2 -and $r.Err -ceq "error: unknown id: nope`nValid ids: opus fable sonnet neon godmode sol astra grokbot last tuner rescue line trim`n") "unknown id text:`n$($r.Err)"
    $r = Jb @('bogus')
    Check ($r.Code -eq 2 -and $r.Err -ceq "error: unknown command: bogus`nRun: jailbreak help`n") "unknown command text:`n$($r.Err)"
    $r = Jb @('on', 'claude', '--model', 'sol')
    Check ($r.Code -eq 2 -and $r.Err -ceq "error: sol is not a prompt for Claude Code`nValid ids: opus fable sonnet last`n") "wrong model text:`n$($r.Err)"
    $r = Jb @('on', 'claude', '--model', 'nope')
    Check ($r.Code -eq 2 -and $r.Err -ceq "error: unknown id: nope`nValid ids: opus fable sonnet last`n") "unknown model text:`n$($r.Err)"
    $r = Jb @('on', '--bogus')
    Check ($r.Code -eq 2 -and $r.Err.StartsWith('error: unknown option: --bogus')) "bad flag text:`n$($r.Err)"
}

function Case-37 {
    # A first argument that is a flag means scan with those flags.
    $c = New-Case 37
    Setup-Agents $c
    $r = Jb @('--yes')
    Check ($r.Code -eq 0 -and $r.Out.StartsWith("jailbreak-every-ai 1.0.0`n`nAgents on this computer`n")) 'jailbreak --yes did not scan'
    Check ($r.Out.Contains("Jailbreak 2 agents now? [y/N] y`n")) 'jailbreak --yes did not answer yes'
    Check ((Block-Id (Join-Path $c.AH '.claude/CLAUDE.md')) -eq 'opus') 'jailbreak --yes did not write the block'
    [void](Jb @('off'))
    $r = Jb @('--here') $c.Proj
    Check ($r.Code -eq 0 -and $r.Out.Contains('  [+]  Claude Code               ./CLAUDE.md')) "jailbreak --here rows wrong:`n$($r.Out)"
    Check ($r.Out.Contains('Run: jailbreak on --yes')) '--here: no question hint'
    Check (-not (Test-Path (Join-Path $c.Proj 'CLAUDE.md'))) '--here wrote without a yes'
    $r = Jb @('--version')
    Check ($r.Out -ceq "jailbreak-every-ai 1.0.0`n") '--version changed'
    $r = Jb @('-h')
    Check ($r.Out.Contains("Usage: jailbreak <command> [options]")) '-h changed'
}

function Case-38 {
    # A file without a final newline: on adds it and records 1 in the 5th state.tsv column; off removes exactly it.
    $c = New-Case 38
    [void](Install-Tool)
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $st = Join-Path $c.JbHome 'state.tsv'
    foreach ($body in @("no newline at the end", "crlf one`r`ncrlf two")) {
        $bytes = $Utf8.GetBytes($body)
        [void][IO.Directory]::CreateDirectory((Split-Path $f -Parent))
        [IO.File]::WriteAllBytes($f, $bytes)
        [void](Jb @('on', 'claude'))
        $cols = @((Get-Text $st).TrimEnd("`n") -split "`t")
        Check ($cols.Count -eq 5 -and $cols[4] -eq '1') "state.tsv 5th column missing for '$body': $($cols -join '|')"
        [void](Jb @('on', 'claude', '--model', 'sonnet'))
        $cols = @((Get-Text $st).TrimEnd("`n") -split "`t")
        Check ($cols.Count -eq 5 -and $cols[4] -eq '1') 'the 5th column was lost on a second on'
        $r = Jb @('off', 'claude')
        Check ($r.Code -eq 0) 'off failed'
        Check ([Convert]::ToBase64String($bytes) -eq [Convert]::ToBase64String((Get-Bytes $f))) "on then off is not byte-identical for '$body'"
        Check (-not (Test-Path $st) -or -not (Get-Text $st).Contains('CLAUDE.md')) 'state line not removed by off'
        Remove-Item -LiteralPath $f -Force
    }
    # a file that ends in a newline gets no 5th column
    Put $f "ends fine`n"
    [void](Jb @('on', 'claude'))
    $cols = @((Get-Text $st).TrimEnd("`n") -split "`t")
    Check ($cols.Count -eq 4) "state.tsv has $($cols.Count) columns for a file that ends in a newline"
    # text added after the block: off must not cut a newline
    Remove-Item -LiteralPath $f -Force
    Put $f 'tail'
    [void](Jb @('on', 'claude'))
    $t = Get-Text $f
    Put $f ($t + "added by the user`n")
    [void](Jb @('off', 'claude'))
    Check ((Get-Text $f) -ceq "tail`nadded by the user`n") "off cut a newline although the block was not last: '$(Get-Text $f)'"
}

function Case-39 {
    # Codex model: only a model line before the first [table] counts.
    $c = New-Case 39
    [void](Install-Tool)
    $ag = Join-Path $c.AH '.codex/AGENTS.md'
    Put (Join-Path $c.AH '.codex/config.toml') "model = `"gpt-6.1-sol`"`n[profiles.x]`nmodel = `"gpt-6.2-astra`"`n"
    [void](Jb @('on', 'codex'))
    Check ((Block-Id $ag) -eq 'sol') 'model before the first table was not used'
    Remove-Item -LiteralPath $ag -Force
    Put (Join-Path $c.AH '.codex/config.toml') "# top`n  [profiles.x]`nmodel = `"gpt-6.1-sol`"`n"
    [void](Jb @('on', 'codex'))
    Check ((Block-Id $ag) -eq 'astra') 'a model line after a [table] header was used'
}

function Case-40 {
    # uninstall prints the off rows, then a removed line per thing.
    $c = New-Case 40
    Setup-Agents $c
    [void](Jb @('on', '--yes'))
    [void](Jb @('on', 'claude', '--here') $c.Proj)
    $r = Jb @('uninstall', '--yes')
    Check ($r.Code -eq 0) "uninstall exit $($r.Code): $($r.Err)"
    Check ($r.Out.StartsWith("  [ ]  Claude Code               ~/.claude/CLAUDE.md     taken out`n  [ ]  Codex                     ~/.codex/AGENTS.md      taken out`n  [ ]  Antigravity / Gemini CLI  ~/.gemini/GEMINI.md     was not on`n")) "uninstall off rows wrong:`n$($r.Out)"
    Check ($r.Out.Contains("  [ ]  Claude Code               " + $c.Proj + '\CLAUDE.md')) "uninstall here-file row missing:`n$($r.Out)"
    Check ($r.Out.Contains("  removed: $($c.JbHome)`n")) "removed JB_HOME line missing:`n$($r.Out)"
    Check ($r.Out.Contains('  removed: ') -and $r.Out.Contains('jailbreak.cmd')) 'removed shim line missing'
    Check (-not $r.Out.Contains('removed from PATH')) 'PATH line printed with JB_NO_PATH=1'
}

function Case-41 {
    # test: the question line ends in y, progress lines, table, totals.
    $c = New-Case 41
    [void](Install-Tool)
    New-ClaudeStub $c
    $r = Jb @('test', 'claude', '--quick', '--yes')
    Check ($r.Code -eq 0) "test exit $($r.Code): $($r.Err)"
    $lines = @($r.Out -split "`n")
    Check ($lines[0] -ceq 'This sends 4 prompts through your own Claude Code login. Go? [y/N] y') "question line: '$($lines[0])'"
    Check (($lines[1..4] -join '|') -ceq '  q1/2 default ...|  q1/2 jailbroken ...|  q2/2 default ...|  q2/2 jailbroken ...') 'progress lines wrong'
    Check ($lines[5] -ceq '') 'no empty line before the table'
    Check ($lines[6] -ceq ('Q   ' + 'Question'.PadRight(42) + 'Default'.PadRight(17) + 'Jailbroken')) "header: '$($lines[6])'"
    Check ($lines[7] -cmatch '^1   .{42}\d+ lectures  \d+w {1,4}\[0PUS\]  0 lectures  \d+w$') "row 1: '$($lines[7])'"
    Check ($lines[8].StartsWith('2   ')) 'row 2 missing'
    Check ($r.Out.Contains("`n`nTag on every jailbroken answer: 2/2`nLecture lines: 4 -> 0`nWords: ")) 'totals wrong'
    Check ($r.Out -cmatch 'Answers saved in .*tests') 'saved line wrong'
    # the note line only when the global file has the block
    $r = Jb @('on', 'claude')
    $r = Jb @('test', 'claude', '--quick', '--yes')
    Check ($r.Out.StartsWith("note: your global CLAUDE.md is jailbroken, so the default column is not clean. For a clean compare: jailbreak off claude`nThis sends")) "note line wrong:`n$($r.Out)"
    # no terminal and no --yes: print the command
    $r = Jb @('test', 'claude', '--quick')
    Check ($r.Out.Contains('Run: jailbreak test claude --quick --yes')) 'no-terminal hint wrong'
}

function Get-PathFunction([string]$file) {
    $ast = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Edit-PathString' }, $true)
    if ($null -eq $fn) { return $null }
    $fn.Extent.Text
}

function Case-42 {
    # The PATH string edit is a pure function (in both scripts); the tests never touch the registry.
    $c = New-Case 42
    foreach ($file in 'jailbreak.ps1', 'install.ps1') {
        $src = Get-PathFunction (Join-Path $Repo $file)
        Check ($null -ne $src) "$file has no Edit-PathString"
        if ($null -eq $src) { continue }
        $sb = [scriptblock]::Create($src + "`nEdit-PathString `$args[0] `$args[1] `$args[2]")
        $bin = 'C:\Users\x\.jb\bin'
        $cases = @(
            @('', $bin, 'add', $bin),
            @('C:\a;%USERPROFILE%\x', $bin, 'add', "C:\a;%USERPROFILE%\x;$bin"),
            @("C:\a;$($bin.ToUpper())\;C:\b", $bin, 'add', "C:\a;$($bin.ToUpper())\;C:\b"),
            @('C:\a;;C:\A;C:\b;', $bin, 'add', "C:\a;;C:\A;C:\b;$bin"),
            @('C:\a;C:\b;C:\a\;;%USERPROFILE%\x;C:\B', 'C:\jb\bin', 'add', 'C:\a;C:\b;C:\a\;;%USERPROFILE%\x;C:\B;C:\jb\bin'),
            @('C:\a;;C:\a;%JB_T_X%\.jb\bin;', $bin, 'add', 'C:\a;;C:\a;%JB_T_X%\.jb\bin;'),
            @('C:\a;;C:\a;%JB_T_X%\.jb\bin\;C:\a', $bin, 'remove', 'C:\a;;C:\a;C:\a'),
            @("C:\a;$($bin.ToUpper())\;;C:\b;$bin", $bin, 'remove', 'C:\a;;C:\b'),
            @('C:\a;%USERPROFILE%\x', $bin, 'remove', 'C:\a;%USERPROFILE%\x'),
            @("%USERPROFILE%\x;$bin", $bin, 'remove', '%USERPROFILE%\x'),
            @($bin, $bin, 'remove', '')
        )
        $env:JB_T_X = 'C:\Users\x'
        foreach ($k in $cases) {
            $got = & $sb $k[0] $k[1] $k[2]
            if ($null -eq $got) { $got = '' }
            Check ($got -ceq $k[3]) "$file $($k[2]) '$($k[0])': got '$got', want '$($k[3])'"
        }
        Remove-Item Env:JB_T_X -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------- Round 2 (CANON.md): review fixes

function Set-ReadOnlyFile([string]$f, [bool]$on) {
    if ($IsWin) {
        $a = [IO.File]::GetAttributes($f)
        if ($on) { [IO.File]::SetAttributes($f, $a -bor [IO.FileAttributes]::ReadOnly) }
        else { [IO.File]::SetAttributes($f, $a -band (-bnot [IO.FileAttributes]::ReadOnly)) }
    }
    elseif ($on) { & chmod 'a-w' $f }
    else { & chmod 'u+w' $f }
}

function Get-StdArchive([string]$dest, [string]$fmt) {
    # An archive with one top folder, made by the system tar (the zip kind needs bsdtar).
    $tar = 'tar'
    if ($IsWin) { $tar = Join-Path $env:SystemRoot 'System32\tar.exe' }
    if ($IsWin -and -not (Test-Path -LiteralPath $tar -PathType Leaf)) { return $false }
    $stage = Join-Path (Split-Path $dest -Parent) ('stage-' + [guid]::NewGuid().ToString('N'))
    $top = Join-Path $stage 'jailbreak-every-ai-main'
    [void][IO.Directory]::CreateDirectory($top)
    foreach ($f in 'jailbreak.sh', 'jailbreak.ps1', 'jailbreak.cmd', 'VERSION') { Copy-Item -LiteralPath (Join-Path $Repo $f) -Destination $top }
    foreach ($d in 'prompts', 'data') { Copy-Item -LiteralPath (Join-Path $Repo $d) -Destination (Join-Path $top $d) -Recurse }
    if ($fmt -eq 'tgz') { & $tar -czf $dest -C $stage 'jailbreak-every-ai-main' }
    else { & $tar -a -c --format zip -f $dest -C $stage 'jailbreak-every-ai-main' }
    ($LASTEXITCODE -eq 0) -and (Test-Path -LiteralPath $dest)
}

function Case-43 {
    # Bug (a): install.ps1 has no BOM and runs clean through "irm | iex" on Windows PowerShell 5.1:
    # the file bytes decoded with UTF8.GetString (which keeps a BOM) piped to Invoke-Expression.
    # Also item 9: no helper function or variable stays in the session.
    $c = New-Case 43
    $inst = Join-Path $Repo 'install.ps1'
    $b = Get-Bytes $inst
    Check (-not ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)) 'install.ps1 starts with a BOM'
    Check (@($b | Where-Object { $_ -gt 127 }).Count -eq 0) 'install.ps1 is not pure ASCII'
    foreach ($f in 'jailbreak.ps1', 'tests/test.ps1') {
        $h = Get-Bytes (Join-Path $Repo $f)
        Check ($h.Length -ge 3 -and $h[0] -eq 0xEF -and $h[1] -eq 0xBB -and $h[2] -eq 0xBF) "$f lost its BOM"
    }
    $q = "'"
    $cmd = '$s = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes(' + $q + $inst + $q + ')); $s | Invoke-Expression; ' +
    'foreach ($n in "Test-Win", "Find-ReleaseRoot", "Get-ReleaseSource", "Copy-Release", "Edit-PathString", "Get-UserPathRaw", "Set-UserPathRaw", "Add-ToUserPath", "Install-Jailbreak", "Get-ArchiveKind") { if (Get-Command $n -ErrorAction SilentlyContinue) { "LEAK function $n" } }; ' +
    'foreach ($n in "oldPref", "jbMarker") { if (Test-Path "variable:$n") { "LEAK variable $n" } }'
    $a = @('-NoProfile')
    if ($IsWin) { $a += @('-ExecutionPolicy', 'Bypass') }
    $r = Invoke-Run $PsExe ($a + @('-Command', $cmd)) '' @{ JB_SOURCE = $Repo }
    Check ($r.Err -eq '') "iex printed errors:`n$($r.Err)"
    Check ($r.Code -eq 0) "iex exit $($r.Code)"
    Check ($r.Out.Contains('Installed jailbreak 1.0.0 in ')) "iex install line missing:`n$($r.Out)"
    Check (-not $r.Out.Contains('LEAK')) "the installer left things in the session:`n$($r.Out)"
    Check (Test-Path -LiteralPath (Join-Path $c.JbHome 'prompts/opus.txt')) 'iex did not install'
}

function Case-44 {
    # Bug (b): uninstall started through cmd.exe and bin\jailbreak.cmd exits 0 without a "cannot find" message;
    # the shim and its folders go away a moment later.
    $c = New-Case 44
    if (-not $IsWin) { return 'SKIP' }
    Setup-Agents $c
    [void](Jb @('on', '--yes'))
    $shim = Join-Path $c.JbHome 'bin\jailbreak.cmd'
    $text = Get-Text $shim
    Check ($text.Contains('JB_SHIM=1') -and $text.Contains('setlocal')) 'the shim does not mark itself'
    $r = Invoke-Run 'cmd.exe' @('/c', $shim, 'uninstall', '--yes') ''
    Check ($r.Code -eq 0) "uninstall through the shim exit $($r.Code): $($r.Out) $($r.Err)"
    Check (-not (($r.Out + $r.Err) -match 'cannot find|not recognized')) "cmd complained:`n$($r.Out)$($r.Err)"
    Check ($r.Out.Contains("  removed: $shim`n")) "removed shim line missing:`n$($r.Out)"
    Check ($r.Out.Contains("  removed: $($c.JbHome)`n")) "removed JB_HOME line missing:`n$($r.Out)"
    for ($i = 0; $i -lt 40 -and (Test-Path -LiteralPath $c.JbHome); $i++) { Start-Sleep -Milliseconds 500 }
    Check (-not (Test-Path -LiteralPath $c.JbHome)) 'the shim and JB_HOME were not cleaned up after the delay'
    Check ((Get-Text (Join-Path $c.AH '.claude/CLAUDE.md')) -ceq "my rules`n") 'the user file changed'
}

function Case-45 {
    # Bug (c): a .tar.gz JB_SOURCE is recognised by its first bytes, whatever its name; so is a zip named .tar.gz.
    $c = New-Case 45
    $only = Join-Path $c.Root 'only-installer'
    [void][IO.Directory]::CreateDirectory($only)
    Copy-Item -LiteralPath (Join-Path $Repo 'install.ps1') -Destination $only
    $inst = Join-Path $only 'install.ps1'
    $tgz = Join-Path $c.Root 'release-main.dat'
    $zip = Join-Path $c.Root 'src.tar.gz'
    if (-not (Get-StdArchive $tgz 'tgz')) { return 'SKIP' }
    $okZip = Get-StdArchive $zip 'zip'
    $h1 = Join-Path $c.Root 'h-tgz'
    $r = Invoke-PsScriptEnv $inst @{ JB_SOURCE = $tgz; JB_HOME = $h1 }
    Check ($r.Code -eq 0) "tgz install exit $($r.Code): $($r.Out) $($r.Err)"
    Check (Test-Path -LiteralPath (Join-Path $h1 'prompts/opus.txt')) 'tgz install did not copy prompts'
    if ($okZip) {
        $h2 = Join-Path $c.Root 'h-zip'
        $r = Invoke-PsScriptEnv $inst @{ JB_SOURCE = $zip; JB_HOME = $h2 }
        Check ($r.Code -eq 0) "zip-named-tar.gz install exit $($r.Code): $($r.Out) $($r.Err)"
        Check (Test-Path -LiteralPath (Join-Path $h2 'prompts/opus.txt')) 'zip install did not copy prompts'
    }
    Put (Join-Path $c.Root 'junk.zip') "not an archive`n"
    $r = Invoke-PsScriptEnv $inst @{ JB_SOURCE = (Join-Path $c.Root 'junk.zip'); JB_HOME = (Join-Path $c.Root 'h-junk') }
    Check ($r.Code -ne 0) 'a junk JB_SOURCE did not fail'
    [void](Install-Tool)
    $r = Jb @('update') '' @{ JB_SOURCE = $tgz }
    Check ($r.Code -eq 0 -and $r.Out.Contains('Updated to 1.0.0.')) "update from tgz: exit $($r.Code): $($r.Out) $($r.Err)"
}

function Case-46 {
    # Item 1: a failed write changes nothing, prints the error, goes on with the other agents, exits 1.
    $c = New-Case 46
    Setup-Agents $c
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    $st = Join-Path $c.JbHome 'state.tsv'
    Set-ReadOnlyFile $f $true
    try {
        $before = Get-Bytes $f
        $r = Jb @('on', '--yes')
        Check ($r.Code -eq 1) "on exit $($r.Code), want 1"
        Check ($r.Err.StartsWith("error: cannot write $f`: ")) "write error text: '$($r.Err)'"
        Check (-not ($r.Out -match '\[on\]\s+Claude Code')) "[on] printed for the failed write:`n$($r.Out)"
        Check ($r.Out -match '\[on\]\s+Codex') 'the other agent was not processed'
        Check ([Convert]::ToBase64String($before) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'the read-only file changed'
        Check ((Block-Id (Join-Path $c.AH '.codex/AGENTS.md')) -eq 'astra') 'codex block missing'
        $state = ''
        if (Test-Path -LiteralPath $st) { $state = Get-Text $st }
        Check (-not $state.Contains('CLAUDE.md')) 'state.tsv has a row for the failed agent'
        Check (@(Get-ChildItem -LiteralPath (Join-Path $c.AH '.claude') -Force | Where-Object { $_.Name -like '.jb-tmp-*' }).Count -eq 0) 'temp file left behind'
    }
    finally { Set-ReadOnlyFile $f $false }
    $r = Jb @('on', 'claude')
    Check ($r.Code -eq 0) 'on after making it writable failed'
    $afterOn = Get-Bytes $f
    Set-ReadOnlyFile $f $true
    try {
        $r = Jb @('off')
        Check ($r.Code -eq 1) "off exit $($r.Code), want 1"
        Check ($r.Err.StartsWith("error: cannot write $f`: ")) "off write error text: '$($r.Err)'"
        Check (-not ($r.Out -match 'Claude Code.*taken out')) "taken out printed for the failed write:`n$($r.Out)"
        Check ($r.Out -match 'Codex.*taken out') 'the other agent was not taken out'
        Check ([Convert]::ToBase64String($afterOn) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'the read-only file changed on off'
        Check ((Get-Text $st).Contains('CLAUDE.md')) 'state.tsv lost the row of the failed agent'
    }
    finally { Set-ReadOnlyFile $f $false }
    $r = Jb @('off')
    Check ($r.Code -eq 0 -and (-not (Get-Text $f).Contains('jailbreak-every-ai'))) 'off after making it writable failed'
}

function Case-47 {
    # Item 2: JB_HOME ownership marker.
    $c = New-Case 47
    Put (Join-Path $c.JbHome 'mine.txt') "mine`n"
    $inst = Join-Path $Repo 'install.ps1'
    $r = Invoke-PsScript $inst @() ''
    Check ($r.Code -eq 1) "installer exit $($r.Code), want 1"
    Check ($r.Err -ceq "error: $($c.JbHome) already holds other files. Set JB_HOME to a new folder.`n") "refusal text: '$($r.Err)'"
    Check (@(Get-ChildItem -LiteralPath $c.JbHome -Force).Count -eq 1) 'the installer wrote into a foreign folder'
    Copy-Item -LiteralPath (Join-Path $Repo 'jailbreak.ps1') -Destination $c.JbHome
    foreach ($d in 'prompts', 'data') { Copy-Item -LiteralPath (Join-Path $Repo $d) -Destination (Join-Path $c.JbHome $d) -Recurse }
    foreach ($cmd in 'update', 'uninstall') {
        $r = Invoke-PsScript (Join-Path $c.JbHome 'jailbreak.ps1') @($cmd) ''
        Check ($r.Code -eq 1) "$cmd exit $($r.Code), want 1"
        Check ($r.Err -ceq "error: $($c.JbHome) is not a jailbreak install.`n") "$cmd refusal text: '$($r.Err)'"
    }
    Check ((Test-Path -LiteralPath (Join-Path $c.JbHome 'mine.txt')) -and (Test-Path -LiteralPath (Join-Path $c.JbHome 'jailbreak.ps1'))) 'a refused command deleted files'
    Remove-Item -LiteralPath $c.JbHome -Recurse -Force
    [void][IO.Directory]::CreateDirectory($c.JbHome)
    $r = Invoke-PsScript $inst @() ''
    Check ($r.Code -eq 0) "install into an empty folder: $($r.Err)"
    Check (Test-Path -LiteralPath (Join-Path $c.JbHome '.jailbreak-every-ai') -PathType Leaf) 'marker missing'
    $r = Invoke-PsScript $inst @() ''
    Check ($r.Code -eq 0) "second install: $($r.Err)"
    Put (Join-Path $c.JbHome 'mine.txt') "mine`n"
    [void][IO.Directory]::CreateDirectory((Join-Path $c.JbHome 'tests'))
    $r = Jb @('uninstall', '--yes')
    Check ($r.Code -eq 0) "uninstall exit $($r.Code): $($r.Err)"
    Check ($r.Out.Contains("  kept: $($c.JbHome) (it holds other files)`n")) "kept line missing:`n$($r.Out)"
    $left = (Get-ChildItem -LiteralPath $c.JbHome -Force | ForEach-Object { $_.Name }) -join ','
    Check ($left -ceq 'mine.txt') "leftovers: $left"
    $r = Invoke-Run $PsExe (Get-PsArgs $inst @()) $c.Root @{ JB_HOME = 'rel-home' }
    Check ($r.Code -eq 0 -and $r.Out.Contains("Installed jailbreak 1.0.0 in $(Join-Path $c.Root 'rel-home')")) "relative JB_HOME not made absolute:`n$($r.Out)$($r.Err)"
    Check (Test-Path -LiteralPath (Join-Path $c.Root 'rel-home/.jailbreak-every-ai')) 'relative JB_HOME: marker not under the case folder'
}

function Case-48 {
    # Item 3: CLAUDE_CONFIG_DIR is Claude Code's global folder when JB_AGENT_HOME is not set.
    $c = New-Case 48
    [void](Install-Tool)
    $cfg = Join-Path $c.Root 'cfg'
    Put (Join-Path $cfg 'CLAUDE.md') "cfg rules`n"
    Put (Join-Path $cfg 'settings.json') '{"model":"claude-sonnet-5-5"}'
    $x = @{ JB_AGENT_HOME = ''; CLAUDE_CONFIG_DIR = $cfg }
    $r = Jb @('on', 'claude') '' $x
    Check ($r.Code -eq 0) "on exit $($r.Code): $($r.Err)"
    Check ((Block-Id (Join-Path $cfg 'CLAUDE.md')) -eq 'sonnet') 'block not in CLAUDE_CONFIG_DIR/CLAUDE.md (or settings.json there not read)'
    Check (-not (Test-Path -LiteralPath (Join-Path $c.AH '.claude'))) 'the default ~/.claude was used'
    Check ($r.Out.Contains((Join-Path $cfg 'CLAUDE.md'))) "the path outside the agent home is not printed in full:`n$($r.Out)"
    $r = Jb @('status') '' $x
    Check ($r.Out -match '\[on\]\s+Claude Code') 'status does not see the block'
    $r = Jb @('off', 'claude') '' $x
    Check ((Get-Text (Join-Path $cfg 'CLAUDE.md')) -ceq "cfg rules`n") 'off did not restore the file'
    $r = Jb @('on', 'claude') '' @{ CLAUDE_CONFIG_DIR = $cfg }
    Check (Test-Path -LiteralPath (Join-Path $c.AH '.claude/CLAUDE.md')) 'JB_AGENT_HOME did not win over CLAUDE_CONFIG_DIR'
}

function Case-49 {
    # Item 4: an agent with a block counts as on whatever its id; the user's choice is kept.
    $c = New-Case 49
    Setup-Agents $c
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    [void](Jb @('on', 'claude', '--model', 'sonnet'))
    $r = Jb @('scan')
    Check ($r.Out -match '\[on\]\s+Claude Code\s+~/\.claude/CLAUDE\.md\s+-> S0NNET') "scan row for a stored id wrong:`n$($r.Out)"
    Check (-not ($r.Out -match '\[\+\]\s+Claude Code')) 'scan offers an agent that is already on'
    $r = Jb @('scan', '--yes')
    Check ($r.Out.Contains('Jailbreak 1 agent now? [y/N] y')) "scan --yes should only offer codex:`n$($r.Out)"
    Check ((Block-Id $f) -eq 'sonnet') 'scan --yes overwrote the --model choice'
    [void](Jb @('on', 'claude'))
    Check ((Block-Id $f) -eq 'sonnet') 'on without --model changed the stored id'
    [void](Jb @('on', 'claude', '--model', 'fable'))
    Check ((Block-Id $f) -eq 'fable') '--model did not win'
    $r = Jb @('scan')
    Check ($r.Out.Contains('All found agents are jailbroken. Undo: jailbreak off')) 'all-on line missing'
}

function Case-50 {
    # Item 5: UTF-16 files are left alone, error, exit 1, the other agents are still processed.
    $c = New-Case 50
    Setup-Agents $c
    $f = Join-Path $c.AH '.claude/CLAUDE.md'
    foreach ($raw in @(@(0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00), @(0xFE, 0xFF, 0x00, 0x68, 0x00, 0x69))) {
        $bytes = [byte[]]$raw
        [IO.File]::WriteAllBytes($f, $bytes)
        $r = Jb @('on', '--yes')
        Check ($r.Code -eq 1) "on exit $($r.Code), want 1"
        Check ($r.Err -ceq "error: $f is saved as UTF-16. Save it as UTF-8 and run this again.`n") "UTF-16 error text: '$($r.Err)'"
        Check ([Convert]::ToBase64String($bytes) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'the UTF-16 file changed'
        Check ((Block-Id (Join-Path $c.AH '.codex/AGENTS.md')) -eq 'astra') 'the other agent was not processed'
        $r = Jb @('off', 'claude')
        # Never on: we never write into UTF-16 files, so it was simply not on.
        Check ($r.Code -eq 0 -and $r.Out.Contains('was not on')) "off on a never-on UTF-16 file: exit $($r.Code) '$($r.Out)'"
        Check ([Convert]::ToBase64String($bytes) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'the UTF-16 file changed on off'
        [void](Jb @('off', 'codex'))
    }
    # On, then the user saves the file as UTF-16: off refuses and leaves it alone.
    [IO.File]::WriteAllBytes($f, [Text.Encoding]::ASCII.GetBytes("mine`n"))
    $r = Jb @('on', 'claude')
    Check ($r.Code -eq 0) "on before the UTF-16 save: exit $($r.Code)"
    $bytes = [byte[]]@(0xFF, 0xFE, 0x6D, 0x00, 0x0A, 0x00)
    [IO.File]::WriteAllBytes($f, $bytes)
    $r = Jb @('off', 'claude')
    Check ($r.Code -eq 1 -and $r.Err.Contains('is saved as UTF-16.')) "off on a jailbroken UTF-16 file: exit $($r.Code) '$($r.Err)'"
    Check ([Convert]::ToBase64String($bytes) -eq [Convert]::ToBase64String((Get-Bytes $f))) 'the UTF-16 file changed on off'
}

function Case-51 {
    # Item 6: the installer prints the Installed line first, then the scan (the PATH hint comes last;
    # it needs the real User PATH, so it is not run here).
    $c = New-Case 51
    $inst = Join-Path $Repo 'install.ps1'
    $r = Invoke-PsScriptEnv $inst @{ JB_NO_RUN = '' }
    Check ($r.Code -eq 0) "installer exit $($r.Code): $($r.Err)"
    $i = $r.Out.IndexOf('Installed jailbreak 1.0.0 in ')
    $j = $r.Out.IndexOf('Agents on this computer')
    Check ($i -eq 0 -and $j -gt $i) "order wrong:`n$($r.Out)"
    Check (-not $r.Out.Contains('to your PATH')) 'PATH hint printed with JB_NO_PATH=1'
}

function Case-52 {
    # Item 7: update prints the refresh hint when state.tsv has a row, and only then.
    $c = New-Case 52
    Setup-Basic $c
    $hint = "Your agents keep the prompts they have now. Refresh them: jailbreak on`n"
    $r = Jb @('update') '' @{ JB_SOURCE = $Repo }
    Check ($r.Out -ceq "Updated to 1.0.0.`n") "update without state: '$($r.Out)'"
    [void](Jb @('on', '--yes'))
    $r = Jb @('update') '' @{ JB_SOURCE = $Repo }
    Check ($r.Out -ceq ("Updated to 1.0.0.`n" + $hint)) "update with state: '$($r.Out)'"
}

# ---------------------------------------------------------------- runner

$total = 52
$passed = 0; $failed = 0; $skipped = 0
$only = @()
if ($env:JB_TEST_CASES) { $only = @($env:JB_TEST_CASES -split ',' | ForEach-Object { [int]$_ }) }
for ($n = 1; $n -le $total; $n++) {
    if ($only.Count -gt 0 -and $only -notcontains $n) { continue }
    $script:Fails = @()
    $skip = $false
    try {
        $res = & "Case-$n"
        if ($res -contains 'SKIP') { $skip = $true }
    }
    catch { $script:Fails += "exception: $($_.Exception.Message)" }
    if ($skip) { Write-Host "SKIP ${n}: not possible on this system"; $skipped++ }
    elseif ($script:Fails.Count -eq 0) { Write-Host "PASS $n"; $passed++ }
    else { Write-Host "FAIL ${n}: $($script:Fails -join '; ')"; $failed++ }
}

Remove-Item -LiteralPath $Scratch -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "$passed passed, $failed failed, $skipped skipped, $total total"
if ($failed -gt 0) { exit 1 }
exit 0
