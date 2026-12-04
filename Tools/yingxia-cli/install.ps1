# Installs the Yingxia CLI on Windows from GitHub Releases:
#   irm https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.ps1 | iex
# $env:YINGXIA_VERSION picks a version; $env:YINGXIA_INSTALL changes %LOCALAPPDATA%\Yingxia\cli.
$ErrorActionPreference = 'Stop'
$Repo = 'jo32/tvbox-silicon'
$Root = if ($env:YINGXIA_INSTALL) { $env:YINGXIA_INSTALL } else { Join-Path $env:LOCALAPPDATA 'Yingxia\cli' }
if ($env:PROCESSOR_ARCHITECTURE -notin @('AMD64', 'ARM64')) { throw "Unsupported CPU $env:PROCESSOR_ARCHITECTURE" }
# Windows on ARM runs the x64 build under emulation.
$Downloads = "https://github.com/$Repo/releases/download"
$Version = $env:YINGXIA_VERSION
if (-not $Version) {
    # The version on main, once its release is out, so GitHub's API (60 calls an hour per address) is rarely needed.
    try {
        $package = (Invoke-WebRequest -UseBasicParsing "https://raw.githubusercontent.com/$Repo/main/Tools/yingxia-cli/package.json").Content | ConvertFrom-Json
        Invoke-WebRequest -UseBasicParsing -Method Head "$Downloads/cli-v$($package.version)/SHA256SUMS.txt" | Out-Null
        $Version = $package.version
    } catch { }
}
if (-not $Version) {
    $releases = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases?per_page=100"
    $tag = ($releases | Where-Object { $_.tag_name -like 'cli-v*' -and -not $_.draft -and -not $_.prerelease } | Select-Object -First 1).tag_name
    if (-not $tag) { throw 'Could not find a Yingxia CLI release. Try again later, or set $env:YINGXIA_VERSION.' }
    $Version = $tag.Substring(5)
}
$Name = "yingxia-$Version-windows-x64.zip"
$Base = "$Downloads/cli-v$Version"
$Temp = Join-Path ([IO.Path]::GetTempPath()) ("yingxia-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $Temp | Out-Null
try {
    Write-Host "Downloading Yingxia CLI $Version for Windows x64"
    Invoke-WebRequest "$Base/$Name" -OutFile (Join-Path $Temp $Name) -UseBasicParsing
    Invoke-WebRequest "$Base/SHA256SUMS.txt" -OutFile (Join-Path $Temp 'SHA256SUMS.txt') -UseBasicParsing
    $expected = (Get-Content (Join-Path $Temp 'SHA256SUMS.txt') | Where-Object { $_ -match " $([regex]::Escape($Name))$" }) -split ' ' | Select-Object -First 1
    $actual = (Get-FileHash (Join-Path $Temp $Name) -Algorithm SHA256).Hash.ToLower()
    if (-not $expected -or $expected -ne $actual) { throw "Checksum mismatch for $Name" }
    $Target = Join-Path $Root "versions\$Version"
    if (Test-Path $Target) { Remove-Item -Recurse -Force $Target }
    Expand-Archive (Join-Path $Temp $Name) -DestinationPath $Temp -Force
    New-Item -ItemType Directory -Path (Split-Path $Target) -Force | Out-Null
    Move-Item (Join-Path $Temp "yingxia-$Version-windows-x64") $Target
    $Bin = Join-Path $Root 'bin'
    New-Item -ItemType Directory -Path $Bin -Force | Out-Null
    Set-Content -Path (Join-Path $Bin 'yingxia.cmd') -Value "@echo off`r`n`"$Target\yingxia.cmd`" %*" -Encoding ASCII
    Get-ChildItem (Join-Path $Root 'versions') | Where-Object { $_.FullName -ne $Target } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    $path = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($path -split ';') -notcontains $Bin) {
        [Environment]::SetEnvironmentVariable('Path', ($(if ($path) { "$path;" } else { '' }) + $Bin), 'User')
        Write-Host "Added $Bin to your PATH (open a new terminal)"
    }
    Write-Host "Installed yingxia $Version in $Root"
    Write-Host 'Try: yingxia init my-site; yingxia check my-site\tvbox.json --device iphone'
} finally { Remove-Item -Recurse -Force $Temp -ErrorAction SilentlyContinue }
