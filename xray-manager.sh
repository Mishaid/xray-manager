#!/usr/bin/env bash
set -Eeuo pipefail

REQUIRED_COMMANDS=("curl" "jq" "openssl" "qrencode")
CONFIG_PATH="/usr/local/etc/xray/config.json"
USERS_DB_PATH="/usr/local/etc/xray/users.json"

tmp_config=""
tmp_users_db=""

COMMAND="${1:-interactive}"
if [[ $# -gt 0 ]]; then
    shift
fi

show_help() {
    cat << EOF
Usage: xray-manager [command] [command options]

Commands:
    install         Install xray on this machine
    uninstall       Uninstall xray from this machine
    user-create     Create new user
    user-list       List all users
    user-url        Generate URL for a user

General Optinos:
    -h, --help              Show help

user-create options:
    --name [username]       Specify username for a new user
    -i                      Interactive user creation

user-list options:
    --all                   Show whole info about every user

user-url options:
    --name [username]       Specify username
    -i                      Interactive URL creation

user-delete options:
    --name [username]       Specify username
    -i                      Interactive URL creation

reality-domain options:
    --domain [domain]       Specify target domain name
    -i                      Interactive domain change

install options:
    --reality-domain        Specify target domain for REALITY
    -i                      Interactive installation

Run without commands and options to start interactive mode
EOF
}

cleanup() {
    for tmp in "$@"; do
        if [[ -n "$tmp" ]]; then
            rm -f -- "$tmp"
        fi
    done
}

require_command() {
    command -v "$1" > /dev/null 2>&1 || {
        printf 'Required command not found: %s\n' "$1" >&2
        return 1
    }
}

set_bbr() {
    local bbr=""
    bbr=$(sysctl -a | grep net.ipv4.tcp_congestion_control)
    if [ "$bbr" = "net.ipv4.tcp_congestion_control = bbr" ]; then
        echo "bbr already set"
        return 0
    else
        echo 'tcp_congestion_control will be set to bbr'
        echo 'net.core.default_qdisc=fq' >> /etc/sysctl.d/99-custom.conf
        echo 'net.ipv4.tcp_congestion_control=bbr' >> /etc/sysctl.d/99-custom.conf
        sysctl -p
    fi
}

user_list() {
    if [[ ! -e  "$USERS_DB_PATH" ]]; then
        echo 'Users database not created'
        return 1
    fi

    if [[ $# -eq 0 ]]; then
        jq -r '.[].username' "$USERS_DB_PATH"
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --all)
                jq -r '["USERNAME", "UUID", "SHORT_ID"],
                    (.[] | [.username, .uuid, .shortId])
                    | @tsv' /usr/local/etc/xray/users.json | column -t -s $'\t'
                shift 1
                ;;
            *)
                echo 'Unknown option'
                show_help
                return 1
                ;;
        esac
    done
}

user_delete() {
    if [[ ! -e  "$USERS_DB_PATH" ]]; then
        echo 'Users database not created'
        return 1
    fi

    if [[ $# -eq 0 ]]; then
        echo 'You should specify options for this function'
        show_help
        return 1
    fi

    local name=""
    local short_id=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -i)
                name=""
                echo '----------------------'
                echo 'Current existing users:'
                user_list
                echo '----------------------'
                until [[ -n "$name" ]]; do
                    read -rp "Enter new username: " name
                done

                break
                ;;
            --name)
                if [[ -z "${2:-}" || "${2:-}" == -* ]]; then
                    echo "Error: --name requires a value"
                    show_help
                    return 1
                fi

                name="$2"
                shift 2
                ;;
            *)
                echo 'Unknown option'
                show_help
                return 1
                ;;
        esac
    done

    # check if user does not exists
    if ! user_list | grep "$name" &>/dev/null; then
        echo "User $name does not exist"
        return 1
    fi

    short_id=$(user_list --all | grep "$name" | awk '{print $3}')

    # removing user and saving result config to temp file
    jq --arg email "$name" --arg shortId "$short_id" \
        '.inbounds |= map(.settings.users |= map(select(.email != $email))) |
        .inbounds[0].streamSettings.realitySettings.shortIds -= [$shortId]' \
        $CONFIG_PATH > "$tmp_config"

    # removing user and saving result DB to temp file
    jq --arg email "$name" \
        'map(select(.username != $email))' \
        $USERS_DB_PATH > "$tmp_users_db"

    # removing user from the original DB and config
    install -m 640 -o root -g xray "$tmp_config" $CONFIG_PATH
    install -m 640 -o root -g xray "$tmp_users_db" $USERS_DB_PATH

    systemctl restart xray
    echo "User $name removed and xray restarted"
}

user_url() {
    if [[ $# -eq 0 ]]; then
        echo 'You should specify options for this function'
        show_help
        return 1
    fi

    local name=""
    local ip=""
    local domain=""
    local uuid=""
    local short_id=""
    local pubkey=""
    local hostname=""
    local url=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -i)
                name=""
                echo '----------------------'
                echo 'Current existing users:'
                user_list
                echo '----------------------'
                until [[ -n "$name" ]]; do
                    read -rp "Enter username: " name
                done

                break
                ;;
            --name)
                if [[ -z "${2:-}" || "${2:-}" == -* ]]; then
                    echo "Error: --name requires a value"
                    show_help
                    return 1
                fi

                name="$2"
                shift 2
                ;;
            *)
                echo 'Unknown option'
                show_help
                return 1
                ;;
        esac
    done

    # check if user exists
    if ! jq --arg username "$name" -e '[.[] | select(.username == $username)]
        | if length == 0 then error("Username not found") else .[] end' $USERS_DB_PATH &>/dev/null; then
        echo "User $name does not exist"
        return 1
    fi

    ip=$(curl -sSL -4 ifconfig.me/ip)
    domain=$(jq -r '.inbounds[0].streamSettings.realitySettings.target' $CONFIG_PATH | cut -f 1 -d ":")
    uuid=$(user_list --all | grep "$name" | awk '{print $2}')
    short_id=$(user_list --all | grep "$name" | awk '{print $3}')
    pubkey=$(awk -F': ' '/Password/ {print $2}' /usr/local/etc/xray/.secret)
    hostname=$(hostname)

    url="vless://$uuid@$ip:443?type=tcp&security=reality&pbk=$pubkey&fp=chrome&sni=$domain&sid=$short_id&flow=xtls-rprx-vision#$hostname"

    qrencode "$url" -t ansiutf8
    echo '----------------------'
    echo "URL for user $name (or scan QR)":
    echo "$url"
}

user_create() {
    if ! require_command xray; then
        echo "Seems like xray not installed"
        return 1
    fi

    if [[ $# -eq 0 ]]; then
        echo 'You should specify options for this function'
        show_help
        return 1
    fi

    local name=""
    local uuid=""
    local short_id=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -i)
                name=""
                until [[ -n "$name" ]]; do
                    read -rp "Enter new username: " name
                done

                break
                ;;
            --name)
                if [[ -z "${2:-}" || "${2:-}" == -* ]]; then
                    echo "Error: --name requires a value"
                    show_help
                    return 1
                fi

                name="$2"
                shift 2
                ;;
            *)
                echo 'Unknown option'
                show_help
                return 1
                ;;
        esac
    done

    uuid=$(xray uuid)
    short_id=$(openssl rand -hex 8)

    # adding user to temp DB
    if ! stat "$USERS_DB_PATH" &>/dev/null; then
        jq --arg uuid "$uuid" --arg email "$name" --arg shortId "$short_id" -n \
            '[{"username": $email, "uuid": $uuid, "shortId": $shortId}]' > "$tmp_users_db"
    else
        # check if user exists
        if user_list | grep "$name" &>/dev/null; then
            echo "User $name already created"
            return 1
        fi
        jq --arg uuid "$uuid" --arg email "$name" --arg shortId "$short_id" \
            '. += [{"username": $email, "uuid": $uuid, "shortId": $shortId}]' \
            $USERS_DB_PATH > "$tmp_users_db"
    fi

    # adding user to temp config
    jq --arg uuid "$uuid" --arg email "$name" --arg shortId "$short_id" \
        '.inbounds[0].settings.users += [{"id": $uuid,"email": $email}] |
        .inbounds[0].streamSettings.realitySettings.shortIds += [$shortId]' \
        $CONFIG_PATH > "$tmp_config"

    # adding user to original DB and config
    install -m 640 -o root -g xray "$tmp_config" $CONFIG_PATH
    install -m 640 -o root -g xray "$tmp_users_db" $USERS_DB_PATH

    systemctl restart xray
    echo "new user $name added and xray restarted"
}

install_xray() {
    if [[ $# -eq 0 ]]; then
        echo 'You should specify options for this function'
        show_help
        return 1
    fi

    if [[ ! -e "./config.json.example" ]]; then
        echo 'File config.json.example not found'
        return 1
    fi

    local reality_target=""
    local pkey=""
    local default_username=""

    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            -i)
                reality_target=""

                until curl -sSL "https://$reality_target" &>/dev/null; do
                    read -rp 'Enter target domain for REALIY (port 443 will be used in config): ' reality_target
                done

                break
                ;;
            --reality-domain)
                if [[ -z "${2:-}" || "${2:-}" == -* ]]; then
                    echo "--reality-domain requires a value"
                    show_help
                    return 1
                fi

                reality_target="$2"
                shift 2
                ;;
            *)
                echo 'Unknown option'
                show_help
                return 1
                ;;
        esac
    done

    if ! curl -sSL "https://$reality_target" 1>/dev/null; then
        echo 'Invalid target domain'
        return 1
    fi

    if systemctl is-active --quiet xray.service; then
        echo "xray already installed and running"
        return 0
    elif command -v xray &>/dev/null; then
        echo "xray already installed but not running"
        return 1
    else
        echo "installing xray..."
    fi

    if [[ -d /usr/local/etc/xray/ ]]; then
        echo 'Existing config directory will be deleted'
        sleep 5
        rm -rfv -- /usr/local/etc/xray/
    fi

    set_bbr
    bash -c "$(curl -sSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

    # setting reality target domain
    target_name1="$reality_target"
    target_name2="www.$reality_target"
    reality_target="$reality_target:443"

    # setting reality key pair
    xray x25519 > /usr/local/etc/xray/.secret
    pkey=$(awk -F': ' '/PrivateKey/ {print $2}' /usr/local/etc/xray/.secret)

    # adding reality secret key and reality target domain to temp config
    jq --arg pkey "$pkey" --arg reality_target "$reality_target" --arg target_name1 "$target_name1" --arg target_name2 "$target_name2" \
        '.inbounds[0].streamSettings.realitySettings.privateKey = $pkey |
        .inbounds[0].streamSettings.realitySettings.target = $reality_target |
        .inbounds[0].streamSettings.realitySettings.serverNames += [$target_name1, $target_name2]' \
        config.json.example > "$tmp_config"

    # installing config without users
    install -m 640 -o root -g xray "$tmp_config" $CONFIG_PATH

    # creating first user
    default_username="xuser"
    user_create --name "$default_username"
}

reality_domain() {
    if [[ $# -eq 0 ]]; then
        echo 'You should specify options for this function'
        show_help
        return 1
    fi

    if ! require_command xray; then
        echo "Seems like xray not installed"
        return 1
    fi

    local reality_target=""
    local current_target=""

    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            -i)
                reality_target=""
                current_target=$(jq -r '.inbounds[0].streamSettings.realitySettings.target' $CONFIG_PATH)
                echo "Current REALITY domain: $current_target"

                until curl -sSL "https://$reality_target" &>/dev/null; do
                    read -rp 'Enter target domain for REALIY (port 443 will be used in config): ' reality_target
                done

                break
                ;;
            --domain)
                if [[ -z "${2:-}" || "${2:-}" == -* ]]; then
                    echo "--domain requires a value"
                    show_help
                    return 1
                fi

                reality_target="$2"
                shift 2
                ;;
            *)
                echo 'Unknown option'
                show_help
                return 1
                ;;
        esac
    done

    if ! curl -sSL "https://$reality_target" 1>/dev/null; then
        echo 'Invalid target domain'
        return 1
    fi

    # setting reality target domain
    target_name1="$reality_target"
    target_name2="www.$reality_target"
    reality_target="$reality_target:443"

    # adding reality target domain to temp config
    jq --arg reality_target "$reality_target" --arg target_name1 "$target_name1" --arg target_name2 "$target_name2" \
        '.inbounds[0].streamSettings.realitySettings.target = $reality_target |
        .inbounds[0].streamSettings.realitySettings.serverNames = [$target_name1, $target_name2]' \
        $CONFIG_PATH > "$tmp_config"

    # installing config without users
    install -m 640 -o root -g xray "$tmp_config" $CONFIG_PATH

    systemctl restart xray
    echo 'New REALITY domain set and xray restarted.'
    echo 'You should generate new URLs for existing users.'
}

uninstall_xray() {
    echo 'uninstalling xray'
    bash -c "$(curl -sSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove
}

manager_menu() {
    echo "What do you want to do?"
    echo "   0) Install xray"
	echo "   1) Add a new user"
	echo "   2) List all users"
	echo "   3) Generate URL for user"
	echo "   4) Revoke existing user"
	echo "   5) Change reality domain"
	echo "   6) Uninstall xray"
	echo "   7) Exit"
	until [[ ${MENU_OPTION:-} =~ ^[0-7]$ ]]; do
		read -rp "Select an option [0-7]: " MENU_OPTION
	done
	case "${MENU_OPTION}" in
	0) install_xray -i;;
	1) user_create -i ;;
	2) user_list ;;
	3) user_url -i ;;
	4) user_delete -i ;;
	5) reality_domain -i ;;
	6) uninstall_xray ;;
	7) exit 0 ;;
	esac
}

# Entry point
for command in "${REQUIRED_COMMANDS[@]}"; do
    require_command "$command"
done

trap 'cleanup "$tmp_config" "$tmp_users_db"' EXIT
trap 'cleanup "$tmp_config" "$tmp_users_db"; exit 1' SIGINT

tmp_config=$(mktemp "config.json.XXXXXX")
tmp_users_db=$(mktemp "users.json.XXXXXX")

case "$COMMAND" in
    install) install_xray "$@" ;;
    uninstall) uninstall_xray "$@" ;;
    interactive) manager_menu "$@" ;;
    user-create) user_create "$@" ;;
    user-list) user_list "$@" ;;
    user-url) user_url "$@" ;;
    user-delete) user_delete "$@" ;;
    reality-domain) reality_domain "$@" ;;
    -h|--help)
        show_help
        exit 0
        ;;
    *)
        echo 'Unknown command'
        show_help
        exit 1
        ;;
esac
