$script:WrapperEntry = 'com.android.internal.os.WrapperInit'
$script:ActivityEntry = 'android.app.ActivityThread'

function Get-StandardWrapperArguments {
    param([string]$Binary = '/system/bin/app_process64')
    return ,@($Binary, '-Xcompiler-option', '--generate-mini-debug-info', '/system/bin',
        '--application', '--nice-name=com.miui.securitycenter:ui', $script:WrapperEntry,
        '37', '36', $script:ActivityEntry, 'seq=123')
}

function Invoke-WrapperCase {
    param(
        [string[]]$CommandArguments,
        [AllowEmptyString()][string]$Token = '.uip.ABC12345',
        [string]$Mode = 'check',
        [string]$Resolved = '',
        [switch]$Missing
    )
    $work = New-TestDirectory
    try {
        Write-TestText (Join-Path $work 'b.jar') 'fixture'
        Write-TestText (Join-Path $work 'mode') $Mode
        if (-not $Missing) { Write-TestText (Join-Path $work 'token') $Token }
        $source = Read-TestText (Join-Path $script:ProjectRoot 'device/wrapper.sh')
        $source = $source.Replace('exec "$app_process" "$@"', 'exec "$MOCK_EXEC" "$app_process" "$@"')
        $source = $source.Replace('exec "$@"', 'exec "$MOCK_EXEC" "$@"')
        Write-TestText (Join-Path $work 'w.sh') $source
        $capture = @'
#!/usr/bin/env bash
printf '%s\0' "$@" > "$WRAPPER_CAPTURE"
'@
        Write-TestText (Join-Path $work 'capture') ($capture + "`n")
        $readlink = @'
#!/usr/bin/env bash
printf '%s\n' "$MOCK_RESOLVED"
'@
        Write-TestText (Join-Path $work 'readlink') ($readlink + "`n")
        $shellWork = ConvertTo-ShellPath $work
        $environment = @{
            MOCK_EXEC = "$shellWork/capture"
            MOCK_RESOLVED = $Resolved
            WRAPPER_CAPTURE = "$shellWork/arguments"
            WRAPPER_ROOT = $shellWork
        }
        $commandLine = @'
chmod +x -- "$WRAPPER_ROOT/capture" "$WRAPPER_ROOT/readlink" || exit
export PATH="$WRAPPER_ROOT:$PATH"
exec "$BASH" "$@"
'@
        $result = Invoke-TestBash -Arguments (@('-c', $commandLine, 'test', "$shellWork/w.sh") + $CommandArguments) `
            -Environment $environment -TimeoutSeconds 10
        Assert-Equal $result.ExitCode 0 ($result.Stdout + $result.Stderr)
        return [pscustomobject]@{
            Arguments = Read-TestNulFields (Join-Path $work 'arguments')
            Work = $shellWork
        }
    }
    finally { Remove-TestDirectory $work }
}

Invoke-TestGroup 'wrapper：原样转发 VM 参数和应用参数' {
    Invoke-TestCase '空参数、空格、引号、特殊字符及 Unicode' {
        $standard = Get-StandardWrapperArguments
        $commandArguments = @($standard[0]) + @('-Xmx256m', '-Dfixture=a b;$HOME''"', '-cp', 'a path/with spaces') + $standard[1..($standard.Count - 1)]
        $commandArguments += @('empty=', '', 'argument with spaces', 'x;$(not-a-command)',
            '双引号"和单引号''', 'C:\a path\ending\', '*?[x]|&<>`$HOME', "line`nbreak", "tab`tvalue")
        $actual = Invoke-WrapperCase $commandArguments
        $split = $commandArguments.IndexOf($script:WrapperEntry)
        $expected = $commandArguments[0..($split + 2)] + @('-cp', ($actual.Work + '/b.jar'),
            'moe.sekiu.usbinstall.Bootstrap', ($actual.Work + '/out'), '.uip.ABC12345', 'check') + $commandArguments[($split + 3)..($commandArguments.Count - 1)]
        Assert-Sequence $actual.Arguments $expected
    }
}

Invoke-TestGroup 'wrapper：仅在别名解析结果一致时使用别名' {
    foreach ($variant in @(
        @('/system/bin/app_process64', '/system/bin/app_process64', '/system/bin/app_process'),
        @('/system/bin/app_process32', '/system/bin/app_process64', '/system/bin/app_process32'),
        @('/system/bin/app_process32', '/system/bin/app_process32', '/system/bin/app_process')
    )) {
        Invoke-TestCase "$($variant[0]) -> $($variant[1])" {
            $actual = Invoke-WrapperCase (Get-StandardWrapperArguments $variant[0]) -Resolved $variant[1]
            Assert-Equal $actual.Arguments[0] $variant[2]
            Assert-True ($actual.Arguments -ccontains 'moe.sekiu.usbinstall.Bootstrap')
        }
    }
}

Invoke-TestGroup 'wrapper：引导文件无效时执行原命令' {
    foreach ($variant in @(
        @{ Name = '空 token'; Options = @{ Token = '' } },
        @{ Name = 'token 含空格'; Options = @{ Token = 'bad token' } },
        @{ Name = 'token 超过 80 字符'; Options = @{ Token = 'x' * 81 } },
        @{ Name = '无效 mode'; Options = @{ Mode = 'invalid' } },
        @{ Name = '缺少 token'; Options = @{ Missing = $true } }
    )) {
        Invoke-TestCase $variant.Name {
            $commandArguments = Get-StandardWrapperArguments
            $options = $variant.Options
            $actual = Invoke-WrapperCase $commandArguments @options
            Assert-Sequence $actual.Arguments $commandArguments
        }
    }
}

Invoke-TestGroup 'wrapper：入口或数字字段不兼容时执行原命令' {
    $standard = Get-StandardWrapperArguments
    $variants = @(
        foreach ($replacement in @(
            @(0, '/other/app_process'), @(7, '3:4'), @(8, '2147483648'),
            @(7, ''), @(8, '-1'), @(9, 'other.Main')
        )) {
            $commandArguments = Get-StandardWrapperArguments
            $commandArguments[$replacement[0]] = $replacement[1]
            @{
                Name = "参数 $($replacement[0]) = <$($replacement[1])>"
                Arguments = $commandArguments
            }
        }
        @{ Name = '缺少 WrapperInit 后续参数'; Arguments = $standard[0..6] }
        @{ Name = '无 WrapperInit'; Arguments = @('/system/bin/app_process64', 'some.Main') }
    )
    foreach ($variant in $variants) {
        Invoke-TestCase $variant.Name {
            $actual = Invoke-WrapperCase $variant.Arguments
            Assert-Sequence $actual.Arguments $variant.Arguments
        }
    }
}
