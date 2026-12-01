# KDE Input Method & Keyboard Layout Monitor for Flux Polymath

NOTE: This is AI-generated. I tweaked it slightly to make it generic over others' plasma installations.

A lightweight shell script that monitors the active keyboard layout/input method in KDE Plasma (using `qdbus6`) and synchronizes it with the Flux Polymath API (`POST /config/updateInputLanguage`).

## Features

- **qdbus6 Integration**: Preferred KDE method for detecting the active keyboard layout index (`org.kde.KeyboardLayouts.getLayout`) and available layouts (`org.kde.KeyboardLayouts.getLayoutsList`).
- **Layout & Variant Detection**: Resolves layouts and variants (e.g. `us+dvorak`, `us`) in accordance with the Flux Polymath API specification.
- **Real-Time D-Bus Monitoring**: Listens for KDE `layoutChanged` and `layoutListChanged` signals to synchronize layout changes instantly without polling overhead.
- **Heartbeat & Session Keeping**: Maintains authenticated ping requests every 5 seconds to ensure Polymath's detection override remains active.
- **Secure Key Management**: Stores and retrieves API keys securely using `secret-tool`.

## Prerequisites

- KDE Plasma 6 (with `qdbus6` and `kreadconfig6`)
- `curl`
- `secret-tool` (standard FreeDesktop Secret Service client)
- Running instance of Flux Polymath

## Usage

### Run as a Continuous Daemon
```bash
./kde_input_method_monitor.sh
```

### Run as a systemd User Service

1. Create the systemd user directory if it doesn't already exist:
   ```bash
   mkdir -p ~/.config/systemd/user

   ```

2. Copy the shell script to ~/.local/bin/ and make sure it's executable
```bash
```bash
   chmod u+x ./kde_input_method_monitor.sh
   cp ./kde_input_method_monitor.sh ~/.local/bin/

```
```

3. Link or copy the service file into the systemd user directory:
   ```bash
   ln -sf "$(pwd)/kde-input-method-monitor.service" ~/.config/systemd/user/
   ```

4. Reload systemd manager configuration and enable the service:
   ```bash
   systemctl --user daemon-reload
   systemctl --user enable --now kde-input-method-monitor.service
   ```

5. Check the service status or view logs:
   ```bash
   systemctl --user status kde-input-method-monitor.service
   journalctl --user -u kde-input-method-monitor.service -f
   ```

### Detect Active KDE Layout (Single Check)
```bash
./kde_input_method_monitor.sh --detect
```

### Sync Layout Once to Polymath API
```bash
./kde_input_method_monitor.sh --sync-once
```

### Help & Options
```bash
./kde_input_method_monitor.sh --help
```
