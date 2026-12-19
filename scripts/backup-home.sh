#!/usr/bin/env bash
# Back up $HOME into dated snapshots, leaving out what can be recreated:
#   - files managed by workstation-setup (chezmoi) and ~/.nvm
#   - cache-only data (backup-home.rules, plus directories with a CACHEDIR.TAG)
#   - git repos whose content is all on a remote: no uncommitted or untracked
#     changes, no stash, no commits missing from the remote-tracking branches.
#     Their directory is kept, empty, and <date>-meta/clone-repos.sh clones them back.
#
# Usage: backup-home.sh [-z | -b] [-x PATH]... DEST
#        backup-home.sh -n [-x PATH]... [DEST]
#        backup-home.sh -l [-d DEPTH] [-x PATH]... [DEST]
#   -z        compress the archive with gzip (<date>-home.tar.gz)
#   -b        compress the archive with bzip2 (<date>-home.tar.bz2)
#             Without -z or -b the archive is an uncompressed <date>-home.tar.
#   -x PATH   also leave out this folder or file (absolute, or relative to the
#             current directory; must be inside $HOME). Repeatable. Git repos
#             inside it are not checked and not put in the clone list.
#   -n        dry run: totals only, nothing is written to DEST
#   -l        dry run that lists what would be backed up, summed per folder down
#             to DEPTH levels below $HOME, with sizes and a total. The full file
#             list is written to meta/files.tsv (size, path).
#   -d DEPTH  folder depth for -l (default 2)
#
# Layout: DEST/<date>-home.tar[.gz|.bz2]  the files, as a tarball
#         DEST/<date>-meta/                repo lists, clone script, filter rules
# <date> is today's date, e.g. 2026-12-19. If DEST already has a backup from
# today, the time (hour and minute) is appended: 2026-12-19-1440-home.tar.
# rsync (dry run) picks the files with the filter rules; tar archives them.
# Every snapshot is a full archive.
#
# Restore: tar -xpf DEST/<date>-home.tar* -C ~ then run DEST/<date>-meta/clone-repos.sh
set -euo pipefail

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit "${1:-0}"; }

dry_run=false ; list=false ; depth=2 ; excludes_opt=() ; compress=""
while getopts nld:x:zbh opt; do
    case $opt in
        z) [ "$compress" != bzip2 ] || { echo "-z and -b cannot be combined" >&2; exit 1; }; compress=gzip ;;
        b) [ "$compress" != gzip ]  || { echo "-z and -b cannot be combined" >&2; exit 1; }; compress=bzip2 ;;
        n) dry_run=true ;;
        l) dry_run=true; list=true ;;
        d) depth=$OPTARG ;;
        x) excludes_opt+=("$OPTARG") ;;
        h) usage 0 ;;
        *) usage 1 ;;
    esac
done
shift $((OPTIND - 1))
[[ $depth =~ ^[1-9][0-9]*$ ]] || { echo "-d needs a positive number" >&2; exit 1; }
if $dry_run; then [ $# -le 1 ] || usage 1; else [ $# -eq 1 ] || usage 1; fi

SRC="${BACKUP_SOURCE:-$HOME}"          # override only for testing
SRC="$(cd "$SRC" && pwd -P)"
DEST="${1:-}"
if [ -n "$DEST" ]; then
    [ -d "$DEST" ] || { echo "Destination $DEST does not exist" >&2; exit 1; }
    DEST="$(cd "$DEST" && pwd -P)"
fi
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
static_rules="$script_dir/backup-home.rules"
case $compress in
    gzip)  ext=tar.gz;  tar_compress=(--gzip) ;;
    bzip2) ext=tar.bz2; tar_compress=(--bzip2) ;;
    *)     ext=tar;     tar_compress=() ;;
esac
# A name is taken if any archive (whatever the compression) or meta folder,
# finished or partial, has it.
taken() { compgen -G "$DEST/$1-home.tar*" >/dev/null || compgen -G "$DEST/$1-meta*" >/dev/null; }
now="$(date +%Y-%m-%d-%H%M)"
stamp="${now%-*}"
if [ -n "$DEST" ] && taken "$stamp"; then
    stamp="$now"
    if ! $dry_run && taken "$stamp"; then
        echo "A backup from $stamp already exists in $DEST; try again in a minute" >&2; exit 1
    fi
fi
archive="$stamp-home.$ext"
meta_name="$stamp-meta"

if $dry_run; then
    meta="$(mktemp -d)/meta"
else
    meta="$DEST/$meta_name.partial"
    partial_archive="$DEST/$archive.partial"
fi
mkdir -p "$meta"
rules="$meta/filter.rules"
: > "$rules"

log() { printf '%s\n' "$*" >&2; }

# rsync treats a backslash as an escape only if the pattern has a wildcard.
pattern() {
    local p=$1
    case $p in
        *[\*\?\[]*) p=$(printf '%s' "$p" | sed 's/[][*?\\]/\\&/g') ;;
    esac
    printf '%s' "$p"
}
exclude()          { printf -- '- /%s\n'   "$(pattern "$1")" >> "$rules"; }
exclude_contents() { printf -- '- /%s/*\n' "$(pattern "$1")" >> "$rules"; }
# find -path takes a glob: escape glob characters in literal paths.
glob_escape() { printf '%s' "$1" | sed 's/[][*?\\]/\\&/g'; }

# --- folders and files excluded on the command line ---------------------------
prune_opt=()
for x in "${excludes_opt[@]}"; do
    abs="$(realpath -m -- "$x")"
    case "$abs" in
        "$SRC")   echo "-x $x: cannot leave out the whole home directory" >&2; exit 1 ;;
        "$SRC"/*) rel="${abs#"$SRC"/}" ;;
        *)        echo "-x $x: $abs is not inside $SRC" >&2; exit 1 ;;
    esac
    if [ -d "$abs" ]; then
        exclude "$rel/"
    else
        [ -e "$abs" ] || log "-x $x: does not exist (excluded anyway)"
        exclude "$rel"
    fi
    prune_opt+=(-o -path "$(glob_escape "$abs")")
    printf '%s\n' "$rel" >> "$meta/excluded-by-option.txt"
done
[ ${#excludes_opt[@]} -eq 0 ] || log "left out on request: ${#excludes_opt[@]} path(s)"

# --- destination inside the source -------------------------------------------
case "$DEST/" in
    "$SRC"/*) rel="${DEST#"$SRC"/}"; exclude "$rel/" ;;
esac

# --- chezmoi-managed files ---------------------------------------------------------
if command -v chezmoi >/dev/null && chezmoi managed --include=files,symlinks > "$meta/chezmoi-managed.txt" 2>/dev/null; then
    grep -v '^\.nvm/' "$meta/chezmoi-managed.txt" | while IFS= read -r f; do
        exclude "$f"
    done
    log "chezmoi: $(grep -vc '^\.nvm/' "$meta/chezmoi-managed.txt") managed files left out"
else
    log "chezmoi not available or not initialised: managed files are backed up too"
fi

# --- find git repos and CACHEDIR.TAG directories ---------------------------------
# Pruned: trees that are excluded anyway and only hold third-party checkouts.
repos=() ; cachedirs=()
while IFS= read -r -d '' hit; do
    case $hit in
        */.git)         repos+=("${hit%/.git}") ;;
        */CACHEDIR.TAG) head -c 43 "$hit" 2>/dev/null | grep -q '^Signature: 8a477f597d28d172789f06886806bc55' \
                            && cachedirs+=("${hit%/CACHEDIR.TAG}") ;;
    esac
done < <(find "$SRC" -xdev \
            \( -path "$SRC/.cache" -o -path "$SRC/.nvm" -o -path "$SRC/.local/share/Trash" \
               -o -path "$SRC/go/pkg" -o -name node_modules -o -name .terraform "${prune_opt[@]}" \) -prune \
            -o \( -name .git -o -name CACHEDIR.TAG \) -print0 2>/dev/null)

for d in "${cachedirs[@]}"; do
    exclude "${d#"$SRC"/}/"
    printf '%s\n' "${d#"$SRC"/}" >> "$meta/excluded-cachedirs.txt"
done

# --- classify repos ------------------------------------------------------------------
# Prints every reason why a repo must be backed up ("; "-separated), or
# nothing if it can be cloned again.
needs_backup() {
    local r=$1 reasons=() has_commits=true
    git -C "$r" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "not a git work tree"; return; }
    git -C "$r" rev-parse -q --verify HEAD >/dev/null || { reasons+=("no commits"); has_commits=false; }
    [ -z "$(git -C "$r" status --porcelain --ignore-submodules=none 2>/dev/null)" ] \
        || reasons+=("uncommitted or untracked changes")
    [ -z "$(git -C "$r" stash list 2>/dev/null)" ] || reasons+=("stashed changes")
    if [ -z "$(git -C "$r" remote)" ]; then
        reasons+=("no remote")
    elif $has_commits && [ -n "$(git -C "$r" rev-list -n1 --branches --tags --not --remotes 2>/dev/null)" ]; then
        reasons+=("commits or tags not on any remote")
    fi
    local IFS=';'
    [ ${#reasons[@]} -eq 0 ] || printf '%s\n' "${reasons[*]}" | sed 's/;/; /g'
}

declare -A reason=()
for r in "${repos[@]}"; do
    reason["$r"]="$(needs_backup "$r")"
done
# A clean repo that contains a repo needing backup is backed up as a whole.
for r in "${repos[@]}"; do
    [ -z "${reason[$r]}" ] || continue
    for other in "${repos[@]}"; do
        if [ -n "${reason[$other]}" ] && [[ $other == "$r"/* ]]; then
            reason["$r"]="contains ${other#"$r"/}, which needs a backup"
            break
        fi
    done
done

skipped=0 ; kept=0
printf 'path\treason\n' > "$meta/repos-backed-up.tsv"
printf 'path\tbranch\thead\tremotes\n' > "$meta/repos-not-backed-up.tsv"
{
    echo '#!/usr/bin/env bash'
    echo '# Clones the git repos this backup left out (generated by backup-home.sh).'
    echo '# Run after restoring home/. Existing checkouts are skipped.'
    echo 'set -uo pipefail'
    echo 'clone() { # path branch-or-commit remote-name url [remote-name url ...]'
    echo '    local dest="$HOME/$1" ref=$2; shift 2'
    echo '    if [ -e "$dest/.git" ]; then echo "skip $dest (exists)"; return; fi'
    echo '    mkdir -p "$dest"'
    echo '    git clone --origin "$1" "$2" "$dest" || return'
    echo '    git -C "$dest" checkout -q "$ref" || echo "  could not check out $ref in $dest" >&2'
    echo '    shift 2'
    echo '    while [ $# -ge 2 ]; do git -C "$dest" remote add "$1" "$2"; git -C "$dest" fetch -q "$1"; shift 2; done'
    echo '}'
} > "$meta/clone-repos.sh"

for r in "${repos[@]}"; do
    rel="${r#"$SRC"/}"
    if [ -n "${reason[$r]}" ]; then
        printf '%s\t%s\n' "$rel" "${reason[$r]}" >> "$meta/repos-backed-up.tsv"
        kept=$((kept + 1))
        continue
    fi
    exclude_contents "$rel"
    skipped=$((skipped + 1))
    ref="$(git -C "$r" symbolic-ref -q --short HEAD || git -C "$r" rev-parse HEAD)"
    head="$(git -C "$r" rev-parse --short HEAD)"
    # origin first, so it becomes the clone's origin
    remote_args=() ; remote_list=""
    for name in $(git -C "$r" remote | grep -x origin; git -C "$r" remote | grep -vx origin); do
        url="$(git -C "$r" remote get-url "$name")"
        remote_args+=("$name" "$url")
        remote_list+="$name=$url "
    done
    printf '%s\t%s\t%s\t%s\n' "$rel" "$ref" "$head" "${remote_list% }" >> "$meta/repos-not-backed-up.tsv"
    printf 'clone %q %q' "$rel" "$ref" >> "$meta/clone-repos.sh"
    printf ' %q' "${remote_args[@]}" >> "$meta/clone-repos.sh"
    printf '\n' >> "$meta/clone-repos.sh"
    # git-ignored files are lost with the repo: list them, minus the usual caches
    ignored="$(git -C "$r" ls-files --others --ignored --exclude-standard --directory 2>/dev/null \
               | grep -vE '(^|/)(node_modules|\.terraform|__pycache__|\.pytest_cache|\.mypy_cache|\.ruff_cache)/' || true)"
    if [ -n "$ignored" ]; then
        { printf '## %s\n' "$rel"; printf '%s\n' "$ignored" | sed 's/^/  /'; } >> "$meta/ignored-files-not-backed-up.txt"
    fi
done
chmod +x "$meta/clone-repos.sh"
log "git: $kept repos backed up, $skipped left out (clone list: $( $dry_run && echo "$meta" || echo "$meta_name")/clone-repos.sh)"
if [ -s "$meta/ignored-files-not-backed-up.txt" ]; then
    log "      git-ignored files in left-out repos are NOT backed up; check $( $dry_run && echo "$meta" || echo "$meta_name")/ignored-files-not-backed-up.txt"
fi

# --- static rules last: the dynamic ones above must win --------------------------
cat "$static_rules" >> "$rules"

# --- rsync picks the files -----------------------------------------------------------------------------
rsync_opts=(-aH -x --no-devices --no-specials --filter="merge $rules")

if $list; then
    # One line per file that would be copied: size TAB path (directories skipped).
    rsync "${rsync_opts[@]}" --dry-run --out-format=$'%l\t%n' "$SRC"/ "$(mktemp -d)"/ \
        2> "$meta/rsync-errors.txt" | grep -v '/$' > "$meta/files.tsv" || true
    awk -F'\t' -v d="$depth" '
        { n = split($2, part, "/")
          if (n <= d) key = $2
          else { key = part[1]; for (i = 2; i <= d; i++) key = key "/" part[i]; key = key "/" }
          bytes[key] += $1; files[key]++ }
        END { for (k in bytes) printf "%s\t%d\t%s\n", bytes[k], files[k], k }' "$meta/files.tsv" \
        | sort -t$'\t' -k3,3 \
        | numfmt -d $'\t' --field=1 --to=iec-i --suffix=B --padding=8 \
        | awk -F'\t' '{ printf "%s %9d files  %s\n", $1, $2, $3 }'
    total_bytes=$(awk -F'\t' '{ s += $1 } END { printf "%d", s }' "$meta/files.tsv")
    printf -- '----------------------------\n%8s %9d files  total\n' \
        "$(numfmt --to=iec-i --suffix=B "$total_bytes")" "$(wc -l < "$meta/files.tsv")"
    if [ -s "$meta/rsync-errors.txt" ]; then
        log "WARNING: $(grep -c . "$meta/rsync-errors.txt") rsync errors, see $meta/rsync-errors.txt"
    fi
    log "Dry run. Full file list: $meta/files.tsv; repo lists, clone script, filter rules: $meta"
    exit 0
fi

if $dry_run; then
    stats="$(rsync "${rsync_opts[@]}" --dry-run --stats "$SRC"/ "$(mktemp -d)"/ 2> "$meta/rsync-errors.txt" || true)"
    # rsync prints e.g. "Total file size: 17,303,459,079 bytes"
    stat_num() { printf '%s\n' "$stats" | sed -n "s/^$1: \([0-9,]*\).*/\1/p" | tr -d ,; }
    total_bytes="$(stat_num 'Total file size')"
    # files and symlinks, as -l counts them: "Number of files: 182,936 (reg: 145,684, dir: 37,056, link: 196)"
    files="$(printf '%s\n' "$stats" | sed -n 's/^Number of files: .*(\(.*\))/\1/p' | tr -d , \
             | awk -F'[:, ]+' '{ for (i = 1; i < NF; i++) if ($i == "reg" || $i == "link") n += $(i+1) } END { print n + 0 }')"
    printf '%8s %9d files  total\n' "$(numfmt --to=iec-i --suffix=B "${total_bytes:-0}")" "${files:-0}"
    if [ -s "$meta/rsync-errors.txt" ]; then
        log "WARNING: $(grep -c . "$meta/rsync-errors.txt") rsync errors, see $meta/rsync-errors.txt"
    fi
    log "Dry run. Per-folder sizes: -l. Repo lists, clone script and filter rules: $meta"
    exit 0
fi

# The file list, NUL-separated, in rsync's order (each directory before its
# contents). rsync prints unprintable characters as \#ooo (octal): decode
# them, unless only the undecoded name exists.
filelist="$(mktemp)"
trap 'rm -f "$filelist"' EXIT
log "Selecting files ..."
rsync "${rsync_opts[@]}" --dry-run --out-format=%n "$SRC"/ "$(mktemp -d)"/ 2> "$meta/rsync-errors.txt" \
    | SRC="$SRC" perl -ne '
        BEGIN { chdir $ENV{SRC} or die "cd $ENV{SRC}: $!\n" }
        chomp; s{/$}{}; next if $_ eq "." or $_ eq "";
        if (/\\#[0-7]{3}/) {
            (my $d = $_) =~ s/\\#([0-7]{3})/chr oct $1/ge;
            $_ = $d if lstat $d or not lstat $_;
        }
        print "$_\0";' > "$filelist" || true
if [ -s "$meta/rsync-errors.txt" ]; then
    cat "$meta/rsync-errors.txt" >&2
    log "WARNING: $(grep -c . "$meta/rsync-errors.txt") errors while selecting files ($meta_name/rsync-errors.txt); unreadable folders are missing"
fi
[ -s "$filelist" ] || { log "No files selected; incomplete backup left in $meta"; exit 1; }

# --ignore-failed-read: a file that vanished or cannot be read is a warning,
# not a failed backup. Its messages are kept in <date>-meta/tar-errors.txt.
tar_opts=(--create --file="$partial_archive" --directory="$SRC" "${tar_compress[@]}"
          --no-recursion --null --verbatim-files-from --files-from="$filelist"
          --ignore-failed-read --warning=no-file-changed)
[ -t 2 ] && tar_opts+=(--checkpoint=10000 --checkpoint-action=ttyout='%{}T%*\r')

log "Writing $archive ..."
set +e
tar "${tar_opts[@]}" 2> >(tee "$meta/tar-errors.txt" >&2)
rc=$?
set -e
wait
[ -t 2 ] && printf '\n' >&2
# 1: files changed while they were read, normal for a live home.
# Unreadable files: the rest is a usable snapshot, so keep it, but say so and
# exit 23 like rsync. Files that vanished before tar got to them are normal.
unreadable=$(grep -v -e 'No such file or directory' -e 'file changed as we read it' \
                     "$meta/tar-errors.txt" | grep -c . || true)
case $rc in
    0|1) ;;
    *)   log "tar failed (exit $rc); incomplete backup left in $partial_archive"; exit $rc ;;
esac
[ "$unreadable" -eq 0 ] || log "WARNING: $unreadable files could not be read ($meta_name/tar-errors.txt); snapshot kept"
[ -s "$meta/tar-errors.txt" ] || rm -f "$meta/tar-errors.txt"
[ -s "$meta/rsync-errors.txt" ] || rm -f "$meta/rsync-errors.txt"
mv "$partial_archive" "$DEST/$archive"
mv "$meta" "$DEST/$meta_name"
log "Backup: $DEST/$archive ($(du -h "$DEST/$archive" | cut -f1)), meta data: $DEST/$meta_name"
if [ "$unreadable" -ne 0 ] || [ -s "$DEST/$meta_name/rsync-errors.txt" ]; then exit 23; fi
