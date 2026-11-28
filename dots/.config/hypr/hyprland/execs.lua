-- put former exec-once commands inside the func and former exec commands outside
hl.on("hyprland.start", function ()

    -- Bar, wallpaper
    hl.exec_cmd("$HOME/.config/hypr/hyprland/scripts/start_geoclue_agent.sh")
    hl.exec_cmd("qs -c $qsConfig")
    hl.exec_cmd("python3 $HOME/.config/quickshell/ii/scripts/hyprland/autostart.py")

    -- Core components (authentication, lock screen, notification daemon)
    -- Secret service: KeePassXC (owns org.freedesktop.secrets). Prompts for the
    -- master password at login and unlocks in place. gnome-keyring's secrets
    -- component is not started since it would fight KeePassXC for the bus name.
    hl.exec_cmd("$HOME/.config/hypr/hyprland/scripts/keepassxc-unlock.sh")
    hl.exec_cmd("hypridle")
    hl.exec_cmd("dbus-update-activation-environment --all")
    hl.exec_cmd("sleep 1 && dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP") -- Some fix idk

    -- Audio
    hl.exec_cmd("easyeffects --hide-window --service-mode")

    -- Clipboard: history
    --hl.exec_cmd("wl-paste --watch cliphist store")
    hl.exec_cmd("wl-paste --type text --watch bash -c 'cliphist store && qs -c $qsConfig ipc call cliphistService update'")
    hl.exec_cmd("wl-paste --type image --watch bash -c 'cliphist store && qs -c $qsConfig ipc call cliphistService update'")

    -- Cursor
    hl.exec_cmd("python3 $HOME/.config/quickshell/ii/scripts/appearance.py cursor")
end)
