# jailbreak-every-ai installer (Windows PowerShell 5.1 and pwsh 7).
#   irm https://raw.githubusercontent.com/Carm1ne6/jailbreak-every-ai/main/install.ps1 | iex
# Env: JB_HOME (where to install), JB_SOURCE (folder or archive URL), JB_NO_PATH=1, JB_NO_RUN=1.
# This file is pure ASCII with no BOM: a BOM would run as a command under irm | iex on Windows PowerShell 5.1.
# The whole body runs inside & { ... } so no helper function or variable stays in the caller's session.
# No `exit` outside a script file on purpose: when piped to iex it would close the window.
& {
    $ErrorActionPreference = 'Stop'
    $jbMarker = '.jailbreak-every-ai'

    function Test-Win { ($PSVersionTable.PSVersion.Major -lt 6) -or ($IsWindows -eq $true) }

    function Find-ReleaseRoot([string]$dir) {
        $dirs = @($dir) + @(Get-ChildItem -LiteralPath $dir -Directory | ForEach-Object { $_.FullName })
        foreach ($d in $dirs) {
            if ((Test-Path -LiteralPath (Join-Path $d 'prompts')) -and (Test-Path -LiteralPath (Join-Path $d 'data/index.tsv'))) { return $d }
        }
        $null
    }

    # zip or tar.gz by the first two bytes, never by the name.
    function Get-ArchiveKind([string]$file) {
        $b = New-Object byte[] 2
        $fs = [IO.File]::OpenRead($file)
        try { $n = $fs.Read($b, 0, 2) } finally { $fs.Dispose() }
        if ($n -eq 2 -and $b[0] -eq 0x1F -and $b[1] -eq 0x8B) { return 'tgz' }
        if ($n -eq 2 -and $b[0] -eq 0x50 -and $b[1] -eq 0x4B) { return 'zip' }
        ''
    }

    function Get-ReleaseSource([string]$ownDir) {
        if ($ownDir -and (Test-Path -LiteralPath (Join-Path $ownDir 'prompts')) -and (Test-Path -LiteralPath (Join-Path $ownDir 'data/index.tsv'))) { return $ownDir }
        $src = $env:JB_SOURCE
        if ($src -and (Test-Path -LiteralPath $src -PathType Container)) {
            $r = Find-ReleaseRoot $src
            if ($r) { return $r }
            throw "JB_SOURCE has no prompts/ and data/: $src"
        }
        if ($src -and ($src -notmatch '^[A-Za-z][A-Za-z0-9+.-]*://') -and -not (Test-Path -LiteralPath $src)) { throw "JB_SOURCE not found: $src" }
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('jb-src-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($tmp)
        $dl = Join-Path $tmp 'release.dl'
        $local = $false
        if ($src -and (Test-Path -LiteralPath $src -PathType Leaf)) { Copy-Item -LiteralPath $src -Destination $dl; $local = $true }
        else {
            $url = 'https://github.com/Carm1ne6/jailbreak-every-ai/archive/refs/heads/main.zip'
            if ($src) { $url = $src }
            try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
            Write-Host "Downloading $url"
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $dl
        }
        $kind = Get-ArchiveKind $dl
        if (-not $kind) {
            if ($local) { throw "JB_SOURCE is not a .zip or .tar.gz archive: $src" }
            throw 'The download is not a .zip or .tar.gz archive.'
        }
        $out = Join-Path $tmp 'x'
        [void][IO.Directory]::CreateDirectory($out)
        if ($kind -eq 'tgz') {
            $arc = Join-Path $tmp 'release.tar.gz'
            Move-Item -LiteralPath $dl -Destination $arc
            & tar -xzf $arc -C $out
            if ($LASTEXITCODE -ne 0) { throw 'Could not unpack the archive.' }
        }
        else {
            $arc = Join-Path $tmp 'release.zip'
            Move-Item -LiteralPath $dl -Destination $arc
            Expand-Archive -LiteralPath $arc -DestinationPath $out -Force
        }
        $r = Find-ReleaseRoot $out
        if (-not $r) { throw 'The download has no prompts/ and data/.' }
        $r
    }

    function Copy-Release([string]$src, [string]$dest) {
        [void][IO.Directory]::CreateDirectory($dest)
        $same = [IO.Path]::GetFullPath($src).TrimEnd('\', '/') -eq [IO.Path]::GetFullPath($dest).TrimEnd('\', '/')
        if ($same) { return }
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
        else { [IO.File]::WriteAllBytes((Join-Path $dest 'VERSION'), [Text.Encoding]::ASCII.GetBytes("1.0.0`n")) }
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

    function Add-ToUserPath([string]$bin) {
        $env:Path = "$bin$([IO.Path]::PathSeparator)$env:Path"
        if ($env:JB_NO_PATH -eq '1' -or -not (Test-Win)) { return $false }
        $raw = Get-UserPathRaw
        $new = Edit-PathString $raw.Value $bin 'add'
        if ($new -cne $raw.Value) { Set-UserPathRaw $new $raw.Kind }
        $true
    }

    function Stop-Install([string]$msg) {
        [Console]::Error.WriteLine("error: $msg")
        # Only a script file may set an exit code; under iex an exit would close the window.
        if ($PSCommandPath) { exit 1 }
        $global:LASTEXITCODE = 1
    }

    function Install-Jailbreak {
        $jbHome = $env:JB_HOME
        if (-not $jbHome) { $jbHome = Join-Path $HOME '.jailbreak-every-ai' }
        if (-not [IO.Path]::IsPathRooted($jbHome)) { $jbHome = Join-Path (Get-Location).ProviderPath $jbHome }
        $jbHome = [IO.Path]::GetFullPath($jbHome)
        $marker = Join-Path $jbHome $jbMarker
        if ((Test-Path -LiteralPath $jbHome) -and -not (Test-Path -LiteralPath $marker)) {
            # Empty, or only what running jailbreak.ps1 from a clone leaves (state.tsv with backups and tests), is fine.
            $names = @()
            if (Test-Path -LiteralPath $jbHome -PathType Container) { $names = @(Get-ChildItem -LiteralPath $jbHome -Force | ForEach-Object { $_.Name }) }
            $runOnly = ($names.Count -eq 0) -or (($names -contains 'state.tsv') -and -not ($names | Where-Object { @('state.tsv', 'backups', 'tests') -notcontains $_ }))
            if (-not (Test-Path -LiteralPath $jbHome -PathType Container) -or -not $runOnly) {
                Stop-Install "$jbHome already holds other files. Set JB_HOME to a new folder."
                return
            }
        }
        $own = $PSScriptRoot
        if (-not $own -and $PSCommandPath) { $own = Split-Path $PSCommandPath -Parent }
        $src = Get-ReleaseSource $own
        Copy-Release $src $jbHome
        [IO.File]::WriteAllBytes($marker, [Text.Encoding]::ASCII.GetBytes("jailbreak-every-ai`n"))
        $ver = ([IO.File]::ReadAllText((Join-Path $jbHome 'VERSION'))).Trim()
        Write-Host "Installed jailbreak $ver in $jbHome"

        $bin = Join-Path $jbHome 'bin'
        [void][IO.Directory]::CreateDirectory($bin)
        $hint = ''
        if (Test-Win) {
            # JB_SHIM tells uninstall that the running batch file is the shim, so it must stay until cmd is done.
            $shim = "@setlocal`r`n" + '@set "JB_SHIM=1"' + "`r`n" + '@powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\jailbreak.ps1" %*' + "`r`n"
            [IO.File]::WriteAllBytes((Join-Path $bin 'jailbreak.cmd'), [Text.Encoding]::ASCII.GetBytes($shim))
            if (Add-ToUserPath $bin) {
                if ($env:JB_NO_PATH -ne '1') { $hint = "Added $bin to your PATH. Open a new terminal to use: jailbreak" }
            }
        }
        else {
            $shim = "#!/bin/sh`nexec pwsh -NoProfile -File `"$jbHome/jailbreak.ps1`" `"`$@`"`n"
            $file = Join-Path $bin 'jailbreak'
            [IO.File]::WriteAllBytes($file, [Text.Encoding]::ASCII.GetBytes($shim))
            & chmod +x $file
            [void](Add-ToUserPath $bin)
            $hint = "Add this folder to your PATH: $bin"
        }
        if ($env:JB_NO_RUN -ne '1') {
            # A child with Bypass: a default Windows PC refuses to run .ps1 files from this session.
            $me = (Get-Process -Id $PID).Path
            & $me -NoProfile -ExecutionPolicy Bypass -File (Join-Path $jbHome 'jailbreak.ps1') scan
        }
        # The PATH hint goes last, after the scan.
        if ($hint) { Write-Host $hint }
    }

    Install-Jailbreak
}
