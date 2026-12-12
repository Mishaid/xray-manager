# Simple management script for xray.

## What can this script do
1. Instal and uninstall xray
2. Create new users
3. List existing users
4. Revoke existing users
5. Generate URL for existing users (with QR code)
6. Change reality target domain

Config stored in `/usr/local/etc/xray/config.json`  
User database is a json file `/usr/local/etc/xray/users.json` and it is considered a source of truth, so if there is user in config but not in user db you won't be able to operate with it via this script.

## Supported protocols
- transport: `vless` with `raw (tcp)` and `xtls-rprx-vision`
- security: `reality`


## How to use
Install required commands
```bash
sudo apt update && sudo apt install -y curl jq openssl qrencode # ubuntu
```

Download files
```bash
mkdir xmanager && cd xmanager
wget -q https://raw.githubusercontent.com/Mishaid/xray-manager/refs/heads/main/config.json.example && \
wget -q https://raw.githubusercontent.com/Mishaid/xray-manager/refs/heads/main/xray-manager.sh
```

Run the script as root user
```bash
chmod +x xray-manager.sh && \
sudo ./xray-manager.sh
```

It supports interactive mode (by running whitout arguments) and non interactive (by providing command and it options).  
Run `./xray-manager.sh --help` to list available commands and options.
