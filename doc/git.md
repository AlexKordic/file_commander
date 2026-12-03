# Git in File Commander

The macOS app has three faces in one window: **Files**, the **Editor** and **Git**. The Git view shows the repository of the folder you are in: its history, its changes, its branches, and everything you do with them. It runs the `git` program you have installed (2.39 or newer) and shows every command it ran in the command log, so nothing happens behind your back.

- [Open it](#open-it)
- [The window](#the-window)
- [Reading history](#reading-history)
- [Searching](#searching)
- [Staging and committing](#staging-and-committing)
- [Branches, remotes and sync](#branches-remotes-and-sync)
- [Stashes](#stashes)
- [Conflicts and the merge editor](#conflicts-and-the-merge-editor)
- [Editing history](#editing-history)
- [Undo](#undo)
- [Blame, file history and the tree at a commit](#blame-file-history-and-the-tree-at-a-commit)
- [Submodules, worktrees, LFS and patches](#submodules-worktrees-lfs-and-patches)
- [Branch workflows](#branch-workflows)
- [Custom commands and repository settings](#custom-commands-and-repository-settings)
- [Repositories on SSH hosts](#repositories-on-ssh-hosts)
- [From a terminal: fc git](#from-a-terminal-fc-git)
- [Keys](#keys)
- [What is kept where](#what-is-kept-where)
- [Limitations](#limitations)

## Open it

**Show Git** (`⇧F10` in the Commander preset, `⌃⌘G` in the Mac preset, or the Git segment of the switch in the toolbar) opens the repository of the focused pane's folder. The same key goes back to where you were. Each repository opens in a tab of its own; drag a tab onto another to put it there, and the order is kept for the next launch. **File › Open Repository…**, **Clone…** and **Create Repository…** are there too.

From a file pane, the context menu has **Show in Git**, **File History** and **Blame** for items inside a repository, and **Apply as Patch in Git** for `.patch` and `.diff` files. In the Editor, the **Git** menu has **Blame This File** (at the cursor's line), **History of This File**, **History of This Line** and **Changes in This File** for files you opened from File Commander; they are in the command palette too, under *Git:*. The cursor's line is read from the Editor's status bar, so History of This Line needs the position shown there.

## The window

From left to right: the **References** panel (branches, remotes, tags, stashes, submodules, worktrees), the **History** list with its search field, and the **detail** area, which shows the page of what is selected. The working tree is the first row of the history; its page, **Changes**, is where you stage and commit. Banners above say when something needs attention: an operation in progress, a detached HEAD, submodules not at their recorded commits. The status strip at the bottom shows the command running (with **Cancel**) or the last result (with **Undo**), and opens the **Command Log**.

Pages you open on purpose stay as tabs over the detail area: **Blame**, the **merge editor**, **Edit Staged Version**, and any file's diff you **Pin** (`⌥Return`, or the file's menu). Selecting another commit shows its page under **Selection**; the pinned pages keep their place and their work, and pinned files come back on launch.

## Reading history

Each commit shows the graph, its subject, the labels of the references that point at it, the author and the date; a stash shows as a small label on the commit it was made from. A merge is one row with a triangle: the commits it brought in are folded away until you unfold it (`→`, or its menu); **View › Unfold All Merges** keeps them all open. Select a commit to see its page: the message, the author, the parents, and its files, which unfold to their diffs. Small commits start unfolded. Select two commits to compare their trees (with **Swap**), or more to act on them together.

Diffs are unified, or side by side when the detail area is wide enough; **Unified or Side by Side** (`⌃D`, `⌃⌘D`) chooses, and Settings › Git sets the width for the automatic choice. Staging lines works in the unified view.

In an edited line, the characters that changed are marked more strongly than the line. Lines are paired by how much they have in common, so a reindented or lightly edited line shows as edited, and side by side puts it opposite its new version even when lines were added around it.

Diff text has syntax colors for C, C++, Objective-C, Swift, Rust, Go, Java, Kotlin, C#, Python, JavaScript, TypeScript, Lua, shell scripts, CMake, Makefiles, Dockerfiles, SQL, CSS, JSON, YAML, TOML, INI, Protobuf and Markdown, found by the file's name, its extension or its `#!` first line. The colors are those of the Editor's theme; when that theme is dark and the window light, or the other way round, Fresh's own light or dark theme is used instead. Settings › Git › Syntax colors in diffs turns them off.

**Settings › Git › Diff Rules** say which differences don't matter, per kind of file: changes in leading or trailing whitespace, in the amount of whitespace between words, in all whitespace, blank lines, line ends, comments, letter case, text that matches a pattern of yours (such as a version stamp), and whole lines that match one (such as `#include` lines). The first rule set whose files match applies; *All other files* comes last and ignores nothing until you say. Changes the rules call unimportant are drawn quieter, and **View › Ignore Unimportant Differences** (`⌃⇧U`, `⌃⌘U`) hides them. A file whose changes are all unimportant says so in its row. Staging always acts on the real change: a hunk with hidden lines stages them too, and its button says how many. Patterns are regular expressions; Settings shows what one matches on a line you type, and says when one doesn't work.

By default, long lines wrap in unified diffs and run on in side-by-side ones. Lines that run on scroll sideways: swipe sideways, turn the mouse wheel with Shift, drag the bar that appears at the bottom, or press `←` and `→` in a unified diff that has the keyboard. **View › Wrap Lines** switches wrapping on or off, and Settings › Git › Wrapping sets it back to Automatic. The line numbers stay in place while the text scrolls.

Binary files show a card for each side with **Open** and **Open With…**; pictures are compared side by side, by swiping, by blending, or by their difference.

## Searching

Type in the field above the History list (`F3` or `⌘F`). A word finds commits whose message has it; fields narrow further, and terms side by side must all hold:

| Query | Finds commits |
| --- | --- |
| `fix crash` | with both words in the message |
| `author:ana` | by an author whose name or email has *ana*; `author:me` is you |
| `path:src/**/*.cpp` | that change matching files (`*` in a folder, `**` across folders, `dir/` for everything below) |
| `file:app.cpp` | that change this file, following its renames |
| `file:app.cpp lines:120-180` | that change those lines |
| `text:kMaxLanes` | that add or remove that text |
| `regex:/TODO\(\w+\)/` | whose changed lines match the expression |
| `after:2026-10 before:2026-11-15` | made in that time; also `date:`, `today`, `yesterday`, `2w` |
| `on:release/2.1`, `range:main..feature` | reachable from a revision, or in a range |
| `is:merge`, `is:local`, `is:mine`, `-is:merge` | of a kind; `-` or `not` leaves them out |
| `(author:ana or author:ivo) subject:readme` | `or` and parentheses combine terms |

Matching ignores case unless you type a capital letter. A query that can't be read says where it stops making sense, and the list keeps the last good result. `Tab` completes field names and values, `↓` in the empty field shows recent and saved queries, and `Esc` clears the search with the selected commit still selected. With a `path:`, `file:`, `text:` or `regex:` term, commit pages show only the files that matched; **Show All Files** lifts that.

## Staging and committing

The Changes page lists **Working Directory**, **Untracked Files** and **Staged Files**. Each file unfolds to its diff; files start folded, and Settings › Git › Files of the Changes page start can unfold them all, or only when the page has a few small changes. A file you fold or unfold stays that way until it moves to another group. **Stage** and **Unstage** work on a file, a hunk (the buttons in the diff) or selected lines; `Space` stages or unstages the file under the cursor. While View › Ignore Whitespace is on, a diff isn't what Git would apply, so its hunks and lines can't be staged, unstaged, discarded, reverted or applied; their button switches Ignore Whitespace off. **Discard** and **Delete** ask first and keep a copy, so Undo can bring the text back. **Stage by Pattern…** (`+`) and **Unstage by Pattern…** (`-`) take a pattern such as `*.swift`. **Edit Staged Version** on a staged file edits what will be committed without touching the file on disk.

Write the message in the box at the top; the button commits (`⌘↩`). Its menu has **Amend**, **Commit Without Hooks** and **Amend Without Hooks**; **Commit with Options…** covers signing, a sign-off line, another author or date, an empty commit and pushing afterwards.

## Branches, remotes and sync

**Check Out…** picks a branch, tag or commit by name. **New Branch…** starts one at the selected commit or HEAD. Branch rows in the References panel have **Merge into…**, **Rebase … onto This…**, **Rename…**, **Delete…** and the upstream commands; tags and remotes have theirs. **Fetch**, **Pull** and **Push** are in the toolbar with the counts of commits to receive and send; hold `⌥` for their sheets. A push the remote refuses explains why and offers to pull first or to replace the remote branch safely (`--force-with-lease`).

Every sheet shows the git command it will run, and that line can be copied.

## Stashes

**Stash Changes** puts the uncommitted changes aside; stashes are listed in the References panel with **Apply**, **Pop**, **New Branch from Stash…** and **Drop…**.

## Conflicts and the merge editor

When a merge, rebase, cherry-pick or revert stops, a banner says what is going on in words ("Merging feature into main; 1 file in conflict") with **Continue**, **Skip** and **Abort**. Commands that would tangle it are disabled and say why. Conflicted files name the two sides by branch: **Take main's Version**, **Take feature's Version**, **Mark as Resolved**, **Open in Editor**, or **Resolve**, which opens the merge editor.

The merge editor shows each conflict with the current side on the left, the incoming side on the right and the result between them. **Take Left** (`⌥←`), **Take Right** (`⌥→`), **Take Both** (`⌥⇧→`), **Take Neither**, or type in the result; `⌥↓` and `⌥↑` move between conflicts, and **Base** shows the common ancestor. Changes that git merged by itself (made on one side only, or the same on both) are shown too, tinted with the side they came from, and the same buttons overrule them; **As Merged** goes back. **Save and Stage** writes the file and marks it resolved. Leaving the page keeps its work, also across a restart.

## Editing history

The commit menu in the History list has **Edit Message…**, **Edit Contents**, **Squash into Parent…**, **Move Up**, **Move Down** and **Drop…**, and with several commits selected **Squash**, **Fix Up** and **Drop**. **Rebase Interactively…** opens the planner: reorder the commits, mark each one keep, reword, edit, squash, fix up or drop, and pause between them. When the range has merge commits they are kept (git's `--rebase-merges`): the commits then keep their order and can be kept, reworded, edited or dropped. **Cherry-pick…**, **Revert…** and **Reset … to This Commit…** have sheets with their options; a hard reset keeps a copy of your changes first. From a commit's file or hunk you can revert or apply just that change to the working tree. Rewriting commits that a remote already has asks first.

## Undo

**Undo** (`⌘Z` in the Mac preset when no text field has the focus) takes back the last action: a commit (its changes come back staged and its message back to the box), a checkout, a reset, a discard, a stash, a branch deleted, a history edit. **Redo** does it again. **Recent Actions** in the command log lists what was done, with **Undo to Here**. Undo refuses when something else moved a branch since, and pushes are listed but not undone.

## Blame, file history and the tree at a commit

**File History** (`⌃⇧L`, `⌃⌘H`) lists the commits that changed a file; **History of These Lines** in a diff's context menu narrows it to the lines you selected. **Blame** (`⌃L`, `⌃⌘B`) shows each line of a file with the commit that last changed it, colored by age; `Return` goes to that commit, **Blame Before This Change** digs past it, and **‹ ›** go back and forward.

**All Files** on a commit page shows the whole tree as of that commit. Folders unfold one level at a time; **Find File…** finds a path by its letters. A file's menu opens that version, saves a copy, compares it with the working tree, or restores it.

## Submodules, worktrees, LFS and patches

**Submodules** are listed with their commit and marks (not initialized, at another commit than recorded, changed files, URL differs), with **Initialize**, **Update**, **Sync URL**, **Open** and **Remove…**; **Add Submodule…** is in the Repository menu. **Worktrees** are listed when there are more than one, with **New Worktree…**, **Open**, **Lock…**, **Unlock**, **Remove…** and **Prune**.

In a repository that uses **Git LFS**, files stored with it carry an *LFS* mark, and file menus have **Track with LFS…**, **Lock** and **Unlock**; **LFS Patterns…** and **Fetch LFS Files** are in the Repository menu. Without `git-lfs` installed a banner says so.

**Create Patch…** and **Copy as Patch** work on commits, a file of a commit, and the staged or unstaged changes. **Apply Patch…** takes a file or the clipboard, says whether it applies cleanly before changing anything, and applies it as commits, to the working tree, or staged.

## Branch workflows

**Set Up Branch Workflow…** sets up long-lived *main* and *develop* branches and prefixes for feature, bugfix, release, hotfix and support branches, with the same settings the `git-flow` extension uses. Then **Start…** begins a branch from the right base, **Publish** pushes it, **Finish…** merges it where the scheme says (and tags a release), each step optional and shown first, and **Rebase on Base** keeps it current.

## Custom commands and repository settings

**Repository › Custom Commands…** adds your own git commands, kept in `git_commands.json` in your profile. An argument list (never passed to a shell) can use placeholders filled from the selection, such as `{commit}`, `{branch}`, `{path}`, `{remote}`, and questions such as `{pick:branch}` or `{ask:Label}`. Commands appear in the palette as *Git: title* and in the context menus you choose.

**Repository Settings…** is a form over git's common settings (your name and email, signing, pull and push behavior, conflict style and more), showing for each value whether it comes from this repository, from you or from the system, with **Set** and **Unset**. It also holds link patterns, which turn text such as `#123` in commit messages into links.

## Repositories on SSH hosts

A pane on an SSH host (see [SSH locations](ssh.md)) opens in Git like a local folder. git runs on the host through the same connection the pane uses, so no new login happens, and the view reads the repository again every few seconds instead of watching it. `git` must be installed on the host; the tab says so when it isn't. History edits work there too: File Commander puts a small script in the repository's Git directory for the time of the edit. The host's own credentials (for a remote of the host's repository) can't be asked for from the Mac: a command that needs them fails with an explanation.

## From a terminal: fc git

The app bundle's `fc` program talks to File Commander:

```sh
fc git [path]                     # the Git view on the repository of path
fc git log guide/harbour.md        # a file's history
fc git log app.cpp:120-180         # the history of those lines
fc git blame app.cpp:40            # blame, at line 40
fc git search 'author:ana after:2w'
```

`fc git mergetool <base> <ours> <theirs> -o <merged>` opens the merge editor on those files and waits; it exits with 0 only when the result was saved with no conflict left. **Settings › Git › Use File Commander as Git's Merge Tool** sets `merge.tool` so that `git mergetool` uses it.

`fc git` talks to the running app, or starts it. To try it against a separate instance instead, set `FC_APP_ARGS`, for example `FC_APP_ARGS="--profile /tmp/try" fc git log app.cpp`: a new instance starts with those arguments.

## Keys

Git has its own keys, active while the Git view is shown; everything is in the palette (`F1` or `⇧⌘P`) and can be rebound there with `⌃K` or in Settings › Keys.

| Command | Commander preset | Mac preset |
| --- | --- | --- |
| Show Git, and back | `⇧F10` | `⌃⌘G` |
| References, History, Detail | `⌃1`, `⌃2`, `⌃3` | `⌘1`, `⌘2`, `⌘3` |
| Search commits | `F3` | `⌘F` |
| Go to HEAD, Working Tree | `⌃H`, `⌃0` | `⌘↑`, `⌘0` |
| Go to Reference… | `⌃G` | `⌘J` |
| Back, Forward | `⌃[`, `⌃]` | `⌘[`, `⌘]` |
| Parent, child, second parent | `⌥↓`, `⌥↑`, `⌥⇧↓` | the same |
| Stage or unstage | `Space` | `Space` |
| Stage, unstage by pattern | `+`, `-` | `+`, `-` |
| Stage all, unstage all | `⌃A`, `⌃⇧A` | `⇧⌘A`, `⇧⌘U` |
| Discard | `F8` | `⌘⌫` |
| Write the commit message | `⌃M` | `⌃⌘M` |
| Commit | `⌘↩` | `⌘↩` |
| Check Out…, New Branch… | `⌃⇧B`, `F7` | `⌘B`, `⇧⌘B` |
| Pull, Fetch, Push | `F5`, `⇧F5`, `F6` | `⌥⌘↓`, `⌥⇧⌘↓`, `⌥⌘↑` |
| Stash, pop the latest | `⌃S`, `⌃⇧S` | `⌥⌘S`, `⌥⇧⌘S` |
| Blame, File History | `⌃L`, `⌃⇧L` | `⌃⌘B`, `⌃⌘H` |
| Undo, Redo | `⌃Z`, `⌃⇧Z` | `⌘Z`, `⇧⌘Z` |
| Command Log | `⌃⇧E` | `⌥⇧⌘E` |
| Ignore whitespace, more and less context, whole file | `⌃⇧W`, `⌃=`, `⌃-`, `⌃\` | `⌃⌘W`, `⌃⌘=`, `⌃⌘-`, `⌃⌘\` |
| Ignore unimportant differences | `⌃⇧U` | `⌃⌘U` |
| Unified or side by side | `⌃D` | `⌃⌘D` |
| Pin a file as a page | `⌥Return` | `⌥Return` |
| Unfold, fold a merge | `→`, `←` | `→`, `←` |

## What is kept where

Settings › Git holds the app's Git preferences (which `git`, layout, diffs, safety). Your profile keeps, under `git/`: the open tabs (`tabs.json`), message drafts, recent and saved queries, merge editor work, link patterns, and per repository the undo list (`git/<id>/undo.json`). `git_commands.json` holds your custom commands. In the repositories themselves File Commander writes only references under `refs/file-commander/` (copies kept for undo) and the settings you change through its sheets.

## Limitations

- On SSH hosts, the host's credentials can't be asked for from the Mac: give the host an SSH key or a credential helper for its remotes.
- The Editor's Git menu knows only the files opened from File Commander, and follows the cursor's line, not a selection of several lines.
- Diffs are drawn by File Commander itself, not by Fresh: their syntax colors come from File Commander's own reading of each language, which is close to the Editor's but not the same, and HTML, XML, Ruby and PHP aren't colored yet.
- Bisect is shown when it is in progress, but not driven.
