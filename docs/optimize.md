# Optimize

A list of maintenance jobs macOS does not run on its own. Each one repairs a specific
problem (stale DNS answers, a broken "Open With" menu, wrong previews…). None of them makes
a healthy Mac faster, and the screen says so: pick what matches the problem you see.

## Jobs — `Optimize/OptimizeTasks.swift`

| Job | What runs | Root | Ticked by default |
|---|---|---|---|
| **Flush DNS cache** | `dscacheutil -flushcache`, then `killall -HUP mDNSResponder` | yes | yes |
| **Rebuild app database** | `lsregister -gc`, then `lsregister -r -f -all local,system,user` | no | yes |
| **Clear Quick Look cache** | `qlmanage -r cache`, then `qlmanage -r` | no | yes |
| **Remove crash reports** | everything inside `~/Library/Logs/DiagnosticReports`, through `Remover` | no | yes |
| **Restart Finder and Dock** | `killall Finder`, `killall Dock` (macOS starts them again) | no | no |
| **Free inactive memory** | `purge` | yes | no |
| **Rebuild Spotlight index** | `mdutil -E /` | yes | no |
| **Delete local Time Machine snapshots** | `tmutil deletelocalsnapshots /` | yes | no |

Jobs that are ticked by default are quick and interrupt nothing. The others have a visible
cost (windows close, search is incomplete for hours, local restore points are lost), which is
shown in orange under the job and repeated in the confirmation dialog.

Every command is a fixed string with an absolute tool path. Nothing is built from user input,
file names or the environment, so there is nothing to inject into the root script.

## Running — `Optimize/OptimizeModel.swift`

1. Jobs that need no password run first, one after another, in list order. A tool that exits
   with a non-zero status marks its job as failed (the tool's error text is the tooltip).
2. Crash reports go through `Remover.remove`, so the safety guard and the *Move to Trash*
   setting apply as everywhere else. With Trash on, the space is freed when the Trash is emptied.
3. All ticked root jobs are joined into **one** script and run behind a single administrator
   prompt. Each job runs in its own subshell with its output discarded, followed by a line
   `healthymac-result <id> <exit status>`. So a failing job doesn't stop the next one, each job
   gets its own result, and a job's output cannot fake a result line. Cancelling the prompt
   marks all root jobs as failed; jobs from steps 1–2 have already run.

`OptimizeTasks.adminScript` and `parseAdminOutput` are pure and covered by tests, including
a run of the script shape (without root) on stand-in commands.

## Limits

- No job reports how much it "gained". Only crash reports have a measurable size, shown next
  to the job before running and as the result after.
- Deleting local snapshots removes all of them for the startup volume; there is no per-snapshot choice.
- `purge` and the Spotlight rebuild are kept for completeness. macOS manages memory and its
  index by itself; these help only in the specific cases described in the list.
