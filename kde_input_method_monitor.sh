#!/usr/bin/env bash

# KDE Input Method & Keyboard Layout Monitor for Flux Polymath API
# Detects active KDE keyboard layouts via qdbus6 and synchronizes with Flux Polymath.

set -o pipefail

API_URL="https://localhost:52323/v1"
SERVICE="kdeInputLanguageMonitor"
USER="api-key"
USER_AGENT="Polymath KDE Input Language Monitor"

# Polymath configuration & data paths
case "$XDG_DATA_HOME" in
    /*) CONFIG_DIR="$XDG_DATA_HOME/flux/config" ;;
    *) CONFIG_DIR="$HOME/.local/share/flux/config" ;;
esac
CONFIG_FILE="$CONFIG_DIR/keys.json"
TLS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/polymath/tls"

connected=false
api_key=""
allow_api_request=true
currently_connecting=false
PING_PID=""
DBUS_PID=""

# Retrieve API key from secure storage
get_api_key() {
    if command -v secret-tool >/dev/null 2>&1; then
        secret-tool lookup service "$SERVICE" user "$USER" 2>/dev/null
    fi
}

# Store API key in secure storage
set_api_key() {
    local key="$1"
    if [[ -z "$key" ]]; then
        return 1
    fi

    if command -v secret-tool >/dev/null 2>&1; then
        printf "%s" "$key" | secret-tool store \
            --label="Polymath API Key" \
            service "$SERVICE" \
            user "$USER"
        sleep 1
    fi
}

# Parse Polymath API configuration from keys.json
get_api_config() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        return 1
    fi

    local content apiActive openPort tls_dir

    content=$(<"$CONFIG_FILE")
    content="${content//[[:space:]]/}"

    if [[ "$content" =~ \"apiActive\":(true|false) ]]; then
        apiActive="${BASH_REMATCH[1]}"
    else
        apiActive="false"
    fi

    if [[ "$content" =~ \"openPort\":([0-9]+) ]]; then
        openPort="${BASH_REMATCH[1]}"
    else
        openPort=52323
    fi

    if [[ "$content" =~ \"publicKeyLocation\":\"([^\"]+)\" ]]; then
        tls_dir="${BASH_REMATCH[1]}"
    else
        tls_dir="${XDG_DATA_HOME:-$HOME/.local/share}/polymath/tls"
    fi

    echo "$apiActive|$openPort|$tls_dir"
}

# Load API configuration dynamically
load_config() {
    local cfg api_active open_port tls_dir

    cfg=$(get_api_config) || return 1
    IFS="|" read -r api_active open_port tls_dir <<<"$cfg"

    if [[ "$api_active" != "true" ]]; then
        return 1
    fi

    API_URL="https://localhost:$open_port/v1"
    if [[ -d "$tls_dir" ]]; then
        TLS_DIR="$tls_dir"
    fi

    return 0
}

# Check if the current API key is valid
auth_check() {
    local key
    key=$(get_api_key)

    if [[ -z "$key" ]]; then
        return 1
    fi

    local res code
    res=$(
        curl -sS -w "\n%{http_code}" \
            --cacert "$TLS_DIR/cert.pem" \
            -H "Authorization: Bearer $key" \
            -H "User-Agent: $USER_AGENT" \
            "$API_URL/authentication/check" 2>/dev/null
    )

    code="${res##*$'\n'}"
    [[ "$code" == "200" ]]
}

# Register application with Polymath API to obtain an API key
register_key() {
    if [[ "$connected" == true ]]; then
        return 0
    fi

    local response body code key
    response=$(
        curl -sS -w "\n%{http_code}" \
            --cacert "$TLS_DIR/cert.pem" \
            -X POST "$API_URL/authentication/register" \
            -H "Content-Type: application/json" \
            -H "User-Agent: $USER_AGENT" \
            -d "{}" 2>/dev/null
    )

    code="${response##*$'\n'}"
    body="${response%$'\n'*}"

    if [[ "$code" != "200" ]]; then
        if [[ "$code" == "403" ]]; then
            allow_api_request=false
            connected=false
        fi
        return 1
    fi

    key=$(echo "$body" | grep -oP '"message"\s*:\s*"\K[^"]+')
    if [[ -z "$key" ]]; then
        return 1
    fi

    set_api_key "$key"
    api_key="$key"
    return 0
}

# Ensure valid authentication
ensure_auth() {
    if [[ "$currently_connecting" == true ]]; then
        return 1
    fi

    api_key=$(get_api_key)
    if [[ -n "$api_key" ]] && auth_check; then
        connected=true
        return 0
    fi

    if register_key && auth_check; then
        connected=true
        return 0
    fi

    connected=false
    return 1
}

# Check server reachability via unauthenticated docs endpoint
docs_check() {
    curl -s --cacert "$TLS_DIR/cert.pem" "$API_URL/docs" >/dev/null 2>&1
}

# Connection handler
try_connect() {
    if [[ "$currently_connecting" == true || "$allow_api_request" != true ]]; then
        return 1
    fi

    currently_connecting=true

    if ! load_config; then
        connected=false
        currently_connecting=false
        return 1
    fi

    if ! docs_check; then
        connected=false
        currently_connecting=false
        return 1
    fi

    if ! auth_check; then
        if ! register_key; then
            currently_connecting=false
            connected=false
            return 1
        fi
    fi

    if auth_check; then
        connected=true
        currently_connecting=false
        return 0
    fi

    currently_connecting=false
    connected=false
    return 1
}

# Background loop to maintain authentication heartbeat (required every 20s by Polymath)
ping_loop() {
    trap 'exit 0' INT TERM
    while true; do
        sleep 5

        if [[ "$currently_connecting" == true ]]; then
            continue
        fi

        if [[ "$connected" == false ]]; then
            try_connect
            continue
        fi

        if ! auth_check; then
            connected=false
            try_connect
        fi
    done
}

# Detect the active KDE keyboard layout using qdbus6 and KDE configurations
get_active_kde_layout() {
    local current_index
    current_index=$(qdbus6 org.kde.keyboard /Layouts org.kde.KeyboardLayouts.getLayout 2>/dev/null)
    if [[ -z "$current_index" || ! "$current_index" =~ ^[0-9]+$ ]]; then
        # Try qdbus fallback if qdbus6 is not in PATH
        if command -v qdbus >/dev/null 2>&1; then
            current_index=$(qdbus org.kde.keyboard /Layouts org.kde.KeyboardLayouts.getLayout 2>/dev/null)
        fi
    fi

    if [[ -z "$current_index" || ! "$current_index" =~ ^[0-9]+$ ]]; then
        echo ""
        return 1
    fi

    # Read layout and variant lists
    local layout_list="" variant_list=""
    if command -v kreadconfig6 >/dev/null 2>&1; then
        layout_list=$(kreadconfig6 --file kxkbrc --group Layout --key LayoutList 2>/dev/null)
        variant_list=$(kreadconfig6 --file kxkbrc --group Layout --key VariantList 2>/dev/null)
    elif command -v kreadconfig5 >/dev/null 2>&1; then
        layout_list=$(kreadconfig5 --file kxkbrc --group Layout --key LayoutList 2>/dev/null)
        variant_list=$(kreadconfig5 --file kxkbrc --group Layout --key VariantList 2>/dev/null)
    fi

    if [[ -z "$layout_list" ]]; then
        local config_path="${XDG_CONFIG_HOME:-$HOME/.config}/kxkbrc"
        if [[ -f "$config_path" ]]; then
            layout_list=$(grep -E '^LayoutList=' "$config_path" | cut -d= -f2-)
            variant_list=$(grep -E '^VariantList=' "$config_path" | cut -d= -f2-)
        fi
    fi

    local -a layouts=()
    local -a variants=()

    if [[ -n "$layout_list" ]]; then
        IFS=',' read -r -a layouts <<< "$layout_list"
        IFS=',' read -r -a variants <<< "$variant_list"
    fi

    if [[ ${#layouts[@]} -gt 0 && $current_index -lt ${#layouts[@]} ]]; then
        local layout="${layouts[$current_index]}"
        local variant=""
        if [[ $current_index -lt ${#variants[@]} ]]; then
            variant="${variants[$current_index]}"
        fi

        if [[ -n "$variant" ]]; then
            echo "${layout}+${variant}"
        else
            echo "${layout}"
        fi
        return 0
    fi

    # Fallback to qdbus6 layout list if kxkbrc lists are unavailable
    local qdbus_layouts
    qdbus_layouts=$(qdbus6 --literal org.kde.keyboard /Layouts org.kde.KeyboardLayouts.getLayoutsList 2>/dev/null)
    if [[ -n "$qdbus_layouts" ]]; then
        local item
        item=$(echo "$qdbus_layouts" | grep -oP '\[Argument:\s*\(sss\)\s*"([^"]+)",\s*"([^"]*)",\s*"([^"]*)"\]' | sed -n "$((current_index + 1))p")
        if [[ -n "$item" ]]; then
            local short_name long_name
            short_name=$(echo "$item" | sed -E 's/.*"([^"]+)",\s*"[^"]*",\s*"([^"]*)".*/\1/')
            long_name=$(echo "$item" | sed -E 's/.*"([^"]+)",\s*"[^"]*",\s*"([^"]*)".*/\2/')
            
            local paren_regex='\(([^)]+)\)'
            if [[ "$long_name" =~ $paren_regex ]]; then
                local extracted_var="${BASH_REMATCH[1],,}" # convert to lowercase
                echo "${short_name}+${extracted_var}"
            else
                echo "${short_name}"
            fi
            return 0
        fi
    fi

    echo ""
    return 1
}

# Post active layout update to Polymath API
send_input_language() {
    ensure_auth || return 1

    local layout="$1"
    local key
    key=$(get_api_key)

    if [[ -z "$key" ]]; then
        return 1
    fi

    curl -s -X POST "$API_URL/config/updateInputLanguage" \
        --cacert "$TLS_DIR/cert.pem" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer $key" \
        -H "User-Agent: $USER_AGENT" \
        -d "{\"layout\":\"$layout\"}" >/dev/null 2>&1

    return $?
}

# Handle input language synchronization
handle_input_language() {
    local layout="$1"

    if [[ "$connected" == false ]]; then
        try_connect
    fi

    if [[ "$connected" == true ]]; then
        send_input_language "$layout"
    fi
}

cleanup() {
    trap - INT TERM EXIT
    if [[ -n "$PING_PID" ]]; then
        kill "$PING_PID" 2>/dev/null
    fi
    if [[ -n "$DBUS_PID" ]]; then
        kill "$DBUS_PID" 2>/dev/null
    fi
    jobs -p | xargs -r kill 2>/dev/null
    exit 0
}

trap cleanup INT TERM EXIT

# Main entry point
main() {
    # Option parsing for single runs / debugging
    case "$1" in
        --detect|--get)
            get_active_kde_layout
            exit $?
            ;;
        --sync-once)
            local current_layout
            current_layout=$(get_active_kde_layout)
            try_connect
            if send_input_language "$current_layout"; then
                echo "Successfully synchronized layout '$current_layout' with Polymath."
                exit 0
            else
                echo "Failed to synchronize layout with Polymath." >&2
                exit 1
            fi
            ;;
        --help|-h)
            echo "Usage: $0 [--detect|--sync-once|--help]"
            echo "  (no args)    Run continuous monitor daemon"
            echo "  --detect     Print detected active KDE layout and exit"
            echo "  --sync-once  Sync current layout to Polymath once and exit"
            exit 0
            ;;
    esac

    # Initialize connection
    try_connect

    # Start background heartbeat ping loop
    ping_loop &
    PING_PID=$!

    # Publish initial layout on startup
    local last_layout
    last_layout=$(get_active_kde_layout)
    handle_input_language "$last_layout"

    # Monitor KDE D-Bus layout changes in real time
    dbus-monitor --session "type='signal',interface='org.kde.KeyboardLayouts'" 2>/dev/null | {
        while read -r line; do
            trap 'exit 0' INT TERM
            if [[ "$line" == *"layoutChanged"* || "$line" == *"layoutListChanged"* ]]; then
                local layout
                layout=$(get_active_kde_layout)
                if [[ "$layout" != "$last_layout" ]]; then
                    last_layout="$layout"
                    handle_input_language "$layout"
                fi
            fi
        done
    } &
    DBUS_PID=$!
    wait "$DBUS_PID" 2>/dev/null
}

main "$@"
