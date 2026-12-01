<#
.SYNOPSIS
    Install the OpenCode port of indian-tax-drafting on Windows.

.DESCRIPTION
    PowerShell counterpart of install.sh. Copies the pre-built tree in
    dist/opencode/ into OpenCode's discovery paths and resolves the
    @PLUGIN_ROOT@ token to the real install directory.

      .\install.ps1              install (or reinstall)
      .\install.ps1 -Uninstall   remove, restoring anything replaced
      .\install.ps1 -DryRun      show what would change, write nothing

    Installed layout (OpenCode discovers skills/ and agents/ directly):

      %XDG_CONFIG_HOME%\opencode\skills\<skill-id>\SKILL.md
      %XDG_CONFIG_HOME%\opencode\agents\<name>.md
      %XDG_CONFIG_HOME%\opencode\skills\indian-tax-drafting\
      %XDG_BIN_HOME%\itd-pair-docx.cmd

    Only the skill directories named in MANIFEST.json and the six agent files
    are managed. Anything else in those folders is left alone. A file or
    directory this installer replaces is copied to a timestamped backup first
    and put back by -Uninstall.
#>

[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$DryRun,
    # Install into an explicit OpenCode config root instead of the default.
    [string]$ConfigRoot,
    # Where the itd-pair-docx.cmd helper is written.
    [string]$BinRoot,
    # Skip adding the helper directory to the user PATH.
    [switch]$NoPathUpdate
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---- paths ---------------------------------------------------------------
$RepoDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($RepoDir)) {
    $RepoDir = (Get-Location).ProviderPath
}
$Src = Join-Path (Join-Path $RepoDir 'dist') 'opencode'
$Manifest = Join-Path $Src 'MANIFEST.json'

$HomeDir = $HOME
if ([string]::IsNullOrEmpty($HomeDir)) {
    $HomeDir = $env:USERPROFILE
}

$ConfigHome = $ConfigRoot
if ([string]::IsNullOrEmpty($ConfigHome)) {
    $ConfigHome = [Environment]::GetEnvironmentVariable('XDG_CONFIG_HOME')
}
if ([string]::IsNullOrEmpty($ConfigHome)) {
    $ConfigHome = Join-Path $HomeDir '.config'
}
$BinHome = $BinRoot
if ([string]::IsNullOrEmpty($BinHome)) {
    $BinHome = [Environment]::GetEnvironmentVariable('XDG_BIN_HOME')
}
if ([string]::IsNullOrEmpty($BinHome)) {
    $BinHome = Join-Path (Join-Path $HomeDir '.local') 'bin'
}
$OnWindows = ($env:OS -eq 'Windows_NT')

$WorkDir = Join-Path $ConfigHome 'opencode'
$SkillsDir = Join-Path $WorkDir 'skills'
$AgentsDir = Join-Path $WorkDir 'agents'
$MetaDir = Join-Path $SkillsDir 'indian-tax-drafting'
$BinDir = $BinHome
$Wrapper = Join-Path $BinDir 'itd-pair-docx.cmd'
$BackupDir = Join-Path $SkillsDir '.indian-tax-drafting-backups'
$BackupLog = Join-Path $BackupDir 'index.tsv'
$BackupLogTmp = $BackupLog + '.tmp'
$Stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
$BackupRunDir = Join-Path $BackupDir $Stamp

# ---- small helpers -------------------------------------------------------
$script:Utf8NoBom = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false

function Read-TextFile {
    param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, $script:Utf8NoBom)
}

function Write-TextFile {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8NoBom)
}

function New-Directory {
    param([string]$Path)
    $null = [System.IO.Directory]::CreateDirectory($Path)
}

# Runs $Action, or only announces it when -DryRun is set.
function Step {
    param([string]$Message, [scriptblock]$Action)
    if ($DryRun) {
        Write-Host ('  would: ' + $Message)
        return
    }
    & $Action
}

# Copy-Item is silent about a missing source in some edge cases; assert first.
function Assert-SourceExists {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw ('Missing source path: ' + $Path)
    }
}

function Copy-Tree {
    param([string]$Source, [string]$Destination)
    Assert-SourceExists $Source
    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Recurse -Force
    if (-not (Test-Path -LiteralPath $Destination)) {
        throw ('Copy failed: ' + $Source + ' -> ' + $Destination)
    }
}

function Copy-FileTo {
    param([string]$Source, [string]$Destination)
    Assert-SourceExists $Source
    $parent = Split-Path -Parent $Destination
    if (-not [string]::IsNullOrEmpty($parent)) {
        if (-not (Test-Path -LiteralPath $parent)) {
            New-Directory $parent
        }
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
    if (-not (Test-Path -LiteralPath $Destination)) {
        throw ('Copy failed: ' + $Source + ' -> ' + $Destination)
    }
}

function Copy-DirectoryContents {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
        throw ('Missing source directory: ' + $Source)
    }
    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Directory $Destination
    }
    $children = @(Get-ChildItem -LiteralPath $Source -Force)
    foreach ($child in $children) {
        Copy-Item -LiteralPath $child.FullName -Destination $Destination -Recurse -Force
    }
}

function Test-CommandExists {
    param([string]$Name)
    $command = Get-Command -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $command) { return $false }
    return $true
}

# Windows has no ~/.local/bin on PATH by default. Append the helper directory to
# the user PATH if it is not already there, so new shells can find the helper.
# Appending (not prepending) keeps existing precedence intact.
function Add-BinToUserPath {
    param([string]$Directory)
    if ($NoPathUpdate) {
        Write-Host '  PATH: skipped (NoPathUpdate)'
        return $false
    }
    if (-not $OnWindows) {
        Write-Host ('  PATH: add this to your shell PATH if needed: ' + $Directory)
        return $false
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ($null -eq $userPath) { $userPath = '' }
    $parts = @($userPath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $already = $false
    foreach ($part in $parts) {
        if ([string]::Equals($part.TrimEnd('\'), $Directory.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            $already = $true
            break
        }
    }
    if ($already) {
        Write-Host ('  PATH: ' + $Directory + ' already present')
        return $false
    }
    $newPath = $userPath.TrimEnd(';')
    if ($newPath.Length -eq 0) {
        $newPath = $Directory
    } else {
        $newPath = $newPath + ';' + $Directory
    }
    Step ('add ' + $Directory + ' to the user PATH') {
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        if ($null -eq $env:Path) {
            $env:Path = $Directory
        } else {
            $env:Path = $env:Path.TrimEnd(';') + ';' + $Directory
        }
    }
    if ($DryRun) {
        Write-Host ('  PATH: ' + $Directory + ' would be appended to your user PATH')
    } else {
        Write-Host ('  PATH: ' + $Directory + ' added to your user PATH (new terminals pick it up)')
    }
    return (-not $DryRun)
}

function Remove-BinFromUserPath {
    param([string]$Directory)
    if (-not $OnWindows) { return }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ([string]::IsNullOrEmpty($userPath)) { return }
    $kept = @()
    $removed = $false
    foreach ($part in ($userPath -split ';')) {
        if ([string]::IsNullOrWhiteSpace($part)) { continue }
        if ([string]::Equals($part.TrimEnd('\'), $Directory.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            $removed = $true
            continue
        }
        $kept += $part
    }
    if (-not $removed) { return }
    Step ('remove ' + $Directory + ' from the user PATH') {
        [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
    }
    if (-not $DryRun) {
        Write-Host ('  PATH: ' + $Directory + ' removed from your user PATH')
    }
}

# Reads the PATH bookkeeping recorded by a previous install. Called before the
# metadata directory (which holds installed.json) is deleted.
function Read-InstallRecord {
    $installedJson = Join-Path $MetaDir 'installed.json'
    $result = [pscustomobject]@{ PathAdded = $false; BinDir = '' }
    if (-not (Test-Path -LiteralPath $installedJson -PathType Leaf)) { return $result }
    try {
        $record = Read-TextFile $installedJson | ConvertFrom-Json
    } catch {
        return $result
    }
    if ($null -eq $record) { return $result }
    $addedProp = $record.PSObject.Properties['path_added']
    if ($null -ne $addedProp -and $addedProp.Value -eq $true) {
        $result.PathAdded = $true
    }
    $binProp = $record.PSObject.Properties['bin_dir']
    if ($null -ne $binProp -and $null -ne $binProp.Value) {
        $result.BinDir = [string]$binProp.Value
    }
    return $result
}

# ---- manifest ------------------------------------------------------------
function Assert-Manifest {
    if (-not (Test-Path -LiteralPath $Manifest -PathType Leaf)) {
        [Console]::Error.WriteLine('ERROR: ' + $Manifest + ' is missing.')
        [Console]::Error.WriteLine('       This checkout is incomplete. Rebuild it with:')
        [Console]::Error.WriteLine('         python scripts/build-opencode.py')
        exit 1
    }
}

function Read-Manifest {
    Assert-Manifest
    $text = Read-TextFile $Manifest
    $parsed = $text | ConvertFrom-Json
    if ($null -eq $parsed) {
        throw ('Could not parse ' + $Manifest)
    }
    return $parsed
}

function Get-ManifestIds {
    param($ManifestObject, [string]$Section)
    $ids = @()
    $property = $ManifestObject.PSObject.Properties[$Section]
    if ($null -eq $property) { return $ids }
    foreach ($entry in @($property.Value)) {
        if ($null -eq $entry) { continue }
        $idProperty = $entry.PSObject.Properties['id']
        if ($null -eq $idProperty) { continue }
        if ($null -eq $idProperty.Value) { continue }
        $ids += [string]$idProperty.Value
    }
    return $ids
}

# ---- @PLUGIN_ROOT@ resolution --------------------------------------------
# dist/opencode/ spells references two ways: "@PLUGIN_ROOT@/skills/<id>/..."
# (token = the OpenCode config directory) and "@PLUGIN_ROOT@/_tax_drafting_base/"
# (token = the skills directory). The token stands for the plugin root, which
# installed.json records as the skills directory, so the redundant "skills"
# segment is folded away before substituting; a plain substitution would leave
# every "/skills/" reference pointing at ...\skills\skills\... and dangle.
function Resolve-PluginRootToken {
    param([string]$Root, [string]$PluginRoot, [string]$SkipUnder)
    if (-not (Test-Path -LiteralPath $Root)) { return 0 }
    $count = 0
    $files = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force)
    foreach ($file in $files) {
        if ([string]::IsNullOrEmpty($SkipUnder) -eq $false) {
            if ($file.FullName.StartsWith($SkipUnder, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }
        }
        $extension = $file.Extension
        if ($extension -ne '.md' -and $extension -ne '.json') { continue }
        $text = Read-TextFile $file.FullName
        if ($text.Contains('@PLUGIN_ROOT@')) {
            $resolved = $text.Replace('@PLUGIN_ROOT@/skills/', '@PLUGIN_ROOT@/')
            $resolved = $resolved.Replace('@PLUGIN_ROOT@', $PluginRoot)
            Write-TextFile $file.FullName $resolved
            $count = $count + 1
        }
    }
    return $count
}

# ---- python / dependencies -----------------------------------------------
function Test-PythonLauncher {
    param([string]$Command, [string[]]$LauncherArguments)
    try {
        $arguments = @($LauncherArguments) + @('--version')
        $null = & $Command @arguments *> $null
        if ($LASTEXITCODE -eq 0) { return $true }
    } catch {
        return $false
    }
    return $false
}

function Resolve-Python {
    # Prefer an interpreter that can actually import python-docx: the wrapper
    # and the table-width fix both need it. Fall back to any working Python so
    # the install still completes and the report can say what is missing.
    $candidates = @()
    if ($OnWindows) {
        $candidates += [pscustomobject]@{ Command = 'py'; Prefix = @('-3') }
    } else {
        $candidates += [pscustomobject]@{ Command = 'python3'; Prefix = @() }
    }
    $candidates += [pscustomobject]@{ Command = 'python'; Prefix = @() }
    if (-not $OnWindows) {
        $candidates += [pscustomobject]@{ Command = 'py'; Prefix = @('-3') }
    } else {
        $candidates += [pscustomobject]@{ Command = 'python3'; Prefix = @() }
    }

    $available = @()
    foreach ($candidate in $candidates) {
        if (-not (Test-CommandExists $candidate.Command)) { continue }
        if (-not (Test-PythonLauncher -Command $candidate.Command -LauncherArguments $candidate.Prefix)) { continue }
        $display = $candidate.Command
        if ($candidate.Prefix.Count -gt 0) {
            $display = $candidate.Command + ' ' + ($candidate.Prefix -join ' ')
        }
        $available += [pscustomobject]@{
            Command  = $candidate.Command
            Prefix   = @($candidate.Prefix)
            Display  = $display
            Resolved = $true
            HasDocx  = $false
        }
    }

    foreach ($candidate in $available) {
        if (Test-PythonModule -Module 'docx' -PythonCommand $candidate.Command -PythonPrefix $candidate.Prefix) {
            return [pscustomobject]@{
                Command  = $candidate.Command
                Prefix   = @($candidate.Prefix)
                Display  = $candidate.Display
                Resolved = $true
                HasDocx  = $true
            }
        }
    }
    if ($available.Count -gt 0) {
        return $available[0]
    }

    return [pscustomobject]@{
        Command  = 'python'
        Prefix   = @()
        Display  = 'python'
        Resolved = $false
        HasDocx  = $false
    }
}

function Test-PythonModule {
    param([string]$Module, [string]$PythonCommand, [string[]]$PythonPrefix)
    $arguments = @()
    $arguments += $PythonPrefix
    $arguments += @('-c', ('import ' + $Module))
    try {
        $null = & $PythonCommand @arguments 2>$null
        if ($LASTEXITCODE -eq 0) { return $true }
    } catch {
        return $false
    }
    return $false
}

function Write-DependencyReport {
    Write-Host ''
    Write-Host 'Dependencies:'
    if (Test-CommandExists 'pandoc') {
        $version = ''
        try {
            $lines = @(& pandoc --version 2>$null)
            if ($lines.Count -gt 0) {
                $version = [string]$lines[0]
            }
        } catch {
            $version = ''
        }
        if ([string]::IsNullOrEmpty($version)) { $version = 'present' }
        Write-Host ('  pandoc      : ' + $version)
    } else {
        Write-Host '  pandoc      : MISSING - Markdown -> .docx conversion unavailable'
        Write-Host '                install with: winget install JohnMacFarlane.Pandoc'
        Write-Host '                or: choco install pandoc    or: scoop install pandoc'
    }

    $python = Resolve-Python
    if ($python.HasDocx) {
        Write-Host '  python-docx : present'
    } else {
        Write-Host '  python-docx : MISSING - table-width fix unavailable'
        if ($OnWindows) {
            Write-Host '                install with: py -3 -m pip install --user python-docx'
        } else {
            Write-Host '                install with: python3 -m pip install --user python-docx'
        }
    }
}

# ---- backup --------------------------------------------------------------
function Backup-Path {
    param([string]$Path, [string]$RelativeName)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $saved = Join-Path $BackupRunDir $RelativeName
    if ($DryRun) {
        Write-Host ('  would: back up ' + $Path + ' -> ' + $saved)
        return
    }
    $parent = Split-Path -Parent $saved
    if (-not [string]::IsNullOrEmpty($parent)) {
        if (-not (Test-Path -LiteralPath $parent)) {
            New-Directory $parent
        }
    }
    Copy-Item -LiteralPath $Path -Destination $saved -Recurse -Force
    if (-not (Test-Path -LiteralPath $saved)) {
        throw ('Backup failed: ' + $Path + ' -> ' + $saved)
    }
    $line = $Path + "`t" + $saved + "`n"
    [System.IO.File]::AppendAllText($BackupLogTmp, $line, $script:Utf8NoBom)
    Write-Host ('  backed up ' + $Path)
}

# ---- install -------------------------------------------------------------
function Invoke-Install {
    Assert-Manifest
    $manifestObject = Read-Manifest
    $skillIds = @(Get-ManifestIds -ManifestObject $manifestObject -Section 'skills')
    $agentIds = @(Get-ManifestIds -ManifestObject $manifestObject -Section 'agents')

    if ($skillIds.Count -eq 0) {
        throw 'MANIFEST.json lists no skills; nothing to install.'
    }

    Write-Host ('Installing indian-tax-drafting (OpenCode port) into ' + $WorkDir)

    Step ('create ' + $SkillsDir + ', ' + $AgentsDir + ', ' + $BackupDir) {
        New-Directory $SkillsDir
        New-Directory $AgentsDir
        New-Directory $BackupDir
    }

    if (-not $DryRun) {
        Write-TextFile $BackupLogTmp ''
    }

    # Preserve anything with a colliding name before replacing it.
    foreach ($skill in $skillIds) {
        Backup-Path -Path (Join-Path $SkillsDir $skill) -RelativeName (Join-Path 'skills' $skill)
    }
    foreach ($agent in $agentIds) {
        Backup-Path -Path (Join-Path $AgentsDir ($agent + '.md')) -RelativeName (Join-Path 'agents' ($agent + '.md'))
    }

    foreach ($skill in $skillIds) {
        $target = Join-Path $SkillsDir $skill
        $source = Join-Path (Join-Path $Src 'skills') $skill
        Step ('replace ' + $target + ' from ' + $source) {
            Copy-Tree -Source $source -Destination $target
        }
    }
    foreach ($agent in $agentIds) {
        $target = Join-Path $AgentsDir ($agent + '.md')
        $source = Join-Path (Join-Path $Src 'agents') ($agent + '.md')
        Step ('copy ' + $source + ' -> ' + $target) {
            Copy-FileTo -Source $source -Destination $target
        }
    }

    $metaLicense = Join-Path $MetaDir 'license'
    Step ('create ' + $metaLicense) {
        New-Directory $metaLicense
    }
    Step ('copy ' + $Manifest + ' -> ' + (Join-Path $MetaDir 'MANIFEST.json')) {
        Copy-FileTo -Source $Manifest -Destination (Join-Path $MetaDir 'MANIFEST.json')
    }
    $srcLicense = Join-Path $Src 'license'
    if (Test-Path -LiteralPath $srcLicense -PathType Container) {
        Step ('copy contents of ' + $srcLicense + ' -> ' + $metaLicense) {
            Copy-DirectoryContents -Source $srcLicense -Destination $metaLicense
        }
    }

    if (-not $DryRun) {
        $logText = ''
        if (Test-Path -LiteralPath $BackupLogTmp) {
            $logText = Read-TextFile $BackupLogTmp
        }
        if ($logText.Length -gt 0) {
            Move-Item -LiteralPath $BackupLogTmp -Destination $BackupLog -Force
        } elseif (Test-Path -LiteralPath $BackupLogTmp) {
            Remove-Item -LiteralPath $BackupLogTmp -Force
        }
    }

    $pathAdded = $false

    if ($DryRun) {
        Write-Host ('  would: resolve @PLUGIN_ROOT@ -> ' + $SkillsDir)
        Write-Host ('  would: write ' + (Join-Path $MetaDir 'installed.json'))
        Write-Host ('  would: write ' + $Wrapper)
        $null = Add-BinToUserPath -Directory $BinDir
    } else {
        # Resolve the install-time token everywhere it appears, including agents.
        $resolved = Resolve-PluginRootToken -Root $SkillsDir -PluginRoot $SkillsDir -SkipUnder $BackupDir
        $resolved = $resolved + (Resolve-PluginRootToken -Root $AgentsDir -PluginRoot $SkillsDir -SkipUnder '')
        Write-Host ('  resolved @PLUGIN_ROOT@ in ' + $resolved + ' file(s)')

        # Markdown -> .docx helper, so `itd-pair-docx draft.md` just works.
        $python = Resolve-Python
        $helper = Join-Path (Join-Path $SkillsDir '_tax_drafting_base') 'pair_md_to_docx.py'
        $wrapperLines = @(
            '@echo off',
            'REM Generated by install.ps1 for the OpenCode port of indian-tax-drafting.',
            'REM Do not edit by hand: re-run install.ps1 to regenerate this wrapper.',
            'REM Converts a Markdown draft into a filed-style .docx via the shipped helper.',
            ($python.Display + ' "' + $helper + '" %*'),
            'exit /b %ERRORLEVEL%'
        )
        $wrapperText = ($wrapperLines -join "`r`n") + "`r`n"
        if (-not (Test-Path -LiteralPath $BinDir)) {
            New-Directory $BinDir
        }
        Write-TextFile $Wrapper $wrapperText
        Write-Host ('  wrote ' + $Wrapper)

        $pathAdded = [bool](Add-BinToUserPath -Directory $BinDir)

        $backupsDirValue = $null
        if (Test-Path -LiteralPath $BackupDir -PathType Container) {
            $backupsDirValue = $BackupDir
        }

        $record = [ordered]@{
            name        = $manifestObject.name
            version     = $manifestObject.version
            source      = $manifestObject.upstream
            license     = $manifestObject.license
            plugin_root = $SkillsDir
            config_root = $WorkDir
            bin_dir     = $BinDir
            wrapper     = $Wrapper
            path_added  = $pathAdded
            backups_dir = $backupsDirValue
            skills      = @($skillIds)
            agents      = @($agentIds)
        }
        $json = ConvertTo-Json -InputObject $record -Depth 5
        Write-TextFile (Join-Path $MetaDir 'installed.json') ($json + "`n")
        Write-Host ('  wrote ' + (Join-Path $MetaDir 'installed.json'))
    }

    Write-DependencyReport

    Write-Host ''
    if ($DryRun) {
        Write-Host ('Dry run complete: would install ' + $skillIds.Count + ' skills and ' + $agentIds.Count + ' agents. Nothing was written.')
        return
    }
    Write-Host ('Installed ' + $skillIds.Count + ' skills and ' + $agentIds.Count + ' agents.')
    Write-Host 'OpenCode picks these up live; run /reload if the skill list looks stale.'
    Write-Host 'Try: "draft a Form 35 CIT(A) appeal" or load the indian-tax-drafting skill.'
}

# ---- uninstall -----------------------------------------------------------
function Read-BackupLog {
    $entries = @()
    if (-not (Test-Path -LiteralPath $BackupLog -PathType Leaf)) { return $entries }
    $text = Read-TextFile $BackupLog
    foreach ($line in ($text -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split "`t"
        if ($parts.Count -lt 2) { continue }
        $original = $parts[0]
        $saved = $parts[1]
        if ([string]::IsNullOrEmpty($original)) { continue }
        if ([string]::IsNullOrEmpty($saved)) { continue }
        $entries += [pscustomobject]@{ Original = $original; Saved = $saved }
    }
    return $entries
}

function Invoke-Uninstall {
    if (-not (Test-Path -LiteralPath $Manifest -PathType Leaf)) {
        [Console]::Error.WriteLine('ERROR: MANIFEST.json not found; cannot determine what to remove.')
        exit 1
    }
    $manifestObject = Read-Manifest
    $skillIds = @(Get-ManifestIds -ManifestObject $manifestObject -Section 'skills')
    $agentIds = @(Get-ManifestIds -ManifestObject $manifestObject -Section 'agents')

    # Read this before the metadata directory is deleted below.
    $installRecord = Read-InstallRecord

    Write-Host ('Uninstalling indian-tax-drafting from ' + $WorkDir)

    Step ('remove ' + $Wrapper) {
        if (Test-Path -LiteralPath $Wrapper) {
            Remove-Item -LiteralPath $Wrapper -Force
        }
    }
    foreach ($agent in $agentIds) {
        $target = Join-Path $AgentsDir ($agent + '.md')
        Step ('remove ' + $target) {
            if (Test-Path -LiteralPath $target) {
                Remove-Item -LiteralPath $target -Force
            }
        }
    }
    foreach ($skill in $skillIds) {
        $target = Join-Path $SkillsDir $skill
        Step ('remove ' + $target) {
            if (Test-Path -LiteralPath $target) {
                Remove-Item -LiteralPath $target -Recurse -Force
            }
        }
    }

    $entries = @(Read-BackupLog)
    if ($entries.Count -gt 0) {
        for ($index = $entries.Count - 1; $index -ge 0; $index--) {
            $original = $entries[$index].Original
            $saved = $entries[$index].Saved
            if (-not (Test-Path -LiteralPath $saved)) { continue }
            if ($DryRun) {
                Write-Host ('  would: remove ' + $original)
                Write-Host ('  would: restore ' + $original + ' from ' + $saved)
                continue
            }
            if (Test-Path -LiteralPath $original) {
                Remove-Item -LiteralPath $original -Recurse -Force
            }
            $parent = Split-Path -Parent $original
            if (-not [string]::IsNullOrEmpty($parent)) {
                if (-not (Test-Path -LiteralPath $parent)) {
                    New-Directory $parent
                }
            }
            Copy-Item -LiteralPath $saved -Destination $original -Recurse -Force
            Write-Host ('  restored ' + $original)
        }
    }

    Step ('remove ' + $BackupDir) {
        if (Test-Path -LiteralPath $BackupDir) {
            Remove-Item -LiteralPath $BackupDir -Recurse -Force
        }
    }

    # Undo the PATH change only if this install is the one that made it.
    if ($installRecord.PathAdded -and -not [string]::IsNullOrEmpty($installRecord.BinDir)) {
        Remove-BinFromUserPath -Directory $installRecord.BinDir
    }

    if ($DryRun) {
        Write-Host 'Dry run complete: nothing was removed.'
        return
    }
    Write-Host 'Done. Run /reload in OpenCode to drop the skills from the list.'
}

# ---- main ----------------------------------------------------------------
try {
    if ($Uninstall) {
        Invoke-Uninstall
    } else {
        Invoke-Install
    }
    exit 0
} catch {
    [Console]::Error.WriteLine('ERROR: ' + $_.Exception.Message)
    exit 1
}
