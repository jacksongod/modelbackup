# mbak — per-model backup of local LLM weights to the SMB share

Backs up individual model folders from `~/.omlx/models` and `~/.mtplx/models`
to an SMB share (set in `config`), one folder per model, then offers to delete
the local copy so the space comes back.

Written for macOS with an SMB share. No dependencies beyond what ships with
macOS (`rsync`, `find`, `stat`, `shasum`, `mount_smbfs`).

## Why it is shaped this way

| requirement | how it is met |
|---|---|
| use as little local disk as possible | nothing is ever staged locally: no tar, no `.zip`, no compression, no temp file. `rsync` streams the model straight onto the share and keeps its resume file **on the share**. Local disk used by a run: a few KB of index + log. |
| separate backup per model | each model folder maps 1:1 to `<share>/modelbackups/<tool>/<path>`, with its own manifest in `_meta/`. Back up, re-run, verify, restore or delete any one of them alone. |
| skip what is already backed up | a fingerprint (file count + per-file byte sizes) is compared against the copy on the share. Matching → shown as `backed-up` and **proposed for SKIP**. With the share unmounted, `list` falls back to the recorded fingerprint: `recorded` if the local files still match the last backup, `needs sync` if they have changed, `new` if there is no record. |
| pick models manually | interactive menu, or `./mbak backup 1,4`, `./mbak backup <name>`, `--only=n` (= only the ones not already backed up). Numbers are the rows of `./mbak list` and work in `backup` and `delete`; `restore` numbers come from `./mbak archived`, since its subject is what is on the share. Lists may be comma or space separated. |
| never delete a loaded model | `lsof` on the folder + a `ps` scan for the path/name + the MTPLX live-server marker. A loaded model is blocked from deletion, and it is right: deleting mmap'd weights frees **zero** bytes until the server exits. |
| don't delete against an unchecked backup | every delete re-checks the copy on the share in that same run, and refuses if it does not match. Default check is the fast one: file names + sizes (catches missing or resized files). `--verify=sha` raises it to sha256 over every file — ~20 min per 100 GB, and the only thing that catches a corrupt copy that kept its size. |

Compression is deliberately off: `.safetensors` weights are already quantised and
do not shrink, so zstd would only burn CPU and time.
Small-file overhead is not a problem either — model folders here are usually
a few dozen files, most of them multi-GB. The rsync path runs at whatever
the link allows; `./mbak test` measures what you actually get.

## First run

```
./mbak probe          # can we reach the NAS? which shares? free space?
./mbak test           # 2 GB write/read probe → real throughput, then it deletes the probe file
./mbak                # the menu: pick models, back up, offer delete
```

Mounting the share (once, then it stays):

* **A — Finder** `⌘K` → `smb://youruser@192.168.1.10/myshare`, tick
  *Remember this password in my keychain*. `mbak` detects the mounted volume.
* **B — `./mbak mount`** runs `sudo mount_smbfs` and *prompts* for the password,
  so it appears in no file, no shell history and no `ps` output.

## Commands

```
./mbak                        menu: list → select → back up → offer delete
./mbak list                   the models you still have locally (shows LOADED for in-use ones)
./mbak archived               everything sitting on the share — including models
                              you deleted locally, with the date each was backed up
./mbak probe                  reachability, share list, free space
./mbak mount                  mount the share (password prompted)
./mbak test                   2 GB speed probe against the share
./mbak backup <1,3|name|n|a>  back up; 'n' = everything not already backed up
./mbak verify [sha]           compare local files against the share (sha = bit-level)
./mbak delete <name|number>  delete local copies: re-checks the copy on the share
                              first (fast check; `--verify=sha` for byte proof),
                              then asks per model. `--yes` does not make it delete
                              by itself — it still asks.
./mbak restore <name|number> [dir]
                              copy a backup back down (default ~/mbak-restored/…).
                              Works even for models you deleted locally — that is
                              what ./mbak archived is for.
./mbak purge-cache            drop the regenerable ~/.omlx/cache
```

Flags: `--dry-run` `--delete-after` `--quick` `--only=<a,b>` `--yes` `--offline`
`--force` `--verify=sha|meta|off` `--host=` `--share=` `--dest=` `--no-color`

Deleting in a script needs an explicit `y` on purpose:
`printf 'y\n' | ./mbak delete example-model`

## What ends up on the share

```
myshare/modelbackups/
  <tool>/<namespace>/<example-model>/    files, mirrored
  <tool>/<example-model>/                files, mirrored
  _meta/<model>.manifest                        size, file count, checksums, date
  _meta/history.log                             append-only history
```

Excluded: `.cache/` (HuggingFace download bookkeeping), `.DS_Store`, `._*`.
Everything else — including `config.json`, tokenizer files,
`model.safetensors.index.json`, `chat_template.jinja`, `mtplx_runtime.json`,
`.mtplx-source.json` — is copied, because a model missing those will not reload.
`~/.omlx/cache` (runtime scratch) is **not** a backup target.

## Deleting local copies

`mbak` offers it after each verified backup (`--delete-after`), and
`./mbak delete <name>` does it on its own. It refuses when:

* the model is in use (`LOADED`) — quitting MTPLX/oMLX first is required;
* the copy on the share is missing, short, or byte-different (sha256 proof,
  unless --quick); the share is not mounted, so nothing can be checked;
* a running process would still hold the files afterwards.

It also re-checks `df` afterwards, because a "deleted" file that a process still
holds open has not actually freed anything.

## Notes for this network

* A 1 GbE link tops out near 110–125 MB/s; `./mbak test` measures what you actually get.
* If the server writes to a fast cache tier first and moves data later, the
  write target is fast — the link is the limit.
* The share is a plain SMB3 share: leave "hide unreadable/Apple protocol" alone,
  and don't enable SMB encryption on it (it would cost roughly a third of the
  link on this CPU/thread count for no benefit on a LAN).
* Interrupted transfers resume: re-running `./mbak` re-detects a `partial` model
  and continues the big files instead of restarting them.
* If a copy ever looks wrong: `./mbak verify sha` does bit-level proof of every
  file, and the MTPLX models carry their upstream `sha256` in
  `.mtplx-source.json` if you ever want a third opinion.

## Single-copy warning

`example-model` may be re-downloadable from its upstream source, but only
slowly. Once a local copy is deleted, the share copy is the only other one.
Keep at least one third copy (another share, a disk, or B2/Backblaze via a
second tool) of anything you would hate to re-download.

## Files here

* `mbak` — the tool (bash 3.2 compatible)
* `config.example` — template for host / share / user / paths / verify mode / excludes. Copy to `config` and edit; `config` itself is local-only.
* `state/` — a few KB of per-model fingerprints, `run.log`, `last-transfer.log`
