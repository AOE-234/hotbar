#!/bin/zsh
# Hotbar runs this text as administrator, after the user types their password. The text and the booster's fingerprint are part of
# Hotbar's own signed program, so changing a file in the app folder cannot change what happens here.
# $1 is the booster inside the app, $2 the fingerprint it must have.
set -euo pipefail
umask 077      # what is made here is for root alone until its rights are set
new="$1"; sum="$2"; folder=/usr/local/libexec/roblox-lag-guard; job=/Library/LaunchDaemons/com.local.roblox-lag-guard.plist
service=system/com.local.roblox-lag-guard
(( EUID == 0 )) || { echo "Needs administrator privileges." >&2; exit 1; }
# Only the system may be able to change any folder on the way.
for d in /usr/local /usr/local/libexec "$folder"; do
  [[ -e "$d" || -L "$d" ]] || /bin/mkdir -m 755 "$d"
  [[ -d "$d" && ! -L "$d" && "$(/usr/bin/stat -f '%u %Lp' "$d")" == '0 '[0-7][0145][0145] ]] || { echo "$d can be changed by others; nothing was installed" >&2; exit 1; }
done
# Copy first and check the copy, so nobody can swap the file between the check and its use.
copy="$folder/gaming-net-guard.new"; order="$folder/service.new"
trap '/bin/rm -f "$copy" "$order"' EXIT
/bin/rm -f "$copy" "$order"
/usr/bin/head -c 20000000 "$new" > "$copy"
[[ "$(/sbin/sha256 -q "$copy")" == "$sum" ]] || { echo "this is not the booster Hotbar was built with; nothing was installed" >&2; exit 1; }
/usr/sbin/chown root:wheel "$copy"; /bin/chmod 755 "$copy"
# What macOS must know to start it. No "<<" here: zsh would first write that text to a folder of somebody else's choice.
print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.local.roblox-lag-guard</string>
  <key>ProgramArguments</key><array><string>/usr/local/libexec/roblox-lag-guard/gaming-net-guard</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict></plist>' > "$order"
/usr/sbin/chown root:wheel "$order"; /bin/chmod 644 "$order"
# Keep the last working copy, and put it back if the new one does not start. The same booster again must not push it out.
had=0; same=0
if [[ -f "$folder/gaming-net-guard" ]]; then
  had=1
  if /usr/bin/cmp -s "$folder/gaming-net-guard" "$copy"; then same=1
  else /bin/cp -p "$folder/gaming-net-guard" "$folder/gaming-net-guard.previous"; fi
fi
start() {
  for i in 1 2 3; do
    /bin/launchctl bootstrap system "$job" 2>/dev/null || true
    /bin/sleep 1
    /bin/launchctl print "$service" 2>/dev/null | /usr/bin/grep -q 'state = running' && return 0
  done
  return 1
}
# Everything is ready. From here a step that fails leads to the way back below, never to a Mac without its booster.
/bin/launchctl bootout "$service" 2>/dev/null || true
for i in {1..100}; do /bin/launchctl print "$service" &>/dev/null || break; /bin/sleep 0.25; done
if (( same )); then
  # Already in its place, for example after an installer that was cut off. It only has to be started; the copy from before stays.
  /bin/mv -f "$order" "$job" || true
  start && exit 0
  /bin/launchctl bootout "$service" 2>/dev/null || true      # so Settings can offer it again
  echo "the booster is in its place but did not start" >&2
  exit 1
fi
moved=0
/bin/mv -f "$order" "$job" && /bin/mv -f "$copy" "$folder/gaming-net-guard" && moved=1 && start && exit 0
/bin/launchctl bootout "$service" 2>/dev/null || true
/bin/sleep 2
# If the new one never got into its place, the one lying there is the right one and only has to be started.
if (( had )) && { (( ! moved )) || [[ -f "$folder/gaming-net-guard.previous" ]] }; then
  # Moved, not copied: it needs no room on the disk, and macOS may refuse a program whose file was written over.
  (( ! moved )) || /bin/mv -f "$folder/gaming-net-guard.previous" "$folder/gaming-net-guard" || true
  if start; then echo "the new booster did not start; the one before it is running again" >&2
  else echo "the new booster did not start, and neither did the one before it" >&2; fi
else
  /bin/rm -f "$job" "$folder/gaming-net-guard"      # or macOS would try to start it for ever
  echo "the new booster did not start; nothing was left installed" >&2
fi
exit 1
