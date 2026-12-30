#!/bin/zsh
# Plays install.zsh on a pretend Mac in a scratch folder. Whatever goes wrong, a working Hotbar must be left running.
# It can only reach the stand-ins below, never the real Hotbar. Another version can be tried: ./install-check.zsh FILE
set -u
script="${${1:-${0:A:h}/install.zsh}:A}"
box="$(mktemp -d)"; trap 'rm -rf "$box"' EXIT
if tail -n +2 "$script" | grep -qE '(^|[^[:alnum:]_."}-])/(bin|sbin|usr|opt)/'; then echo "FAIL install: install.zsh names a tool by its full path, which would reach the real Mac from here"; exit 1; fi
# kill is built into zsh: only `command kill` reaches the stand-in, anything else could signal a real process.
if tail -n +2 "$script" | sed '/^[[:space:]]*#/d; s/command kill/command_/g' | grep -qwE 'kill|pkill|killall'; then echo "FAIL install: install.zsh uses pkill, killall or a kill without \`command\`, which could reach the real Mac from here"; exit 1; fi
mkdir -p "$box/bin" "$box/project"
for t in rm mv mkdir; do ln -s "$(whence -p $t)" "$box/bin/$t"; done
tool() { { print -r '#!/bin/zsh -f'; print -r "box=${(q)box}; app=\$box/home/Applications/Hotbar.app"; cat } > "$box/bin/$1"; chmod +x "$box/bin/$1" }
tool id <<< 'echo 501'
tool sleep <<< ''
tool ditto <<< '/bin/mkdir -p $2; /bin/cp -R $1/. $2/'
tool codesign <<< '[[ "$(<${@[-1]}/copy)" != unsigned ]]'
# Process 1001 is Hotbar. The others only look like it, or are somebody else.
tool ps <<'END'
list() {
  b=$app/Contents/MacOS/Hotbar
  [[ ! -f $box/running ]] || print -r "  1001 $b"
  print -r "  1002 $b --guard 1001 1"
  print -r "  1003 /bin/zsh -c tail $b"
  print -r "  1004 $app.previous/Contents/MacOS/Hotbar"
  print -r "  1005 /Applications/Neighbour.app/Contents/MacOS/Neighbour"
}
n=${@[(i)-p]}
if (( n > $# )); then list; else list | while read -r p a; do [[ $p != ${@[n+1]} ]] || print -r -- $a; done; fi
END
# A "careful" copy obeys only SIGINT, as Hotbar does now.
tool kill <<'END'
[[ "$*" == '-INT 1001' ]] || print -r -- "$*" >> $box/signalled
[[ ${@[-1]} != 1001 || -f $box/stubborn || $1 != -INT && "$(<$box/running)" == careful ]] || /bin/rm -f $box/running
END
tool open <<< '[[ "$(<$app/copy)" == broken ]] || /bin/cp $app/copy $box/running'
tool launchctl <<< '[[ $1 == print ]] && exec /bin/test -f $box/job; exec $box/bin/open'
{ print -r '#!/bin/zsh -f'; print -r "path=(${(q)box}/bin)"; tail -n +2 "$script" } > "$box/project/install.zsh"
print -r '#!/bin/zsh -f' > "$box/project/build.zsh"; chmod +x "$box/project/build.zsh"

bad=0; app="$box/home/Applications/Hotbar.app"
wrong() { echo "FAIL install: $1: $(<"$box/said")"; bad=1 }
# fresh NEW [OLD]: the copy just built, and the one installed and running
fresh() {
  rm -rf "$box/home" "$box/project/build" "$box"/{running,stubborn,job}
  mkdir -p "$box/home/Applications" "$box/project/build/Hotbar.app"; echo $1 > "$box/project/build/Hotbar.app/copy"
  if (( $# > 1 )); then mkdir "$app"; echo $2 | tee "$app/copy" > "$box/running"; touch "$app/only in the old one"; fi
}
run() { env -i HOME="$box/home" /bin/zsh -f "$box/project/install.zsh" > "$box/said" 2>&1 }
here() { [[ -f "$app/copy" && "$(<"$app/copy")" == "$1" && -f "$box/running" && "$(<"$box/running")" == "$1" ]] }

fresh new; run && here new || wrong "a first install did not work"
for job in no yes; do
  fresh new old; [[ $job == no ]] || touch "$box/job"
  run && here new || wrong "an update did not work"
  [[ ! -e "$app/only in the old one" ]] || wrong "a file from the old copy was carried along"
  [[ "$(cat "$app.previous/copy" 2>&1)" == old ]] || wrong "the copy before was not kept"
  fresh broken old; [[ $job == no ]] || touch "$box/job"
  run && wrong "a copy that does not start was called installed"
  here old || wrong "the new copy does not start and the old one is not back"
done
fresh new careful; touch "$box/job"; run && here new || wrong "an update of a copy that obeys only SIGINT did not work"
fresh unsigned old; run && wrong "a damaged copy was called installed"
here old || wrong "a damaged copy ended the working one"
fresh new old; touch "$box/stubborn"; run && wrong "an update beside a copy that would not close was called installed"
here old || wrong "the copy that would not close was replaced"
if [[ -s "$box/signalled" ]]; then echo "FAIL install: signalled something other than SIGINT to Hotbar: ${(j:, :)${(fu)"$(<"$box/signalled")"}}"; bad=1; fi
(( bad )) || echo "install ok"
exit $bad
