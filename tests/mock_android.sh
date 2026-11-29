#!/usr/bin/env bash
set -eu

root=$MOCK_ROOT
scenario=$MOCK_CASE
name=$1
shift
printf '%s\0' "$(( $# + 1 ))" "$name" "$@" >> "$root/calls"

case "$name" in
    id)
        if [ "$scenario" = not_root ]; then printf '2000\n'; else printf '0\n'; fi ;;
    content)
        if [ "$scenario" = unreadable ]; then
            printf 'Result: null\n'
        else
            printf 'Result: Bundle[{security_adb_install_enable=%s}]\n' "$(< "$root/value")"
        fi ;;
    getprop) printf '%s\n' "$(< "$root/wrap")" ;;
    setprop) printf '%s' "$2" > "$root/wrap" ;;
    pidof)
        if [ "$scenario" = busy_process ]; then printf '123\n'; else exit 1; fi ;;
    cmd)
        printf '1 services found:\n'
        if [ "$scenario" = wrong_process ]; then
            printf ' processName=other.process\n'
        else
            printf ' processName=com.miui.securitycenter:ui\n'
        fi
        printf ' uid=1000 flags=0\n' ;;
    stat) printf '0\n' ;;
    restorecon|chown) ;;
    dumpsys)
        if [ "$(< "$root/active")" = true ]; then
            printf 'ServiceRecord: app=null startRequested=false\n'
        else
            printf 'ACTIVITY MANAGER SERVICES\n  (nothing)\n'
        fi ;;
    am)
        case "$1" in
            get-current-user) printf '0\n' ;;
            startservice)
                printf true > "$root/active"
                if [ "$scenario" = start_error ]; then
                    printf 'Error: rejected\n' >&2
                    exit 1
                fi
                workspaces=("$root"/files/.uip.*)
                workspace=${workspaces[0]}
                token=$(< "$workspace/token")
                before=$(< "$root/value")
                status=ok
                code=COMPLETED
                if [ "$scenario" = helper_error ]; then
                    status=error
                    code=TEST_ERROR
                elif [ "$(< "$workspace/mode")" = write ]; then
                    printf true > "$root/value"
                fi
                printf '%s\n' protocol=1 "token=$token" "status=$status" "code=$code" \
                    pid=12345 uid=1000 attached=true "before=$before" \
                    "after=$(< "$root/value")" error_class= > "$workspace/out/result"
                if [ "$scenario" = wrap_changed ]; then
                    printf /changed/by/another/operation > "$root/wrap"
                fi
                printf 'Starting service\n' ;;
            stopservice)
                if [ "$scenario" = cleanup_pending ]; then
                    printf true > "$root/active"
                else
                    printf false > "$root/active"
                fi
                printf 'Service stopped\n'
                exit 255 ;;
            *) exit 90 ;;
        esac ;;
    *) exit 91 ;;
esac
