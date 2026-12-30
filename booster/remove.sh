#!/bin/zsh
# Removes the Wi-Fi booster and everything it and its older versions put on this Mac. Only with the user's yes, and an administrator password:
#   sudo /bin/zsh -f booster/remove.sh
set -euo pipefail
folder=/usr/local/libexec/roblox-lag-guard; job=/Library/LaunchDaemons/com.local.roblox-lag-guard.plist
service=system/com.local.roblox-lag-guard
(( EUID == 0 )) || { echo "Administrator privileges are needed. Run: sudo /bin/zsh -f booster/remove.sh" >&2; exit 1; }
# Asked to stop, the booster puts the network settings, the limit and AirDrop back itself.
/bin/launchctl bootout "$service" 2>/dev/null || true
for i in {1..100}; do /bin/launchctl print "$service" &>/dev/null || break; /bin/sleep 0.25; done
if /bin/launchctl print "$service" &>/dev/null; then echo "The booster did not stop, so nothing was removed." >&2; exit 1; fi
/bin/rm -f "$job"
for f in gaming-net-guard gaming-net-guard.previous gaming-net-guard.new service.new before.txt guard.sh; do
  /bin/rm -f "$folder/$f"
done
[[ ! -d "$folder" ]] || /bin/rmdir "$folder" || echo "$folder has other files in it, so it was left alone."
echo "The booster is gone. Its log is still there: /Library/Logs/RobloxLagGuard.log"
echo "Please restart your Mac once to clear any leftover network settings."
