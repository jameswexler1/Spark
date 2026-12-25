# Spark's Auto-Rice Bootstrapping Scripts (SPARK)

## Installation:

On an Arch-based distribution as root, run the following:

```
curl -LO larbs.xyz/larbs.sh
sh larbs.sh
```

That's it.

## What is SPARK?

SPARK is a script that autoinstalls and autoconfigures a fully-functioning
and minimal terminal-and-vim-based Arch Linux environment.

SPARK can be run on a fresh install of Arch or Artix Linux, and provides you
with a fully configured diving-board for work or more customization.

## Customization

By default, SPARK uses the programs [here in progs.csv](static/progs.csv) and installs
[my dotfiles repo (voidrice) here](https://github.com/lukesmithxyz/voidrice),
but you can easily change this by either modifying the default variables at the
beginning of the script or giving the script one of these options:

- `-r`: custom dotfiles repository (URL)
- `-p`: custom programs list/dependencies (local file or URL)
- `-a`: a custom AUR helper (must be able to install with `-S` unless you
  change the relevant line in the script

### The `progs.csv` list

Both installers use [one shared list](static/progs.csv) for Arch and Artix.
Keep the display server and its XLibre input driver out of the CSV. Spark
selects those packages separately.

| Display server | System | Packages | Source |
| --- | --- | --- | --- |
| Xorg | Arch or Artix | `xorg-server` | System repositories |
| XLibre | Arch | `xlibre-xserver`, `xlibre-input-libinput` | AUR |
| XLibre | Artix | `xlibre-xserver`, `xlibre-xf86-input-libinput` | System repositories |

Spark v2 defaults to the installed server during updates. Use `--xserver xorg`
or `--xserver xlibre` to choose explicitly. The dry run shows the selected
packages and source.

SPARK will parse the given programs list and install all given programs. Note
that the programs file must be a three column `.csv`.

The first column is a "tag" that determines how the program is installed, ""
(blank) for the main repository, `A` for via the AUR or `G` if the program is a
Git repository with a Makefile.

The second column is the name of the program in the repository, or the link to
the git repository, and the third column is a description (should be a verb
phrase) that describes the program. During installation, SPARK will print out
this information in a grammatical sentence. It also doubles as documentation
for people who read the CSV and want to install my dotfiles manually.

Depending on your own build, you may want to tactically order the programs in
your programs file. The original spark.sh processes entries from top to bottom.

If you include commas in your program descriptions, be sure to include double
quotes around the whole description to ensure correct parsing.

### Git builds in Spark v2

Add one G row per project to `static/progs.csv`.

```csv
G,https://github.com/jameswexler1/browserpick.git,"opens a keyboard-driven X11 browser selector."
```

Spark v2 installs package dependencies first, then builds the G rows in order.
Use trusted HTTPS GitHub repositories with unique project names, even across
owners. The installer uses the default branch and replaces the checkout at
`~/.local/src/PROJECT`. Removing a row stops future builds and leaves existing
files in place. Run `--dry-run` to see the published build list.

The target user runs `make` and `make install` with a temporary `DESTDIR`,
`PREFIX=/usr/local` and `MANPREFIX=/usr/local/share/man` for installation.
Each project must stage at least one executable directly in `bin/` and may
include data under `share/`. Use regular nonempty files with simple filenames.
Links, special files, output outside those directories and duplicate install
paths across projects are rejected. The st terminfo entries stay user-local.
Staging does not sandbox a Makefile. It has access to the target account and
the resulting programs are installed system-wide.

One previous version is kept in `~/.local/src/.spark-previous/PROJECT/source`
and `/var/lib/spark/previous/PROJECT/`. Publish the updated v2 installer before
adding new G rows to a live manifest. Older copies only accept four repositories.

### The original script

The script is extensively divided into functions for easier readability and
trouble-shooting. Most everything should be self-explanatory.

The main work is done by the `installationloop` function, which iterates
through the programs file and determines based on the tag of each program,
which commands to run to install it. You can easily add new methods of
installations and tags as well.

Note that programs from the AUR can only be built by a non-root user. What
SPARK does to bypass this by default is to temporarily allow the newly created
user to use `sudo` without a password (so the user won't be prompted for a
password multiple times in installation). This is done ad-hocly, but
effectively with the `newperms` function. At the end of installation,
`newperms` removes those settings, giving the user the ability to run only
several basic sudo commands without a password (`shutdown`, `reboot`,
`pacman -Syu`).
