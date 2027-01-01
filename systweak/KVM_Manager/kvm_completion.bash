# KVM Manager Bash 补全
# 用法:
#   source /path/to/KVM_Manager/kvm_completion.bash
# 安装后 deploy 会写到:
#   ~/.local/share/bash-completion/completions/

_kvm_manager_dir() {
    local src dir
    if [ -n "${KVM_MANAGER_DIR:-}" ] && [ -d "$KVM_MANAGER_DIR" ]; then
        printf '%s\n' "$KVM_MANAGER_DIR"
        return
    fi
    if [ -d /usr/local/lib/systweak-kvm ]; then
        printf '%s\n' /usr/local/lib/systweak-kvm
        return
    fi
    if [ -d "${HOME}/.local/lib/systweak-kvm" ]; then
        printf '%s\n' "${HOME}/.local/lib/systweak-kvm"
        return
    fi
    src="${BASH_SOURCE[0]}"
    dir="$(cd "$(dirname "$src")" && pwd)"
    printf '%s\n' "$dir"
}

_kvm_load_uri() {
    local dir conf
    dir="$(_kvm_manager_dir)"
    for conf in "$dir/kvm.local.conf" "${HOME}/.config/systweak/kvm.local.conf"; do
        if [ -f "$conf" ]; then
            # shellcheck disable=SC1090
            . "$conf"
            break
        fi
    done
}

_kvm_list_names() {
    local uri
    _kvm_load_uri
    uri="${KVM_VIRSH_URI:-qemu:///system}"
    virsh -c "$uri" list --all --name 2>/dev/null | sed '/^$/d'
}

_kvm_list_pools() {
    local uri
    _kvm_load_uri
    uri="${KVM_VIRSH_URI:-qemu:///system}"
    virsh -c "$uri" pool-list --all --name 2>/dev/null | sed '/^$/d'
}

_kvm_vm_complete() {
    local cur prev
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    local commands="start console view shutdown reboot destroy status autostart config hardware memory cpu list info create revert delete help -h --help"
    local autostart_opts="on off enable disable"

    if [ "$COMP_CWORD" -eq 1 ]; then
        COMPREPLY=($(compgen -W "$commands" -- "$cur"))
        return
    fi

    case "${COMP_WORDS[1]}" in
        autostart)
            if [ "$COMP_CWORD" -eq 2 ]; then
                COMPREPLY=($(compgen -W "$autostart_opts" -- "$cur"))
            else
                COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            fi
            ;;
        start)
            if [ "$COMP_CWORD" -eq 2 ]; then
                COMPREPLY=($(compgen -W "--view -v $(_kvm_list_names)" -- "$cur"))
            else
                COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            fi
            ;;
        shutdown|reboot|destroy|status|console|view|list|info)
            COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            ;;
    esac
}

_kvm_disk_complete() {
    local cur cmd
    cur="${COMP_WORDS[COMP_CWORD]}"
    cmd="${COMP_WORDS[1]:-}"
    local disk_cmds="create info attach pool migrate help -h --help"
    if [ "$COMP_CWORD" -eq 1 ]; then
        COMPREPLY=($(compgen -W "$disk_cmds" -- "$cur"))
        return
    fi
    case "$cmd" in
        create)
            if [[ "$cur" == -* ]]; then
                COMPREPLY=($(compgen -W "-p --pool" -- "$cur"))
            fi
            ;;
        attach)
            if [ "$COMP_CWORD" -eq 2 ]; then
                COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            elif [ "$COMP_CWORD" -eq 3 ]; then
                COMPREPLY=($(compgen -f -X '!*.qcow2' -- "$cur"))
            fi
            ;;
        info)
            COMPREPLY=($(compgen -f -X '!*.qcow2' -- "$cur"))
            ;;
        pool)
            COMPREPLY=($(compgen -W "list create delete" -- "$cur"))
            ;;
        migrate)
            if [[ "$cur" == -* ]]; then
                COMPREPLY=($(compgen -W "--move --copy --name -p --pool" -- "$cur"))
            elif [ "${COMP_WORDS[COMP_CWORD-1]}" = "-p" ] || [ "${COMP_WORDS[COMP_CWORD-1]}" = "--pool" ]; then
                COMPREPLY=($(compgen -W "$(_kvm_list_pools)" -- "$cur"))
            else
                COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            fi
            ;;
    esac
}

_kvm_snap_complete() {
    local cur cmd
    cur="${COMP_WORDS[COMP_CWORD]}"
    cmd="${COMP_WORDS[1]:-}"

    local snap_cmds="list info create revert delete help -h --help"
    local snap_opts="--desc --live --quiesce --force --children"

    if [ "$COMP_CWORD" -eq 1 ]; then
        COMPREPLY=($(compgen -W "$snap_cmds" -- "$cur"))
        return
    fi

    case "$cmd" in
        list)
            COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            ;;
        create)
            if [ "$COMP_CWORD" -eq 2 ]; then
                COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            elif [[ "$cur" == -* ]]; then
                COMPREPLY=($(compgen -W "$snap_opts" -- "$cur"))
            fi
            ;;
        info|revert|delete)
            if [ "$COMP_CWORD" -eq 2 ]; then
                COMPREPLY=($(compgen -W "$(_kvm_list_names)" -- "$cur"))
            fi
            ;;
    esac
}

_kvm_deploy_complete() {
    local cur="${COMP_WORDS[COMP_CWORD]}"
    if [ "$COMP_CWORD" -eq 1 ]; then
        COMPREPLY=($(compgen -W "install upgrade uninstall help --help -h" -- "$cur"))
    fi
}

complete -F _kvm_vm_complete 3-kvm_vm.sh kvm_vm.sh
complete -F _kvm_vm_complete 0-kvm_info.sh kvm_info.sh
complete -F _kvm_vm_complete 1-kvm_net.sh kvm_net.sh
complete -F _kvm_vm_complete 4-kvm_share.sh kvm_share.sh
complete -F _kvm_snap_complete 5-kvm_snapshot.sh kvm_snapshot.sh
complete -F _kvm_disk_complete 2-kvm_disk.sh
complete -F _kvm_deploy_complete deploy.sh
