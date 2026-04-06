#!/usr/bin/env bash
set -euo pipefail

ACCOUNTS_DIR="$HOME/.claude-accounts"
CLAUDE_JSON="$HOME/.claude.json"

# Colors
BOLD='\033[1m'
DIM='\033[2m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
CYAN='\033[36m'
RESET='\033[0m'

# Ensure accounts directory exists
mkdir -p "$ACCOUNTS_DIR"

# --- Helpers ---

get_email() {
    local file="$1"
    if command -v jq &>/dev/null; then
        jq -r '.oauthAccount.emailAddress // "unknown"' "$file" 2>/dev/null || echo "unknown"
    else
        echo "(install jq to show emails)"
    fi
}

get_active_account() {
    if [[ -L "$CLAUDE_JSON" ]]; then
        local target
        target="$(readlink "$CLAUDE_JSON")"
        basename "$target" .claude.json
    else
        echo ""
    fi
}

list_accounts() {
    local accounts=()
    for f in "$ACCOUNTS_DIR"/*.claude.json; do
        [[ -e "$f" ]] || continue
        accounts+=("$(basename "$f" .claude.json)")
    done
    printf '%s\n' "${accounts[@]}"
}

# --- Interactive menu with arrow keys and number selection ---

# Global to hold menu selection result
MENU_RESULT=0

select_menu() {
    local prompt="$1"
    shift
    local options=("$@")
    local count=${#options[@]}
    local selected=0
    MENU_RESULT=0

    if [[ $count -eq 0 ]]; then
        return 1
    fi

    # Hide cursor
    tput civis 2>/dev/null || true
    trap 'tput cnorm 2>/dev/null || true' EXIT

    # Draw menu function
    draw_menu() {
        for i in "${!options[@]}"; do
            printf '\033[2K\r' >/dev/tty
            if [[ $i -eq $selected ]]; then
                echo -e "  ${GREEN}>${RESET} ${BOLD}$((i+1)). ${options[$i]}${RESET}" >/dev/tty
            else
                echo -e "    ${DIM}$((i+1)). ${options[$i]}${RESET}" >/dev/tty
            fi
        done
    }

    # Initial draw
    draw_menu

    while true; do
        # Move cursor up to redraw
        printf '\033[%dA' "$count" >/dev/tty

        # Read a single byte from terminal
        IFS= read -rsn1 key </dev/tty
        case "$key" in
            $'\x1b')
                # Read [ and letter separately from terminal
                IFS= read -rsn1 -t 0.1 k2 </dev/tty || true
                if [[ -z "$k2" ]]; then
                    # Standalone Escape — quit
                    tput cnorm 2>/dev/null || true
                    echo "" >/dev/tty
                    echo -e "${DIM}Cancelled.${RESET}" >/dev/tty
                    exit 0
                fi
                IFS= read -rsn1 -t 0.1 k3 </dev/tty || true
                case "${k2}${k3}" in
                    '[A') ((selected > 0)) && ((selected--)) || true ;;   # Up
                    '[B') ((selected < count - 1)) && ((selected++)) || true ;;   # Down
                esac
                ;;
            [1-9])
                if ((key >= 1 && key <= count)); then
                    selected=$((key - 1))
                    draw_menu
                    tput cnorm 2>/dev/null || true
                    echo "" >/dev/tty
                    MENU_RESULT=$selected
                    return 0
                fi
                ;;
            '')
                # Enter key
                draw_menu
                tput cnorm 2>/dev/null || true
                echo "" >/dev/tty
                MENU_RESULT=$selected
                return 0
                ;;
        esac

        draw_menu
    done
}

# --- Commands ---

cmd_switch() {
    local active
    active="$(get_active_account)"

    mapfile -t accounts < <(list_accounts)

    if [[ ${#accounts[@]} -eq 0 ]]; then
        echo -e "${YELLOW}No accounts found.${RESET} Use 'add' to create one."
        return
    fi

    echo -e "${BOLD}Select an account to switch to:${RESET}"
    [[ -n "$active" ]] && echo -e "${DIM}Currently active: ${CYAN}${active}${RESET}\n"

    # Build display list with emails and active marker
    local display=()
    for acc in "${accounts[@]}"; do
        local email
        email="$(get_email "$ACCOUNTS_DIR/$acc.claude.json")"
        local marker=""
        [[ "$acc" == "$active" ]] && marker=" ${GREEN}(active)${RESET}"
        display+=("${acc} ${DIM}— ${email}${RESET}${marker}")
    done

    select_menu "Select account" "${display[@]}"
    local chosen="${accounts[$MENU_RESULT]}"
    if [[ "$chosen" == "$active" ]]; then
        echo -e "${DIM}Already on ${CYAN}${chosen}${RESET}."
        return
    fi

    ln -sf "$ACCOUNTS_DIR/$chosen.claude.json" "$CLAUDE_JSON"
    echo -e "${GREEN}Switched to ${BOLD}${chosen}${RESET}${GREEN}.${RESET}"
    echo -e "${DIM}Restart claude for the change to take effect.${RESET}"
}

cmd_add() {
    echo -en "${BOLD}Account name:${RESET} "
    read -r name

    if [[ -z "$name" ]]; then
        echo -e "${RED}Name cannot be empty.${RESET}"
        return 1
    fi

    # Sanitize: only allow alphanumeric, dash, underscore
    if [[ ! "$name" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        echo -e "${RED}Name can only contain letters, numbers, dashes, and underscores.${RESET}"
        return 1
    fi

    local target="$ACCOUNTS_DIR/$name.claude.json"
    if [[ -e "$target" ]]; then
        echo -e "${RED}Account '${name}' already exists.${RESET}"
        return 1
    fi

    # Copy current claude.json as starting point
    if [[ -e "$CLAUDE_JSON" ]]; then
        cp "$(readlink -f "$CLAUDE_JSON")" "$target"
    else
        echo '{}' > "$target"
    fi

    echo -e "${GREEN}Account '${BOLD}${name}${RESET}${GREEN}' created.${RESET}"
    echo ""
    echo -e "To log in with this account:"
    echo -e "  1. Run: ${BOLD}$(basename "$0") switch${RESET} and select '${name}'"
    echo -e "  2. Run: ${BOLD}claude${RESET} — it will prompt you to log in"
}

cmd_delete() {
    local active
    active="$(get_active_account)"

    mapfile -t accounts < <(list_accounts)

    if [[ ${#accounts[@]} -eq 0 ]]; then
        echo -e "${YELLOW}No accounts to delete.${RESET}"
        return
    fi

    echo -e "${BOLD}Select an account to delete:${RESET}\n"

    local display=()
    for acc in "${accounts[@]}"; do
        local email
        email="$(get_email "$ACCOUNTS_DIR/$acc.claude.json")"
        local marker=""
        [[ "$acc" == "$active" ]] && marker=" ${GREEN}(active)${RESET}"
        display+=("${acc} ${DIM}— ${email}${RESET}${marker}")
    done

    select_menu "Select account to delete" "${display[@]}"
    local chosen="${accounts[$MENU_RESULT]}"

    if [[ "$chosen" == "$active" ]]; then
        echo -e "${RED}Cannot delete the currently active account.${RESET}"
        echo -e "Switch to a different account first."
        return 1
    fi

    echo -en "${YELLOW}Delete account '${chosen}'? [y/N]:${RESET} "
    read -r confirm
    if [[ "$confirm" =~ ^[yY]$ ]]; then
        rm "$ACCOUNTS_DIR/$chosen.claude.json"
        echo -e "${GREEN}Account '${chosen}' deleted.${RESET}"
    else
        echo -e "${DIM}Cancelled.${RESET}"
    fi
}

cmd_status() {
    local active
    active="$(get_active_account)"

    mapfile -t accounts < <(list_accounts)

    if [[ ${#accounts[@]} -eq 0 ]]; then
        echo -e "${YELLOW}No accounts configured.${RESET}"
        echo -e "Run ${BOLD}$(basename "$0") add${RESET} to add your first account."
        return
    fi

    echo -e "${BOLD}Claude Code Accounts${RESET}\n"
    for acc in "${accounts[@]}"; do
        local email
        email="$(get_email "$ACCOUNTS_DIR/$acc.claude.json")"
        if [[ "$acc" == "$active" ]]; then
            echo -e "  ${GREEN}●${RESET} ${BOLD}${acc}${RESET} ${DIM}— ${email}${RESET} ${GREEN}(active)${RESET}"
        else
            echo -e "  ${DIM}○${RESET} ${acc} ${DIM}— ${email}${RESET}"
        fi
    done
    echo ""
}

cmd_migrate() {
    # First-run: migrate existing ~/.claude.json to an account
    if [[ -e "$CLAUDE_JSON" && ! -L "$CLAUDE_JSON" ]]; then
        echo -e "${YELLOW}~/.claude.json exists but is not yet managed.${RESET}"
        echo -en "Migrate it as account named: "
        read -r name

        if [[ -z "$name" || ! "$name" =~ ^[a-zA-Z0-9_-]+$ ]]; then
            echo -e "${RED}Invalid name.${RESET}"
            return 1
        fi

        local target="$ACCOUNTS_DIR/$name.claude.json"
        mv "$CLAUDE_JSON" "$target"
        ln -s "$target" "$CLAUDE_JSON"
        echo -e "${GREEN}Migrated as '${name}' and activated.${RESET}"
    else
        echo -e "${DIM}Nothing to migrate.${RESET}"
    fi
}

# --- Main ---

show_help() {
    echo -e "${BOLD}Claude Code Account Switcher${RESET}\n"
    echo -e "Usage: ${BOLD}cca${RESET} [command]\n"
    echo -e "Commands:"
    echo -e "  ${BOLD}cca${RESET}           Select and switch to an account (default)"
    echo -e "  ${BOLD}cca add${RESET}       Add a new account"
    echo -e "  ${BOLD}cca delete${RESET}    Delete an account"
    echo -e "  ${BOLD}cca status${RESET}    Show all accounts and which is active"
    echo -e "  ${BOLD}cca migrate${RESET}   Convert an existing ~/.claude.json into a managed account."
    echo -e "               Moves the file to ~/.claude-accounts/ and replaces it"
    echo -e "               with a symlink. Only needed once on first use."
    echo -e "  ${BOLD}cca help${RESET}      Show this help"
    echo ""
    echo -e "${YELLOW}Note:${RESET} Restart any running Claude sessions after switching."
    echo -e "      Active sessions may conflict during token refresh."
}

# Auto-migrate on first run
if [[ -e "$CLAUDE_JSON" && ! -L "$CLAUDE_JSON" ]]; then
    mapfile -t existing < <(compgen -G "$ACCOUNTS_DIR/*.claude.json" 2>/dev/null || true)
    if [[ ${#existing[@]} -eq 0 ]]; then
        echo -e "${CYAN}First run detected.${RESET}"
        cmd_migrate
        echo ""
    fi
fi

case "${1:-switch}" in
    switch)  cmd_switch ;;
    add)     cmd_add ;;
    delete)  cmd_delete ;;
    status)  cmd_status ;;
    migrate) cmd_migrate ;;
    help|-h|--help) show_help ;;
    *)
        echo -e "${RED}Unknown command: $1${RESET}"
        show_help
        exit 1
        ;;
esac
