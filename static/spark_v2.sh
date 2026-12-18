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

Without options Spark asks for a mode. Updates keep the current X server.
  --fresh             Create a new account. Refuses existing users and homes.
  --update            Keep account, shell, system settings and browser profiles.
  --user NAME         Target account. Defaults to the invoking user for updates.
  --xserver CHOICE    keep (update default), xorg or xlibre. Switching needs consent.
  --dotfiles-only     Update home configuration only. Requires git and python3.
  --dry-run           Offline plan. No writes, downloads or privilege changes.
  --help              Show this text.

Start with a current system and synchronized package databases. Review package
prompts and AUR builds in an interactive terminal. Fresh Artix setup may ask
to enable Arch extra. Spark never enables testing repositories automatically.
Updates add missing files. Each conflicting file defaults to keeping your copy.
Replacements are backed up in ~/.local/state/spark/backups/ under the target user.
No unattended system upgrades, forced package removals or forced Git resets.
HELP
}

die() { printf 'Spark stopped. %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*" | tee -a "$report"; }
problem() { failures+=("$*"); log "FAILED  $*"; }
skip() { skipped+=("$*"); log "SKIPPED  $*"; }
ask() {
    local reply
    read -r -p "$1 [y/N] " reply </dev/tty || die "No answer received."
    [[ $reply =~ ^([yY]|[yY][eE][sS])$ ]]
}
as_user() {
    sudo -H -u "$account" -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
        -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME -u XDG_CACHE_HOME \
        HOME="$home" USER="$account" LOGNAME="$account" LC_ALL=C.UTF-8 "$@"
}
installed() { pacman -Qq -- "$1" >/dev/null 2>&1; }
require_pkg() {
    pacman -S --needed -- "$@" || die "Could not install required packages ($*)."
}
# The first two fields never contain commas. Descriptions can contain commas.
parse_packages() {
    local tag item description
    while IFS=, read -r tag item description || [[ -n $tag$item ]]; do
        [[ $tag == \#* || -z $tag$item ]] && continue
        [[ -n $description ]] || return 1
        case "$tag" in
            G)
                # The older Artix list still names the upstream st fork.
                [[ $item != https://github.com/lukesmithxyz/st.git ]] ||
                    item=https://github.com/jameswexler1/st.git
                [[ $item =~ ^https://github\.com/jameswexler1/(st|dwm|dwmblocks|dmenu)\.git$ ]] || return 1
                projects+=("$item")
                ;;
            A|'')
                [[ $item =~ ^[a-z0-9][a-z0-9+_.@-]*$ ]] || return 1
                if [[ $tag == A ]]; then aur+=("$item"); else packages+=("$item"); fi
                ;;
            *) return 1 ;;
        esac
    done < "$1"
    (( ${#projects[@]} && ${#packages[@]} ))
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
    if entry=$(getent passwd "$account"); then
        [[ $mode == update ]] || die "Account exists. Use --update."
        IFS=: read -r _ _ uid _ _ home _ <<< "$entry"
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
        [[ $server != xlibre ]] || manifest="xlibre/${distro}progs.csv"
    fi
    printf 'Spark v2 | %s | %s | %s (%s)\n' "$mode" "$distro" "$account" "$home"
    if [[ $mode == fresh ]]; then
        echo 'Create account with zsh, prompt for a password and configure sudo.'
    else
        echo 'Keep password, shell, groups, sudo policy, machine ID and browser profiles.'
    fi
    if (( ! dots )); then
        printf 'Display server %s -> %s. Package list: %s\n' "$current" "$server" "$manifest"
        echo 'Install missing packages and update clean, matching Git builds by fast-forward.'
    fi
    echo 'Copy sparkrice/main. Ask before replacing files and back up accepted changes.'
}

new_user() {
    local policy
    getent group wheel >/dev/null || groupadd wheel || die "Could not create wheel."
    useradd -m -d "$home" -G wheel -s /bin/zsh "$account" || die "Could not create account."
    passwd "$account" || die "Account created. Set its password before continuing."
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

setup_packages() {
    local pkg need_yay=0
    local -a missing=()
    for pkg in "${packages[@]}"; do
        installed "$pkg" && continue
        if pacman -Si -- "$pkg" >/dev/null 2>&1; then
            missing+=("$pkg")
        else
            problem "Package unavailable in configured repositories: $pkg"
        fi
    done
    if (( ${#missing[@]} )); then
        log "Installing missing packages: ${missing[*]}"
        if ! pacman -S --needed -- "${missing[@]}"; then
            for pkg in "${missing[@]}"; do
                installed "$pkg" || problem "$pkg"
            done
            die "Repository package transaction failed or was cancelled. See the report."
        fi
    fi
    for pkg in "${aur[@]}"; do
        installed "$pkg" || need_yay=1
    done
    (( need_yay )) || return 0
    if ! as_user sh -c 'command -v yay' >/dev/null; then
        log "Building yay as $account. Package installation may prompt for this user's sudo password."
        if ! as_user git clone --depth 1 https://aur.archlinux.org/yay.git "$work/yay" ||
           ! as_user bash -c 'cd "$1" && makepkg -si --needed' _ "$work/yay"; then
            problem "yay bootstrap failed. AUR packages were skipped."
            return 0
        fi
    fi
    for pkg in "${aur[@]}"; do
        installed "$pkg" && continue
        log "Installing AUR package $pkg"
        as_user yay -S --needed -- "$pkg" || problem "AUR $pkg"
    done
}

# A local branch or remote change is a reason to stop this build, not to reset it.
build_project() {
    local url=$1 project repo remote branch advertised status ref staging file build
    local -a files
    project=${url##*/}
    project=${project%.git}
    repo="$home/.local/src/$project"
    staging="$work/stage-$project"
    if [[ -e $repo || -L $repo ]]; then
        [[ ! -L $repo && -d $repo/.git ]] || { skip "$project: not a standalone checkout"; return; }
        remote=$(as_user git -C "$repo" remote get-url origin) || { skip "$project: no origin"; return; }
        remote=${remote/git@github.com:/https://github.com/}
        [[ ${remote%.git} == "${url%.git}" ]] || { skip "$project: different origin"; return; }
        status=$(as_user git -C "$repo" status --porcelain --untracked-files=normal) || return 1
        [[ -z $status ]] || { skip "$project: uncommitted changes"; return; }
        branch=$(as_user git -C "$repo" symbolic-ref --quiet --short HEAD) ||
            { skip "$project: detached HEAD"; return; }
        advertised=$(as_user git ls-remote --symref "$url" HEAD) || return 1
        ref=$(awk '$1=="ref:" {print $2}' <<< "$advertised")
        [[ $ref == "refs/heads/$branch" ]] || { skip "$project: branch $branch differs from default"; return; }
        as_user git -C "$repo" fetch --no-tags "$url" "$ref" || return 1
        as_user git -C "$repo" merge-base --is-ancestor HEAD FETCH_HEAD ||
            { skip "$project: local commits or divergent history"; return; }
        as_user git -C "$repo" merge --ff-only FETCH_HEAD || return 1
    else
        as_user git clone --single-branch "$url" "$repo" || return 1
    fi

    # Compile and stage as the target user. Only copy known outputs as root.
    build="$work/build-$project"
    as_user mkdir -p "$staging" "$build" || return 1
    as_user git -C "$repo" archive HEAD | as_user tar -x -C "$build" || return 1
    as_user make -C "$build" || return 1
    as_user env TERMINFO="$home/.terminfo" make -C "$build" install \
        DESTDIR="$staging" PREFIX=/usr/local MANPREFIX=/usr/local/share/man || return 1
    case "$project" in
        st) files=(bin/st bin/st-copyout bin/st-urlhandler share/man/man1/st.1) ;;
        dmenu) files=(bin/dmenu bin/dmenu_path bin/dmenu_run bin/stest share/man/man1/dmenu.1 share/man/man1/stest.1) ;;
        dwm) files=(bin/dwm share/man/man1/dwm.1 share/dwm/larbs.mom) ;;
        dwmblocks) files=(bin/dwmblocks) ;;
        *) return 1 ;;
    esac
    for file in "${files[@]}"; do
        [[ -s $staging/usr/local/$file && -f $staging/usr/local/$file &&
           ! -L $staging/usr/local/$file ]] || return 1
    done
    local perm
    for file in "${files[@]}"; do
        perm=644
        [[ $file != bin/* ]] || perm=755
        install -D -m "$perm" "$staging/usr/local/$file" "/usr/local/$file" || return 1
    done
    log "Installed $project at $(as_user git -C "$repo" rev-parse --short HEAD)"
}

# This entire file operation runs unprivileged. Never copy a checkout's .git
# or follow a destination directory symlink into an unrelated location.
sync_home() {
    as_user python3 - "$1" "$home" <<'PY'
import os, shutil, stat, sys, tempfile
from pathlib import Path

src, home = map(Path, sys.argv[1:])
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

fresh_profile() {
    local profile="$home/.librewolf/spark.default"
    if [[ ! -e $home/.librewolf && ! -L $home/.librewolf && -f $home/.config/firefox/larbs.js ]] &&
        command -v librewolf >/dev/null; then
        as_user librewolf --headless -CreateProfile "spark $profile" &&
        as_user curl -fsSL https://raw.githubusercontent.com/arkenfox/user.js/master/user.js -o "$profile/arkenfox.js" &&
        as_user ln -s "$home/.config/firefox/larbs.js" "$profile/user-overrides.js" &&
        as_user sh -c 'cd "$1" && cat arkenfox.js user-overrides.js > user.js' _ "$profile" ||
            problem "LibreWolf profile initialization"
    fi
    if [[ ! -e $home/.config/nvim/autoload/plug.vim ]]; then
        as_user mkdir -p "$home/.config/nvim/autoload" &&
        as_user curl -fsSL https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim \
            -o "$work/plug.vim" &&
        as_user mv "$work/plug.vim" "$home/.config/nvim/autoload/plug.vim" &&
        as_user nvim --headless -u NONE -c 'source ~/.config/nvim/autoload/plug.vim' \
            -c 'source ~/.config/nvim/init.vim' -c 'PlugInstall --sync' -c 'qa!' ||
            problem "Neovim plugin installation"
    fi
    if [[ ! -e $home/.config/newsboat/urls ]]; then
        as_user sh -c 'mkdir -p "$HOME/.config/newsboat" && printf "%s\n" \
            https://archlinux.org/feeds/news/ https://artixlinux.org/feed.php \
            https://github.com/jameswexler1/sparkrice/commits/main.atom > "$HOME/.config/newsboat/urls"' ||
            problem "Newsboat feeds"
    fi
}

cleanup() {
    if [[ -n $work && $work == /tmp/spark-user.* ]]; then
        as_user rm -rf -- "$work" || printf 'Check temporary directory %s\n' "$work" >&2
    fi
    if [[ -n $run && $run == /var/log/spark/run.* ]]; then
        printf 'Spark report saved in %s\n' "$report"
    fi
}

main() {
    local project missing=0
    mode= account= server= dry=0 dots=0 run= work=
    packages=() aur=() projects=() failures=() skipped=()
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
            --dry-run) dry=1 ;;
            -h|--help) usage; return 0 ;;
            *) die "Unknown option $1. See --help." ;;
        esac
        shift
    done
    [[ -z $server || $dots == 0 ]] || die "Display options cannot be used with --dotfiles-only."
    plan
    if (( dry )); then
        if (( ! dots )); then
            local adjacent
            adjacent=$(dirname -- "$0")/$manifest
            if [[ -f $adjacent ]]; then
                parse_packages "$adjacent" || die "Invalid local package list."
                for project in "${packages[@]}" "${aur[@]}"; do
                    installed "$project" || (( missing += 1 ))
                done
                printf 'Local CSV preview: %d missing package names, %d custom builds.\n' "$missing" "${#projects[@]}"
            fi
            echo "Live runs retrieve the published manifest. Local edits may differ."
        fi
        echo 'Dry run complete. No files or packages changed.'
        return 0
    fi
    (( EUID == 0 )) || die "Run as root, or add --dry-run for an offline preview."
    if (( ! dots )) && [[ $current != none && $current != "$server" ]]; then
        ask "Switch $current to $server? Review any conflicts in the package manager." ||
            die "Display change cancelled."
    fi
    ask "Proceed with this $mode for $account?" || die "Cancelled."
    cd /tmp || exit 1
    install -d -m 700 /var/log/spark || die "Cannot set up logging."
    run=$(mktemp -d /var/log/spark/run.XXXXXXXX) || exit 1
    report="$run/report.log"
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP
    log "Spark v2 $mode for $account on $distro"
    if (( ! dots )); then
        if [[ $mode == fresh ]]; then
            if [[ $distro == artix ]]; then
                require_pkg artix-keyring artix-archlinux-support
                if ! grep -Fxq '[extra]' /etc/pacman.conf; then
                    ask 'Enable the Arch extra repository for Artix?' || die "Repository setup cancelled."
                    cp -p /etc/pacman.conf "$run/pacman.conf" || exit 1
                    printf '\n[extra]\nInclude = /etc/pacman.d/mirrorlist-arch\n' >> /etc/pacman.conf || exit 1
                    pacman-key --populate archlinux || die "Cannot populate Arch keyring."
                    pacman -Syu || die "Full synchronization failed."
                fi
            else
                require_pkg archlinux-keyring
            fi
        fi
        require_pkg sudo curl ca-certificates git python base-devel zsh dbus \
            libx11 libxft libxinerama libxrender libxcb harfbuzz fontconfig freetype2 xorg-setxkbmap
        curl -fsSL "https://raw.githubusercontent.com/jameswexler1/Spark/master/static/$manifest" \
            -o "$run/packages.csv" || die "Could not download package list."
        parse_packages "$run/packages.csv" || die "Malformed or unsupported package list."
        # The published lists may lag the desktop configuration.
        if ! installed python-pywal && [[ " ${packages[*]} " != *" python-pywal "* ]]; then
            if pacman -Si python-pywal >/dev/null 2>&1; then packages+=(python-pywal)
            else aur+=(python-pywal); fi
        fi
        if [[ $distro == artix && $server == xlibre ]] && ! installed xlibre-xserver &&
           ! pacman -Si xlibre-xserver >/dev/null 2>&1; then
            die "XLibre unavailable. Configure a repository providing it or choose Xorg. Testing repositories were left unchanged."
        fi
        if [[ $mode == fresh ]]; then new_user; fi
    else
        for project in sudo git python3; do
            command -v "$project" >/dev/null || die "Missing $project for --dotfiles-only."
        done
    fi
    work=$(as_user mktemp -d /tmp/spark-user.XXXXXXXX) || die "Cannot create user workspace."
    as_user git clone --depth 1 --branch main --single-branch \
        https://github.com/jameswexler1/sparkrice.git "$work/dotfiles" || die "Dotfiles clone failed."
    if (( ! dots )); then
        setup_packages
        if [[ $server == xorg ]]; then
            installed xorg-server || problem "Xorg server missing"
        else
            installed xlibre-xserver || problem "XLibre server missing"
        fi
        as_user mkdir -p "$home/.local/src" || die "Cannot create source directory."
        for project in "${projects[@]}"; do
            log "Checking $project"
            # Keep diagnostics without running the build in a pipeline subshell.
            if ! build_project "$project" 2>"$run/${project##*/}.log"; then
                problem "$project build or installation. See $run/${project##*/}.log"
            fi
        done
    fi
    sync_home "$work/dotfiles" | tee -a "$report" || die "Dotfiles update stopped. Check the report for backup locations."
    if [[ $mode == fresh ]]; then
        as_user mkdir -p "$home/.cache/zsh" "$home/.config/abook" "$home/.config/mpd/playlists" ||
            problem "User directories"
        fresh_profile
    fi
    for project in .config/nvim/plugin/st-layout.lua .local/bin/change_lang .local/bin/remaps; do
        [[ -s $home/$project ]] || problem "Missing $project"
    done
    if (( ! dots )); then
        for project in st dwm dmenu dwmblocks nvim setxkbmap; do
            as_user sh -c 'command -v "$1"' _ "$project" >/dev/null || problem "Missing command $project"
        done
    fi
    log "Summary: ${#failures[@]} failure(s), ${#skipped[@]} skipped build(s)."
    if (( ${#skipped[@]} )); then printf 'Skipped: %s\n' "${skipped[@]}"; fi
    if (( ${#failures[@]} )); then
        printf 'Failed: %s\n' "${failures[@]}" >&2
        return 1
    fi
    if (( dots )); then
        log 'Dotfiles update complete.'
    elif [[ $mode == fresh ]]; then
        log "Log in as $account and run startx if the desktop does not start automatically."
    else
        log 'Finished. Open a new terminal to use rebuilt programs.'
    fi
}

main "$@"
