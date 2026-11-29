#!/system/bin/sh

run_bootstrap() {
    dir=${0%/*}
    [ -r "$dir/b.jar" ] && [ -r "$dir/mode" ] && [ -r "$dir/token" ] || return 1
    [ "$#" -gt 0 ] || return 1
    app_process=$1
    shift
    case "$app_process" in
        /system/bin/app_process32|/system/bin/app_process64) ;;
        *) return 1 ;;
    esac
    if [ "$(readlink -f /system/bin/app_process)" = "$app_process" ]; then
        app_process=/system/bin/app_process
    fi
    prefix=0
    count=$#
    while [ "$prefix" -lt "$count" ] && [ "$1" != com.android.internal.os.WrapperInit ]; do
        set -- "$@" "$1"
        shift
        prefix=$((prefix + 1))
    done
    [ "$#" -ge "$((prefix + 4))" ] || return 1
    shift
    pipe_fd=$1
    target_sdk=$2
    shift 2
    [ "$1" = android.app.ActivityThread ] || return 1
    mode=$(cat "$dir/mode") || return 1
    token=$(cat "$dir/token") || return 1
    case "$mode" in check|write) ;; *) return 1 ;; esac
    case "$token" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
    [ "${#token}" -le 80 ] || return 1
    for number in "$pipe_fd" "$target_sdk"; do
        case "$number" in ''|*[!0-9]*) return 1 ;; esac
        [ "${#number}" -le 10 ] && [ "$number" -le 2147483647 ] || return 1
    done
    trailing=$(($# - prefix))
    set -- "$@" com.android.internal.os.WrapperInit "$pipe_fd" "$target_sdk" \
        -cp "$dir/b.jar" moe.sekiu.usbinstall.Bootstrap "$dir/out" "$token" "$mode"
    while [ "$trailing" -gt 0 ]; do
        set -- "$@" "$1"
        shift
        trailing=$((trailing - 1))
    done
    exec "$app_process" "$@"
}

# 在进入新 VM 前发现参数不兼容时，仍执行系统原来的启动命令。
run_bootstrap "$@"
exec "$@"
