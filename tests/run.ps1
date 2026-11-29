#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$BashPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
$script:TestCount = 0
$script:GroupCount = 0
$script:Failures = @()

function Write-TestText {
    param([string]$Path, [AllowEmptyString()][string]$Text)
    $Text -replace "`r`n", "`n" | Set-Content -LiteralPath $Path -Encoding utf8NoBOM -NoNewline
}

function Read-TestText {
    param([string]$Path)
    return (Get-Content -LiteralPath $Path -Raw -Encoding utf8) ?? ''
}

function ConvertTo-ShellPath {
    param([string]$Path)
    $result = $Path -replace '\\', '/'
    if ($IsWindows -and $result -match '^([A-Za-z]):/(.*)$') {
        return '/' + $Matches[1].ToLowerInvariant() + '/' + $Matches[2]
    }
    return $result
}

function ConvertTo-ShellLiteral {
    param([AllowEmptyString()][string]$Value)
    return "'" + $Value.Replace("'", "'\''") + "'"
}

function Invoke-TestProcess {
    param(
        [string]$FilePath,
        [AllowEmptyCollection()][string[]]$Arguments = @(),
        [hashtable]$Environment = @{},
        [int]$TimeoutSeconds = 25
    )
    $startInfo = [System.Diagnostics.ProcessStartInfo]@{
        FileName = $FilePath
        UseShellExecute = $false
        CreateNoWindow = $true
        WorkingDirectory = $script:ProjectRoot
        RedirectStandardOutput = $true
        RedirectStandardError = $true
        StandardOutputEncoding = [System.Text.Encoding]::UTF8
        StandardErrorEncoding = [System.Text.Encoding]::UTF8
    }
    foreach ($argument in $Arguments) { $startInfo.ArgumentList.Add($argument) }
    $startInfo.Environment['MSYS_NO_PATHCONV'] = '1'
    $null = $startInfo.Environment.Remove('BASH_ENV')
    $null = $startInfo.Environment.Remove('ENV')
    foreach ($key in $Environment.Keys) { $startInfo.Environment[$key] = $Environment[$key] }
    $childProcess = [System.Diagnostics.Process]@{ StartInfo = $startInfo }
    $started = $false
    try {
        $started = $childProcess.Start()
        $stdout = $childProcess.StandardOutput.ReadToEndAsync()
        $stderr = $childProcess.StandardError.ReadToEndAsync()
        $completion = [System.Threading.Tasks.Task]::WhenAll([System.Threading.Tasks.Task[]]@(
            $childProcess.WaitForExitAsync(), $stdout, $stderr
        ))
        if (-not $completion.Wait($TimeoutSeconds * 1000)) {
            if (-not $childProcess.HasExited) {
                $childProcess.Kill($true)
                $null = $childProcess.WaitForExit(5000)
                $null = $completion.Wait(5000)
            }
            throw "测试进程超时（${TimeoutSeconds} 秒），已终止本次进程树。"
        }
        return [pscustomobject]@{
            ExitCode = $childProcess.ExitCode
            Stdout = $stdout.Result
            Stderr = $stderr.Result
        }
    }
    finally {
        if ($started -and -not $childProcess.HasExited) {
            $childProcess.Kill($true)
            $null = $childProcess.WaitForExit(5000)
        }
        $childProcess.Dispose()
    }
}

function Find-TestBash {
    param([string]$RequestedPath)
    $candidates = if ($RequestedPath) {
        $RequestedPath
    }
    elseif ($IsWindows) {
        foreach ($key in @('HKCU:\SOFTWARE\GitForWindows', 'HKLM:\SOFTWARE\GitForWindows')) {
            $installation = Get-ItemProperty -LiteralPath $key -Name InstallPath -ErrorAction SilentlyContinue
            if ($installation) { Join-Path $installation.InstallPath 'bin/bash.exe' }
        }
        foreach ($base in @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)) {
            if ($base) {
                Join-Path $base 'Git/bin/bash.exe'
                Join-Path $base 'Programs/Git/bin/bash.exe'
            }
        }
        foreach ($gitCommand in @(Get-Command git.exe -CommandType Application -All -ErrorAction SilentlyContinue)) {
            $gitRoot = Split-Path (Split-Path $gitCommand.Source -Parent) -Parent
            Join-Path $gitRoot 'bin/bash.exe'
            Join-Path $gitRoot 'usr/bin/bash.exe'
        }
        foreach ($bashCommand in @(Get-Command bash.exe -CommandType Application -All -ErrorAction SilentlyContinue)) {
            if ($bashCommand.Source -notmatch '(?i)[\\/]Windows[\\/]|[\\/]WindowsApps[\\/]') {
                $bashCommand.Source
            }
        }
    }
    else {
        foreach ($bashCommand in @(Get-Command bash -CommandType Application -All -ErrorAction SilentlyContinue)) {
            $bashCommand.Source
        }
        '/bin/bash'
    }
    foreach ($candidate in $candidates | Select-Object -Unique) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        try {
            $probe = Invoke-TestProcess -FilePath $candidate -Arguments @(
                '--noprofile', '--norc', '-c', 'test -n "$BASH_VERSION" && printf "%s\n" "$BASH_VERSION" && uname -s'
            ) -TimeoutSeconds 5
            if ($probe.ExitCode -eq 0 -and (!$IsWindows -or $probe.Stdout -match '(?m)^(MINGW|MSYS)')) {
                return (Get-Item -LiteralPath $candidate).FullName
            }
        }
        catch { }
    }
    throw '未找到可用的 Bash；Windows 请安装 Git for Windows，或用 -BashPath 指定其 bash.exe（不支持 WSL shim）。'
}

function Invoke-TestBash {
    param(
        [string[]]$Arguments,
        [hashtable]$Environment = @{},
        [int]$TimeoutSeconds = 25
    )
    Invoke-TestProcess -FilePath $script:BashExecutable -Arguments (@('--noprofile', '--norc') + $Arguments) `
        -Environment $Environment -TimeoutSeconds $TimeoutSeconds
}

function New-TestDirectory {
    $tempRoot = if ($IsWindows) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $path = Join-Path $tempRoot ('mw {0:x6}' -f (Get-Random -Maximum 0x1000000))
    return (New-Item -ItemType Directory -Path $path).FullName
}

function Remove-TestDirectory {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Container) {
        if (-not $IsWindows) {
            $result = Invoke-TestBash -Arguments @('-c', 'chmod -R u+rwX -- "$1"', 'test', (ConvertTo-ShellPath $Path))
            Assert-Equal $result.ExitCode 0 $result.Stderr
        }
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
}

function Read-TestNulFields {
    param([string]$Path)
    $text = Read-TestText $Path
    if ($text.Length -eq 0) { return ,([string[]]@()) }
    Assert-True ($text[-1] -eq "`0") '参数日志缺少末尾 NUL。'
    return ,($text -replace "`0\z" -split "`0")
}

function Assert-True {
    param([bool]$Condition, [string]$Message = '断言失败。')
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param([AllowNull()]$Actual, [AllowNull()]$Expected, [string]$Context = '')
    if ($Actual -cne $Expected) {
        throw "预期 <$Expected>，实际 <$Actual>。$Context"
    }
}

function Assert-Contains {
    param([string]$Text, [string]$Expected)
    Assert-True ($Text.Contains($Expected)) "输出缺少 <$Expected>。实际输出：$Text"
}

function Assert-Sequence {
    param([AllowEmptyCollection()][object[]]$Actual, [AllowEmptyCollection()][object[]]$Expected)
    Assert-Equal $Actual.Count $Expected.Count '参数数量不同。'
    for ($index = 0; $index -lt $Expected.Count; $index++) {
        Assert-Equal $Actual[$index] $Expected[$index] "参数索引 $index。"
    }
}

function Invoke-TestGroup {
    param([string]$Name, [scriptblock]$Body)
    $script:GroupCount++
    Write-Host $Name
    & $Body
}

function Invoke-TestCase {
    param([string]$Name, [scriptblock]$Body)
    $script:TestCount++
    try {
        & $Body
        Write-Host "  通过 $Name"
    }
    catch {
        $message = "${Name}：$($_.Exception.Message)"
        $script:Failures += $message
        Write-Host "  失败 $message" -ForegroundColor Red
        Write-Host $_.ScriptStackTrace
    }
}

$script:BashExecutable = Find-TestBash $BashPath
Write-Host "Bash：$script:BashExecutable"
. (Join-Path $PSScriptRoot 'test_controller.ps1')
. (Join-Path $PSScriptRoot 'test_wrapper.ps1')
Write-Host "共 $script:GroupCount 组，$script:TestCount 个子场景，失败 $($script:Failures.Count) 个。"
if ($script:Failures.Count -gt 0) { exit 1 }
exit 0
