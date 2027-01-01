# mbak

Back up individual local LLM model folders to an SMB share — one folder per model — then delete the local copy when you want the space back.

It streams files straight to the share with `rsync` (no local staging), checks the share copy before deleting anything, and skips models that are already backed up.

## Platform

Tested on **macOS** (stock bash 3.2, SMB share, `~/.omlx/models` and `~/.mtplx/models`).

The script is plain bash plus `rsync`, `find`, `stat`, and `shasum`, so it should mostly work on Linux or other Unix-like systems too — but that is **untested**. A few spots use macOS-isms (`stat -f`, `mount_smbfs`), so a couple of small tweaks may be needed. The model roots are not hardcoded: set `SRC_ROOTS` in `config` to wherever your model folders live.

## Setup

1. Copy the template and edit it for your setup:

   ```bash
   cp config.example config
   ```

   Set `NAS_HOST`, `NAS_SHARE`, `NAS_USER`, `DEST_ROOT`, and `SRC_ROOTS` to match your machine.

2. Mount the share, then run `mbak`. On macOS:

   ```bash
   ./mbak mount
   ```

   Or use Finder: `⌘K` → `smb://youruser@192.168.1.10/myshare`.

   On Linux or other systems, mount the share any way you like (e.g. `mount.cifs`) — `mbak` only needs the destination folder to be accessible.

## Everyday commands

```bash
./mbak list                       # local models and backup status
./mbak archived                   # what's on the share, including deleted-local models
./mbak backup 1,3                 # back up by list number, or by name / n / a
./mbak backup --only=n            # back up only models not already backed up
./mbak backup --prune-extras 1    # after verify, remove share-only stale files
./mbak auto                       # back up only not-yet-backed-up models, no prompts
./mbak auto --delete-after        # ...and delete each local copy once verified
./mbak verify                     # fast check: names + sizes
./mbak --verify=sha verify        # byte-level check (slower)
./mbak delete 1                   # delete a local copy after checking the share copy
./mbak keep 1                     # never delete this local copy — your call, not the script's
./mbak restore 1                  # restore by archived number, or by name
./mbak restore 1 ~/Desktop/test   # restore to a specific folder
```

### Numbers

- `backup`, `delete`, and `verify` use numbers from `./mbak list`.
- `restore` uses numbers from `./mbak archived`.
- Names work everywhere and don't depend on numbering — use a name when unsure.

Other useful ones:

```bash
./mbak doctor                    # config, share, local/archived counts
./mbak probe                      # reachability, shares, free space
./mbak test                       # 2 GB write/read speed probe
./mbak purge-cache                # remove regenerable ~/.omlx/cache
./mbak                            # interactive menu
```

## Status meanings

When the share is mounted, `list` compares against the share:

- `backed-up` — share copy matches (names + sizes, or bytes with `--verify=sha`)
- `needs sync` — share copy is missing files or differs
- `new` — not on the share

When the share is **not** mounted, `list` uses the last recorded fingerprint:

- `recorded` — a backup was recorded and local files still match it (unverified)
- `needs sync` — local files changed since the last recorded backup
- `new` — no recorded backup

## Deleting local copies

`delete` only removes the local copy. It checks the share copy first and refuses if:

- the model is in use (`LOADED`)
- the share copy is missing or doesn't match
- the share isn't mounted

For scripts, feed an explicit `y`:

```bash
printf 'y\n' | ./mbak delete example-model
```

## Configuration

`config` is local-only. `config.example` is the template. The main settings are:

- `NAS_HOST`, `NAS_SHARE`, `NAS_USER` — where backups go
- `DEST_ROOT` — folder inside the share (default: `modelbackups`)
- `SRC_ROOTS` — local model roots to scan
- `VERIFY` — `meta` (fast), `sha` (byte proof), or `off`
- `MIN_FREE_GB`, `RSYNC_TIMEOUT`, `MAX_TRIES`

Command-line flags override the config file.

## Files here

- `mbak` — the tool (bash 3.2 compatible)
- `config.example` — template; copy to `config` and edit
- `tests/run_tests.sh` — fake-share test harness: `./tests/run_tests.sh`
- `state/` — fingerprints and logs (gitignored)
