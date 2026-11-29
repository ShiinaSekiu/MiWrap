#requires -Version 7.4
[CmdletBinding()]
param(
    [string]$Sdk = ($env:ANDROID_SDK_ROOT ? $env:ANDROID_SDK_ROOT : $env:ANDROID_HOME),
    [ValidateRange(26, 1000)][int]$Api = 36,
    [string]$BuildTools = '36.0.0',
    [switch]$Package
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# javac / java 以非零退出码结束时，同样按 Stop 终止脚本（PowerShell 7.4+）。
$PSNativeCommandUseErrorActionPreference = $true
$root = $PSScriptRoot

function Get-JdkTool([string]$Name) {
    $executable = $IsWindows ? "$Name.exe" : $Name
    if ($env:JAVA_HOME) {
        $candidate = Join-Path $env:JAVA_HOME "bin/$executable"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $command = Get-Command $executable -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    throw "缺少 JDK 工具：$Name"
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

if (-not $Sdk) { throw '请设置 ANDROID_SDK_ROOT，或传入 -Sdk。' }
$Sdk = Convert-Path -LiteralPath $Sdk
$android = Join-Path $Sdk "platforms/android-$Api/android.jar"
$d8 = Join-Path $Sdk "build-tools/$BuildTools/lib/d8.jar"
if (-not (Test-Path -LiteralPath $android -PathType Leaf) -or -not (Test-Path -LiteralPath $d8 -PathType Leaf)) {
    throw '指定的 Android SDK Platform 或 Build Tools 尚未安装。'
}
$javac = Get-JdkTool 'javac'
$java = Get-JdkTool 'java'
$classes = Join-Path $root 'build/classes'
$dist = Join-Path $root 'dist'
if (Test-Path -LiteralPath $classes) { Remove-Item -LiteralPath $classes -Recurse -Force -Confirm:$false }
New-Item -ItemType Directory -Path $classes, $dist -Force | Out-Null
$sources = @(Get-ChildItem -LiteralPath (Join-Path $root 'src') -Filter '*.java' -File -Recurse | Sort-Object FullName)
if ($sources.Count -eq 0) { throw '没有找到 Java 源文件。' }
& $javac --release 8 -Xlint:-options -encoding UTF-8 -classpath $android -d $classes $sources.FullName
$classFiles = @(Get-ChildItem -LiteralPath $classes -Filter '*.class' -File -Recurse | Sort-Object FullName)
& $java -cp $d8 com.android.tools.r8.D8 --min-api 26 --lib $android `
    --output (Join-Path $dist 'bootstrap.jar') $classFiles.FullName
foreach ($name in @('enable.sh', 'wrapper.sh')) {
    $text = (Get-Content -LiteralPath (Join-Path $root "device/$name") -Raw -Encoding utf8) -replace "`r`n", "`n"
    Set-Content -LiteralPath (Join-Path $dist $name) -Value $text -NoNewline -Encoding utf8NoBOM
}
$manifest = [ordered]@{
    format = 1
    android_api = $Api
    min_api = 26
    build_tools = $BuildTools
    artifacts = [ordered]@{}
    sources = [ordered]@{}
}
foreach ($name in @('enable.sh', 'wrapper.sh', 'bootstrap.jar')) {
    $manifest.artifacts[$name] = Get-Sha256 (Join-Path $dist $name)
}
$sourcePaths = @($sources.FullName) + @((Join-Path $root 'device/enable.sh'),
    (Join-Path $root 'device/wrapper.sh'), $PSCommandPath)
Push-Location -LiteralPath $root
try {
    foreach ($path in $sourcePaths) {
        $relative = (Resolve-Path -LiteralPath $path -Relative) -replace '^\.[\\/]' -replace '\\', '/'
        $manifest.sources[$relative] = Get-Sha256 $path
    }
}
finally { Pop-Location }
$json = ($manifest | ConvertTo-Json -Depth 5) -replace "`r`n", "`n"
Set-Content -LiteralPath (Join-Path $dist 'manifest.json') -Value "$json`n" -NoNewline -Encoding utf8NoBOM
Write-Host "构建完成：$dist"

if ($Package) {
    $files = @('dist/enable.sh', 'dist/wrapper.sh', 'dist/bootstrap.jar', 'dist/manifest.json',
        'README.md', 'VALIDATION.md', 'LICENSE')
    foreach ($name in $files) {
        if (-not (Test-Path -LiteralPath (Join-Path $root $name) -PathType Leaf)) { throw "缺少分发文件：$name" }
    }
    $release = Join-Path $root 'release'
    $staging = Join-Path $root 'build/package/MiWrap'
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -Confirm:$false }
    New-Item -ItemType Directory -Path $release, (Join-Path $staging 'dist') -Force | Out-Null
    foreach ($name in $files) {
        Copy-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $staging $name)
    }
    $archivePath = Join-Path $release 'MiWrap.zip'
    # Compress-Archive 会把 -DestinationPath 当通配符解析：路径含 [ ] 时找不到目录，
    # 它的 -Force 也删不掉旧包（会把条目重复追加进去）。所以先按字面路径删除旧包，
    # 再给通配符字符 [ ] * ? ` 逐个加上反引号转义后传入。
    if (Test-Path -LiteralPath $archivePath) { Remove-Item -LiteralPath $archivePath -Force -Confirm:$false }
    Compress-Archive -LiteralPath $staging -DestinationPath ($archivePath -replace '[][*?`]', '`$&') -CompressionLevel Optimal
    $checksum = (Get-Sha256 $archivePath) + "  MiWrap.zip`n"
    Set-Content -LiteralPath (Join-Path $release 'SHA256SUMS') -Value $checksum -NoNewline -Encoding utf8NoBOM
    Write-Host "打包完成：$archivePath"
}
