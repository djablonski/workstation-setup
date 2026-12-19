# workstation-setup

Infrastructure as code for `hamburg`, a Fedora 45 KDE Plasma machine that dual-boots with Windows.

| Layer | Tool | Owns | Runs as | When |
|---|---|---|---|---|
| 1. Base install | Kickstart: `kickstart/` | Disks, bootloader, locale, user, minimal packages | root (Anaconda) | Once per reinstall |
| 2. System | Ansible: `ansible/` | Repos, RPMs, Flatpaks, services, groups, Homebrew prefix | root (`become`) | First boot, then anytime |
| 3. Home | chezmoi: `home/` | Dotfiles, Brewfile, Node via nvm, KDE settings | you | After first login, then anytime |

Each file has one owner. Ansible never writes into `~`. chezmoi never needs root.

The Makefile runs `sudo ansible-playbook` rather than `ansible-playbook -K`. `sudo` on this machine asks for a fingerprint before the password (authselect `with-fingerprint`), and Ansible's `-K` times out waiting for the password prompt. If you run Ansible by hand, use `sudo ansible-playbook site.yml` from `ansible/`.

## Day to day

```bash
make diff      # preview: ansible --check --diff + chezmoi diff
make apply     # converge both (sudo once: fingerprint or password)
make upgrade   # dnf + flatpak + brew upgrades
make drift     # what is installed or changed but not declared
make lint
```

When you install or change something by hand, declare it:

| What | Where |
|---|---|
| RPM, repo, Flatpak, service | `ansible/group_vars/all.yml` |
| Fast-moving CLI tool (newer than Fedora ships) | `home/private_dot_homebrew/Brewfile` |
| A dotfile | `chezmoi add ~/.foo` (writes into `home/`) |
| A KDE setting | `home/.chezmoidata/kde.yaml` |
| Node version | `home/.chezmoidata/toolchains.yaml` |
| Kernel setting (sysctl) | `sysctls` in `ansible/group_vars/all.yml` |
| Claude Code settings | `~/.claude/settings.json`; after changing it in Claude Code, run `chezmoi re-add` |
| Claude Code MCP server (user scope) | `home/.chezmoidata/claude.yaml` |
| Agent skills (`npx skills add …`) | `~/.agents/skills` and the links in `~/.claude/skills`; after installing or updating, `chezmoi add` / `chezmoi re-add` them |

### Homebrew

- Ansible creates `/home/linuxbrew/.linuxbrew` (which needs root), owned by you, and clones brew into it.
- chezmoi runs `brew bundle install --global` (Brewfile: `~/.homebrew/Brewfile`) whenever the Brewfile changes.
- `~/.bashrc.d/10-homebrew` puts brew's bin dirs before `/usr/bin`, so brew versions win.
- Upgrades are not part of `apply`; run `make upgrade`.
- `brew bundle cleanup --global` lists formulae that are not in the Brewfile. Add `--force` to remove them.

`/home/linuxbrew` lives on the kept btrfs `home` subvolume, so it survives a reinstall. The kickstart pins uid/gid 1000 so ownership still matches.

## Backup of `~`

```bash
make backup DEST=/run/media/$USER/<disk> DRY=1   # preview: sizes, repo lists, no writes
make backup DEST=/run/media/$USER/<disk>         # snapshot (uncompressed <date>-home.tar)
make backup DEST=... COMPRESS=gz                 # gzip (<date>-home.tar.gz); COMPRESS=bz2 for bzip2
make backup LIST=1 [DEPTH=3]                     # dry run: what would be backed up, per folder with sizes
make backup DEST=... EXCLUDE="~/hd-test ~/Music" # also leave these out (paths without spaces)
```

Called directly: `scripts/backup-home.sh -h`. `-z` compresses the archive with gzip, `-b` with bzip2. `-x PATH` (repeatable) leaves out a folder or file. `-n` is a dry run with totals, and `-l [-d DEPTH]` a dry run with the per-folder list; its full file list goes into `files.tsv` in a temporary meta folder (the script prints its path).

`scripts/backup-home.sh` writes `~` into the tarball `DEST/<date>-home.tar`, e.g. `2026-12-19-home.tar` (`.tar.gz` with `-z`, `.tar.bz2` with `-b`). Repo lists, the clone script and the filter rules go into `DEST/<date>-meta/`. rsync picks the files (dry run with the filter rules), tar archives them. Every snapshot is a full archive. If DEST already has a backup from today, the time is appended: `2026-12-19-1440-home.tar`, `2026-12-19-1440-meta/`.

Left out:

- **What workstation-setup provides:** everything `chezmoi managed` lists (dotfiles, Claude Code settings, agent skills), `~/.nvm`, the software the chezmoi scripts install (JetBrains Toolbox, the IDEs and the JetBrains daemon's program files, Claude Code, plus their launchers and menu entries), and `~/.config/chezmoi`. That last one matters: restoring chezmoi's state onto a fresh install would stop it from running the install scripts.
- **Caches:** the rules in `scripts/backup-home.rules`, and any directory with a `CACHEDIR.TAG` file. The Android SDK is left out as well, since Android Studio downloads it again.
- **Git repos with everything on a remote:** no uncommitted or untracked changes, no stash, and no commits or tags missing from the remote-tracking branches. Their folder is kept, but empty. `<date>-meta/repos-not-backed-up.tsv` lists them, and `<date>-meta/clone-repos.sh` clones them back. Their git-ignored files (`.env` and the like) are lost. The script warns about them, and `<date>-meta/ignored-files-not-backed-up.txt` lists them.

`<date>-meta/repos-backed-up.tsv` says why each remaining repo was backed up.

Restore: `tar -xpf DEST/<date>-home.tar* -C ~`, then `DEST/<date>-meta/clone-repos.sh`.

The backup is not encrypted, and it contains `~/.ssh`, `~/.gnupg`, `~/.aws` and the like. Use an encrypted disk (LUKS).

## Reinstall

1. Render the kickstart. This fills in the password hash, prompted via `mkpasswd`, and the repo URL (default: `origin`):
   ```bash
   make ks        # -> kickstart/build/fedora-kde.cfg (gitignored)
   ```
   The first-boot `ansible-pull` clones the repo without credentials, so the URL must be readable anonymously (public repo, or a token in the URL that you rotate afterwards).
2. Serve it (`cd kickstart/build && python3 -m http.server` on another machine) or put it on a USB stick.
3. Boot the Fedora 45 **Everything netinstall** ISO and add `inst.ks=http://<host>:8000/fedora-kde.cfg` to the kernel command line.
4. On first boot, `workstation-setup-firstboot.service` runs `ansible-pull` once. Check it with `journalctl -u workstation-setup-firstboot`. If it fails, it runs again on the next boot.
5. Log in, unlock 1Password, then:
   ```bash
   git clone <repo> ~/repos/workstation-setup
   chezmoi init --source ~/repos/workstation-setup --apply   # asks for name/email once
   ```
   This also installs the JetBrains Toolbox App and Claude Code. Both update themselves afterwards.
6. Checklist for what cannot be automated:
   - [ ] **JetBrains Toolbox** (it opens on its own after step 5; otherwise start it from the app menu): sign in to the JetBrains account, then install **GoLand**, **WebStorm** and **Android Studio**. In each IDE, sign in and turn on *Settings → Backup and Sync* to restore settings and plugins.
   - [ ] **Claude Code:** run `claude` and sign in.
   - [ ] Restore the home backup (see [Backup of `~`](#backup-of-)) for everything that is not in this repo.

### Disk safety (dual boot)

The default layout (`ks.layout=dualboot`) **never clears the disk**. `%pre` aborts unless `nvme0n1p1` is vfat, `p5` exists, and `p6` is btrfs with the label `fedora` and a `home` subvolume. It then:

- keeps `nvme0n1p1`, the EFI partition shared with Windows (not formatted)
- reformats `nvme0n1p5` as `/boot`
- keeps the `home` subvolume on `nvme0n1p6`, renames the old `root` subvolume to `root.old-<date>` and creates a new `root`

Windows (`p2`–`p4`, BitLocker) is not touched. Delete old roots later with `btrfs subvolume delete`.

### Test in a VM first

```bash
make vm    # virt-install, ks.layout=vm: wipes only the VM's disk
```

The VM layout shares everything with the real one except partitioning. It does not exercise the dual-boot partition reuse.

## Files

- `kickstart/fedora-kde.ks`: kickstart template with placeholders
- `kickstart/render.sh`: produces `kickstart/build/fedora-kde.cfg`
- `scripts/backup-home.sh`, `scripts/backup-home.rules`: home backup (see above)
- `ansible/`: `site.yml`, roles, `group_vars/all.yml` (desired state), `host_vars/hamburg.yml`
- `.chezmoiroot`: points chezmoi at `home/`
- `home/`: chezmoi source state

Not managed on purpose: SSH private keys (keep them in 1Password or a backup), `~/.profile` (bash reads `.bash_profile`), and app state such as browser profiles.
