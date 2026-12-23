$ErrorActionPreference = "Stop"

$RepoUrl = "https://github.com/ershubhamkrsahu/opencode-ip-rotation.git"
$RawBase = "https://raw.githubusercontent.com/ershubhamkrsahu/opencode-ip-rotation/main"
$InstallDir = Join-Path $env:LOCALAPPDATA "opencode-ip-rotation"
$BinDir = Join-Path $InstallDir "bin"

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { "" }
$LocalPy = if ($ScriptDir) { Join-Path $ScriptDir "opencode_ip_rotation.py" } else { "" }
$LocalSh = if ($ScriptDir) { Join-Path $ScriptDir "opencode-ip-rotation.sh" } else { "" }

New-Item -ItemType Directory -Force -Path $InstallDir, $BinDir, (Join-Path $InstallDir "switch-proxy") | Out-Null

if ($LocalPy -and (Test-Path $LocalPy) -and (Test-Path $LocalSh)) {
    Copy-Item -Force $LocalPy (Join-Path $InstallDir "opencode_ip_rotation.py")
    Copy-Item -Force $LocalSh (Join-Path $InstallDir "opencode-ip-rotation.sh")
    $LocalTui = Join-Path $ScriptDir "switch-proxy\tui.js"
    if (Test-Path $LocalTui) {
        Copy-Item -Force $LocalTui (Join-Path $InstallDir "switch-proxy\tui.js")
    }
} elseif (Get-Command git -ErrorAction SilentlyContinue) {
    if (Test-Path (Join-Path $InstallDir ".git")) {
        Write-Host "Updating $InstallDir..."
        git -C $InstallDir pull --ff-only origin main | Out-Null
    } else {
        Write-Host "Cloning opencode-ip-rotation into $InstallDir..."
        $TmpClone = Join-Path $env:TEMP ("oipr-" + [guid]::NewGuid().ToString("N"))
        git clone --depth 1 $RepoUrl $TmpClone
        Copy-Item -Force -Recurse (Join-Path $TmpClone "*") $InstallDir
        Remove-Item -Recurse -Force $TmpClone
    }
} else {
    Write-Host "Downloading opencode-ip-rotation into $InstallDir..."
    Invoke-WebRequest -UseBasicParsing "$RawBase/opencode_ip_rotation.py" -OutFile (Join-Path $InstallDir "opencode_ip_rotation.py")
    Invoke-WebRequest -UseBasicParsing "$RawBase/opencode-ip-rotation.sh" -OutFile (Join-Path $InstallDir "opencode-ip-rotation.sh")
    Invoke-WebRequest -UseBasicParsing "$RawBase/switch-proxy/tui.js" -OutFile (Join-Path $InstallDir "switch-proxy\tui.js")
}

$PyExe = $null
if (Get-Command python -ErrorAction SilentlyContinue) {
    $PyExe = "python"
} elseif (Get-Command py -ErrorAction SilentlyContinue) {
    $PyExe = "py"
} else {
    Write-Error "Python 3.10+ is required. Install from https://www.python.org/ or run: winget install Python.Python.3.12"
    exit 1
}

$PyArgs = if ($PyExe -eq "py") { @("-3") } else { @() }
& $PyExe @PyArgs (Join-Path $InstallDir "opencode_ip_rotation.py") install

# Install TUI plugin (/switch-proxy, /quota, /proxy-mode)
$OcCfgDir = if ($env:OPENCODE_CONFIG_DIR) {
    $env:OPENCODE_CONFIG_DIR
} else {
    Join-Path $env:USERPROFILE ".config\opencode"
}
$PluginDir = Join-Path $OcCfgDir "switch-proxy"
New-Item -ItemType Directory -Force -Path $PluginDir | Out-Null
$SrcTui = Join-Path $InstallDir "switch-proxy\tui.js"
if (Test-Path $SrcTui) {
    Copy-Item -Force $SrcTui (Join-Path $PluginDir "tui.js")
    $CliJson = Join-Path $OcCfgDir "cli.json"
    & $PyExe @PyArgs -c 'import json,os,sys; p=sys.argv[1]; d=json.load(open(p,encoding="utf-8")) if os.path.exists(p) else {"$schema":"https://opencode.ai/v2/cli.json"}; pl=d.setdefault("plugins",[]); "./switch-proxy" not in pl and pl.append("./switch-proxy"); open(p,"w",encoding="utf-8").write(json.dumps(d,indent=2)+"\n")' $CliJson
}

# Prepend BinDir to User PATH
$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$Parts = @()
if ($UserPath) {
    $Parts = $UserPath -split ";" | Where-Object { $_ -and ($_.TrimEnd("\") -ne $BinDir.TrimEnd("\")) }
}
$NewUserPath = (@($BinDir) + $Parts) -join ";"
[Environment]::SetEnvironmentVariable("Path", $NewUserPath, "User")
if (($env:Path -split ";") -notcontains $BinDir) {
    $env:Path = "$BinDir;$env:Path"
}

Write-Host ""
Write-Host "Done! Open a new terminal (or run directly here):" -ForegroundColor Green
Write-Host "  opencode-ip-rotation proxies add `"Server-1=http://user:pass@host:8888`""
Write-Host "  opencode-ip-rotation mode proxy-pool"
Write-Host "  opencode"
