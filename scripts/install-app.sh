#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
readonly SCRIPT_PATH="${0:A}"

ONEVIEW_INSTALL_TRANSACTION_STATE=idle
ONEVIEW_INSTALL_TRANSACTION_DESTINATION=""
ONEVIEW_INSTALL_TRANSACTION_BACKUP=""
ONEVIEW_INSTALL_TRANSACTION_HAD_DESTINATION=0
ONEVIEW_INSTALL_TRANSACTION_STAGING=""
ONEVIEW_INSTALL_TRANSACTION_LSREGISTER=""

rollback_active_installation() {
    [[ "$ONEVIEW_INSTALL_TRANSACTION_STATE" == replacing || \
       "$ONEVIEW_INSTALL_TRANSACTION_STATE" == replaced || \
       "$ONEVIEW_INSTALL_TRANSACTION_STATE" == committing ]] || return 0

    # Once the retired bundle has been removed, the verified replacement is the
    # only complete copy left. This is the commit point, even if a signal arrives
    # between removing the backup and updating the shell state.
    if [[ "$ONEVIEW_INSTALL_TRANSACTION_STATE" == committing && \
          "$ONEVIEW_INSTALL_TRANSACTION_HAD_DESTINATION" == 1 && \
          ! -d "$ONEVIEW_INSTALL_TRANSACTION_BACKUP" ]]; then
        ONEVIEW_INSTALL_TRANSACTION_STATE=committed
        return 0
    fi

    ONEVIEW_INSTALL_TRANSACTION_STATE=rolling_back
    local rollback_status=0
    /usr/bin/swift "$ROOT/scripts/atomic-app-replacer.swift" \
        terminate com.oneview.viewer || rollback_status=$?

    if [[ "$ONEVIEW_INSTALL_TRANSACTION_HAD_DESTINATION" == 1 ]]; then
        # During the atomic replacer call, the old app remains at destination
        # until the backup exists. A signal before that point needs no restore.
        if [[ -d "$ONEVIEW_INSTALL_TRANSACTION_BACKUP" ]]; then
            /usr/bin/swift "$ROOT/scripts/atomic-app-replacer.swift" \
                restore "$ONEVIEW_INSTALL_TRANSACTION_BACKUP" \
                "$ONEVIEW_INSTALL_TRANSACTION_DESTINATION" || rollback_status=$?
        fi
    elif [[ -e "$ONEVIEW_INSTALL_TRANSACTION_DESTINATION" ]]; then
        /bin/rm -rf "$ONEVIEW_INSTALL_TRANSACTION_DESTINATION" || rollback_status=$?
    fi

    if [[ -x "$ONEVIEW_INSTALL_TRANSACTION_LSREGISTER" && \
          -d "$ONEVIEW_INSTALL_TRANSACTION_DESTINATION" ]]; then
        ONEVIEW_INSTALL_ROLLBACK=1 "$ONEVIEW_INSTALL_TRANSACTION_LSREGISTER" \
            -f "$ONEVIEW_INSTALL_TRANSACTION_DESTINATION" || rollback_status=$?
    fi
    ONEVIEW_INSTALL_TRANSACTION_STATE=rolled_back
    return "$rollback_status"
}

finish_installation_transaction() {
    local reason="$1"
    local exit_code="$2"
    trap - EXIT HUP INT TERM

    if ! rollback_active_installation; then
        print -u2 "installation transaction was interrupted and rollback failed"
        exit_code=1
    fi
    [[ -z "$ONEVIEW_INSTALL_TRANSACTION_STAGING" ]] || \
        /bin/rm -rf "$ONEVIEW_INSTALL_TRANSACTION_STAGING"

    if [[ "$reason" == EXIT ]]; then
        return "$exit_code"
    fi
    exit "$exit_code"
}

exercise_post_replace_fault() {
    local fault="${ONEVIEW_INSTALL_FAULT_AFTER_REPLACE:-}"
    [[ -n "$fault" ]] || return 0
    [[ -z "${ONEVIEW_INSTALL_FAULT_PROOF:-}" ]] || \
        print -r -- "$fault" > "$ONEVIEW_INSTALL_FAULT_PROOF"
    case "$fault" in
        exit) return 91 ;;
        HUP|INT|TERM) /bin/kill -s "$fault" $$; /bin/sleep 1 ;;
        *) print -u2 "unknown installer fault: $fault"; return 2 ;;
    esac
}

install_application() {
    local policy="$1"
    local source="$2"
    local destination="$3"
    local parent="${destination:h}"
    local staging="$parent/.OneView.installing.$$"
    local backup_name=".OneView.backup.$$"
    local verifier="${ONEVIEW_INSTALL_STATIC_VERIFIER:-$ROOT/scripts/verify-app.sh}"
    local runtime_verifier="${ONEVIEW_INSTALL_RUNTIME_VERIFIER:-$ROOT/scripts/verify-app-runtime.sh}"
    local opener="${ONEVIEW_INSTALL_OPENER:-/usr/bin/open}"
    local lsregister="${ONEVIEW_INSTALL_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"

    [[ "$policy" == development || "$policy" == notarized ]] || {
        print -u2 "installer policy must be development or notarized"
        return 2
    }
    [[ -d "$source" ]] || { print -u2 "OneView.app not found: $source"; return 1; }
    "$verifier" --policy="$policy" "$source"
    /bin/mkdir -p "$parent"
    /bin/rm -rf "$staging"
    ONEVIEW_INSTALL_TRANSACTION_STATE=preparing
    ONEVIEW_INSTALL_TRANSACTION_DESTINATION="$destination"
    ONEVIEW_INSTALL_TRANSACTION_BACKUP="$parent/$backup_name"
    ONEVIEW_INSTALL_TRANSACTION_HAD_DESTINATION=0
    [[ -d "$destination" ]] && ONEVIEW_INSTALL_TRANSACTION_HAD_DESTINATION=1
    ONEVIEW_INSTALL_TRANSACTION_STAGING="$staging"
    ONEVIEW_INSTALL_TRANSACTION_LSREGISTER="$lsregister"
    trap 'finish_installation_transaction EXIT $?' EXIT
    trap 'finish_installation_transaction HUP 129' HUP
    trap 'finish_installation_transaction INT 130' INT
    trap 'finish_installation_transaction TERM 143' TERM

    /usr/bin/ditto "$source" "$staging"
    "$verifier" --policy="$policy" "$staging"
    local bundle_identifier
    bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$staging/Contents/Info.plist")"
    /usr/bin/swift "$ROOT/scripts/atomic-app-replacer.swift" terminate "$bundle_identifier"

    local installed_backup
    ONEVIEW_INSTALL_TRANSACTION_STATE=replacing
    installed_backup="$(/usr/bin/swift "$ROOT/scripts/atomic-app-replacer.swift" \
        replace "$staging" "$destination" "$backup_name")"
    ONEVIEW_INSTALL_TRANSACTION_BACKUP="$installed_backup"
    ONEVIEW_INSTALL_TRANSACTION_STATE=replaced
    export ONEVIEW_INSTALL_ACTIVE_BACKUP="$installed_backup"
    export ONEVIEW_INSTALL_DESTINATION="$destination"
    if exercise_post_replace_fault; then
        :
    else
        return $?
    fi

    rollback_installation() {
        rollback_active_installation
    }

    if ! "$verifier" --policy="$policy" "$destination"; then
        rollback_installation || {
            print -u2 "installation verification failed and the previous application could not be restored"
            return 1
        }
        print -u2 "installation verification failed; previous application was restored"
        return 1
    fi
    if [[ -x "$lsregister" ]] && ! "$lsregister" -f "$destination"; then
        rollback_installation || {
            print -u2 "Launch Services registration failed and rollback also failed"
            return 1
        }
        print -u2 "Launch Services registration failed; previous application was restored"
        return 1
    fi
    if ! "$runtime_verifier" "$destination"; then
        rollback_installation || {
            print -u2 "the exact installed application failed to launch and rollback also failed"
            return 1
        }
        print -u2 "the exact installed application failed to launch; previous application was restored"
        return 1
    fi
    if ! "$opener" "$destination"; then
        rollback_installation || {
            print -u2 "opening the installed application failed and rollback also failed"
            return 1
        }
        print -u2 "opening the installed application failed; previous application was restored"
        return 1
    fi

    ONEVIEW_INSTALL_TRANSACTION_STATE=committing
    if [[ -n "$installed_backup" ]] && ! /bin/rm -rf "$installed_backup"; then
        rollback_installation || {
            print -u2 "the retired application could not be removed and rollback also failed"
            return 1
        }
        print -u2 "the retired application could not be removed; previous application was restored"
        return 1
    fi
    ONEVIEW_INSTALL_TRANSACTION_STATE=committed
    unset ONEVIEW_INSTALL_ACTIVE_BACKUP ONEVIEW_INSTALL_DESTINATION
    trap - EXIT HUP INT TERM
    /bin/rm -rf "$staging"
    ONEVIEW_INSTALL_TRANSACTION_STAGING=""
    print -r -- "$destination"
}

create_fixture_app() {
    local app="$1"
    local marker="$2"
    /bin/mkdir -p "$app/Contents"
    /usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
    /usr/bin/plutil -insert CFBundleIdentifier -string "com.oneview.installer-fixture.$$" "$app/Contents/Info.plist"
    print -rn -- "$marker" > "$app/marker"
}

self_test() {
    local directory hooks source destination proof
    directory="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-installer.XXXXXX")"
    hooks="$directory/hooks"
    source="$directory/Source.app"
    destination="$directory/Applications/OneView.app"
    proof="$directory/backup-was-present"
    trap '/bin/rm -rf "$directory"' EXIT
    /bin/mkdir -p "$hooks" "${destination:h}"

    cat > "$hooks/static-verifier" <<'HOOK'
#!/bin/zsh
path="${argv[-1]}"
if [[ "${ONEVIEW_INSTALL_FAILURE_STAGE:-}" == verifier && \
      "$path" == "${ONEVIEW_INSTALL_DESTINATION:-}" ]]; then
    if [[ "${ONEVIEW_INSTALL_EXPECT_BACKUP:-1}" == 1 ]]; then
        [[ -n "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" && -d "$ONEVIEW_INSTALL_ACTIVE_BACKUP" ]] || exit 90
    else
        [[ -z "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" ]] || exit 90
    fi
    print verifier > "$ONEVIEW_INSTALL_PROOF"
    exit 1
fi
HOOK
    cat > "$hooks/lsregister" <<'HOOK'
#!/bin/zsh
if [[ "${ONEVIEW_INSTALL_FAILURE_STAGE:-}" == launchservices && \
      "${ONEVIEW_INSTALL_ROLLBACK:-}" != 1 ]]; then
    if [[ "${ONEVIEW_INSTALL_EXPECT_BACKUP:-1}" == 1 ]]; then
        [[ -n "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" && -d "$ONEVIEW_INSTALL_ACTIVE_BACKUP" ]] || exit 90
    else
        [[ -z "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" ]] || exit 90
    fi
    print launchservices > "$ONEVIEW_INSTALL_PROOF"
    exit 1
fi
HOOK
    cat > "$hooks/runtime-verifier" <<'HOOK'
#!/bin/zsh
if [[ "${ONEVIEW_INSTALL_EXPECT_BACKUP:-1}" == 1 ]]; then
    [[ -n "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" && -d "$ONEVIEW_INSTALL_ACTIVE_BACKUP" ]] || exit 90
else
    [[ -z "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" ]] || exit 90
fi
print "${ONEVIEW_INSTALL_FAILURE_STAGE:-success}" > "$ONEVIEW_INSTALL_PROOF"
[[ "${ONEVIEW_INSTALL_FAILURE_STAGE:-}" != runtime ]]
HOOK
    cat > "$hooks/opener" <<'HOOK'
#!/bin/zsh
if [[ "${ONEVIEW_INSTALL_EXPECT_BACKUP:-1}" == 1 ]]; then
    [[ -n "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" && -d "$ONEVIEW_INSTALL_ACTIVE_BACKUP" ]] || exit 90
else
    [[ -z "${ONEVIEW_INSTALL_ACTIVE_BACKUP:-}" ]] || exit 90
fi
print "${ONEVIEW_INSTALL_FAILURE_STAGE:-success}" > "$ONEVIEW_INSTALL_PROOF"
[[ "${ONEVIEW_INSTALL_FAILURE_STAGE:-}" != open ]]
HOOK
    /bin/chmod +x \
        "$hooks/static-verifier" "$hooks/lsregister" "$hooks/runtime-verifier" "$hooks/opener"

    local stage
    for stage in verifier launchservices runtime open; do
        /bin/rm -rf "$source" "$destination" "$proof"
        create_fixture_app "$source" new
        create_fixture_app "$destination" old
        if /usr/bin/env \
            ONEVIEW_INSTALL_STATIC_VERIFIER="$hooks/static-verifier" \
            ONEVIEW_INSTALL_LSREGISTER="$hooks/lsregister" \
            ONEVIEW_INSTALL_RUNTIME_VERIFIER="$hooks/runtime-verifier" \
            ONEVIEW_INSTALL_OPENER="$hooks/opener" \
            ONEVIEW_INSTALL_FAILURE_STAGE="$stage" \
            ONEVIEW_INSTALL_PROOF="$proof" \
            "$SCRIPT_PATH" --policy=development "$source" "$destination" >/dev/null 2>&1; then
            print -u2 "installer self-test failed: $stage failure was accepted"
            return 1
        fi
        [[ "$(<"$destination/marker")" == old && -f "$proof" ]] || {
            print -u2 "installer self-test failed: $stage did not retain and restore its backup"
            return 1
        }
        [[ -z "$(/usr/bin/find "${destination:h}" -maxdepth 1 -name '.OneView.backup.*' -print -quit)" ]] || {
            print -u2 "installer self-test failed: $stage left a retired backup"
            return 1
        }
    done

    local fault
    for fault in exit HUP INT TERM; do
        /bin/rm -rf "$source" "$destination" "$proof"
        create_fixture_app "$source" new
        create_fixture_app "$destination" old
        if /usr/bin/env \
            ONEVIEW_INSTALL_STATIC_VERIFIER="$hooks/static-verifier" \
            ONEVIEW_INSTALL_LSREGISTER="$hooks/lsregister" \
            ONEVIEW_INSTALL_RUNTIME_VERIFIER="$hooks/runtime-verifier" \
            ONEVIEW_INSTALL_OPENER="$hooks/opener" \
            ONEVIEW_INSTALL_FAULT_AFTER_REPLACE="$fault" \
            ONEVIEW_INSTALL_FAULT_PROOF="$proof" \
            "$SCRIPT_PATH" --policy=development "$source" "$destination" >/dev/null 2>&1; then
            print -u2 "installer self-test failed: post-replace $fault was accepted"
            return 1
        fi
        [[ "$(<"$destination/marker")" == old && "$(<"$proof")" == "$fault" ]] || {
            print -u2 "installer self-test failed: post-replace $fault did not restore the prior app"
            return 1
        }
        [[ -z "$(/usr/bin/find "${destination:h}" -maxdepth 1 \
            \( -name '.OneView.backup.*' -o -name '.OneView.installing.*' \) \
            -print -quit)" ]] || {
            print -u2 "installer self-test failed: post-replace $fault left transaction artifacts"
            return 1
        }
    done

    /bin/rm -rf "$source" "$destination" "$proof"
    create_fixture_app "$source" new
    create_fixture_app "$destination" old
    /usr/bin/env \
        ONEVIEW_INSTALL_STATIC_VERIFIER="$hooks/static-verifier" \
        ONEVIEW_INSTALL_LSREGISTER="$hooks/lsregister" \
        ONEVIEW_INSTALL_RUNTIME_VERIFIER="$hooks/runtime-verifier" \
        ONEVIEW_INSTALL_OPENER="$hooks/opener" \
        ONEVIEW_INSTALL_PROOF="$proof" \
        "$SCRIPT_PATH" --policy=development "$source" "$destination" >/dev/null
    [[ "$(<"$destination/marker")" == new && -f "$proof" ]] || {
        print -u2 "installer self-test failed: successful installation did not finish"
        return 1
    }
    [[ -z "$(/usr/bin/find "${destination:h}" -maxdepth 1 -name '.OneView.backup.*' -print -quit)" ]] || {
        print -u2 "installer self-test failed: successful installation retained its backup"
        return 1
    }

    /bin/rm -rf "$source" "$destination" "$proof"
    create_fixture_app "$source" new
    if /usr/bin/env \
        ONEVIEW_INSTALL_STATIC_VERIFIER="$hooks/static-verifier" \
        ONEVIEW_INSTALL_LSREGISTER="$hooks/lsregister" \
        ONEVIEW_INSTALL_RUNTIME_VERIFIER="$hooks/runtime-verifier" \
        ONEVIEW_INSTALL_OPENER="$hooks/opener" \
        ONEVIEW_INSTALL_EXPECT_BACKUP=0 \
        ONEVIEW_INSTALL_FAILURE_STAGE=open \
        ONEVIEW_INSTALL_PROOF="$proof" \
        "$SCRIPT_PATH" --policy=development "$source" "$destination" >/dev/null 2>&1; then
        print -u2 "installer self-test failed: first-install open failure was accepted"
        return 1
    fi
    [[ ! -e "$destination" && -f "$proof" ]] || {
        print -u2 "installer self-test failed: first-install rollback retained the failed application"
        return 1
    }

    for fault in exit HUP INT TERM; do
        /bin/rm -rf "$source" "$destination" "$proof"
        create_fixture_app "$source" new
        if /usr/bin/env \
            ONEVIEW_INSTALL_STATIC_VERIFIER="$hooks/static-verifier" \
            ONEVIEW_INSTALL_LSREGISTER="$hooks/lsregister" \
            ONEVIEW_INSTALL_RUNTIME_VERIFIER="$hooks/runtime-verifier" \
            ONEVIEW_INSTALL_OPENER="$hooks/opener" \
            ONEVIEW_INSTALL_EXPECT_BACKUP=0 \
            ONEVIEW_INSTALL_FAULT_AFTER_REPLACE="$fault" \
            ONEVIEW_INSTALL_FAULT_PROOF="$proof" \
            "$SCRIPT_PATH" --policy=development "$source" "$destination" >/dev/null 2>&1; then
            print -u2 "installer self-test failed: first-install post-replace $fault was accepted"
            return 1
        fi
        [[ ! -e "$destination" && "$(<"$proof")" == "$fault" ]] || {
            print -u2 "installer self-test failed: first-install post-replace $fault retained the candidate"
            return 1
        }
        [[ -z "$(/usr/bin/find "${destination:h}" -maxdepth 1 \
            \( -name '.OneView.backup.*' -o -name '.OneView.installing.*' \) \
            -print -quit)" ]] || {
            print -u2 "installer self-test failed: first-install post-replace $fault left transaction artifacts"
            return 1
        }
    done

    /bin/rm -rf "$source" "$destination" "$proof"
    create_fixture_app "$source" new
    /usr/bin/env \
        ONEVIEW_INSTALL_STATIC_VERIFIER="$hooks/static-verifier" \
        ONEVIEW_INSTALL_LSREGISTER="$hooks/lsregister" \
        ONEVIEW_INSTALL_RUNTIME_VERIFIER="$hooks/runtime-verifier" \
        ONEVIEW_INSTALL_OPENER="$hooks/opener" \
        ONEVIEW_INSTALL_EXPECT_BACKUP=0 \
        ONEVIEW_INSTALL_PROOF="$proof" \
        "$SCRIPT_PATH" --policy=development "$source" "$destination" >/dev/null
    [[ "$(<"$destination/marker")" == new && -f "$proof" ]] || {
        print -u2 "installer self-test failed: first installation did not finish"
        return 1
    }

    trap - EXIT
    /bin/rm -rf "$directory"
    print "Installer rollback self-test passed"
}

if [[ "${1:-}" == --self-test ]]; then
    self_test
    exit
fi

POLICY=development
if [[ "${1:-}" == --policy=* ]]; then
    POLICY="${1#--policy=}"
    shift
fi
SOURCE="${1:?path to the packaged OneView.app is required}"
DESTINATION="${2:-/Applications/OneView.app}"
install_application "$POLICY" "$SOURCE" "$DESTINATION"
