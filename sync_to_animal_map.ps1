# 把工作副本里最新的脚本 / 着色器 / 场景 / 文档 / 贴图导入设置同步到 D:\animal-map，并重建导入缓存。
# 用法（PowerShell）：
#   powershell -ExecutionPolicy Bypass -File "C:\Users\f\AppData\Local\Doubao\User Data\Profile 1\.doubao\agent_mode\workspace\sakura-godot\sync_to_animal_map.ps1"
param(
    [string]$Src = "C:\Users\f\AppData\Local\Doubao\User Data\Profile 1\.doubao\agent_mode\workspace\sakura-godot",
    [string]$Dst = "D:\animal-map",
    [string]$Godot = "D:\Godot\Godot_v4.7-stable_win64.exe\Godot_v4.7-stable_win64_console.exe"
)

$ErrorActionPreference = "Stop"
Write-Host "源: $Src"
Write-Host "目标: $Dst"

foreach ($d in @("scripts", "shaders", "scenes", "docs")) {
    $to = Join-Path $Dst $d
    if (-not (Test-Path $to)) { New-Item -ItemType Directory -Path $to | Out-Null }
    Copy-Item -Path (Join-Path $Src "$d\*") -Destination $to -Recurse -Force
    Write-Host "  同步 $d"
}

Copy-Item -Path (Join-Path $Src "project.godot") -Destination (Join-Path $Dst "project.godot") -Force
Write-Host "  同步 project.godot"

$srcData = Join-Path $Src "data"
$dstData = Join-Path $Dst "data"
if (-not (Test-Path $dstData)) {
    Write-Host "  目标缺少 data\，整目录复制（约 236 MB，需要一点时间）"
    Copy-Item -Path $srcData -Destination $dstData -Recurse -Force
} else {
    Copy-Item -Path (Join-Path $srcData "scene.json") -Destination $dstData -Force
    if (-not (Test-Path (Join-Path $dstData "geo.bin"))) {
        Copy-Item -Path (Join-Path $srcData "geo.bin") -Destination $dstData -Force
    }
    Copy-Item -Path (Join-Path $srcData "tex\*.png.import") -Destination (Join-Path $dstData "tex") -Force
    Write-Host "  同步 scene.json + 192 个 .import"
}

# 让 Godot 重新导入贴图（mipmaps 开关是靠 .import 生效的）
# 临时目录统一放在 .tmp\，跑完就删，不污染工程（.tmp 已在 .gitignore 里）
$tmp = Join-Path $Dst ".tmp"
$env:APPDATA = Join-Path $tmp "appdata"
$env:LOCALAPPDATA = Join-Path $tmp "localappdata"
New-Item -ItemType Directory -Force -Path $env:APPDATA, $env:LOCALAPPDATA | Out-Null
$log = Join-Path $tmp "import.log"
Write-Host "重建导入缓存..."
& $Godot --headless --path "$Dst" --import *> $log
if (Test-Path $log) {
    $tail = Get-Content $log -Tail 4
    Write-Host "导入日志末尾:"
    $tail | ForEach-Object { Write-Host "  $_" }
    Copy-Item $log (Join-Path $Dst "docs\last-import.log") -Force
}
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "临时目录已清理。完整日志留在 docs\last-import.log"
Write-Host ""
Write-Host "直接运行: & '$Godot' --path '$Dst'"
Write-Host "编辑器:   & 'D:\Godot\Godot_v4.7-stable_win64.exe\Godot_v4.7-stable_win64.exe' --path '$Dst' --editor"
