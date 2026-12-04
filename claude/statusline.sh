#!/bin/sh
# Claude Code status line: no-sandbox warning · branch, with Pure's * when uncommitted and
# ⇣⇡ when behind or ahead of upstream · model and effort · context used · 5-hour limit used
# and reset time · 7-day limit used, colored when ahead of the week's pace, and reset day
# and time

# Colors are Claude Code's dark-theme warning and error colors.
{ read -r dir; read -r project; read -r usage; } <<JSON
$(jq -r 'def color($v; $warn; $crit):
    (if $v >= $crit then "255;107;128" elif $v >= $warn then "255;193;7" else null end) as $rgb
    | if $rgb then "\u001b[38;2;\($rgb)m\(.)\u001b[0m" else . end;
  .workspace.current_dir,
  .workspace.project_dir // .workspace.current_dir,
  ((.context_window.current_usage // {}) as $u
    | ([$u.input_tokens, $u.cache_creation_input_tokens, $u.cache_read_input_tokens] | map(. // 0) | add) as $t
    | [ [.model.display_name, .effort.level] | map(select(.)) | join(" ") ]
    + [ "ctx \("\($t / 1000 | floor)K" | color($t; 100000; 150000))" ]
    + (.rate_limits.five_hour as $l | if $l then
        [ "5h \("\($l.used_percentage | floor)%" | color($l.used_percentage; 70; 90)) ↻\($l.resets_at | strflocaltime("%H:%M"))" ]
      else [] end)
    + (.rate_limits.seven_day as $l | if $l then
        ($l.used_percentage | floor) as $used | ((now - $l.resets_at + 604800) / 6048 | floor) as $pace
        | [ "7d \("\($used)%" | color($used - $pace; 1; 10)) ↻\($l.resets_at | strflocaltime("%a %H:%M"))" ]
      else [] end)
    | join(" · "))')
JSON

# First file that sets sandbox.enabled wins; managed settings and --settings are not read
sandbox=$(cat "$project/.claude/settings.local.json" "$project/.claude/settings.json" "$HOME/.claude/settings.json" 2>/dev/null \
    | jq -s 'map(.sandbox.enabled | select(. != null)) | first // false')
[ "$sandbox" = true ] || warning='\033[38;2;255;107;128mno sandbox\033[0m · '

branch=$(git -C "$dir" branch --show-current 2>/dev/null)
[ -n "$branch" ] && branch=$(git -C "$dir" --no-optional-locks status --porcelain=v2 --branch 2>/dev/null | awk -v b="$branch" '
    /^# branch\.ab / { ahead = $3 != "+0"; behind = $4 != "-0" }
    !/^#/ { dirty = "*" }
    END { printf "%s%s%s%s%s", b, dirty, ahead || behind ? " " : "", behind ? "⇣" : "", ahead ? "⇡" : "" }')
printf '%b%s\n' "$warning" "${branch:+$branch · }$usage"
