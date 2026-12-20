#!/bin/bash
# Spark — standalone, in-memory visual demo. No installer is loaded.
# The only external command is a read-only query for the terminal size.
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then
    printf 'Run this preview as a separate script.\n'
    return 1
fi
if [[ ${1-} == --help ]]; then
    printf '%s\n' 'Spark interface preview — sample data only.' \
        'Use arrows or j/k, Enter, Space, Esc to go back, and q to quit.'
    exit 0
fi
if [[ ! -t 0 || ! -t 1 || ${TERM-} == dumb ]]; then
    printf 'Open the Spark preview in an interactive terminal.\n' >&2
    exit 1
fi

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

cleanup() { printf '\033[0m\033[?25h\033[?1049l'; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 0' TERM HUP QUIT TSTP
trap 'resize=1' WINCH
printf '\033[?1049h\033[?25l'
resize=1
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
at() { frame+="$esc[$((top+n));${left}H"; ((n+=1)); }
edge() { at; frame+="$reset$bg$line$1$rule$2$reset"; }
row() {
    local text=${1-} tone=${2:-$ink} right=${3-} tint=${4:-$tone} gap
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

modes=('Update existing installation' 'Fresh installation' 'Synchronize dotfiles' 'System diagnostics' 'Exit preview')
notes=('Preview packages, builds and dotfiles.' 'Explore setup for a new account.' 'Review example file conflicts.' 'See a sample desktop health report.' 'Return to your terminal.')
groups=('Desktop and shortcuts' 'Terminal and shell' 'Files and media' 'Development tools' 'Academic and LaTeX' 'Printing and OCR')
selected=(1 1 1 1 0 0)
servers=('Xorg' 'XLibre')
policies=('Keep local files' 'Review conflicts' 'Back up and replace')
page=home cursor=0 mode=0 server=0 policy=0 progress=0 paused=0
goto() { page=$1; cursor=${2:-0}; }
back() {
    case $page in
        home) exit 0 ;;
        server|diagnostics|done) goto home "$mode" ;;
        packages) if (( mode==1 )); then goto server "$server"; else goto home; fi ;;
        files) if (( mode==2 )); then goto home 2; else goto packages; fi ;;
        review) goto files "$policy" ;;
        running) goto review ;;
    esac
}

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
draw_server() {
    count=2
    heading 'Choose a display server' 'Example account on Arch Linux'
    choice 0 Xorg 'Default'
    choice 1 XLibre 'Alternative'
    row
    pair 'Account' 'spark'
    pair 'Shell' 'zsh'
    pair 'Window manager' 'dwm'
    row
    row 'No password or account data required.' "$muted"
}
draw_packages() {
    count=${#groups[@]}
    heading 'Choose components' 'Space toggles a group. Enter continues.'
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
    heading 'Dotfile conflicts' 'How should this example handle changes?'
    for i in "${!policies[@]}"; do choice "$i" "${policies[i]}"; done
    row
    pair 'New files' 3
    pair 'Local edits' 2
    pair 'Unchanged' 224
    row
    row 'Sample data only. No files are read.' "$muted"
}
draw_diagnostics() {
    count=1
    heading 'Desktop health' 'Sample results. No system checks run.'
    for item in 'Xorg display' 'dwm and dwmblocks' 'st and dmenu' 'Neovim layout integration' 'Brazilian keyboard shortcuts'; do
        row "  $item" "$ink" "$tick OK  " "$green"
    done
    row
    choice 0 'Return to menu'
    helptext='Enter Menu   Esc Back   q Quit'
}
draw_review() {
    count=2
    heading 'Review your choices' "${modes[mode]}"
    if (( mode!=2 )); then
        pair 'Display server' "${servers[server]}"
        pair 'Component groups' "$total of ${#groups[@]}"
    fi
    pair 'Conflicts' "${policies[policy]}"
    pair 'System changes' 'None'
    row
    choice 0 'Play simulation'
    choice 1 'Return to menu'
    row
    center 'All activity is simulated.' "$amber"
}


start_demo() {
    tasks=()
    if ((mode!=2)); then
        tasks+=('Checking requirements')
        for i in "${!groups[@]}"; do
            ((selected[i])) && tasks+=("${groups[i]}")
        done
    fi
    tasks+=('Comparing dotfiles' 'Reviewing conflicts' 'Checking settings')
    progress=0 paused=0
    goto running
}
draw_running() {
    count=1
    local i block status color
    status='Simulation in progress'
    ((paused)) && status='Simulation paused'
    heading "$status" "${modes[mode]}"
    block=$((progress*${#tasks[@]}/100))
    for i in "${!tasks[@]}"; do
        if ((i<block)); then status=$tick; color=$green
        elif ((i==block)); then status=$marker; color=$amber
        else status=$dot; color=$muted; fi
        row "  $status  ${tasks[i]}" "$color"
    done
    (( n < height-5 )) && row
    local filled=$((progress*(span-6)/100))
    local a=${spaces:0:filled} b=${spaces:0:span-6-filled}
    local percent
    printf -v percent '%3d%%' "$progress"
    row "${a// /$full}" "$amber" "${b// /$empty}  $percent" "$muted"
    helptext='Space Pause   Esc Back   q Quit'
    ((paused)) && helptext='Space Resume   Esc Back   q Quit'
}
draw_done() {
    count=2
    row; row
    center "$tick  Simulation complete" "$green$bold"
    row
    center 'Your system is unchanged.' "$ink"
    row; divider; row
    pair 'Demo steps completed' "${#tasks[@]}"
    pair 'Files written' 0
    pair 'Packages installed' 0
    row
    choice 0 'Return to menu'
    choice 1 'Exit preview'
}
draw() {
    ((resize)) && measure
    frame=$clear clear='' n=0
    if ((rows<height || cols<46)); then
        small=1
        local msg='Resize to 46 x 21 or larger.  q Quit'
        ((cols<=${#msg})) && msg='q Quit'
        ((cols<7)) && msg='q'
        printf '%s%s[%d;%dH%s' "$frame" "$esc" "$(((rows+1)/2))" "$(((cols-${#msg})/2+1))" "$msg"
        return
    fi
    small=0
    edge "$tl" "$tr"
    row "$star  SPARK   /   v2" "$amber$bold" ' UI PREVIEW ' "$badge"
    divider
    helptext='j/k Move   Enter Next   Esc Back'
    case $page in
        home) draw_home ;;
        packages) draw_packages ;;
        files) draw_files ;;
        server) draw_server ;;
        review) draw_review ;;
        diagnostics) draw_diagnostics ;;
        running) draw_running ;;
        done) draw_done ;;
    esac
    while (( n < height-3 )); do row; done
    divider
    center "$helptext" "$muted"
    edge "$bl" "$br"
    printf '%s' "$frame"
}
accept() {
    case $page in
        home)
            mode=$cursor
            case $mode in
                0) server=0; goto packages ;;
                1) goto server "$server" ;;
                2) goto files "$policy" ;;
                3) goto diagnostics ;;
                4) exit 0 ;;
            esac ;;
        server) server=$cursor; goto packages ;;
        packages) goto files "$policy" ;;
        files) policy=$cursor; goto review ;;
        diagnostics) goto home 3 ;;
        review) if ((cursor==0)); then start_demo; else goto home "$mode"; fi ;;
        done) if ((cursor==0)); then goto home "$mode"; else exit 0; fi ;;
    esac
}
while :; do
    draw
    while :; do
        timeout=1
        if [[ $page == running && $paused == 0 && $small == 0 ]]; then timeout=0.07; fi
        if IFS= read -rsn1 -t "$timeout" key; then
            if [[ $key == "$esc" ]]; then
                if IFS= read -rsn1 -t 0.06 prefix; then
                    key=ignore
                    if [[ $prefix == '[' || $prefix == O ]]; then
                        if IFS= read -rsn1 -t 0.06 arrow; then
                            case $arrow in A) key=k ;; B) key=j ;; C) key=next ;; D) key=back ;; esac
                        fi
                    fi
                fi
            fi
            break
        else
            rc=$?
            ((rc==1)) && exit 0
            key=ignore
            ((resize)) && break
            if [[ $timeout == 0.07 ]]; then
                ((progress+=1))
                ((progress>=100)) && goto done
                break
            fi
        fi
    done
    [[ $key == q || $key == Q || $key == $'\003' ]] && exit 0
    ((small)) && continue
    case $key in
        j|J) cursor=$(((cursor+1)%count)) ;;
        k|K) cursor=$(((cursor+count-1)%count)) ;;
        "$esc"|back|h) back ;;
        ''|next|l) accept ;;
        ' ')
            if [[ $page == packages ]]; then selected[cursor]=$((1-selected[cursor]))
            elif [[ $page == running ]]; then paused=$((1-paused)); fi ;;
    esac
done
