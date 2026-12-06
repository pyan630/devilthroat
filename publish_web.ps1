[CmdletBinding()]
param(
    [string]$GodotExe = $(if ($env:GODOT_EXE) { $env:GODOT_EXE } else { 'F:\Gadot\Godot_v4.7.2-stable_win64.exe' }),
    [string]$GodotPreset = 'Web',
    [string]$PagesBranch = 'gh-pages',
    [string]$Remote = 'origin',
    [string]$GitExe = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($root)) {
    $root = (Get-Location).Path
}
$presetPath = Join-Path $root 'export_presets.cfg'
$buildDir = Join-Path $root 'build\web'
$exportHtml = Join-Path $buildDir 'index.html'

if (-not (Test-Path -LiteralPath $GodotExe)) {
    throw "Godot executable not found: $GodotExe"
}
if (-not (Test-Path -LiteralPath $presetPath)) {
    throw "Export preset not found: $presetPath"
}

if ([string]::IsNullOrWhiteSpace($GitExe)) {
    $gitCommand = Get-Command 'git.exe' -ErrorAction SilentlyContinue
    if ($gitCommand) {
        $GitExe = $gitCommand.Source
    } elseif (Test-Path 'C:\Program Files\Git\cmd\git.exe') {
        $GitExe = 'C:\Program Files\Git\cmd\git.exe'
    } else {
        throw 'git.exe was not found. Pass -GitExe explicitly.'
    }
}
if (-not (Test-Path -LiteralPath $GitExe)) {
    throw "Git executable not found: $GitExe"
}

function Invoke-Git {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$WorkingDirectory = $root
    )
    & $GitExe -C $WorkingDirectory @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed with exit code $LASTEXITCODE"
    }
}

# --- 1. Force Thread Support OFF and exclude local folders ----------------
$presetText = Get-Content -LiteralPath $presetPath -Raw
if ($presetText -notmatch '(?m)^name="Web"$') {
    throw 'A preset named "Web" was not found in export_presets.cfg.'
}
if ($presetText -notmatch '(?m)^variant/thread_support=(true|false)$') {
    throw 'variant/thread_support was not found in export_presets.cfg.'
}
$updatedPresetText = [regex]::Replace($presetText,
    '(?m)^variant/thread_support=(true|false)$',
    'variant/thread_support=false')

# Apply to every preset, not just the first one: drop the retired preview images
# and keep local-only folders (export output, the verification harness) out of
# the build. Running this again leaves an already-clean file untouched.
if ($updatedPresetText -notmatch '(?m)^exclude_filter="') {
    throw 'exclude_filter was not found in export_presets.cfg.'
}
$requiredExcludes = @('build/**', 'tools/**')
$retiredExcludes = @('preview*.png')
$updatedPresetText = [regex]::Replace($updatedPresetText,
    '(?m)^exclude_filter="(.*)"$',
    {
        param($excludeMatch)
        $excludeParts = @($excludeMatch.Groups[1].Value -split ',' |
            ForEach-Object { $_.Trim() } |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and
                $retiredExcludes -notcontains $_
            })
        foreach ($required in $requiredExcludes) {
            if ($excludeParts -notcontains $required) {
                $excludeParts += $required
            }
        }
        'exclude_filter="' + ($excludeParts -join ',') + '"'
    })

if ($updatedPresetText -ne $presetText) {
    Set-Content -LiteralPath $presetPath -Value $updatedPresetText -NoNewline
    Write-Host 'Updated export_presets.cfg (Thread Support OFF, local folders excluded).'
} else {
    Write-Host 'Thread Support: OFF; preset filters already correct.'
}

# --- 2. Clean export ------------------------------------------------------
if (Test-Path -LiteralPath $buildDir) {
    Remove-Item -LiteralPath $buildDir -Recurse -Force
}
New-Item -ItemType Directory -Path $buildDir -Force | Out-Null

Write-Host "Exporting the current game to Web (Thread Support OFF)..."
$exportLog = Join-Path ([System.IO.Path]::GetTempPath()) 'devilthroat-web-export.log'
$exportErrorLog = Join-Path ([System.IO.Path]::GetTempPath()) 'devilthroat-web-export.err.log'
$exportProcess = Start-Process -FilePath $GodotExe -ArgumentList @(
    '--headless', '--path', $root, '--export-release', $GodotPreset, $exportHtml
) -Wait -PassThru -NoNewWindow -RedirectStandardOutput $exportLog `
    -RedirectStandardError $exportErrorLog
if ($exportProcess.ExitCode -ne 0) {
    if (Test-Path -LiteralPath $exportErrorLog) {
        Get-Content -LiteralPath $exportErrorLog -Tail 40
    }
    if (Test-Path -LiteralPath $exportLog) {
        Get-Content -LiteralPath $exportLog -Tail 40
    }
    throw "Godot Web export failed with exit code $($exportProcess.ExitCode). Log: $exportLog"
}
foreach ($required in @('index.html', 'index.js', 'index.wasm', 'index.pck')) {
    $file = Join-Path $buildDir $required
    if (-not (Test-Path -LiteralPath $file)) {
        throw "Export did not create $required."
    }
}
Get-ChildItem -LiteralPath $buildDir -Recurse -File -Filter '*.import' |
    Remove-Item -Force
$pckPath = Join-Path $buildDir 'index.pck'
$pckHash = (Get-FileHash -LiteralPath $pckPath -Algorithm SHA256).Hash
$pckVersion = $pckHash.Substring(0, 12).ToLowerInvariant()
$mainPack = "index.pck?v=$pckVersion"
$htmlPath = Join-Path $buildDir 'index.html'
$html = Get-Content -LiteralPath $htmlPath -Raw
$configMatch = [regex]::Match($html, '(?s)const GODOT_CONFIG = (\{.*?\});')
if (-not $configMatch.Success) {
    throw 'Could not find GODOT_CONFIG in the exported index.html.'
}
$godotConfig = $configMatch.Groups[1].Value | ConvertFrom-Json
$godotConfig | Add-Member -NotePropertyName 'mainPack' `
    -NotePropertyValue $mainPack -Force
$godotConfig.fileSizes | Add-Member -NotePropertyName $mainPack `
    -NotePropertyValue (Get-Item -LiteralPath $pckPath).Length -Force
$configJson = $godotConfig | ConvertTo-Json -Compress -Depth 10
$html = $html.Substring(0, $configMatch.Index) +
    "const GODOT_CONFIG = $configJson;" +
    $html.Substring($configMatch.Index + $configMatch.Length)
Set-Content -LiteralPath $htmlPath -Value $html -NoNewline
Write-Host "PCK cache-bust: $mainPack"
Write-Host ("Exported: {0:N0} bytes wasm, {1:N0} bytes pck" -f
    (Get-Item (Join-Path $buildDir 'index.wasm')).Length,
    (Get-Item $pckPath).Length)

# --- 3. Replace the gh-pages build ---------------------------------------
Invoke-Git -Arguments @('fetch', $Remote, $PagesBranch)
$pagesDir = Join-Path ([System.IO.Path]::GetTempPath()) (
    'devilthroat-gh-pages-' + [guid]::NewGuid().ToString('N'))
$worktreeAdded = $false
try {
    Invoke-Git -Arguments @('worktree', 'add', '--detach', $pagesDir,
        "$Remote/$PagesBranch")
    $worktreeAdded = $true

    Get-ChildItem -LiteralPath $pagesDir -Force |
        Where-Object { $_.Name -ne '.git' } |
        Remove-Item -Recurse -Force

    Copy-Item -Path (Join-Path $buildDir '*') -Destination $pagesDir `
        -Recurse -Force
    New-Item -ItemType File -Path (Join-Path $pagesDir '.nojekyll') -Force |
        Out-Null
    Get-ChildItem -LiteralPath $pagesDir -Recurse -File -Filter '*.import' |
        Remove-Item -Force

    Invoke-Git -Arguments @('add', '-A') -WorkingDirectory $pagesDir
    $status = & $GitExe -C $pagesDir status --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "git status failed with exit code $LASTEXITCODE."
    }
    if ([string]::IsNullOrWhiteSpace(($status -join "`n"))) {
        Write-Host 'No Pages file changes to commit.'
    } else {
        $message = 'Deploy Web build (Thread Support OFF) ' +
            (Get-Date -Format 'yyyy-MM-dd HH:mm')
        Invoke-Git -Arguments @('commit', '-m', $message) `
            -WorkingDirectory $pagesDir
    }
    Invoke-Git -Arguments @('push', $Remote, "HEAD:$PagesBranch") `
        -WorkingDirectory $pagesDir
    $commit = (& $GitExe -C $pagesDir rev-parse --short HEAD).Trim()
    Write-Host "Published commit $commit to $Remote/$PagesBranch."

    $remoteUrl = (& $GitExe -C $root remote get-url $Remote).Trim()
    if ($remoteUrl -match 'github\.com[:/](?<owner>[^/]+)/(?<repo>[^/.]+)(?:\.git)?$') {
        Write-Host "Pages URL: https://$($Matches.owner).github.io/$($Matches.repo)/"
    }
} finally {
    if ($worktreeAdded -and (Test-Path -LiteralPath $pagesDir)) {
        & $GitExe -C $root worktree remove --force $pagesDir 2>$null
    }
    & $GitExe -C $root worktree prune 2>$null
}
