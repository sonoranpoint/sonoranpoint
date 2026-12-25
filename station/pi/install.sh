#!/bin/bash
# Sonoran Point station installer for Raspberry Pi OS (Bookworm or later, with desktop).
# Puts in the station app + its updater, the Wi-Fi helper, the NFC reader service, and starts the
# station full screen when the Pi boots. Safe to run again (it updates what's there).
#
#   curl -fsSLO https://app.sonoranpoint.com/station-release/install.zip
#   unzip -o install.zip -d sp-station && cd sp-station && sudo ./install.sh
set -euo pipefail
cd "$(dirname "$0")"
# raspi-config's options differ between Pi OS versions, and an unknown one opens a dialog that stops the install.
# Run it with no terminal so it can only succeed or fail quietly.
rc() { setsid -w raspi-config nonint "$@" </dev/null >/dev/null 2>&1 || echo "  (raspi-config $* not available here; skipped)"; }
step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "Run it with sudo:  sudo ./install.sh"; exit 1; }
KUSER=${SUDO_USER:-}
[ -n "$KUSER" ] && [ "$KUSER" != root ] || { echo "Run it with sudo from your normal user (the one that logs in to the desktop)."; exit 1; }
KHOME=$(getent passwd "$KUSER" | cut -d: -f6)
[ -f release_key.pub ] || { echo "release_key.pub is missing from this folder. Download install.zip again."; exit 1; }
command -v nmcli >/dev/null || { echo "This needs Raspberry Pi OS Bookworm or later (NetworkManager)."; exit 1; }

step "Packages"
apt-get update -q
apt-get install -y -q i2c-tools python3-venv openssl curl unattended-upgrades wlr-randr plymouth swaybg
command -v chromium >/dev/null || command -v chromium-browser >/dev/null || apt-get install -y -q chromium || apt-get install -y -q chromium-browser
CHROMIUM=$(command -v chromium || command -v chromium-browser)

step "Station app and updater"
useradd --system --home /opt/sp-station --shell /usr/sbin/nologin sp-station 2>/dev/null || true
VER=$(grep -o 'const VERSION = "[^"]*"' index.html | cut -d'"' -f2)
mkdir -p "/opt/sp-station/releases/$VER"
cp -r index.html brand "/opt/sp-station/releases/$VER/"
[ -e /opt/sp-station/current ] || ln -sfn "releases/$VER" /opt/sp-station/current   # a newer one from the updater stays
install -m 644 release_key.pub /opt/sp-station/release_key.pub                        # only Sonoran Point's signed updates
chown -R sp-station: /opt/sp-station
install -m 755 station_updater.py /usr/local/bin/station-updater
cat > /etc/systemd/system/station-updater.service <<'UNIT'
[Unit]
Description=Equipment station app server and updater
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/bin/station-updater
Restart=always
User=sp-station
AmbientCapabilities=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
UNIT

step "Wi-Fi helper"
install -m 755 wifi_helper.py /usr/local/bin/station-wifi-helper
cat > /etc/systemd/system/station-wifi-helper.service <<'UNIT'
[Unit]
Description=Equipment station Wi-Fi helper
After=NetworkManager.service

[Service]
ExecStart=/usr/bin/python3 /usr/local/bin/station-wifi-helper
Restart=always
User=root

[Install]
WantedBy=multi-user.target
UNIT

step "NFC reader (PN532 on I2C)"
rc do_i2c 0
grep -q '^dtparam=i2c_arm=on' /boot/firmware/config.txt 2>/dev/null || echo 'dtparam=i2c_arm=on' >> /boot/firmware/config.txt
grep -q '^i2c-dev' /etc/modules 2>/dev/null || echo 'i2c-dev' >> /etc/modules
modprobe i2c-dev 2>/dev/null || true
[ -x /opt/station-nfc/bin/python ] || python3 -m venv /opt/station-nfc
# Blinka needs gpiod v2 on newer Pi OS (and on every Pi 5). Its wheel needs the C compiler only if none fits this Pi.
apt-get install -y -q python3-dev gcc
/opt/station-nfc/bin/pip install -q --upgrade adafruit-circuitpython-pn532 adafruit-blinka pyserial 'gpiod>=2.2.2,<3' 
install -m 755 nfc_reader.py /usr/local/bin/station-nfc-reader
cat > /etc/systemd/system/station-nfc-reader.service <<'UNIT'
[Unit]
Description=Equipment station NFC reader

[Service]
ExecStart=/opt/station-nfc/bin/python /usr/local/bin/station-nfc-reader
Environment=STATION_NFC=i2c
Restart=always
DynamicUser=yes
SupplementaryGroups=i2c dialout gpio

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now station-updater station-wifi-helper station-nfc-reader
systemctl restart station-updater station-wifi-helper station-nfc-reader

step "Screen"
# A Touch Display 2 is a portrait panel (the 10" is 1200x1920). The station is landscape, so turn it a quarter turn.
# SP_ROTATE=90|270|180|0 overrides it (270 if it comes out upside down); no DSI screen (HDMI) = left alone.
OUT=""; ROT=""
for d in /sys/class/drm/card*-DSI-*; do
  [ -e "$d/status" ] && [ "$(cat "$d/status")" = connected ] || continue
  OUT=${d##*/}; OUT=${OUT#card*-}
  MODE=$(head -n1 "$d/modes" 2>/dev/null); W=${MODE%x*}; H=${MODE#*x}
  if [ -n "${SP_ROTATE:-}" ]; then ROT=$SP_ROTATE; elif [ -n "$MODE" ] && [ "${H%%[^0-9]*}" -gt "${W%%[^0-9]*}" ] 2>/dev/null; then ROT=90; fi
  break
done
if [ -n "$OUT" ] && [ -n "$ROT" ]; then
  echo "  $OUT ($MODE): turning it $ROT degrees"
  RCX="$KHOME/.config/labwc/rc.xml"; mkdir -p "$KHOME/.config/labwc"
  # Touch follows the screen's turn when it's tied to that screen; real touches (not mouse emulation) so lists scroll with a finger
  if [ ! -s "$RCX" ]; then printf '<?xml version="1.0"?>\n<labwc_config>\n  <touch mapToOutput="%s" mouseEmulation="no"/>\n</labwc_config>\n' "$OUT" > "$RCX"
  elif grep -q '<touch ' "$RCX"; then sed -i "s|<touch [^>]*/>|<touch mapToOutput=\"$OUT\" mouseEmulation=\"no\"/>|" "$RCX"
  else sed -i "s|</labwc_config>|  <touch mapToOutput=\"$OUT\" mouseEmulation=\"no\"/>\n</labwc_config>|" "$RCX"; fi
  ROTATE_CMD="wlr-randr --output $OUT --transform $ROT || true"
else
  echo "  no portrait DSI screen found: left as it is"; ROTATE_CMD=":"
fi

step "Boot screen"
# Our logo on the station's dark blue instead of the Raspberry Pi rainbow, logo and boot text. SP_SPLASH=off skips it.
if [ "${SP_SPLASH:-on}" != off ] && [ -f splash/sonoranpoint.script ] && command -v plymouth-set-default-theme >/dev/null; then
  TH=/usr/share/plymouth/themes/sonoranpoint; mkdir -p "$TH"
  cp splash/sonoranpoint.plymouth splash/sonoranpoint.script "$TH/"
  # The boot screen isn't turned by the desktop, so the logo is turned to match the station (same turn as the Screen step)
  case "${ROT:-0}" in 90) L=logo-90.png ;; 270) L=logo-270.png ;; 180) L=logo-180.png ;; *) L=logo.png ;; esac
  cp "splash/$L" "$TH/logo.png"
  BOOT=/boot/firmware; [ -f "$BOOT/cmdline.txt" ] || BOOT=/boot
  CMD="$BOOT/cmdline.txt"; CFG="$BOOT/config.txt"
  if [ -f "$CMD" ]; then
    [ -f "$CMD.sp-backup" ] || cp "$CMD" "$CMD.sp-backup"
    LINE=$(head -n1 "$CMD" | sed 's/console=tty1/console=tty3/')
    for w in quiet splash loglevel=3 logo.nologo vt.global_cursor_default=0 plymouth.ignore-serial-consoles; do
      case " $LINE " in *" $w "*) ;; *) LINE="$LINE $w" ;; esac
    done
    printf '%s\n' "$LINE" > "$CMD"
  fi
  if [ -f "$CFG" ] && ! grep -q '^disable_splash=1' "$CFG"; then printf '\n[all]\ndisable_splash=1\n' >> "$CFG"; fi
  echo "  setting the boot screen (this takes a minute)"
  plymouth-set-default-theme -R sonoranpoint >/dev/null 2>&1 || { plymouth-set-default-theme sonoranpoint && update-initramfs -u >/dev/null 2>&1; } || echo "  couldn't set the boot screen; the Pi still starts normally"
else
  echo "  skipped"
fi

step "Start full screen at boot"
cat > /usr/local/bin/station-kiosk <<EOF
#!/bin/bash
# Turns the screen to landscape if needed, waits for the station app, then opens it full screen. Chromium restarts it if it closes.
$ROTATE_CMD
for i in \$(seq 1 60); do curl -fs -o /dev/null http://localhost/ && break; sleep 1; done
while true; do
  "$CHROMIUM" --kiosk --noerrdialogs --disable-session-crashed-bubble --disable-infobars --no-first-run \\
    --password-store=basic --autoplay-policy=no-user-gesture-required --check-for-update-interval=31536000 --overscroll-history-navigation=0 http://localhost/
  sleep 2
done
EOF
chmod 755 /usr/local/bin/station-kiosk
rc do_boot_behaviour B4      # log in to the desktop automatically
if [ -d /etc/lightdm ]; then           # and the direct way, for versions where that option is named differently
  mkdir -p /etc/lightdm/lightdm.conf.d
  printf '[Seat:*]\nautologin-user=%s\n' "$KUSER" > /etc/lightdm/lightdm.conf.d/50-sp-station.conf
fi
rc do_wayland W3                       # labwc desktop (the default on newer Pi OS)
rc do_blanking 1                       # never blank the screen
mkdir -p "$KHOME/.config/labwc"
AUTO="$KHOME/.config/labwc/autostart"
touch "$AUTO"; grep -q station-kiosk "$AUTO" || echo "/usr/local/bin/station-kiosk &" >> "$AUTO"
chown -R "$KUSER": "$KHOME/.config/labwc"

# Station session: labwc with only our own config, so the Pi desktop (wallpaper, taskbar) never shows. The boot logo stays up
# (swaybg, same logo and blue as the boot screen) until the station opens over it. SP_DESKTOP=on keeps the normal desktop instead.
if [ "${SP_DESKTOP:-off}" != on ] && [ -d /etc/lightdm ] && command -v labwc >/dev/null; then
  KD=/etc/sp-station/labwc; mkdir -p "$KD"
  [ -f splash/logo.png ] && cp splash/logo.png /etc/sp-station/boot-logo.png
  if [ -s "$KHOME/.config/labwc/rc.xml" ]; then cp "$KHOME/.config/labwc/rc.xml" "$KD/rc.xml"
  else printf '<?xml version="1.0"?>\n<labwc_config>\n</labwc_config>\n' > "$KD/rc.xml"; fi
  { echo "$ROTATE_CMD"
    [ -f /etc/sp-station/boot-logo.png ] && echo "swaybg -c '#0e1622' -i /etc/sp-station/boot-logo.png -m center &" || echo "swaybg -c '#0e1622' &"
    echo "/usr/local/bin/station-kiosk &"; } > "$KD/autostart"
  chmod 644 "$KD"/*
  cat > /usr/share/wayland-sessions/sp-station.desktop <<'SESSION'
[Desktop Entry]
Name=Sonoran Point station
Comment=The station full screen, without the desktop
Exec=labwc -C /etc/sp-station/labwc
Type=Application
DesktopNames=sp-station
SESSION
  printf '[Seat:*]\nautologin-user=%s\nautologin-session=sp-station\nuser-session=sp-station\n' "$KUSER" > /etc/lightdm/lightdm.conf.d/50-sp-station.conf
  # lightdm.conf itself is read last and raspi-config writes a session there: point those lines at ours too
  if [ -f /etc/lightdm/lightdm.conf ]; then
    [ -f /etc/lightdm/lightdm.conf.sp-backup ] || cp /etc/lightdm/lightdm.conf /etc/lightdm/lightdm.conf.sp-backup
    sed -i -E 's/^#?(autologin-session|user-session)=.*/\1=sp-station/' /etc/lightdm/lightdm.conf
  fi
  echo "  starts straight into the station (no desktop); SP_DESKTOP=on brings the desktop back"
else
  echo "  normal desktop session kept"
  [ -f /etc/lightdm/lightdm.conf.sp-backup ] && cp /etc/lightdm/lightdm.conf.sp-backup /etc/lightdm/lightdm.conf
  [ -d /etc/lightdm ] && printf '[Seat:*]\nautologin-user=%s\n' "$KUSER" > /etc/lightdm/lightdm.conf.d/50-sp-station.conf
fi

step "Security updates"
dpkg-reconfigure -f noninteractive unattended-upgrades || true

step "Checks"
sleep 6
ok() { printf '  %-22s %s\n' "$1" "$2"; }
ok "Station app" "$(curl -fs http://127.0.0.1/update/status || echo 'NOT RUNNING: journalctl -u station-updater')"
ok "Wi-Fi helper" "$(curl -fs http://127.0.0.1:8765/wifi/status >/dev/null && echo running || echo 'NOT RUNNING: journalctl -u station-wifi-helper')"
ok "NFC reader" "$(curl -fs http://127.0.0.1:8766/nfc/status || echo 'NOT RUNNING: journalctl -u station-nfc-reader')"
ok "PN532 on I2C" "$( [ -e /dev/i2c-1 ] || echo 'I2C turns on after a reboot: run this again after sudo reboot'; [ -e /dev/i2c-1 ] && { i2cdetect -y 1 2>/dev/null | grep -q ' 24' && echo found || echo 'not found: check the switches (1 ON, 2 OFF) and wires'; } )"
echo
echo "Done. Restart with:  sudo reboot"
echo "The station opens full screen. Alt+F4 closes it for a moment; it comes back by itself."
