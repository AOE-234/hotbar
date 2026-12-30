#!/bin/zsh
# Checks the booster, its installer and its removal on a pretend Mac in a scratch folder. No administrator rights; the system
# commands are stand-ins.
set -u
cd "${0:A:h}"
box="$(mktemp -d)"; trap 'rm -rf "$box"' EXIT
libexec="$box/usr/local/libexec"; folder="$libexec/roblox-lag-guard"; jobs="$box/Library/LaunchDaemons"
(     # the booster itself, at the same time
  mkdir "$box/b"; cp booster.swift "$box/b/main.swift"; cp check.swift ../app/BoosterNeed.swift "$box/b/"
  swiftc -Onone -swift-version 5 -target arm64-apple-macosx27.0 -D CHECK "$box"/b/*.swift -o "$box/b/run" && "$box/b/run"
) & booster=$!
bad=0; wrong() { echo "FAIL installer: $1"; bad=1 }
pretend() {     # the real script, with the pretend Mac's folders, commands and owner
  sed -e "s#/usr/local#$box/usr/local#g" -e "s#/Library/LaunchDaemons#$box/Library/LaunchDaemons#g" -e "s#/bin/launchctl#$box/launchctl#g" \
      -e "s#/bin/sleep#/usr/bin/true#g" -e "s#/usr/sbin/chown#/usr/bin/true#g" -e "s#/bin/mv#$box/mv#g" -e 's/EUID == 0/1/' -e "s/== '0 /== '$UID /" "$1"
}
old() { mkdir -p "$folder"; echo "$1" > "$folder/gaming-net-guard"; touch "$box/running" }
is() { [[ "$(<"$folder/$1")" == "$2" ]] }
fresh() { rm -f "$box/running" "$box/stuck" "$box/cut"; rm -rf "$box/usr" "$box/Library"; mkdir -p "$libexec" "$jobs"; echo "${1:-new}" > "$box/app copy"; sum="$(/sbin/sha256 -q "$box/app copy")" }
run() { /bin/zsh -f -c "$(pretend install.sh)" install "$box/app copy" "$sum" > "$box/said" 2>&1 }
has() { [[ -f "$folder/gaming-net-guard" && "$(<"$folder/gaming-net-guard")" == "$1" ]] }
# Runs whatever was installed, except a program that begins with "broken".
cat > "$box/launchctl" <<P
#!/bin/zsh -f
case \$1 in
  bootstrap) [[ -f "\$3" && "\$(<"$folder/gaming-net-guard")" != broken* ]] && touch "$box/running" ;;
  bootout) rm -f "$box/running" ;;
  print) [[ -f "$box/running" ]] || exit 113; echo 'state = running' ;;
esac
P
# Moves nothing whose names contain the text in "stuck"; an empty one stops every move.
cat > "$box/mv" <<P
#!/bin/zsh -f
[[ -e "$box/stuck" && "\$*" == *"\$(<"$box/stuck")"* ]] && exit 1
/bin/mv "\$@" || exit 1
[[ ! -e "$box/cut" || "\$2" != *gaming-net-guard.new ]] || kill \$PPID      # the installer is cut off right after this move
P
chmod +x "$box/launchctl" "$box/mv"

fresh; run && has new && [[ -f "$jobs/com.local.roblox-lag-guard.plist" ]] || wrong "a first install did not work: $(<"$box/said")"
[[ "$(stat -f %Lp "$folder/gaming-net-guard")" == 755 ]] || wrong "the installed booster has the wrong rights"

fresh; echo changed > "$box/app copy"; run && wrong "a changed booster was accepted"
has changed && wrong "a changed booster was installed"
[[ -z "$(ls "$folder" 2>/dev/null)" ]] || wrong "a refused booster was left behind"

fresh; run; echo changed > "$box/app copy"; touch "$box/running"; run
has new && [[ -f "$box/running" ]] || wrong "a refused update touched the working booster"

fresh; chmod 777 "$libexec"; run && wrong "a folder anyone can change was accepted"
fresh; rmdir "$libexec"; mkdir "$box/elsewhere"; ln -s "$box/elsewhere" "$libexec"; run && wrong "a link in the way was accepted"

fresh; old one; run && has new && is gaming-net-guard.previous one || wrong "an update did not keep the one before"
run && has new && is gaming-net-guard.previous one || wrong "the same booster again pushed out the one before"

fresh broken; run && wrong "a first booster that does not start was called installed"
[[ ! -e "$jobs/com.local.roblox-lag-guard.plist" && ! -e "$folder/gaming-net-guard" ]] || wrong "macOS would keep starting a broken booster"
[[ "$(<"$box/said")" == *"nothing was left installed"* ]] || wrong "untrue words after a failed first install: $(<"$box/said")"

fresh broken; old one; run && wrong "a broken update was called installed"
has one && [[ -f "$box/running" && "$(<"$box/said")" == *"running again"* ]] || wrong "the one before did not come back: $(<"$box/said")"

# A step that fails partway must never leave the Mac without a booster.
fresh; old one; TMPPREFIX=/none/zz run && has new && [[ -f "$box/running" ]] && /usr/bin/plutil -lint -s "$jobs/com.local.roblox-lag-guard.plist" || wrong "it needs a temporary file in a place chosen by others: $(<"$box/said")"
fresh; old one; echo job > "$jobs/com.local.roblox-lag-guard.plist"; chmod 555 "$jobs"; run && wrong "a failed step was called installed"
chmod 755 "$jobs"; has one && [[ -f "$box/running" ]] || wrong "after a failed step no booster runs: $(<"$box/said")"

fresh; old one; echo job > "$jobs/com.local.roblox-lag-guard.plist"; echo -n > "$box/stuck"; run && wrong "an install without a single move was called installed"
has one && [[ -f "$box/running" ]] || wrong "no file could be moved, and the old booster was not started again: $(<"$box/said")"
for older in "" older; do     # the same booster again, with and without an older copy beside it
  fresh; old new; echo job > "$jobs/com.local.roblox-lag-guard.plist"; echo gaming-net-guard.new > "$box/stuck"
  [[ -z "$older" ]] || echo older > "$folder/gaming-net-guard.previous"
  run; has new && [[ -f "$box/running" ]] || wrong "the good booster was replaced or deleted because a move failed (older copy: ${older:-none}): $(<"$box/said")"
done

fresh broken; old "broken too"; run
[[ "$(<"$box/said")" == *"neither did"* ]] || wrong "untrue words when neither starts"

fresh; old one; touch "$folder"/{gaming-net-guard.previous,service.new,before.txt,guard.sh} "$jobs/com.local.roblox-lag-guard.plist" "$jobs/other.plist"
/bin/zsh -f -c "$(pretend remove.sh)" remove > "$box/said" 2>&1 && [[ ! -e "$folder" && ! -e "$box/running" && ! -e "$jobs/com.local.roblox-lag-guard.plist" && -e "$jobs/other.plist" ]] || wrong "removal left something or took too much: $(<"$box/said")"
[[ "$(<"$box/said")" == *"Please restart your Mac once"* ]] || wrong "removal does not ask for a restart"
wait $booster || bad=1

# What Settings offers now, by the app's own rule.
offer() {
  "$box/launchctl" print > /dev/null; local how=$?
  "$box/b/run" offer "$(/sbin/sha256 -q "$folder/gaming-net-guard")" "$sum" $how
}
fresh; old one; touch "$box/cut"; run; rm "$box/cut"
has new && [[ ! -f "$box/running" ]] || wrong "the installer was not cut off where this check wants it"
[[ "$(offer)" == start ]] || wrong "the installer was cut off, nothing runs, and Settings offers: $(offer)"
run && has new && [[ -f "$box/running" ]] && is gaming-net-guard.previous one || wrong "a second try did not simply start the booster: $(<"$box/said")"
[[ "$(offer)" == nothing ]] || wrong "the booster runs, and Settings offers: $(offer)"
for s in 0 1 64 125 -1; do [[ "$("$box/b/run" offer a a $s)" == nothing ]] || wrong "an unclear answer from macOS ($s) shows a button"; done
[[ "$("$box/b/run" offer a b 113)" == update ]] || wrong "a newer booster is not offered while nothing runs"
fresh broken; old broken; echo one > "$folder/gaming-net-guard.previous"; run && wrong "a booster that does not start was called started"
has broken && is gaming-net-guard.previous one && [[ "$(offer)" == start ]] || wrong "the same booster did not start, and files were swapped or no button is left: $(<"$box/said")"
(( bad )) || echo "installer ok"
exit $bad
