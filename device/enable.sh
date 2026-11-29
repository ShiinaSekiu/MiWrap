#!/system/bin/sh
set -eu
umask 077

PACKAGE=com.miui.securitycenter
PROCESS=com.miui.securitycenter:ui
SERVICE=com.miui.gamebooster.service.GameBoosterTelecomManager
COMPONENT=$PACKAGE/$SERVICE
PROPERTY=wrap.$PROCESS
URI=content://com.miui.securitycenter.remoteprovider
KEY=security_adb_install_enable
FILES=/data/user/0/com.miui.securitycenter/files
LOCK=/data/local/tmp/.MiWrap.lock
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
mode=${1:---enable}
run_dir=
wrap_value=
started=0
wrap_owned=0

fail() { echo "ERROR: $1" >&2; exit "${2:-1}"; }

read_bool() {
    reply=$(timeout 10 content call --uri "$URI" --method callPreference --arg GET \
        --extra type:i:1 --extra key:s:"$KEY" --extra default:b:false 2>&1) || return 1
    case "$reply" in
        *"Result: Bundle"*"$KEY=true"*) echo true ;;
        *"Result: Bundle"*"$KEY=false"*) echo false ;;
        *) return 1 ;;
    esac
}

field() { sed -n "s/^$1=//p" "$run_dir/out/result"; }

cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    set +e
    if [ -n "$run_dir" ] && [ ! -L "$run_dir" ] && [ ! -L "$run_dir/out" ]; then
        rm -f "$run_dir/out/active"
    fi
    keep=0
    if [ "$wrap_owned" = 1 ]; then
        current=$(getprop "$PROPERTY")
        if [ "$current" = "$wrap_value" ]; then
            setprop "$PROPERTY" "" || keep=1
        elif [ -n "$current" ]; then
            echo 'CLEANUP: wrap 已被其他操作改变，未覆盖。' >&2
            keep=1
        fi
    fi
    if [ "$started" = 1 ]; then
        timeout 10 am stopservice --user 0 -n "$COMPONENT" >/dev/null 2>&1 || true
        clean=0
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
            state=$(timeout 5 dumpsys activity services "$SERVICE" 2>/dev/null)
            case "$state" in *'(nothing)'*) clean=1; break ;; esac
            sleep 0.2
        done
        if [ "$clean" = 1 ]; then
            echo 'CLEANUP: 服务记录已清除。'
        else
            echo 'CLEANUP_PENDING: 服务记录尚未清除；未强停整个安全中心。' >&2
            keep=1
        fi
    fi
    if [ "$keep" = 0 ] && [ -n "$run_dir" ]; then
        if [ -L "$run_dir" ] || [ -L "$run_dir/out" ] \
                || [ "$(stat -c %u "$run_dir" 2>/dev/null)" != 0 ]; then
            keep=1
        else
            rm -f "$run_dir/out/result" "$run_dir/out/result.tmp"
            if [ -d "$run_dir/out" ] && ! rmdir "$run_dir/out" 2>/dev/null; then
                keep=1
            else
                rm -f "$run_dir/w.sh" "$run_dir/b.jar" "$run_dir/mode" "$run_dir/token" \
                    "$run_dir/started"
                rmdir "$run_dir" 2>/dev/null || keep=1
            fi
        fi
    fi
    rmdir "$LOCK/recovery" 2>/dev/null || true
    if [ "$keep" = 0 ]; then
        rm -f "$LOCK/owner" "$LOCK/workspace"
        rmdir "$LOCK" 2>/dev/null || keep=1
    fi
    if [ "$keep" = 1 ]; then
        echo "CLEANUP: 保留恢复记录；检查后可运行 --cleanup。工作目录：$run_dir" >&2
        [ "$rc" = 0 ] && rc=4
    fi
    exit "$rc"
}

install_traps() {
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' HUP TERM
}

recover() {
    if [ ! -e "$LOCK" ] && [ ! -L "$LOCK" ]; then
        echo 'CLEANUP: 无遗留锁。'
        exit 0
    fi
    [ -d "$LOCK" ] && [ ! -L "$LOCK" ] \
        && [ "$(stat -c %u "$LOCK")" = 0 ] || fail '锁目录所有权异常，拒绝自动清理。' 2
    [ -f "$LOCK/owner" ] && [ ! -L "$LOCK/owner" ] || fail '缺少有效的锁所有者记录。' 2
    owner=$(cat "$LOCK/owner")
    case "$owner" in ''|*[!0-9]*|0) fail '锁所有者记录无效。' 2 ;; esac
    if kill -0 "$owner" 2>/dev/null; then fail '锁所有者进程仍存在，未接管。' 2; fi
    mkdir "$LOCK/recovery" 2>/dev/null || fail '另一次恢复或未完成的恢复记录存在。' 2
    trap 'rmdir "$LOCK/recovery" 2>/dev/null || true' EXIT
    [ "$(cat "$LOCK/owner")" = "$owner" ] || fail '锁所有者发生变化。' 2
    if kill -0 "$owner" 2>/dev/null; then fail '锁所有者进程仍存在，未接管。' 2; fi
    [ -f "$LOCK/workspace" ] && [ ! -L "$LOCK/workspace" ] || fail '缺少工作目录记录，需手动检查。' 2
    run_dir=$(cat "$LOCK/workspace")
    case "$run_dir" in
        "$FILES"/.uip.????????) ;;
        *) fail '工作目录不属于本工具。' 2 ;;
    esac
    suffix=${run_dir##*/.uip.}
    case "$suffix" in *[!a-zA-Z0-9]*) fail '工作目录名称无效。' 2 ;; esac
    [ -d "$FILES" ] && [ ! -L "$FILES" ] && [ -d "$run_dir" ] \
        && [ ! -L "$run_dir" ] && [ ! -L "$run_dir/out" ] \
        && [ "$(stat -c %u "$run_dir")" = 0 ] || fail '工作目录所有权或类型异常。' 2
    wrap_value="/system/bin/sh $run_dir/w.sh"
    current=$(getprop "$PROPERTY")
    [ -z "$current" ] || [ "$current" = "$wrap_value" ] || fail 'wrap 已属于其他操作，未接管。' 2
    if [ -f "$run_dir/started" ] && [ ! -L "$run_dir/started" ] \
            && [ "$(stat -c %u "$run_dir/started")" = 0 ]; then
        started=1
    else
        state=$(timeout 10 dumpsys activity services "$SERVICE") || fail '无法检查服务状态。' 2
        case "$state" in *'(nothing)'*) ;; *) fail '存在服务记录，但没有本工具的启动记录。' 2 ;; esac
    fi
    wrap_owned=1
    install_traps
    printf '%s\n' "$$" > "$LOCK/owner"
    echo 'CLEANUP: 恢复已退出控制端的清理流程。'
    exit 0
}

case "$mode" in
    --help|-h)
        echo '用法：su -c "sh enable.sh [--enable|--status|--check|--verify-write|--cleanup]"'
        echo '--enable       默认；未开启时才运行引导器'
        echo '--status       只读取当前开关'
        echo '--check        只验证正常 attach 和 Provider 读取'
        echo '--verify-write 即使已开启，也通过引导器重复 SET true'
        echo '--cleanup      恢复已退出控制端的遗留清理，不修改开关'
        exit 0 ;;
    --enable|--status|--check|--verify-write|--cleanup) ;;
    *) fail '未知参数，请使用 --help。' 2 ;;
esac
[ "$#" -le 1 ] || fail '只接受一个操作参数。' 2
[ "$(id -u)" = 0 ] || fail '需要 root。' 2
for command in content timeout getprop setprop am dumpsys cmd stat mktemp restorecon pidof grep sed seq cat; do
    command -v "$command" >/dev/null || fail "缺少系统命令：$command" 2
done
[ "$(timeout 10 am get-current-user)" = 0 ] || fail '当前仅支持设备主用户 0。' 2
[ "$mode" != --cleanup ] || recover
before=$(read_bool) || fail '无法从安全中心读取布尔值，未修改设备。' 2
echo "USB_INSTALL=$before"
[ "$mode" != --status ] || exit 0
if [ "$mode" = --enable ] && [ "$before" = true ]; then
    echo 'ALREADY_ENABLED: 无需启动目标进程。'
    exit 0
fi

[ -f "$HERE/bootstrap.jar" ] && [ -f "$HERE/wrapper.sh" ] || fail '缺少 bootstrap.jar 或 wrapper.sh。' 2
mkdir "$LOCK" 2>/dev/null || fail "另一次执行或遗留锁存在：$LOCK；检查后可运行 --cleanup。" 2
install_traps
printf '%s\n' "$$" > "$LOCK/owner"
[ -z "$(getprop "$PROPERTY")" ] || fail '目标已有 wrap 配置，未接管。' 2
if pidof "$PROCESS" >/dev/null; then fail '目标 :ui 进程已在运行，未停止它。' 2; fi
service_info=$(timeout 10 cmd package query-services --user 0 -n "$COMPONENT") || fail '无法查询目标组件。' 2
printf '%s\n' "$service_info" | grep -q '^1 services found:' || fail '目标服务不存在或不唯一。' 2
printf '%s\n' "$service_info" | sed 's/^[[:space:]]*//' | grep -Fxq "processName=$PROCESS" || fail '目标服务进程与已验证配置不符。' 2
printf '%s\n' "$service_info" | grep -q '^[[:space:]]*uid=1000[[:space:]]' || fail '目标应用不是 system UID。' 2
service_state=$(timeout 10 dumpsys activity services "$SERVICE") || fail '无法检查服务状态。' 2
case "$service_state" in *'(nothing)'*) ;; *) fail '目标服务已有运行或 pending 记录，未接管。' 2 ;; esac
[ -d "$FILES" ] && [ ! -L "$FILES" ] || fail '目标私有目录不符合预期。' 2

run_dir=$(mktemp -d "$FILES/.uip.XXXXXXXX")
printf '%s\n' "$run_dir" > "$LOCK/workspace"
chown 0:1000 "$run_dir"
chmod 0750 "$run_dir"
mkdir "$run_dir/out"
chown 1000:1000 "$run_dir/out"
chmod 0700 "$run_dir/out"
cp "$HERE/bootstrap.jar" "$run_dir/b.jar"
cp "$HERE/wrapper.sh" "$run_dir/w.sh"
printf '%s\n' "${run_dir##*/}" > "$run_dir/token"
if [ "$mode" = --check ]; then operation=check; else operation=write; fi
printf '%s\n' "$operation" > "$run_dir/mode"
: > "$run_dir/out/active"
chown 0:1000 "$run_dir/b.jar" "$run_dir/w.sh" "$run_dir/token" "$run_dir/mode"
chmod 0440 "$run_dir/b.jar" "$run_dir/token" "$run_dir/mode"
chmod 0550 "$run_dir/w.sh"
restorecon -R "$run_dir"
wrap_value="/system/bin/sh $run_dir/w.sh"
[ "${#wrap_value}" -le 91 ] || fail 'wrap 属性超过系统长度限制。' 2
wrap_owned=1
setprop "$PROPERTY" "$wrap_value"
[ "$(getprop "$PROPERTY")" = "$wrap_value" ] || fail 'wrap 设置未生效。'
: > "$run_dir/started"
started=1
start_output=$(timeout 10 am startservice --user 0 -n "$COMPONENT" 2>&1) || fail '目标服务启动失败。'
case "$start_output" in *'Error:'*) fail '目标服务启动失败。' ;; esac
echo 'BOOTSTRAP: 等待正常应用初始化。'

for attempt in $(seq 1 150); do
    [ ! -s "$run_dir/out/result" ] || break
    sleep 0.2
done
[ -s "$run_dir/out/result" ] || fail '引导器结果超时；请用 --status 核对当前值。'
[ "$(field protocol)" = 1 ] && [ "$(field token)" = "${run_dir##*/}" ] || fail '结果协议或执行标识不匹配。'
if [ "$(field status)" != ok ]; then
    echo "BOOTSTRAP_ERROR=$(field code) CLASS=$(field error_class) ATTACHED=$(field attached)" >&2
    exit 1
fi
[ "$(field uid)" = 1000 ] && [ "$(field attached)" = true ] || fail '结果未确认正常应用身份。'
after=$(read_bool) || fail '控制端无法完成独立读回。'
if [ "$operation" = write ] && [ "$after" != true ]; then fail '写入后开关仍未开启。'; fi
printf 'RESULT=ok MODE=%s BEFORE=%s AFTER=%s PID=%s ATTACHED=true\n' \
    "$operation" "$(field before)" "$after" "$(field pid)"
