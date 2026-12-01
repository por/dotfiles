#!/bin/bash
# Manage agent skills via symlinks in a central state directory.
# sync_all mirrors the state into each app's skills folder.

SKILLS_SRC="$HOME/.dotfiles/agents/skills"
SKILLS_STATE="$HOME/.dotfiles/agents/skills-enabled"
DEFAULT_FILE="$HOME/.dotfiles/agents/skills.default"
SOURCES_FILE="$HOME/.dotfiles/agents/skills.sources"

mkdir -p "$SKILLS_STATE" || { echo "Error: Cannot create $SKILLS_STATE" >&2; exit 1; }

is_enabled() {
    [ -L "$SKILLS_STATE/$1" ]
}

enable_skill() {
    local skill="$1"
    if [ ! -d "$SKILLS_SRC/$skill" ]; then
        echo "Error: Skill '$skill' not found in $SKILLS_SRC"
        return 1
    fi
    ln -sfn "$SKILLS_SRC/$skill" "$SKILLS_STATE/$skill"
}

disable_skill() {
    rm -f "$SKILLS_STATE/$1"
}

# Expand owner/repo shorthand to a GitHub URL.
repo_url() {
    if [[ "$1" != *://* && "$1" =~ ^[^/@:]+/[^/@:]+$ ]]; then
        echo "https://github.com/$1"
    else
        echo "$1"
    fi
}

# Fetch a skill from a git repo and copy it into the source dir.
# Usage: add_skill <repo-url-or-owner/repo> <skill-name>
add_skill() {
    local source="$1" repo skill="$2"

    if [ -z "$source" ]; then
        echo "Usage: skills add <repo-url> --skill <name>"
        return 1
    fi
    if ! command -v git &> /dev/null; then
        echo "Error: git is required for 'skills add'"
        return 1
    fi

    repo=$(repo_url "$source")

    local tmp
    tmp=$(mktemp -d) || { echo "Error: cannot create temp dir"; return 1; }

    echo "Cloning $repo ..."
    if ! git clone --depth 1 "$repo" "$tmp/repo" &> /dev/null; then
        echo "Error: failed to clone $repo"
        rm -rf "$tmp"
        return 1
    fi

    # Locate the source folder: a dir named "$skill" containing SKILL.md, or
    # (when no --skill given) the repo root itself if it holds a SKILL.md.
    local src_dir=""
    if [ -n "$skill" ]; then
        src_dir=$(find "$tmp/repo" -type d -name "$skill" \
            -exec test -f '{}/SKILL.md' \; -print 2>/dev/null | head -1)
        if [ -z "$src_dir" ]; then
            echo "Error: skill '$skill' (with a SKILL.md) not found in $repo"
            rm -rf "$tmp"
            return 1
        fi
    elif [ -f "$tmp/repo/SKILL.md" ]; then
        src_dir="$tmp/repo"
        skill=$(basename "$repo" .git)
    else
        echo "Error: no --skill given and repo root has no SKILL.md"
        rm -rf "$tmp"
        return 1
    fi

    local dest="$SKILLS_SRC/$skill"
    if [ -e "$dest" ]; then
        echo "Error: '$skill' already exists at $dest (remove it first to re-add)"
        rm -rf "$tmp"
        return 1
    fi

    cp -R "$src_dir" "$dest" || { echo "Error: copy failed"; rm -rf "$tmp"; return 1; }
    rm -rf "$dest/.git"

    local path="${src_dir#"$tmp/repo"}"
    path="${path#/}"
    echo "$skill $source ${path:-.} $(git -C "$tmp/repo" rev-parse --short HEAD)" >> "$SOURCES_FILE"
    rm -rf "$tmp"

    echo "Added '$skill' to $SKILLS_SRC"
    echo "Enable it by running: skills pick"
}

# Re-copy skills from the upstreams in skills.sources, leaving the result
# uncommitted for review. Usage: update_skills [skill...] (default: all)
update_skills() {
    if [ ! -f "$SOURCES_FILE" ]; then
        echo "Error: $SOURCES_FILE not found"
        return 1
    fi

    local tmp
    tmp=$(mktemp -d) || { echo "Error: cannot create temp dir"; return 1; }

    local name source path pinned dir head failed=" "
    while read -r name source path pinned; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        [ $# -gt 0 ] && [[ " $* " != *" $name "* ]] && continue
        [[ "$failed" == *" $source "* ]] && continue
        if [ ! -d "$SKILLS_SRC/$name" ]; then
            echo "$name: not in $SKILLS_SRC, skipped (delete its line from skills.sources)"
            continue
        fi

        dir="$tmp/${source//[^A-Za-z0-9._-]/_}"
        if [ ! -d "$dir" ] && ! git clone --depth 1 "$(repo_url "$source")" "$dir" &> /dev/null; then
            echo "$name: failed to clone $source"
            failed="$failed$source "
            continue
        fi
        if [ ! -f "$dir/$path/SKILL.md" ]; then
            echo "$name: $path is gone from $source (renamed or retired upstream?)"
            continue
        fi

        head=$(git -C "$dir" rev-parse --short HEAD)
        # P protects a LICENSE copied in from the repo root.
        rsync -a --delete --exclude .DS_Store --filter 'P LICENSE' "$dir/$path/" "$SKILLS_SRC/$name/"
        sed -i '' "s|^$name $source $path $pinned\$|$name $source $path $head|" "$SOURCES_FILE"

        if [ -n "$(git -C "$SKILLS_SRC" status --porcelain -- "$name")" ]; then
            echo "$name: updated ($pinned -> $head)"
        else
            echo "$name: up to date"
        fi
    done < "$SOURCES_FILE"

    rm -rf "$tmp"
    echo "Review with: git -C ~/.dotfiles diff -- agents/skills"
}

# Mirror the enabled skills into an app's skills folder as symlinks.
sync_to() {
    local dst="$1"
    mkdir -p "$dst"

    for link in "$SKILLS_STATE"/*; do
        [ -L "$link" ] || continue
        ln -sfn "$SKILLS_SRC/$(basename "$link")" "$dst/$(basename "$link")"
    done

    for link in "$dst"/*; do
        [ -L "$link" ] || continue
        [ -L "$SKILLS_STATE/$(basename "$link")" ] || rm -f "$link"
    done
}

sync_all() {
    # Broken symlinks are skills deleted from the source dir.
    find "$SKILLS_STATE" -maxdepth 1 -type l ! -exec test -e {} \; -exec rm {} +

    for dst in "$HOME/.claude/skills" "${CODEX_HOME:-$HOME/.codex}/skills"; do
        sync_to "$dst"
    done
}

if [ -t 1 ]; then
    BOLD=$'\e[1m' DIM=$'\e[2m' GREEN=$'\e[32m' RED=$'\e[31m' RESET=$'\e[0m'
fi

all_skills() {
    for d in "$SKILLS_SRC"/*/; do
        [ -f "$d/SKILL.md" ] && basename "$d"
    done | sort
}

# The frontmatter description, with folded (>) and wrapped lines joined.
skill_description() {
    awk '
        NR == 1 { if ($0 != "---") exit; next }
        $0 == "---" { exit }
        found && /^[ \t]/ { sub(/^[ \t]+/, ""); d = d (d == "" ? "" : " ") $0; next }
        found { exit }
        /^description:/ { sub(/^description:[ \t]*/, ""); if ($0 !~ /^[>|][-+]?$/) d = $0; found = 1 }
        END { gsub(/^["\047]|["\047]$/, "", d); print d }
    ' "$SKILLS_SRC/$1/SKILL.md"
}

# "name  description" per skill, names padded to one column and each row cut
# to the terminal width minus $1 columns of picker chrome.
skill_rows() {
    local width=$(( $(tput cols 2>/dev/null || echo 100) - $1 ))
    local names=() name name_w=0 desc row
    while IFS= read -r name; do
        names+=("$name")
        (( ${#name} > name_w )) && name_w=${#name}
    done < <(all_skills)

    for name in "${names[@]}"; do
        desc=$(skill_description "$name")
        if [ -n "$desc" ]; then
            printf -v row '%-*s  %s' "$name_w" "$name" "$desc"
        else
            row=$name
        fi
        (( ${#row} > width )) && row="${row:0:width-1}…"
        echo "$row"
    done
}

list_skills() {
    local row name count=0 total=0
    while IFS= read -r row; do
        name=${row%% *}
        total=$((total + 1))
        if is_enabled "$name"; then
            count=$((count + 1))
            echo "${GREEN}●${RESET} ${BOLD}$name${RESET}${DIM}${row#"$name"}${RESET}"
        else
            echo "${DIM}○ $row${RESET}"
        fi
    done < <(skill_rows 3)
    echo
    echo "$count of $total enabled. Change with: skills pick"
}

interactive_mode() {
    if ! command -v gum &> /dev/null; then
        echo "gum not found. Install it with: brew install gum"
        exit 1
    fi

    local rows=() selected_args=() row name
    while IFS= read -r row; do
        rows+=("$row")
        # --selected splits on commas unless they are escaped.
        is_enabled "${row%% *}" && selected_args+=(--selected "${row//,/\\,}")
    done < <(skill_rows 4)

    if [ ${#rows[@]} -eq 0 ]; then
        echo "No skills found in $SKILLS_SRC"
        exit 0
    fi

    local picked
    picked=$(gum filter --no-limit \
        --header "Skills (type to search, tab to toggle, ctrl+a for all, enter to apply)" \
        --placeholder "Search names and descriptions..." \
        --height 20 \
        "${selected_args[@]}" \
        "${rows[@]}") || { echo "Cancelled."; exit 0; }

    local chosen=" " to_enable=() to_disable=()
    while IFS= read -r row; do
        [ -n "$row" ] && chosen+="${row%% *} "
    done <<< "$picked"

    while IFS= read -r name; do
        if [[ "$chosen" == *" $name "* ]]; then
            is_enabled "$name" || to_enable+=("$name")
        else
            is_enabled "$name" && to_disable+=("$name")
        fi
    done < <(all_skills)

    if [ $(( ${#to_enable[@]} + ${#to_disable[@]} )) -eq 0 ]; then
        echo "No changes."
        exit 0
    fi

    for name in "${to_enable[@]}"; do echo "${GREEN}+ $name${RESET}"; done
    for name in "${to_disable[@]}"; do echo "${RED}- $name${RESET}"; done
    # With nothing selected, gum returns the highlighted row, so always confirm.
    gum confirm "Apply these changes?" || { echo "Cancelled."; exit 0; }

    for name in "${to_enable[@]}"; do enable_skill "$name"; done
    for name in "${to_disable[@]}"; do disable_skill "$name"; done
    sync_all
    echo "Done. Start a new agent session to load them."
}

case "$1" in
    ""|"--help"|"-h")
        echo "Usage: skills <command>"
        echo ""
        echo "Commands:"
        echo "  list, ls                       Show all skills and which are enabled"
        echo "  pick                           Choose enabled skills (searchable)"
        echo "  add <repo> --skill <name>      Fetch a skill from a git repo into the source dir"
        echo "  update [name...]               Re-copy skills from their upstreams in skills.sources"
        echo "  init                           Bootstrap from skills.default (fresh install)"
        ;;
    list|ls)
        list_skills
        ;;
    pick)
        interactive_mode
        ;;
    add)
        shift
        repo=""
        skill=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --skill) skill="$2"; [ -n "$skill" ] || { echo "Error: --skill needs a value"; exit 1; }; shift 2 ;;
                --skill=*) skill="${1#*=}"; shift ;;
                *) repo="$1"; shift ;;
            esac
        done
        add_skill "$repo" "$skill"
        ;;
    update)
        shift
        update_skills "$@"
        ;;
    init)
        # Bootstrap from skills.default (for fresh installs)
        if [ ! -f "$DEFAULT_FILE" ]; then
            echo "No skills.default found, skipping bootstrap"
            exit 0
        fi

        # Only bootstrap if no skills are currently enabled
        has_skills=false
        for link in "$SKILLS_STATE"/*; do
            [ -L "$link" ] && has_skills=true && break
        done

        if $has_skills; then
            echo "Skills already configured, skipping bootstrap"
            exit 0
        fi

        echo "Bootstrapping skills from skills.default..."
        while IFS= read -r skill || [ -n "$skill" ]; do
            skill=$(echo "$skill" | xargs)  # trim whitespace first
            # Skip comments and empty lines
            [[ "$skill" =~ ^#.*$ || -z "$skill" ]] && continue
            if enable_skill "$skill"; then
                echo "  Enabled: $skill"
            fi
        done < "$DEFAULT_FILE"

        sync_all
        ;;
    *)
        echo "Usage: skills <command>  (run 'skills' for help)"
        exit 1
        ;;
esac
