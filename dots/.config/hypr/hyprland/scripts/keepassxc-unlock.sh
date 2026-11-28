#!/usr/bin/env bash
# Start KeePassXC inside the Hyprland session (so it has a display and owns
# org.freedesktop.secrets), then prompt for the master password and unlock it
# in place over D-Bus. Wrong passwords are retried; cancelling leaves KeePassXC
# running locked (it will prompt itself when an app requests a secret).
DB="${KEEPASSXC_DB:-$HOME/Passwords/Passwords.kdbx}"
BUS=org.keepassxc.KeePassXC.MainWindow

pgrep -u "$USER" -x keepassxc >/dev/null || (setsid keepassxc --minimized "$DB" >/dev/null 2>&1 &)

# Wait for KeePassXC's D-Bus interface (up to ~15s)
for _ in $(seq 60); do
    busctl --user status "$BUS" >/dev/null 2>&1 && break
    sleep 0.25
done

prompt="  KeePassXC  "
for _ in 1 2 3; do
    pw=$(fuzzel --dmenu --password --prompt-only="$prompt" \
        --placeholder="Master password for $(basename "$DB")" --width 40) || exit 0
    [[ -z "$pw" ]] && exit 0
    if printf '%s' "$pw" | keepassxc-cli db-info -q "$DB" >/dev/null 2>&1; then
        busctl --user call "$BUS" /keepassxc "$BUS" openDatabase ss "$DB" "$pw"
        notify-send -a KeePassXC -i keepassxc "KeePassXC" "Database unlocked" 2>/dev/null
        exit 0
    fi
    prompt="  Wrong password, retry  "
done
notify-send -a KeePassXC -i keepassxc -u critical "KeePassXC" "Unlock failed — database still locked" 2>/dev/null
