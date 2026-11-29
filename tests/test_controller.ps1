function Read-ControllerCalls {
    param([string]$Path)
    $fields = Read-TestNulFields $Path
    $calls = @(for ($index = 0; $index -lt $fields.Count;) {
        $count = [int]$fields[$index++]
        Assert-True ($count -gt 0 -and $index + $count -le $fields.Count) '替身调用日志损坏。'
        ,$fields[$index..($index + $count - 1)]
        $index += $count
    })
    return ,$calls
}

function Invoke-ControllerCase {
    param([string]$Scenario, [string]$Operation = '--enable')
    $work = New-TestDirectory
    try {
        $bundle = Join-Path $work 'bundle'
        $mockbin = Join-Path $work 'bin'
        $files = Join-Path $work 'files'
        $lock = Join-Path $work 'lock'
        $null = New-Item -ItemType Directory -Path $bundle, $mockbin, $files
        $source = Read-TestText (Join-Path $script:ProjectRoot 'device/enable.sh')
        $source = $source.Replace('FILES=/data/user/0/com.miui.securitycenter/files',
            'FILES=' + (ConvertTo-ShellLiteral (ConvertTo-ShellPath $files)))
        $source = $source.Replace('LOCK=/data/local/tmp/.MiWrap.lock',
            'LOCK=' + (ConvertTo-ShellLiteral (ConvertTo-ShellPath $lock)))
        Write-TestText (Join-Path $bundle 'enable.sh') $source
        Write-TestText (Join-Path $bundle 'bootstrap.jar') 'mock fixture'
        Write-TestText (Join-Path $bundle 'wrapper.sh') 'mock fixture'
        foreach ($command in @('id', 'am', 'content', 'getprop', 'setprop', 'pidof', 'cmd', 'stat', 'restorecon', 'chown', 'dumpsys')) {
            $launcher = "#!/usr/bin/env bash`n" + 'exec "$BASH" "$MOCK_ANDROID" ' + $command + ' "$@"' + "`n"
            Write-TestText (Join-Path $mockbin $command) $launcher
        }
        Write-TestText (Join-Path $mockbin 'timeout') "#!/usr/bin/env bash`nshift`nexec `"`$@`"`n"
        Write-TestText (Join-Path $work 'value') ($Scenario -eq 'already_enabled' ? 'true' : 'false')
        $wrap = $Scenario -eq 'existing_wrap' ? '/original/private/wrapper' : ''
        $active = 'false'
        if ($Scenario -clike 'recover_*') {
            $null = New-Item -ItemType Directory -Path $lock
            $workspace = Join-Path $files '.uip.ABC12345'
            $null = New-Item -ItemType Directory -Path (Join-Path $workspace 'out') -Force
            foreach ($name in @('b.jar', 'w.sh', 'mode', 'token', 'started', 'out/active')) {
                Write-TestText (Join-Path $workspace $name) 'fixture'
            }
            Write-TestText (Join-Path $lock 'owner') "2147483647`n"
            Write-TestText (Join-Path $lock 'workspace') ((ConvertTo-ShellPath $workspace) + "`n")
            $wrap = '/system/bin/sh ' + (ConvertTo-ShellPath $workspace) + '/w.sh'
            $active = 'true'
            switch ($Scenario) {
                'recover_other_wrap' { $wrap = '/someone/else/wrapper' }
                'recover_bad_path' {
                    Write-TestText (Join-Path $lock 'workspace') ((ConvertTo-ShellPath (Join-Path $work 'outside')) + "`n")
                }
                'recover_unowned_service' { Remove-Item -LiteralPath (Join-Path $workspace 'started') }
            }
        }
        Write-TestText (Join-Path $work 'wrap') $wrap
        Write-TestText (Join-Path $work 'active') $active
        Write-TestText (Join-Path $work 'calls') ''
        $environment = @{
            MOCK_ROOT = ConvertTo-ShellPath $work
            MOCK_CASE = $Scenario
            MOCK_ANDROID = ConvertTo-ShellPath (Join-Path $PSScriptRoot 'mock_android.sh')
        }
        $commandLine = @'
chmod +x -- "$MOCK_ROOT/bin/"* || exit
export PATH="$MOCK_ROOT/bin:$PATH"
if [ "$MOCK_CASE" = recover_live ]; then printf '%s\n' "$$" > "$MOCK_ROOT/lock/owner"; fi
exec "$BASH" "$1" "$2"
'@
        $result = Invoke-TestBash -Arguments @('-c', $commandLine, 'test', (ConvertTo-ShellPath (Join-Path $bundle 'enable.sh')), $Operation) -Environment $environment
        return [pscustomobject]@{
            Result = $result
            State = [pscustomobject]@{
                Value = Read-TestText (Join-Path $work 'value')
                Wrap = Read-TestText (Join-Path $work 'wrap')
                Active = (Read-TestText (Join-Path $work 'active')) -eq 'true'
                Calls = Read-ControllerCalls (Join-Path $work 'calls')
            }
            Remaining = @(Get-ChildItem -LiteralPath $files -Force)
            Locked = Test-Path -LiteralPath $lock -PathType Container
        }
    }
    finally { Remove-TestDirectory $work }
}

function Test-ControllerCall {
    param($State, [string]$Command, [string]$FirstArgument = '')
    foreach ($call in $State.Calls) {
        if ($call[0] -eq $Command -and ($FirstArgument -eq '' -or ($call.Count -gt 1 -and $call[1] -eq $FirstArgument))) {
            return $true
        }
    }
    return $false
}

function Assert-NoControllerMutation {
    param($State)
    Assert-True (-not (Test-ControllerCall $State 'setprop')) '不应修改 wrap 属性。'
    Assert-True (-not (Test-ControllerCall $State 'am' 'startservice')) '不应启动服务。'
}

function Assert-ControllerExit {
    param($Case, [int]$Expected)
    Assert-Equal $Case.Result.ExitCode $Expected ($Case.Result.Stdout + $Case.Result.Stderr)
}

function Assert-ControllerClean {
    param($Case)
    Assert-Equal $Case.State.Wrap ''
    Assert-Equal $Case.Remaining.Count 0
    Assert-True (-not $Case.Locked) '锁目录应已清除。'
}

Invoke-TestGroup '控制器：只读取状态' {
    Invoke-TestCase 'normal --status' {
        $case = Invoke-ControllerCase 'normal' '--status'
        Assert-ControllerExit $case 0
        Assert-Contains $case.Result.Stdout 'USB_INSTALL=false'
        Assert-NoControllerMutation $case.State
        Assert-Equal $case.Remaining.Count 0
        Assert-True (-not $case.Locked)
    }
}

Invoke-TestGroup '控制器：已开启时不启动进程' {
    Invoke-TestCase 'already_enabled' {
        $case = Invoke-ControllerCase 'already_enabled'
        Assert-ControllerExit $case 0
        Assert-Contains $case.Result.Stdout 'ALREADY_ENABLED'
        Assert-NoControllerMutation $case.State
    }
}

Invoke-TestGroup '控制器：拒绝不支持或繁忙的环境' {
    foreach ($scenario in @('not_root', 'unreadable', 'busy_process', 'existing_wrap', 'wrong_process')) {
        Invoke-TestCase $scenario {
            $case = Invoke-ControllerCase $scenario
            Assert-ControllerExit $case 2
            Assert-NoControllerMutation $case.State
            Assert-Equal $case.Remaining.Count 0
            Assert-True (-not $case.Locked)
            Assert-True (($case.Result.Stdout + $case.Result.Stderr) -cnotlike '*/original/private/wrapper*')
        }
    }
}

Invoke-TestGroup '控制器：成功后清除属性、服务、工作目录及锁' {
    Invoke-TestCase 'normal --enable' {
        $case = Invoke-ControllerCase 'normal'
        Assert-ControllerExit $case 0
        Assert-Equal $case.State.Value 'true'
        Assert-True (-not $case.State.Active)
        Assert-ControllerClean $case
        Assert-Contains $case.Result.Stdout 'ATTACHED=true'
    }
}

Invoke-TestGroup '控制器：检查模式不修改开关' {
    Invoke-TestCase 'normal --check' {
        $case = Invoke-ControllerCase 'normal' '--check'
        Assert-ControllerExit $case 0
        Assert-Equal $case.State.Value 'false'
        Assert-ControllerClean $case
    }
}

Invoke-TestGroup '控制器：启动及引导失败后仍执行清理' {
    foreach ($scenario in @('start_error', 'helper_error')) {
        Invoke-TestCase $scenario {
            $case = Invoke-ControllerCase $scenario
            Assert-ControllerExit $case 1
            Assert-True (-not $case.State.Active)
            Assert-ControllerClean $case
        }
    }
}

Invoke-TestGroup '控制器：报告未完成的服务清理' {
    Invoke-TestCase 'cleanup_pending' {
        $case = Invoke-ControllerCase 'cleanup_pending'
        Assert-ControllerExit $case 4
        Assert-Equal $case.State.Wrap ''
        Assert-Contains $case.Result.Stderr 'CLEANUP_PENDING'
        Assert-True ($case.Remaining.Count -gt 0)
        Assert-True $case.Locked
    }
}

Invoke-TestGroup '控制器：不覆盖并发修改的 wrap' {
    Invoke-TestCase 'wrap_changed' {
        $case = Invoke-ControllerCase 'wrap_changed'
        Assert-ControllerExit $case 4
        Assert-Equal $case.State.Wrap '/changed/by/another/operation'
        Assert-True ($case.Remaining.Count -gt 0)
        Assert-True $case.Locked
    }
}

Invoke-TestGroup '控制器：无锁时无需恢复' {
    Invoke-TestCase 'normal --cleanup' {
        $case = Invoke-ControllerCase 'normal' '--cleanup'
        Assert-ControllerExit $case 0
        Assert-NoControllerMutation $case.State
        Assert-True (-not (Test-ControllerCall $case.State 'content'))
        Assert-Equal $case.Remaining.Count 0
        Assert-True (-not $case.Locked)
    }
}

Invoke-TestGroup '控制器：恢复已退出的控制端且不写开关' {
    Invoke-TestCase 'recover_normal' {
        $case = Invoke-ControllerCase 'recover_normal' '--cleanup'
        Assert-ControllerExit $case 0
        Assert-Equal $case.State.Value 'false'
        Assert-True (-not $case.State.Active)
        Assert-True (-not (Test-ControllerCall $case.State 'content'))
        Assert-True (-not (Test-ControllerCall $case.State 'am' 'startservice'))
        Assert-ControllerClean $case
    }
}

Invoke-TestGroup '控制器：拒绝接管存活进程或无归属资源' {
    foreach ($scenario in @('recover_live', 'recover_other_wrap', 'recover_bad_path', 'recover_unowned_service')) {
        Invoke-TestCase $scenario {
            $case = Invoke-ControllerCase $scenario '--cleanup'
            Assert-ControllerExit $case 2
            Assert-NoControllerMutation $case.State
            Assert-True (-not (Test-ControllerCall $case.State 'am' 'stopservice'))
            Assert-True ($case.Remaining.Count -gt 0)
            Assert-True $case.Locked
        }
    }
}
