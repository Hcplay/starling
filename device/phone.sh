#!/usr/bin/env bash
# PC side (Git Bash). Runs a device script inside a test app's own process (am instrument), never opening any app.
#   device/phone.sh host 'sh spike/device/exec.sh'
#   device/phone.sh client 'TOOLS=$OTHER_NLD sh spike/device/exec.sh'
export MSYS_NO_PATHCONV=1
ADB=${ADB:-C:/Users/Joaol/AppData/Local/Android/Sdk/platform-tools/adb.exe}
D=${D:-192.168.1.13:39003}
case $1 in
  host) PKG=io.github.juanluci.compilerspike ;;
  client) PKG=io.github.juanluci.compilerspike.client ;;
  *) echo "host or client"; exit 2 ;;
esac
"$ADB" -s "$D" shell "am instrument -w -e cmd '$2' $PKG/io.github.juanluci.compilerspike.Run"
