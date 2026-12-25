#!/bin/bash
# Spark v2 | Arch and Artix desktop setup | GPLv3
# Run from a terminal. See --help. Never source a downloaded installer as root.
[ -n "$BASH_VERSION" ] || exec /bin/bash "$0" "$@"
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/bin
export LC_ALL=C
unset CDPATH
umask 022

usage() {
    cat <<'HELP'
Spark v2 — Arch and Artix desktop setup
  bash spark_v2.sh --update --user alice --dry-run
  sudo bash spark_v2.sh --update --user alice
  sudo bash spark_v2.sh --fresh --user alice --xserver xorg
  sudo bash spark_v2.sh --update --user alice --dotfiles-only

Run without options for the centered menu. Without root it opens in dry-run mode.
  --ui                Use the menu with command-line options.
  --plain             Use line prompts and plain output.
  --fresh             Set up Zsh on an existing account or create a new one.
  --update            Keep account, shell, system settings and browser profiles.
  --user NAME         Target account. Defaults to the invoking user for updates.
  --xserver CHOICE    keep (update default), xorg or xlibre. Switching needs consent.
  --conflicts MODE    replace (default), review or keep for dotfile conflicts.
  --dotfiles-only     Update home configuration only. Requires git and python3.
  --dry-run           Fetch package list from GitHub and preview without installing.
  --help              Show this text.

Start with a current system and synchronized package databases. Routine package and
AUR installs use --noconfirm. Review the selected groups before applying.
Fresh Artix setup may ask to enable Arch extra. Spark never enables testing
repositories automatically.
Updates add missing files and automatically back up and replace local edits.
Press L during installation to toggle the live log. Press R in the summary to retry packages.
Replacements are backed up in ~/.local/state/spark/backups/ under the target user.
Full runs replace the Git checkouts listed in the published manifest, including
local edits, with their latest default branches. Only list repositories you
trust. Their Makefiles run as the target user and their executables install
system-wide. Each successful replacement retains one previous checkout in
~/.local/src/.spark-previous/PROJECT/source and the previous /usr/local files
in /var/lib/spark/previous/PROJECT/.
The next successful replacement discards the older backup.
No unattended system upgrades, forced package removals or forced Git resets.
HELP
}

ui_active=0
ui_close() {
    if (( ui_active )); then
        printf '\033[0m\033[?25h\033[?1049l'
        ui_active=0
    fi
}
die() {
    if [[ -z ${output-} ]]; then
        ui_close
        printf 'Spark stopped. %s\n' "$*" >&2
    else
        stopped=$*
        printf 'Spark stopped. %s\n' "$*" >> "$output"
    fi
    exit 1
}
log() { printf '%s\n' "$*" | tee -a "$report"; }
problem() {
    failures+=("$*")
    failed_steps+=" $step "
    log "FAILED  $*"
    status "Error recorded. See the log."
}
ask() {
    local reply
    read -r -p "$1 [y/N] " reply </dev/tty || die "No answer received."
    [[ $reply =~ ^([yY]|[yY][eE][sS])$ ]]
}
as_user() {
    sudo -n -H -u "$account" -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
        -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME -u XDG_CACHE_HOME \
        HOME="$home" USER="$account" LOGNAME="$account" LC_ALL=C.UTF-8 "$@"
}
installed() { pacman -Qq -- "$1" >/dev/null 2>&1; }
require_pkg() {
    pacman -S --needed --noconfirm -- "$@" || die "Could not install required packages ($*)."
}
# The first two fields never contain commas. Descriptions can contain commas.
parse_packages() {
    local tag item description name
    local -A seen=()
    while IFS=, read -r tag item description || [[ -n $tag$item ]]; do
        [[ $tag == \#* || -z $tag$item ]] && continue
        [[ -n $description ]] || return 1
        case "$tag" in
            G)
                # GitHub HTTPS only. Names also key the checkout and rolling backup.
                item=${item%.git}
                if [[ ! $item =~ ^https://github\.com/[a-zA-Z0-9][a-zA-Z0-9-]*/[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; then
                    printf 'Invalid GitHub URL: %q\n' "$item" >&2
                    return 1
                fi
                name=${item##*/}
                if [[ -n ${seen[${name,,}]-} ]]; then
                    echo "Duplicate checkout name: $name" >&2
                    return 1
                fi
                seen[${name,,}]=1
                projects+=("$item.git")
                ;;
            A|'')
                [[ $item =~ ^[a-z0-9][a-z0-9+_.@-]*$ ]] || return 1
                if [[ $tag == A ]]; then aur+=("$item"); else packages+=("$item"); fi
                ;;
            *) return 1 ;;
        esac
    done
    (( ${#packages[@]} ))
}

# Both paths validate the same response. Only live runs retain a copy.
load_packages() {
    local csv url="https://raw.githubusercontent.com/jameswexler1/Spark/master/static/$manifest"
    command -v curl >/dev/null || die "curl is required to fetch $manifest from GitHub."
    printf 'Fetching %s from GitHub...\n' "$manifest"
    csv=$(curl -qfsSL --connect-timeout 10 --max-time 60 "$url") ||
        die "Could not download $url. Check the connection and retry."
    parse_packages <<< "$csv" || die "Malformed or unsupported package list from $url."
    if (( ! dry )); then
        printf '%s\n' "$csv" > "$run/packages.csv" || die "Cannot save the package list."
    fi
    resolve_packages
    filter_packages
}

select_display_packages() {
    display_source=repo
    case "$server:$distro" in
        xorg:*) display_packages=(xorg-server) ;;
        xlibre:arch)
            display_source=AUR
            display_packages=(xlibre-xserver xlibre-input-libinput) ;;
        xlibre:artix)
            display_packages=(xlibre-xserver xlibre-xf86-input-libinput) ;;
        *) die "Unsupported display server or distribution." ;;
    esac
}

plan() {
    local entry
    if [[ -z $mode ]]; then
        (( dry == 0 )) || die "Specify --fresh or --update for the preview."
        read -r -p 'Mode [update/fresh, default update] ' mode </dev/tty || exit 1
        mode=${mode:-update}
    fi
    [[ $mode == fresh || $mode == update ]] || die "Invalid mode."
    [[ $mode == update || $dots == 0 ]] || die "--dotfiles-only requires update mode."
    if [[ -z $account && $mode == update ]]; then
        account=${SUDO_USER:-$(id -un)}
        [[ $account != root ]] || account=
    fi
    if [[ -z $account ]]; then
        (( dry == 0 )) || die "Specify --user NAME."
        read -r -p 'Target username: ' account </dev/tty || exit 1
    fi
    [[ $account =~ ^[a-z_][a-z0-9_-]*$ && $account != root ]] || die "Invalid username."
    existing=0 login_shell=
    if entry=$(getent passwd "$account"); then
        existing=1
        IFS=: read -r _ _ uid _ _ home login_shell <<< "$entry"
        if [[ $mode == fresh ]]; then
            [[ $uid -ge 1000 && $uid -lt 65534 && $login_shell != */nologin && $login_shell != */false ]] &&
                grep -Fqx "$entry" /etc/passwd || die "Fresh requires a regular local login account."
        fi
        [[ $uid != 0 && $home == /* && $home != / && -d $home && ! -L $home ]] ||
            die "Expected a regular account with its own home."
        [[ $(stat -c %u "$home") == "$uid" ]] || die "Home ownership mismatch."
    else
        [[ $mode == fresh ]] || die "Unknown user. Use --fresh for a new account."
        home=/home/$account
        [[ ! -e $home && ! -L $home ]] || die "Existing home detected. Refusing to overwrite."
    fi
    if [[ -e /etc/artix-release ]] || grep -qs '^ID=artix$' /etc/os-release; then
        distro=artix
    else
        distro=arch
    fi
    current=none
    if (( ! dots )); then
        command -v pacman >/dev/null || die "Spark requires pacman on Arch or Artix."
        if installed xlibre-xserver; then current=xlibre
        elif installed xorg-server; then current=xorg; fi
        if [[ -z $server && $mode == fresh && $dry == 0 ]]; then
            read -r -p 'Display server [xorg/xlibre, default xorg] ' server </dev/tty || exit 1
            server=${server:-xorg}
        fi
        server=${server:-keep}
        [[ $server == keep || $server == xorg || $server == xlibre ]] || die "Invalid display server."
        if [[ $server == keep ]]; then
            server=$current
            if [[ $server == none ]]; then
                [[ $mode == fresh ]] || die "No known X server. Select --xserver xorg or xlibre explicitly."
                server=xorg
            fi
        fi
        manifest=progs.csv
        select_display_packages
    fi
    (( ui_active )) || show_plan
}

show_plan() {
    printf 'Spark v2 | %s | %s | %s (%s)\n' "$mode" "$distro" "$account" "$home"
    if [[ $mode == fresh ]]; then
        if (( existing )); then
            echo "Reuse $account. Keep home, password, groups and sudo policy. Set login shell to zsh."
        else
            echo 'Create account with zsh, prompt for a password and configure sudo.'
        fi
    else
        [[ $login_shell == */zsh ]] || echo "Warning: $login_shell will be preserved. Automatic desktop startup expects zsh."
        echo 'Keep password, shell, groups, sudo policy, machine ID and browser profiles.'
    fi
    if (( ! dots )); then
        printf 'Display server %s -> %s. Package list: %s\n' "$current" "$server" "$manifest"
        printf 'Display packages (%s): %s\n' "$display_source" "${display_packages[*]}"
        local index
        for index in "${!groups[@]}"; do
            (( selected[index] )) || printf 'Excluded from package requests: %s\n' "${groups[index]}"
        done
        echo 'Install missing packages and rebuild the GitHub projects listed in the manifest.'
        echo 'Replace local source trees including edits. Keep one previous version per project.'
        echo 'Backups: ~/.local/src/.spark-previous/ and /var/lib/spark/previous/'
    fi
    case $conflicts in
        keep) echo 'Add missing dotfiles and keep local edits.' ;;
        review) echo 'Copy sparkrice/main. Ask before replacing files and back up accepted changes.' ;;
        replace) echo 'Back up and replace conflicting dotfiles without further prompts.' ;;
    esac
}

create_account() {
    local policy
    getent group wheel >/dev/null || groupadd wheel || die "Could not create wheel."
    useradd -m -d "$home" -G wheel -s /bin/zsh "$account" || die "Could not create account."
    prompt_task "Set password for $account" terminal passwd "$account" || die "Account created. Set its password before continuing."
    # Grant ordinary password-authenticated sudo to the new account only.
    policy=/etc/sudoers.d/80-spark-$account
    [[ ! -e $policy && ! -L $policy ]] || die "Sudo policy already exists."
    mkdir -p /etc/sudoers.d || die "Cannot create sudoers directory."
    printf '%s ALL=(ALL:ALL) ALL\n' "$account" > "$run/policy"
    visudo -cf "$run/policy" && install -m 440 "$run/policy" "$policy" || die "Invalid sudo policy."
    if ! visudo -c >/dev/null; then
        unlink "$policy"
        die "Sudo validation failed. Removed the new rule."
    fi
}

fresh_setup() {
    (( existing )) || create_account
    if [[ $distro == artix && ! -s /etc/machine-id && ! -s /var/lib/dbus/machine-id ]]; then
        dbus-uuidgen --ensure || problem "D-Bus machine ID"
    fi
    if [[ ! -e /etc/X11/xorg.conf.d/40-libinput.conf && ! -L /etc/X11/xorg.conf.d/40-libinput.conf ]]; then
        mkdir -p /etc/X11/xorg.conf.d && cat > /etc/X11/xorg.conf.d/40-libinput.conf <<'TOUCH' || problem "Touchpad setup"
Section "InputClass"
    Identifier "Spark touchpad"
    MatchIsTouchpad "on"
    MatchDevicePath "/dev/input/event*"
    Driver "libinput"
    Option "Tapping" "on"
EndSection
TOUCH
    fi
}

# Accept the legacy names too, so older published manifests still work.
available() { [[ -n ${repo_index[$1]-} ]]; }
read_repositories() {
    local index pkg
    index=$(pacman -Slq) || die 'Cannot read package repositories.'
    repo_index=()
    while read -r pkg; do
        [[ -z $pkg ]] || repo_index[$pkg]=1
    done <<< "$index"
}
resolve_packages() {
    local pkg kind
    local -a repo_list=() aur_list=()
    local -A seen=()
    read_repositories
    local -a requested=("${packages[@]}" python-pywal16)
    for kind in requested aur; do
        local -n entries=$kind
        for pkg in "${entries[@]}"; do
            case $pkg in
                # Ignore display entries from older published lists.
                xorg-server|xlibre-xserver|xlibre-xserver-bootstrap|xlibre-input-libinput|xlibre-xf86-input-libinput)
                    continue ;;
                python-pywal|python-pywal16)
                    if installed python-pywal || installed python-pywal16 || command -v wal >/dev/null; then continue; fi
                    pkg=python-pywal16 ;;
                librewolf|librewolf-bin)
                    if installed librewolf || installed librewolf-bin; then continue; fi
                    if available librewolf; then pkg=librewolf; else pkg=librewolf-bin; fi ;;
                pandoc|pandoc-cli)
                    if installed pandoc || installed pandoc-cli; then continue; fi
                    if available pandoc-cli; then pkg=pandoc-cli; else pkg=pandoc; fi ;;
                ttf-font-awesome|otf-font-awesome)
                    if available otf-font-awesome; then pkg=otf-font-awesome; else pkg=ttf-font-awesome; fi ;;
            esac
            [[ -z ${seen[$pkg]-} ]] || continue
            seen[$pkg]=1
            if available "$pkg"; then repo_list+=("$pkg")
            elif [[ $kind == aur || $pkg == python-pywal16 || $pkg == librewolf-bin ]]; then aur_list+=("$pkg")
            else repo_list+=("$pkg"); fi
        done
    done
    if [[ $display_source == AUR ]]; then
        aur_list=("${display_packages[@]}" "${aur_list[@]}")
    else
        repo_list=("${display_packages[@]}" "${repo_list[@]}")
    fi
    packages=("${repo_list[@]}")
    aur=("${aur_list[@]}")
    if (( ${#aur[@]} )) && ! installed yay && ! installed yay-bin && [[ -z ${seen[yay]-} ]]; then
        aur+=(yay)
    fi
}

package_problem() {
    failed_packages[$2]=$1
    reasons[$2]=$3
    failed_steps+=" $step "
    log "PACKAGE  $2  $3"
}

# Read package metadata as data. Never source a PKGBUILD or run makepkg as root.
aur_info() {
    curl -qfsSL --retry 2 --max-time 30 --get --data-urlencode "arg[]=$1" \
        https://aur.archlinux.org/rpc/v5/info |
    python3 -I -c '
import json, sys
results = json.load(sys.stdin)["results"]
if not results:
    print("Unavailable from AUR:", sys.argv[1], file=sys.stderr)
    sys.exit(44)
p, = results
assert p["Name"] == sys.argv[1]
print(p["PackageBase"])
for field in ("MakeDepends", "CheckDepends", "Depends"):
    for dep in p.get(field, []):
        print(dep)
' "$1"
}

aur_build() {
    local pkg=$1 chain=$2 info base dep name dir file archive
    local -a fields=() flags=(--needed --noconfirm)
    [[ $chain != *" $pkg "* ]] || { echo "Dependency cycle: $chain $pkg"; return 1; }
    [[ -z $chain ]] || flags+=(--asdeps)
    status "$aur_progress $pkg (dependencies)"
    log "Resolving AUR $pkg${chain:+ via $chain}"
    aur_error='AUR metadata'
    info=$(aur_info "$pkg") || {
        if (( $? == 44 )); then aur_error='unavailable from AUR'; fi
        return 1
    }
    mapfile -t fields <<< "$info"
    base=${fields[0]}
    [[ $base =~ ^[a-z0-9][a-z0-9+_.@-]*$ ]] || return 1
    for dep in "${fields[@]:1}"; do
        pacman -T -- "$dep" >/dev/null && continue
        name=${dep%%[<=>]*}
        aur_error='invalid dependency'
        [[ $name =~ ^[a-z0-9][a-z0-9+_.@-]*$ ]] || return 1
        aur_error="dependency $name"
        if pacman -Sp --noconfirm -- "$dep" >/dev/null 2>&1; then
            pacman -S --asdeps --needed --noconfirm -- "$dep" || return 1
        else
            if ! aur_build "$name" "$chain $pkg "; then
                log "Dependency $name failed for $pkg ($aur_error)"
                aur_error="dependency $name"
                return 1
            fi
        fi
        pacman -T -- "$dep" >/dev/null || { aur_error="unsatisfied $name"; return 1; }
    done
    status "$aur_progress $pkg (build)"
    aur_error='AUR download'
    dir=$(as_user mktemp -d "$work/aur.XXXXXXXX") || return 1
    as_user setsid -w env GIT_TERMINAL_PROMPT=0 git clone --depth 1 \
        "https://aur.archlinux.org/$base.git" "$dir" </dev/null || return 1
    aur_error='makepkg failed'
    as_user setsid -w env GIT_TERMINAL_PROMPT=0 PKGDEST="$dir" bash -c \
        'cd "$1" && exec makepkg --noconfirm --cleanbuild' _ "$dir" </dev/null || return 1
    # Stage a private snapshot. Only install the requested output of a split build.
    aur_error='no matching archive'
    archive="$run/package.pkg.tar"
    while IFS= read -r -d '' file; do
        as_user cat -- "$file" > "$archive" || continue
        [[ $(pacman -Qqp -- "$archive") == "$pkg" ]] || continue
        status "$aur_progress $pkg (install)"
        aur_error='pacman install'
        pacman -U "${flags[@]}" -- "$archive" && installed "$pkg" || return 1
        rm -f -- "$archive"
        return 0
    done < <(as_user find "$dir" -maxdepth 1 -type f -name '*.pkg.tar*' ! -name '*.sig' -print0)
    return 1
}

setup_packages() {
    local pkg i=0 aur_progress aur_error
    local -a missing=() builds=() install_cmd=(pacman -S --needed --noconfirm)
    for pkg in "${packages[@]}"; do
        installed "$pkg" && continue
        if available "$pkg"; then missing+=("$pkg")
        else package_problem repo "$pkg" 'unavailable'; fi
    done
    if (( ${#missing[@]} )); then
        log "Installing missing packages: ${missing[*]}"
        status "Installing ${#missing[@]} repository packages"
        if [[ $current != none && $current != "$server" ]]; then
            install_cmd=(prompt_task 'Review display server change' terminal pacman -S --needed)
        fi
        if ! "${install_cmd[@]}" -- "${missing[@]}"; then
            for pkg in "${missing[@]}"; do
                installed "$pkg" || package_problem repo "$pkg" 'transaction failed'
            done
            [[ $current == none || $current == "$server" ]] || die 'Display server change failed or cancelled.'
        fi
    fi
    for pkg in "${aur[@]}"; do
        installed "$pkg" || builds+=("$pkg")
    done
    for pkg in "${builds[@]}"; do
        (( ++i ))
        installed "$pkg" && continue
        aur_progress="AUR $i/${#builds[@]}"
        if [[ $pkg == librewolf-extension-* && ( -n ${failed_packages[librewolf]-} || -n ${failed_packages[librewolf-bin]-} ) ]]; then
            package_problem aur "$pkg" 'needs LibreWolf'
            continue
        fi
        aur_build "$pkg" '' || package_problem aur "$pkg" "$aur_error"
    done
    rm -f -- "$run/package.pkg.tar"
}


# Run in the target account. Stage on the destination filesystem so that
# replacing the checkout preserves the entire old tree, including .git.
publish_checkout() {
    as_user python3 - "$home" "$1" "$2" "$3" <<'PY'
import os, shutil, sys, tempfile
from pathlib import Path

home, clone, terminfo = map(Path, sys.argv[1:4])
name = sys.argv[4]
src = home / '.local/src'
repo = src / name
store = src / '.spark-previous'
previous = store / name
for folder in (home / '.local', src, store):
    if folder.is_symlink():
        sys.exit(f'Refusing symlinked directory {folder}')
    folder.mkdir(mode=0o700, exist_ok=True)
if previous.is_symlink() or (previous.exists() and not (previous / '.spark-backup').is_file()):
    sys.exit(f'Unrecognized backup directory {previous}')
if repo.is_symlink() or (repo.exists() and not repo.is_dir()):
    sys.exit(f'Expected a source directory at {repo}')
if (repo / '.git').is_file() or (repo / '.git/worktrees').exists():
    sys.exit(f'Move linked Git worktrees before replacing {repo}')

with tempfile.TemporaryDirectory(dir=store, ignore_cleanup_errors=True) as tmp:
    incoming = Path(tmp) / 'checkout'
    shutil.copytree(clone, incoming, symlinks=True)
    changes = [(incoming, repo, Path('source'))]
    if name == 'st':
        for item in terminfo.glob('*/*'):
            if item.is_symlink() or item.parent.is_symlink() or not item.is_file():
                sys.exit('Unexpected terminfo entry')
            rel = Path('.terminfo') / item.relative_to(terminfo)
            dest = home / rel
            if (home / '.terminfo').is_symlink() or dest.parent.is_symlink() or dest.is_symlink():
                sys.exit(f'Unsafe terminfo path {dest}')
            dest.parent.mkdir(parents=True, exist_ok=True)
            staged = Path(tmp) / rel
            staged.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(item, staged)
            changes.append((staged, dest, rel))

    # Never include originals in automatic temporary directory cleanup.
    saved = Path(tempfile.mkdtemp(prefix=name + '-', dir=store))
    undo = []
    retired = Path(tmp) / 'retired'
    try:
        (saved / '.spark-backup').touch()
        for new, dest, rel in changes:
            if dest.exists():
                old = saved / rel
                old.parent.mkdir(parents=True, exist_ok=True)
                dest.rename(old)
                undo.append((old, dest))
            new.rename(dest)
            undo.append((dest, new))
        if previous.exists():
            previous.rename(retired)
            undo.append((retired, previous))
        saved.rename(previous)
    except BaseException:
        for original, dest in reversed(undo):
            original.rename(dest)
        shutil.rmtree(saved)
        raise
PY
}

# Inspect the whole stage as the target user. A NUL-delimited list keeps
# unusual filenames from turning into extra entries in the root process.
inventory_build() {
    local project=$1 staging=$2 record file has_bin=0
    local -n result=$3
    local inventory="$run/$project.files"
    result=()
    as_user /usr/bin/find -P "$staging" ! -type d -printf '%y:%n:%P\0' > "$inventory" || return 1
    while IFS= read -r -d '' record; do
        # Reject links (including hard links), devices, FIFOs and anything
        # outside the install prefix. st's tic output is published as the user.
        case $record in
            f:1:terminfo/*)
                [[ $project == st ]] || return 1
                continue ;;
            f:1:usr/local/*) file=${record#f:1:usr/local/} ;;
            *) printf 'Unsupported staged entry: %q\n' "$record" >&2; return 1 ;;
        esac
        if [[ ! $file =~ ^(bin|share)/[[:alnum:]_+@.-]+(/[[:alnum:]_+@.-]+)*$ ||
              /$file/ == */./* || /$file/ == */../* ]]; then
            printf 'Invalid install path: %q\n' "$file" >&2
            return 1
        fi
        if [[ $file == bin/* ]]; then
            [[ $file != bin/*/* && -x $staging/usr/local/$file ]] || return 1
            has_bin=1
        fi
        if [[ -n ${published[$file]-} ]]; then
            printf '%s already supplied by %s\n' "$file" "${published[$file]}" >&2
            return 1
        fi
        result+=("$file")
    done < "$inventory"
    (( has_bin )) || { echo "No executable staged in /usr/local/bin for $project" >&2; return 1; }
}

# Only allow the conventional Arch share/man -> ../man alias. Do not follow
# links to other destinations, even when replacing a previously installed file.
safe_destination() {
    local file=$1 parent expected actual mode
    parent=/usr/local/${file%/*}
    expected=$parent
    if [[ $file == share/man/* && -L /usr/local/share/man ]]; then
        expected=/usr/local/man${parent#/usr/local/share/man}
    fi
    actual=$(realpath -m -- "$parent") || return 1
    [[ $actual == "$expected" && ! -L /usr/local/$file ]] || return 1
    while [[ $actual != / ]]; do
        if [[ -e $actual ]]; then
            [[ -d $actual && -O $actual ]] || return 1
            mode=$(stat -c %a -- "$actual") || return 1
            (( (8#$mode & 0022) == 0 )) || return 1
        fi
        [[ $actual == /usr/local ]] && break
        actual=${actual%/*}
    done
}

prepare_build_backup() {
    local pending=$1 staging=$2 file
    shift 2
    mkdir "$pending/files" "$pending/new" || return 1
    for file in "$@"; do
        safe_destination "$file" || { echo "Unsafe destination: /usr/local/$file" >&2; return 1; }
        [[ -s $staging/usr/local/$file && -f $staging/usr/local/$file &&
           ! -L $staging/usr/local/$file ]] || return 1
        mkdir -p "$pending/new/${file%/*}" || return 1
        as_user /usr/bin/cat "$staging/usr/local/$file" > "$pending/new/$file" || return 1
        [[ -s $pending/new/$file ]] || return 1
        if [[ -e /usr/local/$file ]]; then
            [[ -f /usr/local/$file ]] || return 1
            mkdir -p "$pending/files/${file%/*}" &&
                cp -a -- "/usr/local/$file" "$pending/files/$file" || return 1
        fi
    done
}

# The validated files are copied as the target user into root-owned staging
# before publication. Keep the directory structure even for equal basenames.
publish_build() {
    local project=$1 clone=$2 staging=$3
    shift 3
    local store=/var/lib/spark/previous file perm temp pending previous
    local -a changed=()
    previous="$store/$project"
    install -d -m 700 "$store" || return 1
    pending=$(mktemp -d "$store/.$project.XXXXXXXX") || return 1
    if ! prepare_build_backup "$pending" "$staging" "$@"; then
        rm -rf -- "$pending"
        return 1
    fi
    if [[ -d $previous ]]; then mv -T "$previous" "$pending/retired" || return 1; fi
    if ! mv -T "$pending/files" "$previous"; then
        [[ ! -d $pending/retired ]] || mv -T "$pending/retired" "$previous"
        return 1
    fi
    for file in "$@"; do
        perm=644
        [[ $file != bin/* ]] || perm=755
        mkdir -p "/usr/local/${file%/*}" || break
        temp=$(mktemp "/usr/local/${file%/*}/.spark.XXXXXXXX") || break
        if ! install -m "$perm" "$pending/new/$file" "$temp" ||
           ! mv -fT "$temp" "/usr/local/$file"; then
            rm -f -- "$temp"
            break
        fi
        changed+=("$file")
    done
    if (( ${#changed[@]} != $# )) ||
       ! publish_checkout "$clone" "$staging/terminfo" "$project"; then
        echo "Restoring $project from $previous" >&2
        for file in "${changed[@]}"; do
            if [[ -e $previous/$file || -L $previous/$file ]]; then
                cp -a --remove-destination "$previous/$file" "/usr/local/$file" || return 1
            else
                rm -f -- "/usr/local/$file" || return 1
            fi
        done
        mv -T "$previous" "$pending/files" || return 1
        if [[ -d $pending/retired ]]; then mv -T "$pending/retired" "$previous" || return 1; fi
        rm -rf -- "$pending"
        return 1
    fi
    rm -rf -- "$pending" || echo "Check retired files in $pending" >&2
    log "Previous $project: $home/.local/src/.spark-previous/$project and $previous"
}

build_project() {
    local url=$1 project repo clone staging build revision remote file
    local -a files
    project=${url##*/}
    project=${project%.git}
    repo="$home/.local/src/$project"
    clone="$work/clone-$project"
    staging="$work/stage-$project"
    build="$work/build-$project"
    as_user git clone -- "$url" "$clone" || return 1
    revision=$(as_user git -C "$clone" rev-parse --short HEAD) || return 1
    # Keep SSH push access when replacing a checkout of the same fork.
    remote=$(as_user git -C "$repo" config --get remote.origin.url 2>/dev/null) || remote=
    if [[ ${remote%.git}.git == "git@github.com:${url#https://github.com/}" ]]; then
        as_user git -C "$clone" remote set-url origin "$remote" || return 1
    fi
    as_user mkdir -p "$staging/terminfo" "$build" || return 1
    as_user git -C "$clone" archive HEAD | as_user tar -x -C "$build" || return 1
    as_user make -C "$build" || return 1
    as_user env TERMINFO="$staging/terminfo" make -C "$build" install \
        DESTDIR="$staging" PREFIX=/usr/local MANPREFIX=/usr/local/share/man || return 1
    inventory_build "$project" "$staging" files || return 1
    publish_build "$project" "$clone" "$staging" "${files[@]}" || return 1
    for file in "${files[@]}"; do published[$file]=$project; done
    (( rebuilt += 1 ))
    log "Installed $project at $revision"
}

# This entire file operation runs unprivileged. Never copy a checkout's .git
# or follow a destination directory symlink into an unrelated location.
sync_files() {
    sync_home "$work/dotfiles" | tee -a "$report"
}
sync_home() {
    as_user python3 - "$1" "$home" "$conflicts" <<'PY'
import os, shutil, stat, sys, tempfile
from pathlib import Path

src, home = map(Path, sys.argv[1:3])
policy = sys.argv[3]
if policy not in ('keep', 'review', 'replace'):
    sys.exit('Unknown conflict policy')
os.umask(0o077)
backup = None
added = changed = kept = same = 0

def ensure_parent(path):
    parent = home
    for part in path.relative_to(home).parts[:-1]:
        parent /= part
        if parent.is_symlink() or (parent.exists() and not parent.is_dir()):
            return False
        parent.mkdir(exist_ok=True)
    return True

def link_target(path):
    target = os.readlink(path)
    if target.startswith('/home/gustavo/'):
        target = str(home / target[len('/home/gustavo/'):])
    return target

def equivalent(a, b):
    if a.is_symlink() or b.is_symlink():
        return a.is_symlink() and b.is_symlink() and link_target(a) == os.readlink(b)
    return (a.read_bytes() == b.read_bytes() and
            (a.stat().st_mode & 0o111) == (b.stat().st_mode & 0o111))

def install_file(a, b):
    with tempfile.TemporaryDirectory(dir=b.parent) as temp:
        tmp = Path(temp) / 'item'
        if a.is_symlink():
            tmp.symlink_to(link_target(a))
        else:
            shutil.copyfile(a, tmp)
            mode = stat.S_IMODE(a.stat().st_mode) & 0o755
            if b.is_file() and not b.is_symlink():
                mode &= (stat.S_IMODE(b.stat().st_mode) | 0o100)
            tmp.chmod(mode)
        os.replace(tmp, b)

for root, dirs, names in os.walk(src):
    base = Path(root)
    dirs[:] = sorted(d for d in dirs if d != '.git')
    names += [d for d in dirs if (base / d).is_symlink()]
    dirs[:] = [d for d in dirs if not (base / d).is_symlink()]
    for name in sorted(names):
        a = base / name
        rel = a.relative_to(src)
        if str(rel) in {'.local/share/bg', '.local/share/thiemeyer_road_to_samarkand.jpg'}:
            continue
        if rel.parts[0] not in {'.config','.local','.xprofile','.zprofile','.gtkrc-2.0'}:
            continue
        if '.git' in rel.parts or name == '.gitmodules':
            continue
        b = home / rel
        if not ensure_parent(b) or (not b.is_symlink() and b.exists() and not b.is_file()):
            print('Kept path with incompatible type or symlinked parent', repr(str(rel)))
            kept += 1
            continue
        if a.is_symlink() and os.path.normpath(b.parent / link_target(a)) == str(b):
            print('Skipped self-referencing link', repr(str(rel)))
            kept += 1
            continue
        if os.path.lexists(b):
            if equivalent(a, b):
                same += 1
                continue
            if policy == 'keep':
                kept += 1
                continue
            if policy == 'review':
                with open('/dev/tty', 'r') as tty, open('/dev/tty', 'w') as prompt:
                    print(f'Replace {str(rel)!r} after backup? [y/N] ', end='', flush=True, file=prompt)
                    reply = tty.readline()
                if not reply:
                    sys.exit('Terminal disconnected')
                if reply.strip().lower() not in ('y', 'yes'):
                    kept += 1
                    continue
            if backup is None:
                folder = home / '.local/state/spark/backups'
                if not ensure_parent(folder / 'placeholder'):
                    sys.exit('Unsafe backup path')
                backup = Path(tempfile.mkdtemp(prefix='before-update-', dir=folder))
                print('Original files saved in', backup, flush=True)
            saved = backup / rel
            saved.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(b, saved, follow_symlinks=False)
            changed += 1
        else:
            added += 1
        install_file(a, b)
print(f'Dotfiles: {added} added, {changed} replaced, {kept} kept or skipped, {same} unchanged.')
PY
}

init_browser() {
    local profile="$home/.librewolf/spark.default"
    if [[ ! -e $home/.librewolf && ! -L $home/.librewolf && -f $home/.config/firefox/larbs.js ]] &&
        command -v librewolf >/dev/null; then
        as_user librewolf --headless -CreateProfile "spark $profile" &&
        as_user curl -fsSL https://raw.githubusercontent.com/arkenfox/user.js/master/user.js -o "$profile/arkenfox.js" &&
        as_user ln -s "$home/.config/firefox/larbs.js" "$profile/user-overrides.js" &&
        as_user sh -c 'cd "$1" && cat arkenfox.js user-overrides.js > user.js' _ "$profile" ||
            warnings+=("LibreWolf profile initialization")
    fi
}

fresh_profile() {
    init_browser
    if [[ ! -e $home/.config/nvim/autoload/plug.vim ]]; then
        as_user mkdir -p "$home/.config/nvim/autoload" &&
        as_user curl -fsSL https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim \
            -o "$work/plug.vim" &&
        as_user mv "$work/plug.vim" "$home/.config/nvim/autoload/plug.vim" &&
        as_user nvim --headless -u NONE -c 'source ~/.config/nvim/autoload/plug.vim' \
            -c 'source ~/.config/nvim/init.vim' -c 'PlugInstall --sync' -c 'qa!' ||
            warnings+=("Neovim plugin installation")
    fi
    if [[ ! -e $home/.config/newsboat/urls ]]; then
        as_user sh -c 'mkdir -p "$HOME/.config/newsboat" && printf "%s\n" \
            https://archlinux.org/feeds/news/ https://artixlinux.org/feed.php \
            https://github.com/jameswexler1/sparkrice/commits/main.atom > "$HOME/.config/newsboat/urls"' ||
            warnings+=("Newsboat feeds")
    fi
}

cleanup() {
    stop_monitor
    if (( ui_active )); then ui_close >/dev/tty; fi
    if [[ -n $stopped ]]; then printf 'Spark stopped. %s\n' "$stopped" >/dev/tty; fi
    if [[ -n $work && $work == /tmp/spark-user.* ]]; then
        as_user rm -rf -- "$work" || printf 'Check temporary directory %s\n' "$work" >&2
    fi
    if [[ -n $run && $run == /var/log/spark/run.* ]]; then
        if [[ -n $output ]]; then
            printf 'Spark report: %s\nInstallation log: %s\n' "$report" "$output" >/dev/tty
        else
            printf 'Spark report saved in %s\n' "$report"
        fi
    fi
}

ui_palette() {
    # Palette: charcoal, warm white, amber and mint.
    esc=$'\033'
    reset=$'\033[0m'
    bg= ink= muted= line= amber= green= highlight= badge= bold=
    if [[ ! -v NO_COLOR ]]; then
        bold=$'\033[1m'
        if [[ ${COLORTERM-} == truecolor || ${COLORTERM-} == 24bit || $TERM == st* ]]; then
            bg=$'\033[48;2;26;30;38m'
            ink=$'\033[38;2;238;240;244m'
            muted=$'\033[38;2;166;178;197m'
            line=$'\033[38;2;79;91;112m'
            amber=$'\033[38;2;255;186;98m'
            green=$'\033[38;2;122;222;180m'
            highlight=$'\033[48;2;255;186;98;38;2;29;26;27m'
            badge=$'\033[48;2;59;47;36;38;2;255;196;123m'
        else
            ink=$'\033[37m'; muted=$'\033[37m'; line=$'\033[90m'
            amber=$'\033[93m'; green=$'\033[92m'
            highlight=$'\033[43;30m'; badge=$'\033[33m'
        fi
    fi
    case ${LC_ALL:-${LC_CTYPE:-${LANG-}}} in
        *UTF-8*|*utf8*|*utf-8*) unicode=1 ;;
        *) unicode=0 ;;
    esac
    [[ $TERM == linux || -v SPARK_ASCII ]] && unicode=0
    if (( unicode )); then
        tl=╭ tr=╮ bl=╰ br=╯ hor=─ vert=│ marker=❯ tick=✓
        full=━ empty=─ star=✦ dot=·
        logo=(
            '▄████  ████▄  ▄███▄  ████▄  █  ▄█'
            '█      █   █  █   █  █   █  █▄█▀ '
            '▀███▄  ████▀  █████  ████▀  ██▄  '
            '    █  █      █   █  █  █▄  █ ▀█▄'
            '████▀  █      █   █  █   █  █   █'
        )
    else
        tl=+ tr=+ bl=+ br=+ hor=- vert='|' marker='>' tick=x
        full='#' empty=- star='*' dot=.
        logo=(
            ' ####  ####    ###   ####   #   #'
            '#      #   #  #   #  #   #  #  # '
            ' ###   ####   #####  ####   ###  '
            '    #  #      #   #  #  #   #  # '
            '####   #      #   #  #   #  #   #'
        )
    fi

}

measure() {
    resize=0
    read -r rows cols <<< "$(/usr/bin/stty size <&0)"
    (( rows > 0 && cols > 0 )) || { rows=24; cols=80; }
    width=$((cols-2)); (( width > 68 )) && width=68
    height=21
    left=$(((cols-width)/2+1))
    top=$(((rows-height)/2+1))
    inside=$((width-2))
    pad=3; (( width < 57 )) && pad=1
    span=$((inside-2*pad))
    printf -v spaces '%*s' "$cols" ''
    rule=${spaces:0:inside}
    rule=${rule// /$hor}
    clear=$'\033[2J'
}

# Each helper draws one complete row in an off-screen string.
at() {
    frame+="$esc[$((top+n));${left}H"
    ((n+=1))
}
edge() { at; frame+="$reset$bg$line$1$rule$2$reset"; }
row() {
    local text=${1-} tone=${2:-$ink} right=${3-}
    local tint=${4:-$tone} gap
    right=${right:0:span-1}
    gap=$((span-${#text}-${#right}))
    if ((gap<0)); then
        text=${text:0:span-${#right}-1}
        gap=$((span-${#text}-${#right}))
    fi
    at
    frame+="$reset$bg$line$vert${spaces:0:pad}$tone$text${spaces:0:gap}$tint$right"
    frame+="$reset$bg$line${spaces:0:pad}$vert$reset"
}
center() {
    local size=$(( (span-${#1})/2 ))
    (( size < 0 )) && size=0
    row "${spaces:0:size}$1" "${2:-$ink}"
}
divider() { row "${rule:0:span}" "$line"; }
choice() {
    local i=$1 label=$2 extra=${3-}
    if (( i == cursor )); then
        row " $marker  $label" "$highlight$bold" "$extra "
    else
        row "    $label" "$ink" "$extra " "$muted"
    fi
}
heading() { row; row "$1" "$bold$ink"; row "$2" "$muted"; row; }
pair() { row "  $1" "$muted" "$2  " "$ink"; }

modes=('Update existing installation' 'Fresh installation' 'Synchronize dotfiles' 'System diagnostics' 'Exit')
notes=('Update packages, builds and dotfiles.' 'Set up a new or existing account.' 'Update configuration files only.' 'Check installed desktop commands.' 'Return to your terminal.')
groups=('Desktop, shell and tools' 'Music and video' 'Mail, feeds and calendar' 'Documents and LaTeX' 'Printing, scanning and OCR')
selected=(1 1 1 1 1)
servers=(xorg xlibre)
policies=('Keep local files' 'Review conflicts' 'Back up and replace')
actions=(keep review replace)
goto() { page=$1; cursor=${2:-0}; }

draw_home() {
    count=5
    row
    for glyph in "${logo[@]}"; do center "$glyph" "$amber$bold"; done
    center 'Desktop setup' "$muted"
    row
    for i in "${!modes[@]}"; do choice "$i" "${modes[i]}"; done
    row
    center "${notes[cursor]}" "$muted"
    helptext='j/k Move   Enter Select   q Quit'
}
draw_packages() {
    count=${#groups[@]}
    heading 'Choose components' 'Desktop required. Space toggles extras.'
    total=0
    for i in "${!groups[@]}"; do
        box='[ ]'
        if (( selected[i] )); then box="[$tick]"; ((total+=1)); fi
        choice "$i" "$box  ${groups[i]}"
    done
    row
    pair 'Selected' "$total of $count"
    helptext='Space Toggle   Enter Next   Esc Back'
}
draw_files() {
    count=3
    heading 'Dotfile conflicts' 'New files are always added.'
    for i in "${!policies[@]}"; do choice "$i" "${policies[i]}"; done
    row
    row 'Keep leaves existing files untouched.' "$muted"
    row 'Review asks about each changed file.' "$muted"
    row 'Replace saves backups automatically.' "$muted"
}
draw_account() {
    count=1
    heading 'Target username' "${modes[operation]}"
    row "  ${account}_" "$highlight"
    row
    if [[ $mode == update ]]; then
        row 'Enter an existing non-root account.' "$muted"
    else
        row 'Enter a new or existing username.' "$muted"
    fi
    helptext='Type name   Enter Next   Esc Back'
}
draw_server() {
    count=2
    heading 'Choose a display server' "Account  $account"
    choice 0 Xorg
    choice 1 XLibre
    row
    pair 'Installed' "$detected"
    [[ $mode == fresh ]] && pair 'Shell' 'zsh'
    pair 'Window manager' 'dwm'
}
draw_diagnostics() {
    count=1
    heading 'Desktop health' 'Commands available on this system'
    local item
    for item in dwm dwmblocks st dmenu nvim setxkbmap git python3; do
        if command -v "$item" >/dev/null; then
            row "  $item" "$ink" "$tick Found  " "$green"
        else
            row "  $item" "$ink" 'Missing  ' "$amber"
        fi
    done
    row
    choice 0 'Return to menu'
    helptext='Enter Menu   Esc Back   q Quit'
}
draw_review() {
    count=2
    heading 'Review your choices' "${modes[operation]}"
    pair 'Account' "$account"
    if [[ $mode == fresh ]]; then
        if (( existing )); then pair 'Reuse user, keep password' 'Set zsh'
        else pair 'New account' 'zsh + sudo'; fi
    elif [[ $login_shell != */zsh ]]; then
        row 'Keep shell (auto-start expects zsh)' "$amber"
    else
        pair 'System' "$distro"
    fi
    if (( ! dots )); then
        pair 'Display server' "$current -> $server"
        row 'Automatic package and AUR installs' "$muted"
        row 'Replace local builds and source edits' "$amber"
        row 'Keep one previous copy per project' "$muted"
        pair 'Component groups' "$total of ${#groups[@]}"
    fi
    pair 'Dotfile conflicts' "${policies[policy]}"
    if (( dry )); then
        if (( dots )); then choice 0 'Show plan'
        else choice 0 'Fetch list and show plan'; fi
        choice 1 'Cancel'
        center 'No changes. Use sudo for a live run.' "$amber"
    else
        choice 0 'Apply changes'
        choice 1 'Cancel'
        if [[ $conflicts == replace ]]; then
            center 'Local edits get backed up and replaced.' "$amber"
        else
            center 'Applying changes will modify the system.' "$amber"
        fi
    fi
}

draw() {
    ((resize)) && measure
    frame=$clear clear='' n=0
    if ((rows<height || cols<46)); then
        small=1
        local msg='Resize to 46 x 21 or larger.  q Quit'
        if (( step )); then msg='Resize to 46 x 21 or larger.'; fi
        ((cols<=${#msg})) && msg='q Quit'
        ((cols<7)) && msg='q'
        if (( step && cols < 30 )); then msg='...'; fi
        printf '%s%s[%d;%dH%s' "$frame" "$esc" "$(((rows+1)/2))" "$(((cols-${#msg})/2+1))" "$msg"
        return
    fi
    small=0
    edge "$tl" "$tr"
    row "$star  SPARK   /   v2" "$amber$bold" "$banner" "$badge"
    divider
    helptext='j/k Move   Enter Next   Esc Back'
    case $page in
        home) draw_home ;;
        packages) draw_packages ;;
        files) draw_files ;;
        server) draw_server ;;
        review) draw_review ;;
        diagnostics) draw_diagnostics ;;
        account) draw_account ;;
        progress) draw_progress ;;
        log) draw_log ;;
        result) draw_result ;;
        prompt) draw_prompt "$prompt_title" ;;

    esac
    if [[ $page == log && $banner == ' SUMMARY ' ]]; then helptext='L  Summary    Enter  Close'; fi
    while (( n < height-3 )); do row; done
    divider
    center "$helptext" "$muted"
    edge "$bl" "$br"
    printf '%s' "$frame"
}

wizard() {
    local LC_ALL=C.UTF-8 page cursor key prefix arrow rc operation=0 policy=2
    local i glyph count box total banner=' LIVE ' detected=none resize=1
    case $conflicts in keep) policy=0 ;; review) policy=1 ;; esac
    local locked_mode=$mode locked_server=$server locked_user=$account
    local default_user=${SUDO_USER:-$(id -un)}
    [[ $default_user == root ]] && default_user=
    (( ${#account} <= 32 )) || die "Username exceeds 32 characters."
    [[ -z $account || $account =~ ^[a-z_][a-z0-9_-]*$ ]] || die 'Invalid username.'
    [[ $mode != fresh || $dots == 0 ]] || die '--dotfiles-only requires update mode.'
    (( dots )) && locked_mode=update
    (( dry )) && banner=' DRY RUN '
    ui_palette
    trap ui_close EXIT
    trap 'exit 130' INT TERM HUP QUIT
    trap 'resize=1' WINCH
    ui_active=1
    printf '\033[?1049h\033[?25l'
    goto home
    if [[ -n $locked_mode ]]; then
        [[ $mode == fresh ]] && operation=1
        (( dots )) && operation=2
        goto start
    fi
    while :; do
        if [[ $page == start ]]; then
            mode=update dots=0 server=$locked_server account=$locked_user
            (( operation == 1 )) && mode=fresh
            (( operation == 2 )) && dots=1
            if [[ -z $account ]]; then
                [[ $mode == update ]] && account=$default_user
                goto account
            else
                goto display
            fi
        fi
        if [[ $page == display ]]; then
            if (( dots )); then
                [[ -z $server ]] || die 'Display options cannot be used with dotfiles only.'
                goto files "$policy"
            elif [[ -n $locked_server ]]; then
                goto packages
            else
                detected=none
                if installed xlibre-xserver; then detected=xlibre
                elif installed xorg-server; then detected=xorg; fi
                goto server
                [[ ${server:-$detected} == xlibre ]] && cursor=1
            fi
        fi
        draw
        while :; do
            if IFS= read -rsn1 -t 0.5 key; then
                if [[ $key == "$esc" ]] && IFS= read -rsn1 -t 0.06 prefix; then
                    key=ignore
                    if [[ $prefix == '[' || $prefix == O ]] && IFS= read -rsn1 -t 0.06 arrow; then
                        case $arrow in A) key=up ;; B) key=down ;; D) key=back ;; esac
                    fi
                fi
                break
            else
                rc=$?
                (( rc == 1 )) && exit 0
                if (( resize )); then key=ignore; break; fi
            fi
        done
        if (( small )); then [[ $key == q ]] && exit 0; continue; fi
        if [[ $page == account && $key != "$esc" && $key != back ]]; then
            case $key in
                '') [[ $account =~ ^[a-z_][a-z0-9_-]*$ && $account != root ]] && goto display ;;
                $'\177'|$'\b') account=${account%?} ;;
                $'\025') account= ;;
                [a-z0-9_-]) (( ${#account} < 32 )) && account+=$key ;;
            esac
            continue
        fi
        case $key in
            q|Q) exit 0 ;;
            j|J|down) cursor=$(((cursor+1)%count)) ;;
            k|K|up) cursor=$(((cursor+count-1)%count)) ;;
            "$esc"|back|h)
                case $page in
                    home) exit 0 ;;
                    review) goto files "$policy" ;;
                    files|packages|server|account|diagnostics)
                        if [[ $page == files && $dots == 0 ]]; then goto packages
                        elif [[ $page == packages && -z $locked_server ]]; then goto display
                        elif [[ $page != account && $page != diagnostics && -z $locked_user ]]; then goto account
                        elif [[ -z $locked_mode ]]; then goto home "$operation"
                        else exit 0; fi ;;
                esac ;;
            ' ') if [[ $page == packages && $cursor != 0 ]]; then selected[cursor]=$((1-selected[cursor])); fi ;;
            '')
                case $page in
                    home)
                        operation=$cursor
                        case $operation in
                            3) goto diagnostics ;;
                            4) exit 0 ;;
                            *) goto start ;;
                        esac ;;
                    diagnostics) goto home 3 ;;
                    server) server=${servers[cursor]}; goto packages ;;
                    packages) goto files "$policy" ;;
                    files)
                        policy=$cursor conflicts=${actions[cursor]}
                        plan
                        goto review "$((1-dry))" ;;
                    review)
                        (( cursor == 0 )) || exit 0
                        if (( dry )); then
                            ui_close
                            trap - EXIT INT TERM HUP WINCH QUIT
                            show_plan
                        fi
                        return 0 ;;
                esac ;;
        esac
    done
}

# These switches only filter explicit manifest entries. Dependencies are
# still resolved by pacman and yay. Unclassified entries stay in the core.
filter_packages() {
    local list pkg group
    local -a chosen
    for list in packages aur; do
        local -n entries=$list
        chosen=()
        for pkg in "${entries[@]}"; do
            case $pkg in
                mpd|mpc|mpv|ncmpcpp|yt-dlp|pipe-viewer*|mediainfo) group=1 ;;
                abook|calcurse|newsboat|mutt-wizard*) group=2 ;;
                pandoc*|texlive*|zathura*|poppler) group=3 ;;
                tesseract*|simple-scan|cups|ocrmypdf) group=4 ;;
                *) group=0 ;;
            esac
            (( selected[group] )) && chosen+=("$pkg")
        done
        entries=("${chosen[@]}")
    done
}

# The installer stays in the foreground. Only the renderer reads navigation
# keys, and it yields the terminal entirely for authentication and review.
monitor= step=0 detail= stopped= failed_steps= view=progress
phases=('Checking requirements' 'Fetching dotfiles' 'Installing packages'
        'Building desktop programs' 'Synchronizing dotfiles' 'Checking installation')

draw_progress() {
    local i tone symbol part done_count=$((step-1)) size=${#phases[@]}
    local filled a b label title="Updating $account"
    [[ $mode == fresh ]] && title="Setting up $account"
    (( dots )) && title="Updating dotfiles for $account"
    row
    center "$title" "$bold$ink"
    row
    for i in "${!phases[@]}"; do
        part=$((i+1))
        if [[ $failed_steps == *" $part "* ]]; then symbol='!'; tone=$amber
        elif (( part < step )); then symbol=$tick; tone=$green
        elif (( part == step )); then symbol=$marker; tone=$amber$bold
        else symbol=$dot; tone=$muted; fi
        row "    $symbol  ${phases[i]}" "$tone"
    done
    row
    center "$detail" "$ink"
    row
    label="$done_count of $size complete"
    filled=$((done_count*(span-${#label}-3)/size))
    a=${spaces:0:filled} b=${spaces:0:span-${#label}-3-filled}
    row "${a// /$full}" "$amber" "${b// /$empty}  $label" "$muted"
    [[ -z $failed_steps ]] || center 'See log for errors' "$amber"
    helptext='L  View live log'
}

draw_log() {
    local entry
    row 'Installation log' "$bold$ink" 'Latest output' "$muted"
    row
    # Limit the amount read and strip terminal control characters from
    # remote messages and build output before painting them in the frame.
    while IFS= read -r entry || [[ -n $entry ]]; do
        row "$entry" "$ink"
    done < <(tail -c 8192 "$output" | LC_ALL=C tr '\r' '\n' |
        LC_ALL=C tr -cd '\n -~' | tail -n 13)
    helptext='L  Return to progress'
}

draw_result() {
    local i
    if (( ${#errors[@]} )); then center 'Desktop needs attention' "$amber$bold"
    elif (( ${#notices[@]} )); then center 'Completed with warnings' "$amber$bold"
    else center "$tick  Installation complete" "$green$bold"; fi
    if (( ! dots )); then
        pair 'New packages (incl. deps)' "$new_count"
        pair 'Desktop programs rebuilt' "$rebuilt"
    fi
    pair 'Dotfiles' "$dot_counts"
    pair 'Critical' "${#errors[@]}"
    pair 'Warnings' "${#notices[@]}"
    divider
    for ((i=offset; i<offset+5 && i<${#issues[@]}; ++i)); do
        if (( i < ${#errors[@]} )); then row "! ${issues[i]}" "$bold$amber"
        else row "- ${issues[i]}" "$amber"; fi
    done
    center "$guidance" "$ink"
    center "$run/" "$muted"
    helptext='L Log  Enter Close'
    (( ${#failed_packages[@]} )) && helptext="R Retry  $helptext"
    (( ${#issues[@]} > 5 )) && helptext="j/k More  $helptext"
}

draw_prompt() {
    row; row
    center 'Input required' "$amber$bold"
    row
    center "$1" "$ink"
    helptext='Follow the terminal prompt'
}

screen_loop() {
    local LC_ALL=C.UTF-8 page banner=' INSTALLING ' resize=1 key rc
    local state last= tick_no=0 finished=$1 elapsed
    [[ -f $run/log-open ]] && view=log
    if (( finished )); then banner=' SUMMARY '; fi
    trap 'resize=1' WINCH
    while (( finished )) || { [[ -f $run/display ]] && kill -0 "$$" 2>/dev/null; }; do
        if (( ! finished )); then
            if IFS='|' read -r step failed_steps detail 2>/dev/null < "$run/display"; then
                elapsed=$((SECONDS-start_time))
                printf -v banner ' %02d:%02d ' "$((elapsed/60))" "$((elapsed%60))"
                state="$step|$failed_steps|$detail|$elapsed"
            else
                continue
            fi
        else
            state="summary:$offset"
        fi
        page=$view
        if (( finished )) && [[ $view != log ]]; then page=result; fi
        if (( resize )) || [[ $page:$state != "$last" ]] ||
           [[ $page == log && $tick_no == 0 ]]; then
            draw
            last="$page:$state"
        fi
        tick_no=$(((tick_no+1)%4))
        if IFS= read -rsn1 -t 0.2 key; then
            case $key in
                l|L)
                    if [[ $view == log ]]; then view=progress; rm -f -- "$run/log-open"
                    else view=log; : > "$run/log-open"; fi ;;
                r|R)
                    if (( finished && ${#failed_packages[@]} )) && [[ $view != log ]]; then
                        retry_requested=1
                        break
                    fi ;;
                j|J) (( finished && offset+5 < ${#issues[@]} )) && (( ++offset )) ;;
                k|K) (( finished && offset )) && (( --offset )) ;;
                ''|q|Q) (( finished )) && break ;;
            esac
        else
            rc=$?
            (( rc == 1 )) && break
        fi
    done
}

start_monitor() {
    (( tui )) || return 0
    printf '\033[?25l' >/dev/tty
    screen_loop 0 </dev/tty >/dev/tty &
    monitor=$!
}
stop_monitor() {
    [[ -n $monitor ]] || return 0
    rm -f -- "$run/display"
    wait "$monitor" || :
    monitor=
}

status() {
    detail=$1
    (( tui )) || return 0
    printf '%s|%s|%s\n' "$step" "$failed_steps" "$detail" > "$run/display.tmp" && mv -f "$run/display.tmp" "$run/display" ||
        die "Cannot update progress."
}
stage() {
    (( ++step ))
    log "Step $step: ${phases[step-1]}"
    status "$1"
    if [[ -z $monitor ]]; then start_monitor; fi
}

# Commands using /dev/tty must never compete with the log viewer for input.
prompt_task() {
    local prompt_title=$1 kind=$2 rc
    shift 2
    if (( ! tui )); then "$@"; return; fi
    stop_monitor
    local LC_ALL=C.UTF-8 page=prompt banner=' INPUT ' resize=1 prompt_row=10
    draw </dev/tty >/dev/tty
    if (( small )); then printf '\033[2J\033[H' >/dev/tty
    else printf '\033[%d;%dH' "$((top+prompt_row))" "$((left+pad+1))" >/dev/tty; fi
    printf '\033[?25h' >/dev/tty
    if [[ $kind == terminal ]]; then "$@" </dev/tty >/dev/tty 2>&1
    else "$@" </dev/tty; fi
    rc=$?
    status "$detail"
    start_monitor
    return "$rc"
}


main() {
    local -A repo_index=() published=() failed_packages=() reasons=()
    local display_source
    local -a display_packages=()
    local -a warnings=() issues=() notices=() errors=()
    local new_count=0 guidance= dot_counts= retry_requested=0 offset=0 start_time=0
    local project missing=0 tui=auto conflicts=replace
    local invocation=$#
    mode= account= server= dry=0 dots=0 run= work= output=
    packages=() aur=() projects=() failures=() rebuilt=0
    while (( $# )); do
        case "$1" in
            --update|--fresh)
                [[ -z $mode ]] || die "Choose one mode."
                mode=${1#--} ;;
            --user|--xserver)
                (( $# > 1 )) && [[ -n $2 && $2 != -* ]] || die "Missing value for $1."
                if [[ $1 == --user ]]; then account=$2; else server=$2; fi
                shift ;;
            --dotfiles-only) dots=1 ;;
            --conflicts)
                case ${2-} in
                    keep|review|replace) conflicts=$2; shift ;;
                    *) die "Use --conflicts keep, review or replace." ;;
                esac ;;
            --ui) tui=1 ;;
            --plain) tui=0 ;;
            --dry-run) dry=1 ;;
            -h|--help) usage; return 0 ;;
            *) die "Unknown option $1. See --help." ;;
        esac
        shift
    done
    [[ -z $server || $dots == 0 ]] || die "Display options cannot be used with --dotfiles-only."
    if [[ $tui == auto ]]; then
        tui=0
        if [[ -t 0 && -t 1 && -n ${TERM-} && $TERM != dumb ]] &&
           (( ! dry || invocation == 1 )); then
            tui=1
        fi
    fi
    if (( tui )); then
        [[ -t 0 && -t 1 && -n ${TERM-} && $TERM != dumb ]] || die "Open a terminal or use --plain."
        if (( EUID != 0 && ! dry )); then
            [[ -z $mode && -z $account && -z $server && $dots == 0 ]] || die "Use sudo for installation or add --dry-run."
            dry=1
        fi
        wizard
    else
        plan
    fi
    if (( dry )); then
        if (( ! dots )); then
            load_packages
            for project in "${packages[@]}" "${aur[@]}"; do
                installed "$project" || (( missing += 1 ))
            done
            if (( ${#projects[@]} )); then printf '  Build %s\n' "${projects[@]}"; fi
            printf 'GitHub preview: %d missing package names, %d custom builds.\n' "$missing" "${#projects[@]}"
        fi
        echo 'Dry run complete. No files or packages changed.'
        return 0
    fi
    (( EUID == 0 )) || die "Run as root, or add --dry-run for a preview."
    if (( ! dots )) && [[ $current != none && $current != "$server" ]]; then
        if (( tui )); then printf '\033[2J\033[H\033[?25h'; fi
        ask "Switch $current to $server? Review any conflicts in the package manager." ||
            die "Display change cancelled."
    fi
    (( tui )) || ask "Proceed with this $mode for $account?" || die "Cancelled."
    cd /tmp || exit 1
    install -d -m 700 /var/log/spark || die "Cannot set up logging."
    run=$(mktemp -d /var/log/spark/run.XXXXXXXX) || die "Cannot create the log directory."
    report="$run/report.log"
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP QUIT
    if (( dots )); then phases=("${phases[@]:0:2}" "${phases[@]:4}"); fi
    if (( tui )); then
        output="$run/install.log"
        : > "$output" || die "Cannot create installation log."
        install_steps </dev/null >>"$output" 2>&1
        local rc=$?
        while :; do
            stop_monitor
            retry_requested=0 offset=0 view=progress
            rm -f -- "$run/log-open"
            screen_loop 1
            rm -f -- "$run/log-open"
            (( retry_requested )) || break
            view=progress
            retry_packages </dev/null >>"$output" 2>&1
            rc=$?
        done
        ui_close
        return "$rc"
    fi
    install_steps
}

install_steps() {
    # Never resolve installer commands through the directory being populated.
    local PATH=/usr/bin:/bin:/usr/sbin:/sbin
    local project index=0
    start_time=$SECONDS
    log "Spark v2 $mode for $account on $distro"
    stage "Checking tools and dependencies"
    if (( ! dots )); then
        pacman -Qq | sort -u > "$run/before" || die 'Cannot read installed packages.'
    fi
    if (( ! dots )); then
        if [[ $mode == fresh ]]; then
            if [[ $distro == artix ]]; then
                require_pkg artix-keyring artix-archlinux-support
                if ! grep -Fxq '[extra]' /etc/pacman.conf; then
                    prompt_task "Artix repository setup" terminal ask 'Enable the Arch extra repository for Artix?' || die "Repository setup cancelled."
                    cp -p /etc/pacman.conf "$run/pacman.conf" || exit 1
                    printf '\n[extra]\nInclude = /etc/pacman.d/mirrorlist-arch\n' >> /etc/pacman.conf || exit 1
                    pacman-key --populate archlinux || die "Cannot populate Arch keyring."
                    prompt_task "Review full system upgrade" terminal pacman -Syu || die "Full synchronization failed."
                fi
            else
                require_pkg archlinux-keyring
            fi
        fi
        require_pkg sudo curl ca-certificates git python base-devel zsh dbus openssh file \
            libx11 libxft libxinerama libxrender libxcb harfbuzz fontconfig freetype2 xorg-setxkbmap
        status "Fetching $manifest from GitHub"
        load_packages
        log "Display packages ($display_source): ${display_packages[*]}"
        if [[ $distro == artix && $server == xlibre ]]; then
            for project in "${display_packages[@]}"; do
                installed "$project" || available "$project" ||
                    die "$project unavailable. Configure a repository providing it or choose Xorg. Testing repositories were left unchanged."
            done
        fi
        if [[ $mode == fresh ]]; then fresh_setup; fi
    else
        for project in sudo git python3; do
            command -v "$project" >/dev/null || die "Missing $project for --dotfiles-only."
        done
    fi
    stage "Downloading sparkrice/main"
    work=$(as_user mktemp -d /tmp/spark-user.XXXXXXXX) || die "Cannot create user workspace."
    as_user git clone --depth 1 --branch main --single-branch \
        https://github.com/jameswexler1/sparkrice.git "$work/dotfiles" || die "Dotfiles clone failed."
    if (( ! dots )); then
        stage "Checking installed packages"
        setup_packages
        stage "Preparing builds"
        exec {build_lock}>/var/log/spark/build.lock || die "Cannot open build lock."
        flock -n "$build_lock" || die "Another Spark build is running."
        for project in "${projects[@]}"; do
            (( ++index ))
            status "Building ${project##*/}   $index of ${#projects[@]}"
            log "Checking $project"
            # Keep diagnostics without running the build in a pipeline subshell.
            if ! build_project "$project"; then
                problem "${project##*/} build or installation"
            fi
        done
        exec {build_lock}>&-
    fi
    stage "Applying dotfiles ($conflicts)"
    if [[ $conflicts == review ]]; then
        prompt_task "Review dotfile changes" logged sync_files
    else
        sync_files
    fi || die "Dotfiles update stopped. Check the report for backup locations."
    if [[ $mode == fresh ]]; then
        as_user mkdir -p "$home/.cache/zsh" "$home/.config/abook" "$home/.config/mpd/playlists" ||
            problem "User directories"
        if (( existing )) && [[ $login_shell != */zsh ]]; then
            as_user test -s "$home/.zprofile" && usermod -s /bin/zsh "$account" ||
                problem "Could not enable Zsh login"
        fi
        fresh_profile
    fi
    stage "Checking configuration"
    dot_counts=$(awk '/^Dotfiles: / {print $2 " added, " $4 " replaced"}' "$report" | tail -1)
    check_desktop
}

check_desktop() {
    local item shell
    local -a critical=() optional=()
    shell=$(getent passwd "$account" | cut -d: -f7)
    if [[ $shell != */zsh ]]; then
        if [[ $mode == fresh ]]; then critical+=("Zsh login shell missing")
        else optional+=("Shell kept. Use zsh for auto-start"); fi
    fi
    for item in .zprofile .config/x11/xinitrc .config/x11/xprofile .config/zsh/.zshrc; do
        as_user test -r "$home/$item" && as_user test -s "$home/$item" ||
            critical+=("$item unreadable")
    done
    as_user test -x "$home/.config/x11/xinitrc" || critical+=("xinitrc is not executable")
    as_user grep -q 'startx' "$home/.zprofile" || optional+=("Check startx in .zprofile")
    as_user grep -q 'setbg' "$home/.config/x11/xprofile" || optional+=("Check setbg in xprofile")
    for item in change_lang remaps setbg; do
        as_user test -x "$home/.local/bin/$item" || optional+=("$item missing or not executable")
    done
    as_user test -s "$home/.config/nvim/plugin/st-layout.lua" || optional+=("Neovim layout plugin missing")
    if ! as_user sh -c '
        for f in "$HOME/.local/share/bg" "$HOME/.local/share/wallpapers/spark.jpg"; do
            [ -f "$f" ] && [ -r "$f" ] || continue
            case $(file -Lb --mime-type "$f") in image/*) exit 0;; esac
        done
        exit 1'; then optional+=("No usable wallpaper"); fi
    if (( ! dots )); then
        for item in "${display_packages[@]}"; do
            installed "$item" || critical+=("$item missing")
        done
        for item in "${!published[@]}"; do
            if [[ $item == bin/* && ! -x /usr/local/$item ]]; then
                critical+=("/usr/local/$item missing")
            fi
        done
        for item in startx dbus-launch ssh-agent dwm st dwmblocks dmenu browserpick nvim setxkbmap librewolf xwallpaper; do
            as_user env PATH="/usr/local/bin:/usr/bin:/bin:$home/.local/bin" sh -c 'command -v "$1"' _ "$item" >/dev/null && continue
            case $item in
                startx|dbus-launch|ssh-agent|dwm|st) critical+=("$item missing") ;;
                *) optional+=("$item missing") ;;
            esac
        done
    fi
    errors=("${failures[@]}" "${critical[@]}")
    notices=("${warnings[@]}")
    for item in "${!failed_packages[@]}"; do
        notices+=("$item - ${reasons[$item]}")
    done
    notices+=("${optional[@]}")
    issues=("${errors[@]}" "${notices[@]}")
    for item in "${errors[@]}"; do log "CRITICAL  $item"; done
    for item in "${notices[@]}"; do log "WARNING  $item"; done
    if (( ! dots )); then
        new_count=$(comm -13 "$run/before" <(pacman -Qq | sort -u) | wc -l)
        log "$new_count new packages including dependencies. $rebuilt desktop programs rebuilt."
    fi
    log "Summary: ${#errors[@]} critical, ${#notices[@]} warnings."
    if (( ${#errors[@]} )); then guidance='Check critical errors before login.'
    elif [[ $shell != */zsh ]]; then guidance='Use chsh -s /bin/zsh for auto-start.'
    elif [[ $mode == fresh ]]; then guidance="Log in as $account on tty1."
    elif (( dots )); then guidance='Dotfiles updated.'
    else guidance='Open a new terminal for new builds.'; fi
    log "$guidance"
    (( ${#errors[@]} == 0 ))
}

retry_packages() {
    local PATH=/usr/bin:/bin:/usr/sbin:/sbin pkg
    local -a packages=() aur=() phases=('Retrying packages' 'Checking installation')
    read_repositories
    for pkg in "${!failed_packages[@]}"; do
        if [[ $pkg == librewolf-bin ]] && available librewolf; then packages+=(librewolf)
        elif [[ $pkg == librewolf-bin ]]; then aur=("$pkg" "${aur[@]}")
        elif [[ ${failed_packages[$pkg]} == repo ]]; then packages+=("$pkg")
        else aur+=("$pkg"); fi
    done
    failed_packages=() reasons=() failed_steps= step=0
    stage 'Retrying failed packages'
    setup_packages
    if [[ $mode == fresh && " ${packages[*]} ${aur[*]} " == *' librewolf'* ]]; then
        init_browser
    fi
    stage 'Rechecking desktop'
    check_desktop
}


main "$@"
