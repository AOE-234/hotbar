#!/bin/zsh
# Builds, then swaps the installed copy and starts it again. The Mac's screen comes on for a moment.
set -e
cd "${0:A:h}"
./build.zsh
T="$HOME/Applications/Hotbar.app"; N="$T.new"; O="$T.previous"; job="gui/$(id -u)/io.github.aoe-234.hotbar"
# This user's processes whose whole command line is the installed program: not its guard, nor a line that only mentions it.
bin="$T/Contents/MacOS/Hotbar"
found() { ps -xww -o pid=,args= | while read -r pid args; do if [[ "$args" == "$bin" ]]; then echo $pid; fi; done }
running() { [[ -n "$(found)" ]] }
start() { if launchctl print "$job" &>/dev/null; then launchctl kickstart "$job"; else open -g "$T"; fi }
# The new copy is complete and checked before the old one is asked to stop.
rm -rf "$N"; ditto build/Hotbar.app "$N"; codesign --verify --strict "$N"
# SIGINT closes every version for good; SIGTERM from the user's own programs is not obeyed.
# Each number is looked at again just before the signal. `command`: the pretend Mac must be able to stand in for kill.
for pid in $(found); do
  if [[ "$(ps -ww -p $pid -o args=)" == "$bin" ]]; then command kill -INT $pid || true; fi
done
for i in {1..24}; do running || break; sleep .5; done
if running; then echo "Hotbar did not close, so nothing was replaced. If its icon is gone, open it again." >&2; exit 1; fi
rm -rf "$O"
if [[ -d "$T" ]]; then mv "$T" "$O"; fi
mv "$N" "$T"
start || true; sleep 3      # a failed start must still reach the lines below
if ! running; then
  if [[ ! -d "$O" ]]; then echo "The new copy did not start." >&2; exit 1; fi
  mv "$T" "$N"; mv "$O" "$T"; start || true
  echo "The new copy did not start. The one before it is back; the new one is $N." >&2; exit 1
fi
echo installed
if [[ -d "$O" ]]; then echo "The copy before it is $O"; fi
