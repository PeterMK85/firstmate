#!/usr/bin/env bash
# Differential drive: the real base-revision drain and the real new drain run on
# byte-identical copies of adversarial homes; outputs and persisted state must match.
# usage: adv.sh <scenario>
set -u
ROOT=$PWD; BASE=$ROOT/.t-base
. "$ROOT/tests/wake-drain-fixture.sh"
unset FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_SUPERVISION_ACTOR
export FM_SUPERVISION_MODEL=autoarm
sc=$1
W=$(mktemp -d "${TMPDIR:-/tmp}/fm-adv.XXXXXX"); trap 'rm -rf -- "$W"' EXIT

mutate() { # <home> <round>
  local s=$1/state r=$2
  case "$sc:$r" in
    lifecycle:1) printf 'needs-decision [key=new-one]: choose a colour\n' >> "$s/sample-task-002.status" ;;
    lifecycle:2) for i in 1 2 3 4 5 6; do printf 'working: burying line %s\n' $i; done >> "$s/sample-task-002.status"
                 printf 'note: an informational answer\n' >> "$s/sample-task-003.status" ;;
    lifecycle:3) printf 'resolved [key=new-one]: answered: blue\n' >> "$s/sample-task-002.status" ;;
    lifecycle:4) printf 'blocked: keyless blocker\n' >> "$s/sample-task-004.status"
                 printf 'done: finished work\n' >> "$s/sample-task-006.status" ;;
    hostile:1) printf 'note: nul \0 inside\n' >> "$s/sample-task-001.status"
               printf 'note:\ttabs\tand cr\r\n' >> "$s/sample-task-002.status"
               printf 'needs-decision [key=uni]: v\303\241lassz \360\237\232\200 \377 bad utf8\n' >> "$s/sample-task-003.status"
               printf 'done: no trailing newline' >> "$s/sample-task-004.status"
               : > "$s/empty.status"; printf '\n\n  \n' > "$s/blank.status"
               ln -s "$s/sample-task-001.status" "$s/link.status"
               printf 'note: %070000d\n' 7 >> "$s/sample-task-006.status" ;;
    hostile:2) printf 'needs-decision [key=replaced]: new log\n' > "$s/x"; mv "$s/x" "$s/sample-task-001.status"
               printf 'blocked [key=trunc]: short\n' > "$s/sample-task-002.status"
               rm "$s/sample-task-003.status"
               printf ' continued\nnote: next\n' >> "$s/sample-task-004.status" ;;
    hostile:3) printf 'garbage\0x' > "$s/.sample-task-005.open-decisions-cursor"
               printf 'failed: it broke\n' >> "$s/sample-task-007.status" ;;
    hostile:4) rm -f "$s/.status-presentation-cursor" ;;
    divergence:1) # captain hold resolved in log for several still-held calls
               printf 'resolved [key=call-sample-task-001]: yes\n' >> "$s/sample-task-001.status"
               printf 'note: prose mentions [key=call-sample-task-009] was resolved elsewhere\n' >> "$s/sample-task-009.status" ;;
    divergence:2) printf 'needs-decision [key=call-sample-task-001]: reopened\n' >> "$s/sample-task-001.status" ;;
    divergence:3) printf 'resolved [key=call-sample-task-013]: from another log\n' >> "$s/sample-task-002.status"
               printf 'needs-decision [key=call-sample-task-013]: x\nresolved [key=call-sample-task-013]: y\n' >> "$s/sample-task-003.status" ;;
    queue:1) printf 'short row\n1700000000\tabc\tsignal\tk\tp\n' >> "$s/.wake-queue" ;;
    queue:2) printf '1700000000\t9\tcheck\tinactive-outcome:deadbeef\tpayload\n' >> "$s/.wake-queue" ;;
    queue:3) printf 'garbage outcome index' > "$s/.sample-idx"; : > "$s/.wake-queue" ;;
  esac
}
norm() { HP=$1 perl -pe 's/\Q$ENV{HP}\E/HOME/g; s/\Q$ENV{BINROOT}\E/CHECKOUT/g; s/^\d{10}\t/EPOCH\t/; s/(--recovery-generation )\S+/$1GEN/; s/fm-adv\S*//g'; }
drive() { # <checkout> <home> <log>
  local BINROOT=$1 h=$2 log=$3 r ack; export BINROOT
  for r in 1 2 3 4; do
    mutate "$h" "$r"
    FM_HOME=$h bash -c '. "$1"; fm_wake_append signal sample-task-002.status "signal: x"; fm_wake_append signal sample-task-004.status "signal: y"' _ "$BINROOT/bin/fm-wake-lib.sh"
    touch "$h/state/.last-watcher-beat"
    echo "== round $r drain" >> "$log"
    FM_ROOT_OVERRIDE=$h FM_HOME=$h "$BINROOT/bin/fm-wake-drain.sh" > "$W/o" 2> "$W/e"; echo "rc=$?" >> "$log"
    cat "$W/o" "$W/e" | norm "$h" >> "$log"
    read -r -a ack <<< "$(sed -n 's/^WAKE_ACK_REQUIRED:.*fm-wake-drain.sh //p' "$W/e")"
    echo "== round $r ack ${#ack[@]} args" >> "$log"
    [ "${#ack[@]}" -eq 0 ] || { FM_ROOT_OVERRIDE=$h FM_HOME=$h "$BINROOT/bin/fm-wake-drain.sh" "${ack[@]}" > "$W/o" 2> "$W/e"; echo "rc=$?" >> "$log"; cat "$W/o" "$W/e" | norm "$h" >> "$log"; }
    echo "== round $r state" >> "$log"
    { cut -f 2- "$h/state/.wake-queue"; cut -f 1,3- "$h/state/.status-presentation-cursor"
      for c in "$h"/state/.*.open-decisions-cursor; do echo "${c##*/}"; sed '/^ident=/d' "$c"; done
      FM_HOME=$h "$BINROOT/bin/fm-captain-hold.sh" diverged; ls -A "$h/state" | grep -E 'tmp|lock|unread|span|latest|prepared'; } 2>&1 | norm "$h" >> "$log"
  done
}
make_large_wake_home "$W/h" 16 60 || exit 9
mkdir "$W/a" "$W/b";
make_large_wake_home "$W/a/h" 16 60; make_large_wake_home "$W/b/h" 16 60
drive "$BASE" "$W/a/h" "$W/a.log" &
( W2=$W; W=$W/b; drive "$ROOT" "$W2/b/h" "$W2/b.log" ) & wait
cp "$W/a.log" "$ROOT/.t-out/adv-$sc.base.log"; cp "$W/b.log" "$ROOT/.t-out/adv-$sc.new.log"
if diff "$W/a.log" "$W/b.log" > "$ROOT/.t-out/adv-$sc.diff"; then echo "$sc: IDENTICAL ($(wc -l < "$W/a.log") lines)"; else echo "$sc: DIFFERS"; head -c 3000 "$ROOT/.t-out/adv-$sc.diff"; fi
