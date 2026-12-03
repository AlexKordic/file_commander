# Spec: the Git view

File Commander gets a third face. Next to **Files** (the panes) and **Editor** (Fresh), the main window gains **Git**: a complete Git client for the repository you are standing in. The switch in the toolbar becomes **Files | Editor | Git**.

This document says what the Git view does and how it fits into File Commander. It is a specification, not a plan: it fixes behavior, names, rules and boundaries. The order of building is in [Milestones](#26-milestones); the step-by-step plan for each milestone is written when that milestone starts.

Status: draft of 2026-11-24, nothing built. Decisions that need the owner's word are collected in [section 2](#2-decisions); each has a recommended answer that the rest of the text assumes.

- [1. Goal, scope and principles](#1-goal-scope-and-principles)
- [2. Decisions](#2-decisions)
- [3. The Git view in the window](#3-the-git-view-in-the-window)
- [4. Repositories](#4-repositories)
- [5. History](#5-history)
- [6. The commit page](#6-the-commit-page)
- [7. Changes](#7-changes)
- [8. Diffs](#8-diffs)
- [9. References: branches, remotes, tags](#9-references-branches-remotes-tags)
- [10. Sync: fetch, pull, push](#10-sync-fetch-pull-push)
- [11. Stashes](#11-stashes)
- [12. Editing history](#12-editing-history)
- [13. Operations in progress and conflicts](#13-operations-in-progress-and-conflicts)
- [14. Search](#14-search)
- [15. File history, blame and the tree at a commit](#15-file-history-blame-and-the-tree-at-a-commit)
- [16. Submodules, worktrees, LFS, patches, workflows](#16-submodules-worktrees-lfs-patches-workflows)
- [17. Commands, keys, menus](#17-commands-keys-menus)
- [18. Command log and status](#18-command-log-and-status)
- [19. Credentials, SSH and signing](#19-credentials-ssh-and-signing)
- [20. Architecture](#20-architecture)
- [21. Settings](#21-settings)
- [22. Theme elements](#22-theme-elements)
- [23. Safety](#23-safety)
- [24. Performance](#24-performance)
- [25. Testing and explainers](#25-testing-and-explainers)
- [26. Milestones](#26-milestones)
- [Appendix A: what we looked at](#appendix-a-what-we-looked-at)
- [Appendix B: the git commands behind each action](#appendix-b-the-git-commands-behind-each-action)

## 1. Goal, scope and principles

### 1.1 Goal

A person who lives in File Commander should not need another Git program or a terminal for everyday work: see what changed, commit exactly the right lines, move between branches, sync with remotes, read history, find out why a line is the way it is, resolve conflicts, and tidy up commits before publishing them.

### 1.2 Where the ideas came from, and what we take from there

We studied Sublime Merge (build 2132) as a well-regarded Git client: its menus, commands, keys, preferences, search help, changelog and documentation. [Appendix A](#appendix-a-what-we-looked-at) is the full inventory.

We take the *list of things a Git client should be able to do*, and nothing else. In particular:

- No code, no resources, no file formats, no settings files, no command names, no query syntax and no wording of that product are used. Names, layout, keys and language here are ours and follow File Commander's existing conventions.
- Nothing in File Commander reads, launches or talks to that product, and nothing is compatible with its packages, themes or key maps on purpose.
- Where we do a thing differently (one window, sheets instead of palette prompts for options, our own query language, a real undo list, snapshots before destructive commands, repositories on SSH hosts), we do it because it fits File Commander, not to be different.

After this document is accepted, the reference product is left behind: design questions are answered from this text and from how Git itself behaves.

### 1.3 Principles

1. **It is Git, not a model of Git.** Every action is one or a few commands of the user's own `git` program, shown on request before they run and logged after ([section 18](#18-command-log-and-status)). The user's configuration, hooks, credential helpers, signing set-up, filters and aliases apply because Git applies them.
2. **Native lists, Fresh for file text.** Lists, trees, the graph, toolbars, sheets, menus and the commit message box are native Mac controls like the rest of the app. Every surface that shows the text of a file (the diffs that unfold under file rows, a file at a revision, blame, the columns of the merge editor) is Fresh's, so it has Fresh's syntax colors, diff colors and fonts. There is no terminal interface for the Git view: the FTXUI interface does not get one, and Fresh's own terminal-drawn panels are not used for it.
3. **Keyboard first, like the panes.** Everything is a command with an ID, a place in the menus, an entry in the palette and a rebindable key. Arrow keys, `Tab` between areas, `Space` and `Return` on the thing under the cursor.
4. **It knows where you are.** The Git view opens the repository of the focused pane's folder. A file in a diff opens in the Editor at that line; a folder opens in a pane. The three faces are one program.
5. **Safe by default.** Nothing that loses work happens without saying what will be lost, and what can be kept for undo is kept ([section 23](#23-safety)).
6. **Never in the way.** The window never waits for Git. Lists show what is known and fill in; long commands have progress and Cancel ([section 24](#24-performance)).
7. **Local and SSH alike, eventually.** File Commander browses SSH hosts and Fresh edits there. The Git view is designed so that a repository on an SSH host works by running `git` on that host; it is delivered after the local case ([D3](#2-decisions)).

### 1.4 In scope

Everything in sections 3 to 19: repositories and tabs, the History graph, commit pages, the Changes page with file, hunk and line staging, committing, diffs including images, branches, remotes, tags, fetch, pull, push, stashes, history editing with undo, operations in progress and a three-way merge editor, search, file and line history, blame, the tree at a commit, submodules, worktrees, LFS, patches, branch workflows, custom commands, credentials and signing.

### 1.5 Not in scope

- **Hosting services.** Pull requests, issues, reviews, CI status, avatars from a service. Only **Open in Browser** for a remote.
- **A Git implementation.** We do not read or write Git's object store, index or references ourselves ([D1](#2-decisions)).
- **Other version control systems.**
- **The terminal interface.** `fc` (FTXUI) gains no Git view; Lua scripts get the Git commands only when scripts can drive the app's window at all.
- **Several windows.** One main window, repository tabs inside the Git view.
- **Bisect, the reflog as a browsable list, notes, `git replace`, sparse-checkout editing, a repository-wide content grep.** Good later additions; none is needed for the goal. The reflog's main use, getting back what you lost, is covered by Undo.
- **Git status in the file panes** (marks on changed files, a branch name in the path bar). Wanted, and the engine in [section 20](#20-architecture) is built so the panes can ask it, but it is a Files feature with its own design.

### 1.6 Words used here

| Word | Meaning |
| --- | --- |
| **Git view**, **Git mode** | The third face of the main window. |
| **Repository tab** | One open repository inside the Git view. |
| **References panel** | The left list: branches, remotes, tags, stashes, submodules, worktrees. |
| **History list** | The middle list: the working tree row and the commits with their graph. |
| **Detail area** | The right part: the Changes page, a Commit page, a comparison, a stash, blame, the merge editor. |
| **Changes page** | The page for the working tree: the commit message box, the author and the Commit button, then the groups Working Directory, Untracked Files and Staged Files. |
| **Composer** | The commit message box together with the author line and the Commit button. |
| **Text surface** | Fresh's text in the Git view, in one of two forms. An **inline editor** is read-only and unfolds under a file row; it is a picture of what Fresh drew until it has the focus, then a live Fresh editor. A **text area** is the live Fresh editor filling a pinned page. |
| **Engine** | The part of File Commander's core that runs Git and holds the repository model. |
| **Command log** | The record of Git commands File Commander ran. |
| **Snapshot** | A copy of uncommitted work, stored as Git objects, taken before a destructive command. |
| **Sheet**, **palette**, **job**, **Activity**, **error lines**, **explainer**, **profile** | As everywhere else in File Commander ([the macOS app](../macos_app.md)). |

## 2. Decisions

Each decision has a recommended answer; the document is written as if all were accepted. Changing one changes the sections named with it.

| | Question | Recommended | Why, and what else was considered |
| --- | --- | --- | --- |
| **D1** | How do we talk to Git? | Run the user's `git` program (2.39 or newer), parsing its machine-readable output. | Hooks, filters, LFS, credential helpers, signing, partial clones, new storage formats and every configuration key work because Git does them. It also makes "show the command" true, and the same engine works on an SSH host by running `git` there. A library (libgit2) would be faster for some reads but does none of those things and trails Git's features; bundling our own Git can be added later without changing the design. Affects [20.1](#201-the-git-program), [Appendix B](#appendix-b-the-git-commands-behind-each-action). |
| **D2** | What draws text? | Fresh, for all file text, through a second Fresh session that belongs to the Git view and a File Commander plugin. Diffs in lists are read-only **inline editors**: the one with the focus is a live Fresh editor, the others are pictures of what Fresh drew. Pinned pages (blame, a file at a revision, the merge editor) are the same live editor filling the page. The commit message is a native text box. | This is "reuse our editor": Fresh's syntax colors, diff grammar, side-by-side composite view, overlays, gutters and folds. A separate session keeps the user's editing session (tabs, unsaved text) untouched, because one Fresh session shows one scene and every client of it sees the same thing. The same fact is why, of several unfolded files, one is live and the rest are pictures ([20.4](#204-text-surfaces)). Native text views for diffs would mean writing a second editor. Fresh's existing Git panels (Review Diff, Git Log, Blame, Merge) are drawn in cells inside Fresh, which is the terminal look we don't want; we reuse their primitives, not their panels. Affects [20.4](#204-text-surfaces), [20.5](#205-additions-to-the-fresh-fork). |
| **D3** | Repositories on SSH hosts? | Designed in from the start, delivered last (M7). `git` runs on the host over the SSH connection File Commander already keeps. | It is what makes this Git view File Commander's own. It is last because the remote helper today only does file operations and SSH tabs are polled, not watched; both need work that the local case doesn't. Until then the Git view explains itself in an SSH tab. Affects [20.6](#206-repositories-on-ssh-hosts). |
| **D4** | Where does the logic live? | In the C++ core, as a new library in the engine bundle, behind the `fc_engine` facade; Swift holds views and view models only. | It matches the architecture (one model, a thin front end), it puts the logic under the existing C++ test lanes and sanitizers, it can use the SSH transport, and a future Linux front end gets it for free. An all-Swift engine would be quicker to start and harder to keep. Affects [20.2](#202-parts) and [20.3](#203-the-engine). |
| **D5** | One file's diff at a time, or files that unfold in one scroll? | **Decided by the owner on 2026-11-24: files unfold in place.** A page is one scroll; every file is a row in a folding group, and unfolding a row shows its diff under it in a read-only Fresh editor. Several can be open at once. | It reads like a review: the message, then everything that will go into the commit, without leaving the page. The earlier draft showed one file at a time in a single text area. A Fresh session shows one buffer at a time, so only the editor with the focus is live and the others are frozen pictures of it (the owner's proposal, the same day). That asks no new rendering of Fresh; its cost is the care needed to swap a picture for the live editor without anything moving. Affects [3.2](#32-layout), [7](#7-changes), [6.3](#63-files), [20.4](#204-text-surfaces). |
| **D6** | Are Git commands file jobs? | No. Each repository has its own queue; Activity lists running Git commands under their own heading. | The file job queue is serial and a paused job holds it. A fetch must not wait for a copy. Affects [18.1](#181-status). |
| **D7** | May File Commander write references into the user's repositories? | Yes, only under `refs/file-commander/`, for snapshots and undo. | Objects need a reference to survive garbage collection, and undo must not depend on the reflog. Git never pushes or fetches that namespace by default. The alternative, no snapshots, makes Discard irreversible. Affects [12.6](#126-undo-and-redo), [23](#23-safety). |
| **D8** | Which keys? | The table in [17.2](#172-keys): function keys keep their Files meaning by analogy (`F3` find, `F4` edit, `F7` new, `F8` delete), `Space` stages as it marks, `⇧F10` and `⌃⌘G` switch to Git. | A proposal to be tried by hand; all of it is rebindable. |
| **D9** | How far do we trust a repository's own configuration? | As far as `git` does. No extra sandbox, no "restricted mode". | A repository's configuration can name programs Git will run (a file-system monitor, filters, hooks). Git guards against repositories owned by someone else, and we surface that. A stricter mode (reads with those features off until the user trusts the repository) is possible later; it costs speed in large repositories and a prompt on every first open. Affects [23](#23-safety), [4.5](#45-trust-and-unusual-repositories). |
| **D10** | Which front ends get it? | The macOS app only. | The goal is three faces of the Mac window. The terminal interface stays a file manager. The engine has no Mac-only code apart from watching, so a later native Linux front end can use it. |
| **D11** | Branch workflows (the git-flow scheme)? | Built natively, in the last milestone, compatible with the extension's configuration keys. | It is in the inventory, few people use it, and custom commands cover lighter conventions. Dropping it costs nothing elsewhere. Affects [16.5](#165-branch-workflows). |
| **D12** | Hosting services (pull requests and the like)? | Out. | A different product; the Git view must be complete without any account. |

Smaller choices that were made while writing, listed so they can be challenged: sheets rather than palette prompts for commands with options ([17.1](#171-commands-and-the-palette)); the commit message as a native text box rather than a Fresh pane ([7.5](#75-the-commit-message-box)); a Commit button with four forms that run at once, the rarer options in a sheet ([7.6](#76-the-commit-button)); a Conflicts group ahead of the three file groups; small commits unfolded by default ([6.3](#63-files)); our own query language ([14.1](#141-the-query-language)); folded merges by default ([5.3](#53-folded-merges)); gaps between hunks that open on a click instead of dragging hunk edges ([8.2](#82-context)); no terminal and no external editor hand-off; staging by `Space`.

## 3. The Git view in the window

### 3.1 The mode switch and toolbar

The main window has one content area with three faces. The toolbar's switch, today **Files | Editor**, becomes **Files | Editor | Git**.

- **Switching** is instant and loses nothing: each face keeps its state while another is shown (pane positions, the editor's tabs and unsaved text, the Git view's tabs, selection and scroll positions). The app starts with the face it had when it quit.
- **Keys**: `show_git` (`⇧F10` in the Commander preset, `⌃⌘G` in the Mac preset) shows Git; pressed in Git it returns to the face you came from. `F10` keeps toggling Files and Editor, and in Git it goes to the Editor. **View › Files**, **Editor**, **Git** do the same.
- **Focus** lands where it was when you left the Git view; the first time, on the History list.

What the rest of the window does while Git is shown follows what the Editor already does:

| Part | In Git mode |
| --- | --- |
| Title | *repository — branch*, with `↑` `↓` counts; the subtitle is the repository's path. |
| Toolbar | The mode switch, Activity and Errors stay. Copy, Move, New Folder, Delete and Find leave; in their place: the **branch button** (the current branch; a click opens the Check Out picker), **Fetch**, **Pull**, **Push** (each with an arrow for its sheet, and badges for the counts), **Stash**, the **search field**, and a **More** menu (the Repository menu's most used commands). The command palette and Help stay. |
| App sidebar (bookmarks, servers, locations) | Folds away, as for the Editor. The References panel takes its place at the left. The sidebar toggle shows and hides the References panel. |
| Error lines, job bar | Stay at the bottom, under the Git view's own status strip, so a copy's progress stays in view. |
| Menu bar | Git's menus ([17.3](#173-menus)). |
| Palette | Global and Git commands ([17.1](#171-commands-and-the-palette)). |
| Sheets | One at a time for the window, as now; a Git sheet and a file-operation sheet never overlap. A command that needs a sheet while one is up is refused, as today. |

### 3.2 Layout

```text
+-------------------------------------------------------------------------------------+
| ● ● ●  file_commander — master ↑2   [Files|Editor|Git]   master▾  ⟳ ↓ ↑2   ⌕ search |
+-------------------------------------------------------------------------------------+
| [ file_commander • ][ editor-fresh ][ + ]                          repository tabs  |
+----------------+-----------------------------+--------------------------------------+
| filter         | ○ Working tree   3 changes  | +----------------------------------+ |
| ▾ BRANCHES  4  | ● fix(macos): keep… [master]| | fix(panes): watch recursively    | |
|   • master ↑2  | ● feat(files): create and … | |                                  | |
|     macos_app  | ● feat(editor): pin… [o/m]  | +----------------------------------+ |
| ▸ REMOTES   2  | ●─╮ Merge remote-tracking…  | Ana Kovač <ana@…>    [ Commit 1 ▾ ]  |
| ▸ TAGS     12  | │ ● deps: pin Fresh from …  | ▾ Working Directory 1                |
| ▸ STASHES   1  | ● │ fix(tutorial): preserve |   ▾ M pane_model.cpp  Discard  Stage |
|                | ●─╯ feat(tutorial): record… |     181   - auto w = make_watcher(); |
|                |                             |       181 + auto w = make_watcher(r);|
|                |                             | ▾ Untracked Files 1                  |
|                |                             |   ▸ ? notes.txt        Delete  Stage |
|                |                             | ▾ Staged Files 1                     |
|                |                             |   ▸ M app_model.cpp         Unstage  |
+----------------+-----------------------------+--------------------------------------+
| Pushing master to origin   ██████░░░  writing objects 62 %                [Cancel]  |
| ! error lines · job bar                                                             |
+-------------------------------------------------------------------------------------+
```

Three areas, left to right: the **References panel**, the **History list**, the **detail area**. `Tab` moves between them.

- **Columns** (`git.layout`): *three* as drawn; *two*, with the References panel above the History list in one column; *one*, where the areas replace each other as you go in and `Esc` goes back out. *Auto* picks by the window's width (three from 1 300 points, two from 900, else one). Dividers can be dragged; widths are remembered per layout.
- **The detail area** shows one **page** at a time. The page that follows the selection: the [Changes page](#7-changes) for the working tree row, a [Commit page](#6-the-commit-page) for a commit, a comparison for two commits, a stash's page. And pages opened on purpose, which stay until closed ([pinned pages](#64-pinned-pages)): [blame](#152-blame), a [file at a revision](#153-the-tree-at-a-commit), the [merge editor](#133-the-merge-editor), a branch comparison.
- **A page is one scroll, top to bottom.** The Changes page, as drawn: first the **commit message box**, a multi-line text box; under it one line with the **author** at the left and the **Commit button** at the right; then the folding groups **Working Directory**, **Untracked Files** and **Staged Files**, in that order ([section 7](#7-changes)). A Commit page has the commit's header where the message box is, then the commit's files.
- **Files unfold in place.** Every file is a row in its group. Unfolding a row shows that file's diff right under it, in a **read-only Fresh editor** as tall as its text. Any number of rows can be unfolded at once, and the page scrolls through all of them; the row of the file being read stays pinned at the top while its diff passes under it. An unfolded editor is a still picture of what Fresh drew until it gets the focus; the one that has the focus is the live editor ([20.4](#204-text-surfaces)).
- **Open in Editor** (`F4`) with the cursor in an unfolded file opens that file in the Editor, on the same line.
- **Pages that are one document** (blame, a file at a revision, the merge editor, a pinned file) fill the detail area with a live Fresh pane instead, called a **text area** ([20.4](#204-text-surfaces)). **Zoom** lets a text area fill the whole Git view; `Esc` unzooms.

### 3.3 Going to Files and the Editor

- **Open in Editor** on any file opens the working-tree file in the Editor at the line under the cursor and switches to the Editor. On a file of an old commit it opens the working-tree file when the path still exists; **Open This Version** shows the old contents, read-only, inside the Git view instead.
- **Show in Files** switches to Files with the file selected in the focused pane; **Show in Left Pane** and **Show in Right Pane** choose the pane. On the repository, a submodule or a worktree it opens that folder.
- **Edit Ignore File** and **Edit Attributes File** open `.gitignore` and `.gitattributes` of the repository in the Editor, creating them when missing. **Ignore…** on an untracked file offers the file, its extension, or its folder as the pattern, and which ignore file to write it to (the repository's, the folder's, or the private `info/exclude`), and adds the line.
- **From Files**: **Show in Git**, **File History**, **Blame**, **Apply as Patch in Git**, in the context menu and the palette, for items inside a repository.
- **From the Editor**: **Git: Blame This File**, **Git: History of This File**, **Git: History of Selected Lines**, **Git: Changes in This File**, in Fresh's palette and context menu. File Commander's Fresh plugin adds them; they switch to Git on the right page.
- There is no "open in a terminal": the Git view has no terminal, and the log's **Copy Command** covers the need.

### 3.4 What is remembered

Across launches: the open repository tabs and their order, the active tab, the closed-tab list, recent repositories, the layout and divider positions, and per repository what [section 21](#21-settings) lists (selection, scroll position, open folders, folded groups and unfolded files, hidden references, the message draft). A page that was opened on purpose (blame, a file at a revision) is restored; an unsaved merge editor is restored with its text, because losing a half-done resolution is losing work.

### 3.5 Banners

Banners sit between the repository tabs and the three areas. At most two show; more fold into a count.

| Banner | When | Offers |
| --- | --- | --- |
| **Operation in progress** | A merge, rebase, cherry-pick, revert or patch series has stopped | [Section 13.1](#131-the-operation-banner) |
| **Editing a commit** | During *Edit Contents* | **Save Changes**, **Cancel Editing** |
| **Detached HEAD** | HEAD is not on a branch | What that means in one line; **New Branch Here…**, **Check Out…**. If commits made here are on no branch, it says how many and that they will be hard to find after a checkout. |
| **Diverged from upstream** | The branch is both ahead and behind | [Section 10.4](#104-when-local-and-upstream-have-diverged) |
| **Upstream gone** | The current branch's upstream was deleted | **Remove Upstream**, **Push as New Branch…**, **Delete Branch…** |
| **Not trusted**, **LFS missing**, **Submodules out of date**, **Slow status** | See [4.5](#45-trust-and-unusual-repositories), [16.3](#163-lfs), [16.1](#161-submodules), [4.3](#43-keeping-up-with-changes) | |
| **Repository on a server, limited** | Until M7, for a folder in an SSH tab | Explains that the Git view works on local repositories for now |

Banners of the informative kind can be dismissed and stay dismissed for that state.

## 4. Repositories

### 4.1 Which repository the Git view shows

File Commander knows where you are: the focused pane's folder. The Git view uses it.

- **Switching to Git from Files** opens the repository that contains the focused pane's folder, in a tab, or activates its tab if it is already open. A folder inside a submodule or a linked worktree opens that submodule or worktree, not its parent.
- If the folder is in no repository, the Git view shows the tab it showed last. If there is none, it shows the start page (below).
- **Switching to Git from the Editor** does the same with the folder of the editor's active file.
- `git.follow_pane` (on by default) turns this off; the Git view then always returns to its last tab.
- **Show in Git** (context menu of a folder or file in a pane, and the palette) opens the repository of that item and, for a file, selects it on the Changes page if it has changes, otherwise opens its history.

**The start page** appears when no repository is open: **Open Repository…**, **Clone…**, **Create Repository in *focused folder***, and the recent repositories with their path and current branch; an entry whose folder is gone is dimmed with **Remove**. Folders dropped on the page open.

### 4.2 Repository tabs

- Each open repository is a tab at the top of the Git view, like the tabs of a pane, and the tab commands are the same ones (New Tab, Close Tab, Previous Tab, Next Tab) acting on these tabs while Git is shown.
- A tab shows the folder name, or an alias you gave it (**Rename Tab…**), and a dot while the repository has uncommitted changes. Its tooltip has the full path, the branch and the change counts. Two repositories with the same folder name show enough of the parent path to tell them apart.
- **New Tab** shows the start page in a new tab. **Reopen Closed Tab** brings back the last closed one with its selection.
- **Switch Repository…** is a palette picker over open tabs first, then recent repositories, then repositories found under the folders of your bookmarks. `⌘`-`Return` opens in a new tab.
- Tabs can be reordered by dragging. There is no limit; they scroll like pane tabs.
- A repository whose folder disappears keeps its tab with a message and **Close**; it comes back by itself when the folder does (a volume mounted again).

### 4.3 Keeping up with changes

The view is always current without a Refresh command in normal use.

- **What is watched**: the working tree, and inside the Git directory `HEAD`, `index`, `refs/`, `packed-refs`, `config`, `FETCH_HEAD`, `logs/HEAD`, and the files that mark an operation in progress (`MERGE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`, `rebase-merge/`, `rebase-apply/`, `sequencer/`, `BISECT_LOG`). `objects/` and lock files are ignored.
- **What a change triggers**: a working tree or `index` change reads the status again; a `refs` or `HEAD` change reads references and the new commits; a `config` change reads the configuration. Bursts are collected: the read starts 150 ms after the last change and at the latest 1 s after the first.
- **Our own commands** don't wait for the watcher: the engine refreshes what each command can have changed as soon as it ends.
- **Only the shown repository** is watched in full. Other tabs watch `HEAD` and `index` only, enough for their change dot, and catch up when shown. Nothing is watched while File Commander is in the background beyond what the app already watches; coming to the front refreshes the shown repository.
- **Refresh** (`⌘R` in the Mac preset, `⌃R` in the Commander preset, as in Files) rereads everything. It is there for file systems that don't report changes.
- A status that takes longer than 2 s (a huge tree, a slow disk) shows a spinner on the working tree row and suggests `core.untrackedCache` and `core.fsmonitor` once, with a button that sets them for that repository.

### 4.4 Creating and cloning

- **Create Repository…**: folder (the focused pane's folder by default), the first branch's name (`init.defaultBranch`, or `main`), and optionally a first `.gitignore` chosen from a short list. A folder that is already in a repository is refused with the reason.
- **Clone…**: URL, the parent folder (the focused pane's folder by default), the folder name (derived from the URL, editable). Under **Options**: branch, *Shallow* with a depth, *Without file contents until needed* (a blobless partial clone), *Include submodules*, *Bare*. A URL on the clipboard prefills the field. The clone shows Git's progress in the status strip and in Activity, can be cancelled (the partial folder is removed), and on success opens the tab; the focused pane can go there with **Show in Files**.
- Credentials and host key questions during a clone appear as sheets ([section 19](#19-credentials-ssh-and-signing)).

### 4.5 Trust and unusual repositories

- **Not trusted by Git.** When Git refuses a repository because another user owns it, the tab shows Git's explanation in plain words, the owner, and **Trust This Repository** (adds it to your global `safe.directory`) next to **Close**. Nothing else is read until then.
- **Bare repositories** show History and References. There is no working tree row, no Changes page and no checkout.
- **A repository with no commits** shows an empty History with the working tree row, and the Changes page works.
- **Shallow and partial clones** work. In a partial clone, showing a file can make Git download it; that happens only for what you open, uses the same credential sheets, and is switched off for background work.
- **Object format** (SHA-1 or SHA-256), reference storage, split index, sparse checkout and `core.worktree` are Git's business; the engine treats hashes as opaque text of any length and never reads the Git directory's contents itself except the marker files above.
- **Sparse checkout**: the tree mode ([section 15.3](#153-the-tree-at-a-commit)) shows which folders are checked out. Editing the sparse set is not in the first version.
- **Network and removable volumes**: watching falls back to checking `HEAD` and `index` every few seconds while the view is shown.

## 5. History

The History list is the middle of the Git view: the commits of the repository, newest at the top, with a graph of how they join.

### 5.1 Rows

- **Working tree row.** Always first, unless the repository is bare. It reads *Clean*, or "*12 changes, 3 staged*", or the state of an operation in progress ("*Rebasing: 2 conflicts*"). Selecting it shows the [Changes page](#7-changes). It carries the same change mark as the repository's tab.
- **Commit rows.** Each shows the graph, the subject, labels for the references that point at it, the author, the date, and optionally the short hash. Two row styles ([Settings](#21-settings): `git.history_rows`): *compact*, one line with columns (Description, Author, Date, Hash; right-click the header to choose, as in the file panes); and *roomy*, two lines with the subject above and author and date below.
- **Reference labels.** Local branches, remote branches, tags, and HEAD. The current branch is bold. A local branch and its upstream on the same commit are drawn as one joined label. When labels don't fit, the rest fold into "+3" with a popover. A label has the color of its lane. Clicking a label selects that reference in the References panel; its context menu is the reference's menu.
- **Stashes.** Each stash is a small side node on the commit it was made from, labelled with its message. Hide them with **View › Stashes in History**.
- **Marks.** A lines-changed mark (added and removed, as a number or a small bar) filled in after the row is first shown. A signature mark: good, bad, unknown key, or none; which states count as problems is a [setting](#21-settings). A marker on commits that only exist locally (on no remote branch).
- **Dates** are relative for a week ("3 h ago", "Tue 14:02") and absolute after; the tooltip has both dates in full. The format follows the system's locale.
- **Shallow edge.** In a shallow clone the last commits show a cut-off edge with **Fetch More History…**.

### 5.2 The graph

- One lane per line of development; edges for parents. Lanes are assigned so that the first parent continues straight down, which keeps a branch on one lane for as long as possible.
- Lane colors come from the theme (`git.graph.lane1` … `lane8`, [Theme elements](#22-theme-elements)) and repeat. A branch keeps its color while it stays loaded.
- The graph column can be resized and never takes more than half the list; beyond that, far lanes are squeezed and drawn thinner.
- Hovering a commit highlights its lane and its direct parents and children.

### 5.3 Folded merges

A merge commit, by default, hides the commits that came in through its second parent: you read the mainline, one row per merge. A disclosure triangle on the merge (and `→` / `←` with the cursor on it) unfolds and folds the side branch. `⌥→` unfolds everything below the merge. **View › Unfold All Merges** is the standing choice (`git.unfold_merges`). A folded commit that a reference points at, or that is selected or found by search, is unfolded for as long as needed.

### 5.4 Order and loading

- **Order** (`git.history_order`): *by commit date* (the default), *by author date*, or *topological* (a branch's commits kept together). All three keep a child above its parents.
- **What is shown**: commits reachable from the references that are not hidden ([Filtering and visibility](#92-filtering-and-visibility)), plus HEAD. **View › Current Branch Only** limits it to HEAD; **View › First Parents Only** drops every side branch.
- **Loading** is a stream. The first screen appears from the first few hundred commits; the rest load in the background while the list is usable, and the scroll bar grows. Selection and scroll position hold while more arrives. Above `git.history_limit` (default 2 000 000 commits) loading pauses with **Load More** at the end; search still covers everything, by asking Git for what isn't loaded.
- After a change to the repository, only what changed is reloaded: new commits are read from the moved references down to commits already known.

### 5.5 Moving around

The keys are in [17.2](#172-keys); what the commands do:

- **Go to Parent**, **Go to Child**, **Go to Second Parent** follow the graph from the commit under the cursor. With several children, *Go to Child* prefers the one on the same lane.
- **Back** and **Forward** walk through what you selected, like a browser, across the History list, the References panel and pinned pages. Mouse buttons 4 and 5 do the same.
- **Go to HEAD** and **Go to Working Tree** jump to the checked-out commit and to the first row.
- **Go to Reference…** is a palette picker over branches, tags, remote branches and stashes, with the same matching as the command palette. **Go to Commit…** takes a hash or any revision Git understands (`HEAD~3`, `main@{yesterday}`). A target that is hidden or folded is shown.
- **Open** (`Return`) on a commit moves the focus to its file list; again, unfolds the first file and goes into its diff. `Esc` comes back out the same way.
- Typing in the list searches the loaded subjects and jumps to the next match, as typing filters a file pane; `Esc` clears it.

### 5.6 Selecting commits

Selection follows the app's selection style (Settings › General): in the Commander style `Space` marks the commit under the cursor and moves down, as it marks a file in a pane; in the Finder style `⇧` extends and `⌘` adds.

- **One commit**: the [Commit page](#6-the-commit-page).
- **Two commits**: a comparison of their trees, older to newer, with **Swap**. Useful across branches.
- **More than two**: a page that lists them with totals, and the commands that take several commits (cherry-pick, revert, squash, fix up, drop, create patches, copy hashes). A contiguous run also shows its combined diff.

## 6. The commit page

Selecting a commit in the History list shows its page in the detail area: a header, then the commit's files as rows that unfold to their diffs.

### 6.1 Header

- **Subject** in the title font, then the **body**.
- **Hash**, short, with the full hash on hover; a click copies the full hash and says so.
- **Author** with the author date. **Committer** with the commit date, shown only when either differs from the author's. A small circle with the author's initials, colored from the name; no pictures are fetched.
- **Parents**: each as a short hash and subject; a click goes there. Hidden for a root commit. A merge names its parents *first*, *second*.
- **References** that point here, as labels with their menus.
- **Contained in**: the nearest tag after this commit and the branches that contain it, filled in after the rest (it can be slow) and folded when long.
- **Signature**: the state of [19.3](#193-signing) with the signer's name and key; a click shows Git's verification text.
- **Totals**: files changed, lines added and removed.
- **Details** (folded): the tree hash, both dates in full with zones, the encoding when it isn't UTF-8.
- Every value has a context menu with **Copy**; the author's has *Copy Name*, *Copy Email*, *Copy Name and Email*, *Search by This Author*.

### 6.2 Message

- Shown as selectable text. Web addresses are links. A run of 7 to 64 hexadecimal digits that names a commit in this repository is a link to it, as is `<hash>..<hash>`.
- **Link patterns** per repository (Repository Settings): a regular expression and an address template, so that `#123` or `PROJ-45` opens the right page in the browser.
- Text found by the active search is marked.
- **Edit Message** ([12.1](#121-one-commit-at-a-time)) makes the message editable where it stands, in a text box like the one of the Changes page, with **Save** and **Cancel**.

### 6.3 Files

- The files the commit changed are rows under the header, built like the rows of the Changes page ([7.1](#71-file-groups)): a triangle, a status letter (**A** added, **M** modified, **D** deleted, **R** renamed, **C** copied, **T** type changed), the path with the folder dimmed, lines added and removed, and marks for *binary*, *LFS*, *mode changed*, *submodule*. A rename reads *old → new* with only the differing part of the path spelled out.
- **A row unfolds in place** to the file's diff in a read-only Fresh editor, exactly as on the Changes page: `→` and `←`, `Return` to go into the diff and `Esc` to come back, any number unfolded at once, **Unfold All** and **Fold All**, and `F4` to open the file in the Editor on the same line.
- **Small commits start unfolded** (`git.unfold_commit_files`: by default a commit of at most 10 files and 1 000 changed lines), because reading a commit is reading its diff. Larger ones start folded, so that the list of files is the overview.
- **Flat or tree** (View › Files as Tree), and a **filter** by typing, as in a pane. Sorted by path; the header can sort by size of change.
- **A merge commit** has a switch above the list: **Against First Parent** (what the merge brought in, the default), **Against Second Parent**, **Resolutions Only** (the lines that differ from both parents, which is where conflicts were settled by hand).
- **Changed Files | All Files**: the second shows the whole tree as of the commit ([15.3](#153-the-tree-at-a-commit)).
- A commit with more than 2 000 files lists them without line counts until a row comes into view.

### 6.4 Pinned pages

The detail area normally follows the selection. Some pages are opened on purpose and stay: blame, a file at a revision, the merge editor, a branch comparison, a search-restricted history of a file. Each becomes a small tab at the top of the detail area, after the tab that follows the selection:

```text
[ Selection ] [ Blame: app_model.cpp × ] [ Merge: pane_model.cpp • × ]
```

- **Pin** on any file (its context menu, or `⌥Return`) opens that file's diff or contents as a pinned page of its own, filling the detail area, so that several files can be kept at hand and compared by switching.
- Pinned pages are per repository tab, restored on launch, closed with their `×` or **Close Page**. A page with unsaved text (the merge editor) shows a dot and asks before closing.
- Selecting something in the History list returns to the *Selection* tab; the pinned pages stay.

### 6.5 Commit commands

In the commit's context menu, the **Commit** menu and the palette. Most open a sheet described elsewhere.

| Command | Where |
| --- | --- |
| **Check Out This Commit** (detached), **New Branch Here…**, **New Tag Here…** | [9.3](#93-branch-commands), [9.7](#97-tags) |
| **Merge into *current*…**, **Rebase *current* onto This…** | [9.4](#94-merge), [9.5](#95-rebase) |
| **Cherry-pick**, **Revert** | [12.4](#124-revert-and-cherry-pick) |
| **Reset *branch* to This Commit…** | [12.5](#125-reset) |
| **Edit Message**, **Edit Contents**, **Squash into Parent**, **Move Up**, **Move Down**, **Drop**, and for a selection **Squash Selected**, **Fix Up Selected**, **Drop Selected** | [12.1](#121-one-commit-at-a-time), [12.2](#122-several-commits) |
| **Rebase Interactively from Here…** | [12.3](#123-the-rebase-planner) |
| **Create Patch…**, **Copy as Patch** | [16.4](#164-patches) |
| **Copy Hash**, **Copy Short Hash**, **Copy Subject**, **Copy Message** | |
| **Compare with Working Tree**, **Compare with…** (a picker) | A comparison page, as for two selected commits |
| **Hide the Branches on This Commit**, **Show Only the Branches on This Commit** | [9.2](#92-filtering-and-visibility) |
| **Tree at This Commit** | [15.3](#153-the-tree-at-a-commit) |

A command that can't apply is shown disabled with the reason in its tooltip ("not an ancestor of the current branch").

### 6.6 File and hunk commands

On a file of a commit:

| Command | Does |
| --- | --- |
| **Open in Editor**, **Open This Version**, **Show in Files**, **Pin** | [3.3](#33-going-to-files-and-the-editor), [6.4](#64-pinned-pages) |
| **File History**, **Blame** (as of this commit) | [15.1](#151-file-and-line-history), [15.2](#152-blame) |
| **Revert This File's Change**, **Cherry-pick This File's Change** | [12.4](#124-revert-and-cherry-pick) |
| **Restore This Version to the Working Tree…** | Replaces the working-tree file with the file as of this commit, after a confirmation and a snapshot when the file has uncommitted changes. |
| **Save a Copy…** | Writes this version to a folder (the focused pane's by default). |
| **Create Patch…**, **Copy Path**, **Copy Path from Repository Root** | |
| **Lock**, **Unlock** | For LFS files ([16.3](#163-lfs)) |

On a hunk, or on selected lines, in a commit's diff: **Revert This Change** and **Cherry-pick This Change** ([12.4](#124-revert-and-cherry-pick)), **Copy**, **Copy as Patch**, **History of These Lines** ([15.1](#151-file-and-line-history)).

## 7. Changes

Selecting the working tree row shows the Changes page: the message for the next commit, and what differs between the last commit, the index and the working tree. It is one scroll, in this order: the commit message box; the author and the Commit button; the groups of files.

```text
| +------------------------------------------------------------+ |
| | fix(panes): watch recursively                              | |
| |                                                            | |
| | The funnel reported direct children only.                  | |
| +------------------------------------------------------------+ |
| Ana Kovač <ana@example.org>                [ Commit 1 File ▾ ] |
|                                                                |
| ▾ Working Directory 2                 Discard All    Stage All |
|   ▾ M pane_model.cpp          +4 −2      Discard        Stage  |
|     | @@ -178,7 +178,7 @@ void PaneModel::start_watcher()     ||
|     |  180 180   void PaneModel::start_watcher() {            ||
|     |  181     - auto w = make_watcher();                     ||
|     |      181 + auto w = make_watcher(recursive);            ||
|     |  182 182   w.start();                                   ||
|   ▸ D old_helper.hpp            −40      Discard        Stage  |
| ▾ Untracked Files 1                    Delete All    Stage All |
|   ▸ ? notes.txt                           Delete        Stage  |
| ▾ Staged Files 1                                   Unstage All |
|   ▸ M app_model.cpp          +12 −3                   Unstage  |
```

### 7.1 File groups

Three groups, always present and always in this order. Each folds (a click on its header, or `←` on it), shows a count, and has its buttons at the right of the header:

- **Working Directory**: tracked files with changes that are not staged. **Discard All…**, **Stage All**.
- **Untracked Files**: files Git doesn't know. **Delete All…**, **Stage All**. Ignored files are not listed; **View › Ignored Files** adds them as a folded list at the end of this group.
- **Staged Files**: what the next commit will contain. **Unstage All**.

An empty group keeps its header, dimmed, so the page doesn't jump and a file can be dragged onto it. A fourth group, **Conflicts**, appears above the three only while files are in conflict ([13.2](#132-conflicted-files)), because nothing can be committed until it is empty.

**A file row** has a triangle, a status letter (**M** modified, **A** added, **D** deleted, **R** renamed, **T** type changed, **?** untracked), the path with the folder dimmed, the lines added and removed, and its buttons at the right: **Discard** and **Stage** in Working Directory, **Delete** and **Stage** in Untracked Files, **Unstage** in Staged Files. Further:

- A file with some changes staged and some not appears in both Working Directory and Staged Files, each row with its own part. That is how Git sees it, and it is what makes partial commits readable.
- **Marks**: *mode changed* (with old and new mode), *new, not yet added* for intent-to-add entries, *submodule* with its kind of change ([16.1](#161-submodules)), *LFS*, *binary*, *whitespace only*.
- **Untracked folders** with many files are one row (*folder/ — 124 files*) that opens into its files; staging the row stages the folder.
- **Order**: by path. Untracked Files can be newest first (an option on its header), which puts the file just created at the top.
- **Flat or tree** (View › Files as Tree), and a **filter** by typing, as in a pane. With a filter, the group buttons act on the rows shown and say so (**Stage 4 Shown**).
- A group with thousands of rows stays fast because the list is virtual; line counts are filled in for visible rows only.

**Unfolding a row** shows the file under it:

- `→`, or a click on the triangle, unfolds the row: the file's diff appears right under it in a **read-only Fresh editor**, with the file's syntax colors, line numbers and diff colors ([section 8](#8-diffs)). For an untracked file it is the file's contents, every line an added line. `←` folds it again.
- **Any number of rows can be unfolded.** Each editor is as tall as its text and the page scrolls through them all. While a long diff scrolls, its file row stays pinned under the group header, so the name and the buttons stay in reach. **Unfold All** and **Fold All** (`⌥→`, `⌥←`) act on the group under the cursor.
- **Rows start folded** (`git.unfold_changes`). A row stays as you left it while the file stays in its group, across refreshes and across switching faces; a row that moves to another group arrives folded.
- **One editor is live, the others are pictures.** An unfolded editor shows a still picture of what Fresh drew for the file, which is all that reading and scrolling need. `Return` on the row, or a click into the picture, gives it the focus, and it becomes the live Fresh editor on the spot, without anything moving: a cursor appears, and Fresh's own movement keys, selection, find and copy work. Only one editor is live at a time. `Esc` returns to the row, and giving the focus to anything else does the same: the editor is a picture again. `↓` on the last line continues into the next row.
- **Read-only** means the text can be read, selected and copied, never typed into, also while the editor is live. To change the file, open it in the Editor:
- **Open in Editor** (`F4`) with the cursor on a line of the live editor opens the working-tree file in the Editor with the cursor on that same line. On a removed line it goes to the place where the line was. In Staged Files the line is carried through the file's unstaged changes, so that it lands on the same text. On a row, folded or not, it opens the file at its first change; a right-click on a line of a picture offers it for that line. For a deleted file it says that the file is gone and offers **Open This Version** instead.

### 7.2 Staging files

- **`Space`** on a row stages it, or unstages it in Staged Files, and moves the cursor down: staging is marking files for the commit, with the key that marks files in a pane. The row moves to the other group; the cursor stays in the group it was in.
- **Row buttons** and the context menu: **Stage**, **Unstage**, **Discard…**, **Delete…**, and in Conflicts **Resolve**. The same commands act on a multi-selection.
- **Group buttons**: **Stage All**, **Unstage All**, **Discard All…**, **Delete All…**.
- **Commands**: **Stage Everything** (Working Directory and Untracked Files), **Stage Changed Files** (Working Directory only), **Unstage Everything**, **Stage by Pattern…** and **Unstage by Pattern…** (`+` and `-`, with the pattern sheet of the panes).
- **Dragging** rows between groups stages and unstages.
- **Discard** restores the staged version of the file (or the last commit's when nothing of it is staged) and loses the working-tree changes: confirmation, snapshot, undo ([23](#23-safety)). Discarding a deleted file brings it back. **Delete** removes untracked files: the same care.
- A conflicted file can't be staged by `Space`. **Mark as Resolved** does it, and warns when the file still contains conflict markers.
- **Ignore…** on an untracked row ([3.3](#33-going-to-files-and-the-editor)).

### 7.3 Hunks and lines

In an unfolded row of Working Directory the editor shows the difference between the index and the working tree; in Staged Files, between the last commit and the index.

- **A hunk**: every hunk's header line carries its buttons at the right end: **Stage Hunk** and **Discard Hunk…** in Working Directory, **Unstage Hunk** in Staged Files. The buttons work on a picture as well as in the live editor. With the cursor anywhere in the hunk of the live editor, `Space` stages or unstages it, and `F8` or `⌘⌫` discards it from the working tree.
- **Lines**: select lines, and the same keys and buttons act on the changed lines in the selection only; the buttons then read **Stage 3 Lines**, **Discard 3 Lines…**. Context lines in the selection are ignored. A selection that pairs a removed line with its added replacement stages the replacement as a whole; staging only the added line of a pair is allowed and results in what Git would do: the old line stays and the new one is added.
- **Untracked files** can be staged by lines too: the file is first recorded as *new, not yet added*, then the chosen lines are staged.
- After each action the editor updates in place, without jumping; the cursor goes to the next unstaged change, or to the next file's row when none is left.
- **Hunks are as fine as the context allows.** With less context ([8.2](#82-context)) neighboring changes separate into hunks of their own; `Space` always acts on the hunk as displayed.
- Line staging works in the unified and the side-by-side style. With **Ignore Whitespace** on, staging and discarding from the diff are disabled, because the diff on screen is then not the one Git would apply; the hunk buttons say so and offer to switch it off. As built, a hunk then has one button, *Stop Ignoring Whitespace to Stage or Discard* (*to Unstage*, *to Revert or Apply*), the engine refuses a patch made from such a diff, and an untracked file, which is read whole, is not affected.
- With unimportant differences hidden ([8.3](#83-whitespace-and-wrapping)), the lines chosen are those shown (a context row is never chosen), and a hunk button stages the whole hunk, hidden lines too, and says so: *Stage Hunk (2 hidden lines)*; the same for Unstage, Discard, Revert and Apply.
- Binary files, submodules and mode-only changes are staged as a whole.

### 7.4 Editing what is staged

**Edit Staged Version** on a row of Staged Files opens the staged contents of that file in an editable text area, as a pinned page. Saving writes the edited text straight to the index and leaves the working tree alone. It is for the last small correction of what is about to be committed (removing a debug line) without touching the file on disk. The page's title shows *staged* so it is never mistaken for the file; closing with unsaved text asks.

### 7.5 The commit message box

The first thing on the page is the box the message is written in: a native multi-line text box, four lines tall when empty, growing with the text up to a third of the page and scrolling inside from there. Empty, it reads *Commit message*.

- **A Mac text box**: the system's text keys, undo, input methods and dictation work as in any Mac text field. It uses the theme's monospaced font (`git.composer.text`). It is deliberately not a Fresh editor: a message is prose, the system's spelling check comes with a native box, and committing must work even when the editor backend doesn't.
- **Subject and body**: the first line is the subject and is drawn stronger. **Guides** stand at the columns of `git.message_rulers` (50 and 72); a subject running past the first guide is tinted from there on. **Wrap Paragraph** rewraps the paragraph under the cursor with real line breaks at the last guide.
- **Spelling**: checked as you type with the system's checker and languages; the context menu offers corrections and **Learn** (`git.message_spellcheck`).
- **Template and comments**: an empty box starts from `commit.template` when one is set. Lines starting with the comment character (`core.commentChar`) are dimmed and handled as `commit.cleanup` says. A message that would be empty after that is refused, with the reason.
- **Prefilled** during a merge, squash, revert or cherry-pick with the message Git prepared.
- **Drafts**: what you type is kept per repository and branch, across switching faces, tabs, branches and restarts, until it is committed or cleared.
- **Earlier messages** (`⌃↑` in an empty box, or the small arrow in the box's corner): the last messages committed from File Commander in this repository and the recent commits' messages, to reuse or adapt.
- `Tab` leaves the box for the Commit button (`⌥Tab` types a tab). `⌘↩` commits, from the box and from anywhere on the page.

### 7.6 The Commit button

Under the message box is one line: the **author** at the left, the **Commit button** at the right.

- **The author** is the name and email the commit will carry, as Git's configuration gives them. Hovering says which configuration file they come from; a click opens a small form to change them for this repository or for all. With none configured the line reads **Set Author…**, and committing opens that form first.
- **The button** has a main part and an arrow. The main part runs the plain commit and counts what it will take: **Commit 3 Files**. The arrow lists the four forms, and choosing one runs it:

| Form | Runs | What it does |
| --- | --- | --- |
| **Commit *n* Files** | `git commit` | Commits the staged files with the message in the box. |
| **Amend** | `git commit --amend` | Replaces the last commit: the staged files are added to it. With an empty box that commit keeps its message; with text in the box, the text becomes its message. Works with nothing staged, to change the message alone. Warns when the commit is already on a remote branch. |
| **Commit Without Hooks** | `git commit --no-verify` | As the first, skipping the pre-commit and commit-message hooks. |
| **Amend Without Hooks** | `git commit --amend --no-verify` | As the second, skipping the hooks. |

- **When it can't commit**, the main part is disabled and says why on its face: *Nothing Staged*, *Write a Message*, *Resolve 2 Conflicts First*. While an operation is in progress it reads **Continue Merge** (or Rebase, Cherry-pick, Revert) and does that ([13.1](#131-the-operation-banner)).
- `⌘↩` runs the main part.
- **Commit with Options…** (Commit menu, palette) is a sheet for the rarer wishes: sign or don't sign this commit ([19.3](#193-signing)), add a sign-off line, another author or date, allow an empty commit, stage all tracked changes first, push afterwards. Like every sheet it shows the command it will run.

After a commit: the box clears, the new commit appears in History, a line in the status strip says *Committed 1a2b3c4* with **Undo**. The selection stays on the working tree row while changes remain, otherwise it moves to the new commit.

If a hook rejects the commit, nothing is lost: the message stays, the hook's output is shown in a sheet with **Open Log**, and files a hook modified show up as changes.

## 8. Diffs

A diff is shown in the read-only editor that unfolds under its file's row or, for a pinned file, in a text area; in both with the file's syntax colors. The row is the diff's header. The controls of this section apply to every diff of the page; they are in the **Diff Options** button at the top right of the detail area, in the View menu, and on keys.

### 8.1 Styles

- **Unified**: one column; removed lines above their replacements; two line-number columns (old, new); `−` and `+` marks, and background tints from the theme.
- **Side by side**: old on the left, new on the right, aligned line for line with blank filler where one side has more; both scroll together.
- **Auto** (the default) uses side by side when the detail area is at least `git.side_by_side_min_columns` wide. Files that were added, deleted or are untracked have one side only and are always shown as one column.
- **Inside a changed line**, the part that actually changed is marked more strongly. Lines are paired by similarity, so a reindented or lightly edited line shows as edited, not as removed and added. As built: the removed and added lines of a change block are paired in order by the share of tokens they have in common (a word weighs 3, any other character 1), at 0.5 or more, the pairs chosen so that their similarities add up to the most; a block of more than 250 000 removed × added lines, or any block once a document has spent 2 000 000, pairs each removed line with the most similar added line near its proportional place. Inside a pair, the tokens that stay are a longest common subsequence after the common start and end; two changes join over at most 2 characters that are not a word; space is compared only where the tokens around it are the same, and only the part that differs is marked; a pair with more than 70 % of either line changed keeps its pairing but gets no marks; a line over 10 000 bytes is compared by its common start and end. Side by side shows a pair on one row, the lines left over between pairs meeting by position.
- **Syntax colors**: diff text is colored by the file's language, found by the file's name, its extension, or a `#!` first line, with the colors of the Editor's theme (`git.syntax_colors`; see [20.4](#204-text-surfaces)). A file whose text can't be read, or differs from what the diff says (a filter, or a file changed since), or is larger than `git.large_file_mb`, has marks but no colors. Characters inside a mark whose syntax color would have a contrast under 3:1 on the mark (a dark theme's comments on the added mark) are drawn in the plain text color.
- **Hunk headers** show the line ranges and the enclosing function or section that Git reports.
- **Moved text** is not specially marked in the first version.

### 8.2 Context

- Diffs start with `git.diff_context` unchanged lines around each change.
- Between hunks, and above the first and below the last, sits a **gap line**: *⋯ 124 unchanged lines*. `Return` or a click on it shows 20 more lines on each side of the gap; `⌥`-click or **Show All of This Gap** opens it fully.
- **More Context** and **Less Context** change the number for the whole diff (0, 1, 3, 10, 25). **Whole File** shows the complete file with the changes marked in place, which is the natural view for reading a change in a small file.
- The choice is kept per page kind (Changes, commit) for the session, not per file.

### 8.3 Whitespace and wrapping

- **Ignore Whitespace** hides changes that only alter spaces and tabs, for reading; see [7.3](#73-hunks-and-lines) for what it disables. A file whose whole change disappears that way is marked *whitespace only* in the list.
- **Show Whitespace** (`git.show_whitespace`): never, in the selection, or always, as dots and arrows. Trailing whitespace added by a change is always tinted.
- **Wrapping** (`git.wrap`): on, off, or auto, which wraps in unified and scrolls sideways in side by side. Without wrapping, each unfolded editor scrolls sideways by itself.
- **Tab width** comes from Fresh's settings for the file's language.
- **Line ends**: a file with mixed or changed line ends says so in the header (*CRLF → LF*), and carriage returns are then drawn at the ends of the lines that have them. *No newline at end of file* is a mark at the end of the last line.
- **Invisible and direction-changing characters** (zero-width spaces, bidirectional controls) are drawn as visible marks in diffs, always: a diff must not be able to show something other than what will be compiled.
- **Unimportant differences.** Settings › Git › Diff Rules (`git.diff_rules`) holds rule sets with file masks; the first set whose masks match a file applies, and the last, *All other files*, matches the rest. A set says which changes don't matter: changes in leading or trailing whitespace, in the amount of whitespace between words, in all whitespace (also where one side has none), blank lines, line ends (CR), comments (in the languages the diffs color), letter case, text matching a pattern (left out of both sides before comparing) and lines matching a pattern (left out whole). By default nothing is ignored.
- A changed line is **unimportant** when the rules leave it out, when its block reads the same under the rules (a comment reflowed, a block reindented), or when every change of its pair does. Unimportant lines are drawn quieter: a fainter tint, the text in `git.diff.unimportant.text` without syntax colors; an unimportant mark inside an important pair has `git.diff.unimportant.mark` behind it. A block that changes whether the lines around it are inside a comment or a string (code commented out with `/*` and `*/` lines) has its comments compared as text. A file whose changes are all unimportant is marked *unimportant changes only* once its diff has been read.
- **Ignore Unimportant Differences** (View menu, `git.ignore_unimportant`) hides them: an unimportant pair becomes one context row with both line numbers and the new text, an unimportant added line a context row, an unimportant removed line is left out. Git's hunks never change, so staging acts on the real change ([7.3](#73-hunks-and-lines)), and the rules work the same with Ignore Whitespace on.
- Patterns are Perl regular expressions, matched by bytes and widened to whole characters. A pattern that makes matching give up is switched off until the rules change, and Settings says so; a document spends at most 100 ms in patterns, and lines over 10 000 bytes aren't run through them.

### 8.4 Text, encoding and line ends

- Whether a file is text or binary is Git's decision (its attributes, then its heuristic), so the view agrees with `git diff`.
- Files are decoded as UTF-8, or as their `working-tree-encoding` attribute says. Text that fails to decode is shown with replacement marks and a note in the header; nothing is ever written back from a diff view.
- Renames and copies are detected as Git's configuration says (`diff.renames`), and the header shows *old → new* with the similarity.
- A mode change, a change of type (file to link), and a submodule change are stated in words in the header.

### 8.5 Images and binary files

- **Images** (what macOS can decode: PNG, JPEG, GIF, HEIC, WebP, TIFF, BMP, PSD, ICO, PDF's first page; SVG as rendered, with a switch to its text diff) are compared in a native view in place of the inline editor: **Side by Side**, **Swipe** (a divider you drag across), **Blend** (a slider from old to new), **Difference** (changed pixels lit). Zoom to fit, 100 %, and scroll; both sides move together. Under the pictures: dimensions, file size and color space of each side, with the differences emphasized.
- **Other binary files** show a card for each side: size, kind, and the object hash, and **Open Old Version With…**, **Open New Version With…**, which write the version to a temporary file and hand it to the chosen app.
- **LFS** files follow [16.3](#163-lfs).

### 8.6 Commands in a diff

Beside what sections 6.6 and 7.3 list: **Copy** (the selected text, without the `+` and `−`), **Copy as Patch**, **Open in Editor** on the same line (`F4`), **Next Change** and **Previous Change** (which step from the last change of one unfolded file to the first of the next), **Next File**, **Previous File**, **Find** and **Go to Line** (Fresh's own, in the editor that has the focus), **Pin** (the same diff as a page of its own), and the style, context and whitespace switches. The context menu is native and holds these.

### 8.7 Limits

- A diff of more than `git.large_diff_lines` changed lines, or of a file larger than `git.large_file_mb`, is not computed when its row is unfolded. The row shows the totals and **Show Anyway**.
- Lines longer than 10 000 characters are cut in the display with a mark; copying takes the whole line.
- The same limits bound the text read for syntax colors and the comments rule: a text larger than `git.large_file_mb` is not read, and its diff has marks but no colors.
- Generated and vendored files (`linguist-generated` or `-diff` in the attributes) start folded, with **Show**.
- These limits protect the window, not the commands: staging, committing and patches work on files of any size.

## 9. References: branches, remotes, tags

### 9.1 The References panel

The panel on the left lists what has a name in the repository, in sections that fold: **Branches**, **Remotes**, **Tags**, **Stashes**, **Submodules**, **Worktrees**. Each header shows a count and has a `+` for the section's *create* command. Empty sections stay as a header only; Submodules and Worktrees are hidden until the repository has one.

- **Folders.** A `/` in a name makes a folder (`feature/login` is *login* in *feature*), for branches, remote branches and tags. A remote is the top folder of its branches. Folders remember whether they are open, per repository.
- **Order.** Natural order within a folder (`v2` before `v10`). **Sort Tags by Date** is an option on the Tags header. The current branch is not moved to the top; it is bold with a mark, and the folders above it are tinted so it can be found when they are closed.
- **A branch row** shows the name, and when it has an upstream, how far it is ahead (`↑2`) and behind (`↓5`). The counts are buttons: `↑` pushes that branch, `↓` pulls it (for a branch that isn't checked out: fast-forwards it from its upstream without a checkout, or says why it can't). A branch whose upstream no longer exists is dimmed with *upstream gone*. A branch checked out in another worktree shows that worktree's name and can't be checked out here.
- **A remote row** shows its name and, in the tooltip, its fetch and push URLs.
- **A tag row** shows the name; annotated and signed tags have a mark, and the tooltip has the tagger, date and message.
- **Selecting** a row selects that commit in the History list and scrolls to it. **Double-click** or `Return`: a local branch is checked out; a remote branch gets a local branch that tracks it (or the existing one is checked out); a tag asks *Check out at this tag (detached)* or *Create a branch here*; a stash opens its page; a submodule or worktree opens as a repository tab.
- **Keys** are those of a file pane where they make sense: arrows, `←` `→` to fold, type to filter.

### 9.2 Filtering and visibility

- **Filter field** above the list (`⌥⌘F`, and typing in the panel). Words must all match somewhere in the full name; `or`, `not` and brackets work as in [search](#141-the-query-language); `after:` and `before:` test the date of the commit a reference points at (`after:3m` hides branches untouched for three months). The filter only affects the panel.
- **Visibility** decides which references feed the History list. Every row has an eye on hover: **Hide** takes the reference (or a whole folder or remote) out of the graph, **Show** brings it back, **Show Only This** hides everything else. **Show All** on the panel's header resets it. Hidden rows are dimmed. Visibility is kept per repository. HEAD is always shown; checking out a hidden branch shows it.
- **On a commit**: *Hide the Branches on This Commit*, *Show Only the Branches on This Commit*.

### 9.3 Branch commands

Every command is in the row's context menu, the **Branch** menu, and the palette. A command run from the palette without a selection asks for the branch with a picker. Sheets show the git command they will run, updated as options change, with a copy button.

| Command | Details |
| --- | --- |
| **Check Out** | Local branch: switch to it. With uncommitted changes that would be overwritten, a sheet offers *Bring changes along* (stash, switch, reapply), *Leave them stashed*, or Cancel; it never forces. Remote branch: create or reuse the tracking branch. Commit or tag: detached, after a sheet that says what detached means once (with *don't show again*). |
| **New Branch…** | Name, starting point (HEAD, the selected commit, branch or tag), *Check out* (on by default), and for a start on a remote branch *Track* (on). The name is checked as you type: spaces become `-`, characters Git refuses are refused with the reason, and a clash with an existing name is shown. From a folder's menu the name starts with the folder's prefix. |
| **Rename…** | The same checks. Renaming the current branch works. If the branch has an upstream of the same name, the sheet says the remote branch keeps its old name and offers nothing automatic. |
| **Delete…** | A fully merged branch is deleted after a plain confirmation. One with commits that would become unreachable gets a sheet that counts them and requires **Delete Anyway**. *Also delete "origin/name"* is a checkbox, off by default. The current branch can't be deleted. Several selected branches are deleted together, with one summary. |
| **Delete Remote Branch…** | Confirmation names the remote. It is a push; it can't be undone. |
| **Set Upstream…**, **Remove Upstream** | A picker of remote branches with the current one marked. |
| **Fast-forward** | For a branch that is only behind its upstream, without checking it out. |
| **Compare with Current Branch** | A comparison page: commits only here, commits only there, and the diff of the two tips against their merge base. |
| **Copy Name** | For folders, the prefix. |
| **Search Commits on This Branch** | Fills the search field with `on:name`. |

### 9.4 Merge

**Merge into *current*…** on a branch, remote branch, tag or commit opens a sheet:

- **How**: *Fast-forward if possible* (the default, or what `merge.ff` says), *Always create a merge commit*, *Squash into one set of staged changes*.
- **Options**: *Review before committing* (stop with the result staged), *Allow unrelated histories*, and the merge message, prefilled.
- **Preview**: the commits that will come in, whether it will fast-forward, and whether Git expects conflicts (tried with `git merge-tree --write-tree`, which touches nothing), with the files that would conflict.

Conflicts lead to [section 13](#13-operations-in-progress-and-conflicts).

### 9.5 Rebase

**Rebase *current* onto…** takes a branch, tag or commit. The sheet previews the commits that will be replayed and the ones that will be skipped because the target already has them, and offers *Stash and reapply uncommitted changes*, *Keep merge commits*, *Move other branches in the range along*, and **Plan…**, which opens [the rebase planner](#123-the-rebase-planner) on the same range. The three rules of [section 12](#12-editing-history) apply.

### 9.6 Remotes

| Command | Details |
| --- | --- |
| **Add Remote…** | URL and name. The name is suggested from the URL (`origin` for the first remote, otherwise the owner or host) and checked. *Fetch now* is on. A pasted URL in the clipboard prefills the field. |
| **Rename…**, **Remove…** | Remove says how many remote branches go with it and which local branches lose their upstream. |
| **Edit URLs…** | Fetch URL, and a separate push URL when one is set. |
| **Fetch**, **Prune** | For this remote; see [Fetch](#101-fetch). |
| **Copy URL**, **Open in Browser** | The browser address is worked out from the URL for the usual host layouts (`git@host:owner/repo.git`, `https://host/owner/repo`); the command is hidden when it can't be. |

### 9.7 Tags

| Command | Details |
| --- | --- |
| **New Tag…** | Name (checked like a branch name), the commit, an optional message (with one, the tag is annotated), *Sign* when signing is set up, *Push to* a remote (off). |
| **Delete…** | Local. *Also delete on* each remote that has it, off by default. |
| **Push Tag…**, **Delete on Remote…** | Per remote. |
| **Check Out**, **New Branch from Tag…**, **Copy Name** | As for branches. |

## 10. Sync: fetch, pull, push

The toolbar shows the current branch with its `↑` and `↓` counts and three buttons: **Fetch**, **Pull**, **Push**. A click runs the default; the arrow beside each opens its sheet. Network commands run in the repository's queue ([Command log and status](#18-command-log-and-status)) with a progress line and **Cancel**; they never block the window.

### 10.1 Fetch

- **Default**: fetch every remote, pruning what `fetch.prune` says.
- **Sheet**: one remote or all; *Prune deleted branches*; *Fetch all tags*; *Update submodules*.
- **Automatic fetch** (`git.auto_fetch_minutes`, off by default): while the repository's tab is open and the app is in front, fetch quietly at that interval. An automatic fetch never asks for a password: if credentials are needed it stops, and the Fetch button shows a mark with the reason. It is skipped on a metered or absent network and while another command runs.
- After a fetch the branch counts and the graph update; nothing in the working tree changes.

### 10.2 Pull

- **Default**: what the repository is configured to do (`pull.rebase`, `pull.ff`, `branch.<name>.rebase`). When nothing is configured and the branches have diverged, the sheet opens instead of guessing.
- **Sheet**: the remote branch (the upstream by default), and **How**: *Fast-forward only*, *Merge*, *Rebase*. *Stash and reapply uncommitted changes* for rebase. The sheet shows what is coming: commits to receive, and the local commits that a rebase would replay.
- A branch with no upstream gets the sheet with a picker and *Remember as upstream*.

### 10.3 Push

- **Default**: push the current branch where Git's configuration sends it (`push.default`, `remote.pushDefault`, `branch.<name>.pushRemote`). A branch with no upstream gets the sheet, prefilled with the default remote and the same name, *Set as upstream* on.
- **Sheet**: remote, remote branch name (asked explicitly when it differs from the local name), *Set as upstream*, *Include tags that point into the pushed commits*, *Skip the pre-push hook*, and **Force**.
- **Force** is only ever *force with lease*: the push is refused by the remote unless its branch is still where our last fetch saw it. Before sending, the sheet fetches that branch and lists the remote commits that will drop off it, by subject and author. If there are none it says the push needs no force. The button reads **Replace Remote Branch**.
- **Rejected push** (the remote has new commits): the error is turned into a choice: **Pull, then Push**, **Fetch and Look**, or Cancel.
- Pushing never touches other branches. **Push All Tags** and **Push Branch…** for a branch that isn't checked out are separate commands.

### 10.4 When local and upstream have diverged

A banner on the History list says how many commits each side has and offers **Pull (Merge)**, **Pull (Rebase)**, and under **More**: **Reset to Upstream…** ([Reset](#125-reset), hard, with its warning). Each button's tooltip is the git command. The banner can be dismissed for that pair of positions.

## 11. Stashes

A stash is uncommitted work put aside. Stashes are listed in the References panel, newest first, with their message, the branch they came from, and their age; and drawn in the History list ([Rows](#51-rows)).

| Command | Details |
| --- | --- |
| **Stash Changes** | Stashes tracked changes with the default message, at once. |
| **Stash…** | A sheet: message (prefilled *On branch: last subject*); *Include untracked files*; *Keep staged changes in place*; *Only staged changes*; and when files are selected on the Changes page, *Only the selected files*. A message being written in the commit message box is kept with the stash and comes back with it. |
| **Apply**, **Pop** | Apply keeps the stash, Pop removes it once it applied. Both try to restore what was staged. On conflict the stash is kept (Git's rule), the conflicted files appear under Conflicts, and a message explains that the stash was not removed. |
| **Drop…**, **Clear All…** | Confirmation names the stash or the count. A dropped stash can be brought back with [Undo](#126-undo-and-redo). |
| **New Branch from Stash…** | Checks out the stash's base commit on a new branch and pops the stash there: the way out when a stash no longer applies. |
| **Show** | Selecting a stash shows a page like a commit's: message, base, and its files in up to three groups (staged, unstaged, untracked) with diffs. Files and hunks there have **Apply This File** and **Apply This Hunk**, which copy that part to the working tree. |

**Pop Latest Stash** has a key; the others are in the menu, the row's context menu and the palette.

## 12. Editing history

Everything here rewrites commits. Three rules hold for all of it:

- **Published commits get a warning.** If any commit about to be rewritten is on a remote-tracking branch, the confirmation says so, names the branch, and explains that others who have the old commits will need to deal with it. The default button is Cancel.
- **The working tree must allow it.** With uncommitted changes, the sheet offers *Stash and reapply* (`--autostash`), on by default per `rebase.autoStash`, or stops.
- **It can be undone.** The engine records where every branch was before it starts ([Undo and redo](#126-undo-and-redo)).

### 12.1 One commit at a time

These act on the selected commit when it is an ancestor of HEAD on the current branch (or of a detached HEAD). On any other commit they are disabled, and the menu item says why.

| Command | What happens |
| --- | --- |
| **Edit Message** | The message on the Commit page becomes editable in place. `⌘↩` saves, `Esc` cancels. On HEAD this is an amend; deeper it is a rebase that rewords that commit. |
| **Edit Contents** | The repository is rewound to that commit with its changes staged, and the Changes page opens with a banner *Editing "subject"*. You stage, unstage and edit as for a new commit. **Save Changes** recommits and replays the later commits; **Cancel Editing** puts everything back. A commit can be split here: commit part, then commit the rest. |
| **Squash into Parent** | The commit and its parent become one. The sheet shows both messages joined for editing. |
| **Move Up**, **Move Down** | Swaps the commit with its neighbor towards HEAD or away from it. Not offered across a merge commit. |
| **Drop** | Removes the commit. The confirmation shows its subject and file count. |

### 12.2 Several commits

With several commits selected in the History list:

| Command | What happens |
| --- | --- |
| **Squash Selected** | A contiguous run becomes one commit with the messages joined, oldest first, for editing. |
| **Fix Up Selected** | The same, keeping only the oldest commit's message. |
| **Drop Selected** | Removes them all, contiguous or not. |

### 12.3 The rebase planner

**Branch › Rebase Interactively…** opens a sheet that lists the commits from the chosen base to HEAD, oldest at the top, as rows you can reorder (drag, or `⌥↑` `⌥↓`) and mark: *keep*, *reword*, *edit*, *squash*, *fix up*, *drop*, with *pause here* between rows. Each row shows what its commit will become; a squash is drawn joined to the row above. **Start** runs the plan. This is the general form of 12.1 and 12.2, which are one-click plans.

How it runs: the engine writes the to-do list itself and starts `git rebase -i` with a helper program as the sequence editor, which hands Git that list; messages for *reword* and *squash* come from a second helper as the commit editor. No terminal and no editor window is involved. Merge commits inside the range are kept with `--rebase-merges` when the range has any; the sheet says so. Other branches that point into the range move along when `rebase.updateRefs` is on.

When a step stops (a conflict, an *edit*, a *pause here*, or a failing hook), [the operation banner](#131-the-operation-banner) takes over.

### 12.4 Revert and cherry-pick

- **Revert** makes a new commit that undoes the selected commit, or one per commit for a selection, newest first. For a merge commit the sheet asks which parent to keep (the first by default).
- **Cherry-pick** copies the selected commits onto the current branch, oldest first. Options: *Add "cherry picked from" to the message* (`-x`), *Apply without committing*, and what to do with a commit that becomes empty (skip by default).
- From a file in a commit: **Revert This File's Change** and **Cherry-pick This File's Change** apply only that file's part to the working tree, unstaged. From a hunk: the same for the hunk. If the patch does not apply cleanly, a three-way merge is tried and conflict markers are left in the file, with a message naming it.

### 12.5 Reset

**Reset *branch* to This Commit…** opens a sheet with the four ways, each in plain words, and what you will have afterwards for this repository right now:

| Mode | Staged changes | Working tree |
| --- | --- | --- |
| **Soft** | kept, plus the difference to the old HEAD | untouched |
| **Mixed** (default) | cleared | untouched; the difference shows as unstaged changes |
| **Keep** | cleared | moved to the commit, keeping your uncommitted changes; refuses when they overlap |
| **Hard** | cleared | made equal to the commit; **uncommitted changes are discarded** |

Under the table: the number of commits that will no longer be on the branch and whether any other reference still holds them. Hard takes a snapshot first ([Safety](#23-safety)) and its button is labelled **Discard Changes and Reset**.

### 12.6 Undo and redo

**Repository › Undo *action*** (`⌘Z` when no text field has the focus) and **Redo** work on a list of the actions done from File Commander in this repository. The list is ours; it does not depend on the reflog still holding an entry.

- **What is recorded.** For every changing action: its name, the time, each reference that moved with its old and new value, where HEAD pointed, the upstream settings it changed, and a snapshot when uncommitted work could be lost. Snapshots are ordinary Git objects kept alive by references under `refs/file-commander/`, which are never pushed and never shown in our lists.
- **What undo does.** It puts those references back, compare-and-swap: if a reference is no longer where the action left it (something else moved it), undo stops and says which one. Then it restores the index and working tree for that kind of action.

| Action | Undo gives you |
| --- | --- |
| Commit | The commit gone from the branch, its changes staged, its message back in the message box |
| Amend, Edit Message | The previous commit back; the amended difference staged |
| Checkout | The previous branch or commit checked out |
| Create, rename, delete a branch or tag; change an upstream | The reference and its upstream as they were |
| Merge, pull, rebase, cherry-pick, revert, reset, every history edit | The branch where it was, the working tree as before the action |
| Discard, delete untracked files, hard reset | The files back from the snapshot |
| Stash, pop, apply, drop, clear | The stash list and working tree as before |

- **What is not undone.** Anything on a remote: push, deleting a remote branch or tag. They appear in the list, marked, and undo steps over nothing: it stops at them with "Push can't be undone here". Undoing a commit that has since been pushed warns like any history edit.
- **Staging is not in the list.** Stage and unstage are reversed by doing the opposite.
- **Recent Actions** (in the [command log](#18-command-log-and-status)) shows the list with times, and lets you undo back to a point after showing what that involves.
- Entries are dropped after 30 days or beyond 200 per repository ([Settings](#21-settings)); their snapshots go with them.

## 13. Operations in progress and conflicts

### 13.1 The operation banner

A merge, rebase, cherry-pick, revert or patch series that stops half-way leaves the repository in a state Git remembers. The Git view shows it wherever you are in the repository, also after a restart, and also when the operation was started in a terminal.

- **The banner** names the operation and where it stands: *Rebasing feature onto main: commit 3 of 7, "subject"; 2 files in conflict.* For a rebase, a disclosure lists the steps done, the current one and those to come.
- **Continue** is enabled when no conflict is left; it commits the step with the message in the message box (prefilled by Git) and goes on. **Skip** (rebase, cherry-pick, patch series) drops the current commit. **Abort** returns the repository to how it was before the operation started; it asks first when resolutions would be thrown away.
- **Why it stopped** is said in words: conflicts; a commit that became empty (**Skip** or **Commit Anyway**); an *edit* or *pause* step of a plan (**Continue** when ready); a hook that failed (with its output).
- While an operation is in progress, commands that would tangle it (checkout, another merge, pull, history edits) are disabled with the reason. Staging, editing, the merge editor, stash and browsing work.
- The working tree row and the repository tab show the state. The History list marks the commits involved: the one being applied, the target, and for a merge both tips.
- A bisect in progress, which we don't drive, is shown as a banner with **End Bisect**, so the view is never silently in an odd state.

### 13.2 Conflicted files

The **Conflicts** section of the Changes page lists each file with what happened, in words: *both changed*, *both added*, *deleted here, changed there*, *changed here, deleted there*, *renamed differently*, and for a submodule *points to different commits*.

| Command | Does |
| --- | --- |
| **Resolve** (`Return`, double-click) | Opens the merge editor for a text file. |
| **Take Ours**, **Take Theirs** | Uses one side's whole file and stages it. The menu items name the sides by what they are: *Take main's Version*, *Take feature's Version*. |
| **Keep the File**, **Delete the File** | For a conflict where one side deleted it. |
| **Mark as Resolved** | Stages the working-tree file as it is; warns when conflict markers are still in it. |
| **Mark as Unresolved** | Puts a staged file back into conflict, recreating the markers. |
| **Open in Editor** | For those who prefer resolving in the file; the Editor shows Git's markers. |

"Ours" and "theirs" are confusing words, and in a rebase they are the other way round from what people expect. Everywhere, the two sides are labelled by name: the branch or commit you are on or building, and the one being merged or applied. The words *ours* and *theirs* appear only in tooltips, for those who think in Git's terms.

Unfolding a conflicted file's row, without opening the merge editor, shows its diff with the conflict regions marked, read-only.

### 13.3 The merge editor

A pinned page with three panes in the text area:

```text
| pane_model.cpp       2 of 5 conflicts left        Base  Save and Stage |
+----------------------+------------------------+------------------------+
| main (current)       | Result                 | feature (incoming)     |
|  40 auto w = make(); |  40 ▸ unresolved ◂     |  40 auto w = make(r);  |
|  41 w.start();       |  41                    |  41 w.start(true);     |
|  42                  |  42 log("started");    |  42 log("started");    |
```

- **Left** and **right** are the two sides, read-only. **Result**, in the middle, is the file being produced and can be edited freely. All three have the file's syntax colors and scroll together, kept aligned line for line by filler.
- **What starts in Result**: everything the two sides don't disagree on is already merged (changes made on one side only, and identical changes made on both). Each real conflict is an *unresolved* block.
- **On a conflict**: **Take Left** (`⌥←`), **Take Right** (`⌥→`), **Take Both** (`⌥⇧→`: left then right; again for right then left), **Take Neither**, or type in the block. A block taken or edited becomes *resolved*, tinted differently, and can be reset to unresolved. Arrows drawn at the block's edges in the side panes do the same by mouse.
- **Also on a change that merged by itself**: the same commands, to overrule the automatic choice. Such blocks are tinted lightly in the side they came from.
- **Next Conflict**, **Previous Conflict** (`⌥↓`, `⌥↑`) move through unresolved blocks; the header counts what is left.
- **Base** shows the common ancestor's text in a fourth pane under Result, aligned with it, for seeing what each side changed.
- **Edited by hand** lines in Result carry a mark in the gutter, so that it is clear afterwards what was typed rather than taken.
- **Save and Stage** writes the file and marks it resolved. With conflicts left it asks: *2 conflicts are unresolved; they will be saved with conflict markers.* **Save Without Staging** is in the arrow's menu. `git.trim_on_merge_save` removes trailing spaces from lines that were edited.
- **Cancel** closes without writing; it asks when anything was resolved. Leaving the page (another selection, another tab, another face) does not close it: it is pinned, shows a dot, and its text survives a restart.
- **If the file was already edited** by hand since the conflict arose, opening asks: **Continue from the File** (the remaining markers become the unresolved blocks) or **Start Over from the Three Versions**.
- After the last file is resolved, the banner's **Continue** lights up and the focus offers it.
- The same editor serves `fc git mergetool` ([17.7](#177-command-line)), with file paths instead of index stages.

## 14. Search

Search answers "which commits…". It narrows the History list while you type. It is also the engine behind file history, folder history and line history ([section 15](#15-file-history-blame-and-the-tree-at-a-commit)).

### 14.1 The query language

The language is ours. It follows the `field:value` habit of mail and issue trackers so that it needs little explaining.

```text
query   = or
or      = and { "or" and }
and     = unary { [ "and" ] unary }        two terms side by side mean "and"
unary   = [ "not" | "-" ] primary
primary = "(" query ")" | field ":" value | value
value   = word | '"' any text '"' | "/" regular expression "/"
```

A value with no field is matched against the commit message. Matching ignores case unless the value has an upper-case letter. A bare value of 7 to 64 hexadecimal digits also matches a commit whose hash starts with it.

| Field | Matches commits… | Example |
| --- | --- | --- |
| `message:` | whose message contains the text (the default field) | `message:"null check"` |
| `subject:` | whose first line contains the text | `subject:fix` |
| `author:` | whose author name or email contains the text; `author:me` is the identity in the repository's configuration | `author:ana` |
| `committer:` | the same for the committer | `committer:me` |
| `hash:` | whose hash starts with the value | `hash:73448d1` |
| `tree:` | whose tree hash starts with the value | `tree:4b825d` |
| `on:` | reachable from a branch, tag or any revision | `on:release/2.1` |
| `range:` | in a Git range | `range:main..feature` |
| `path:` | that change a path matching a pattern; `*` stays inside one folder, `**` crosses folders; a pattern ending in `/` means everything below | `path:macos/**/*.swift` |
| `file:` | that change this one file, following its renames | `file:commands.cpp` |
| `lines:` | that change these lines of the `file:` in the same query | `file:app.cpp lines:120-180` |
| `text:` | that add or remove an occurrence of the text | `text:"kMaxLanes"` |
| `regex:` | whose added or removed lines match the expression | `regex:/TODO\(\w+\)/` |
| `before:`, `after:` | made before or after a moment | `after:2026-10 before:2026-11-15` |
| `date:` | made within a day, month or year | `date:2026-11` |
| `parents:` | with this many parents; `>`, `>=`, `<`, `<=` allowed | `parents:>1` |
| `is:` | `merge`, `root`, `signed`, `unsigned`, `mine`, `local` (on no remote branch yet), `pushed`, `shown` (drawn in the graph with the present visibility), `head` (reachable from HEAD), `stash` | `is:local -is:merge` |

Moments are `YYYY`, `YYYY-MM`, `YYYY-MM-DD`, optionally `THH:MM[:SS]` and a zone (`Z`, `+01:00`); without a zone they are local time. Relative forms: `today`, `yesterday`, and a number with `h`, `d`, `w`, `m`, `y` meaning that long ago (`after:2w`). Dates use the committer date, or the author date when the History list is ordered by author date.

Rules that keep results unsurprising:

- `path:`, `file:`, `text:` and `regex:` look at what a commit changed against its first parent. Merge commits are left out of those terms unless the query says `is:merge` or `parents:`.
- `lines:` needs exactly one `file:` and can't be combined with `path:`.
- A query that can't be parsed is not run. The field shows where it stops making sense ("`lines:` needs a `file:`") and the list keeps the last good result.
- The scope is every reference, hidden or not, plus stashes when `is:stash` is used. `is:shown`, `on:` and `is:head` narrow it.

### 14.2 Using it

- **Search** (`⌘F` in the Mac preset, `F3` in the Commander preset: the key that finds files in Files) puts the focus in the search field of the toolbar, with the last query selected.
- Results replace the graph with a flat list in History order, with the number found and a spinner while slower terms are still running. Matched text is marked in the subject, in the message on the Commit page, and in diffs for `text:` and `regex:`.
- With a `path:`, `file:`, `text:` or `regex:` term, the Commit page shows only the files that matched. **Show All Files** on the page lifts that for one commit.
- Completion offers field names, then values: authors and committers seen in the history, references for `on:`, paths of HEAD for `path:` and `file:`, the list for `is:`. `Tab` accepts, as in the palette.
- `Esc` clears the field and brings the graph back with the selected commit still selected and in view. `Esc` in an empty field gives the focus back to the History list.
- The last 30 queries of a repository are kept and offered under the field (`↓` in an empty field). **Search › Save Query** names a query; saved queries of a repository are listed in the palette as *Search: name*.
- Menus put queries together for you: **Search Commits on This Branch** (`on:`), **Search by This Author** (`author:`), **History of This File** (`file:`), **History of These Lines** (`file:` and `lines:`), **History of This Folder** (`path:folder/`).

### 14.3 How a query runs

- The engine already holds the loaded history in memory ([section 20.3](#203-the-engine)). `message:`, `subject:`, `author:`, `committer:`, `hash:`, `tree:`, `parents:`, dates and most of `is:` are answered from that table without starting Git, so they keep up with typing. Message bodies are not in the table: a word is matched against subjects at once and against bodies by one `git log --grep` that follows.
- `on:`, `range:`, `path:`, `file:`, `lines:`, `text:`, `regex:`, `is:local` and `is:pushed` each become one `git log` or `git rev-list` that streams hashes. The engine combines the sets itself: `and` intersects, `or` unites, `not` subtracts from the scope. Git is never asked to express `or` or `not`.
- Terms that need Git start 150 ms after the last key press. A changed query cancels the processes of the old one. Results appear as they arrive; the list is not reordered under the cursor, new matches are inserted in History order.
- The answer to a slow term (`text:`, `regex:`, `lines:`) is cached for the session, keyed by the term and the positions of the references it depended on.

## 15. File history, blame and the tree at a commit

### 15.1 File and line history

- **File History** on any file (in a diff, a file list, a pane in Files, the Editor) fills the search field with `file:path` ([14](#14-search)): the History list becomes the commits that changed the file, following it through renames, and each Commit page shows only that file, unfolded. A rename step is marked in the list (*renamed from old/path*).
- **History of These Lines**, on a selection in a diff, a file view, blame, or the Editor, adds `lines:from-to`: the commits that touched those lines, each showing how the lines looked before and after. The range is tracked back through the edits.
- **Folder History** on a folder: `path:folder/`.
- Arrow keys in the list walk through the file's versions; the diff stays on the same file. **Compare with Working Tree** and comparing two selected versions work as for commits.
- `Esc` returns to the full history.

### 15.2 Blame

**Blame** on a file opens a pinned page: the file's text as of a commit (the working tree by default), with a margin that says for every line which commit last changed it.

```text
| app_model.cpp   as of master         Ignore Whitespace  Follow Moves   ‹ › |
| 73448d1 Ana    3 d  | 208     case Cmd::open_in_editor:                    |
|                     | 209         return open_in_editor(ctx);              |
| 5ac6773 Ivo   2 mo  | 210     case Cmd::new_file:                          |
| 9c32ce5 Ana   1 y   | 211         break;                                   |
```

- **The margin** shows, on the first line of each run of lines from one commit, the short hash, the author and the age; all lines of the run carry a strip in an age color, from fresh to old (`git.blame.age1`…`8`). Lines changed but not committed read *Not committed*; staged ones *Staged*. The margin's width adapts and can be reduced to the strip alone.
- **The cursor's line** selects its commit: the run is emphasized, every other run from the same commit is tinted, and the header shows that commit's subject. `Return` (or a click on the margin) selects the commit in the History list and shows its page in the *Selection* tab, leaving blame open.
- **Blame Before This Change** on a line re-blames the file as of the parent of that line's commit, at the same line, following a rename if the file had another name then. **Back** and **Forward** (`‹ ›`) walk through the blames visited. This is how you dig through a reformatting commit to the change that mattered.
- **Options**: *Ignore Whitespace*; *Follow Moves* within the file and across files (the margin then also names the file a line came from); *Skip Listed Commits* when the repository has an ignore-revisions file (`blame.ignoreRevsFile`), with **Add This Commit to the List**.
- **Hover** on the margin shows a card: author, date, subject, the first lines of the body, the totals.
- The text has syntax colors and can be searched and copied. **Open in Editor** goes to the same line of the working-tree file. **History of These Lines** works from here.
- Blame fills in as Git reports it: the text appears at once, the margin from the most recent commits backwards, with a progress mark in the header. It can be closed before it finishes.
- Blame of a binary file is refused in words.

### 15.3 The tree at a commit

- **All Files** on a Commit page (and **Tree at This Commit**) replaces the changed-file list by the complete tree as of that commit: folders unfold one level at a time, files show their size, files changed by this commit keep their status letter. The filter matches names; **Find File…** (`⌘P`-style matching over all paths of the tree) jumps to one.
- A file row unfolds to its contents, read-only, with syntax colors; images and other binary files as in [8.5](#85-images-and-binary-files).
- Commands on a file or folder there: **Open This Version** (pin), **Save a Copy…** (a folder is saved with everything below it), **Compare with Working Tree**, **Restore This Version to the Working Tree…**, **File History**, **Blame** as of this commit, **Copy Path**.
- In a sparse checkout, folders that are not checked out are marked.
- A later idea, not in this version: opening a commit's tree as a read-only location in a file pane, the way an archive opens, so that files of any commit can be copied out with the usual Copy.

## 16. Submodules, worktrees, LFS, patches, workflows

### 16.1 Submodules

- **Listed** in the References panel by path, each with the commit it is on (a branch name when on one), and marks: *not initialized*, *changed files* (count of modified and untracked), *different commit than recorded*, *URL differs from `.gitmodules`*.
- **On the Changes page** a submodule whose commit changed is a row like a file. Its "diff" is the list of commits between the recorded and the present commit (or "moved back by 3"), not a text diff. Staging it records the new commit.
- **Commands**: **Add Submodule…** (URL, path, branch), **Initialize**, **Update** (to the recorded commit), **Sync URL**, each for one submodule or for all, recursively; **Remove…** (deinitialize and remove from the index, with confirmation); **Open** as a repository tab, which keeps a way back to the parent (the tab title reads *parent › submodule*).
- A submodule that is not initialized opens nothing; the row offers **Initialize**.
- After a checkout, pull or merge that moves a recorded submodule commit, a banner offers **Update Submodules**; `git.update_submodules` set to *always* does it without asking.

### 16.2 Worktrees

- **Listed** with folder name, path, the branch or commit checked out, and *locked* or *missing* marks. The worktree you are in is marked.
- **Commands**: **New Worktree…** (folder, defaulting to a sibling of the repository named *repo-branch*; an existing branch, or a new branch and its start), **Open** (as a repository tab), **Show in Files** (the folder in the focused pane), **Lock…** with a reason, **Unlock**, **Remove…** (refuses with uncommitted changes unless confirmed; a locked one needs a second confirmation), **Prune** missing ones.
- Branch rows show which worktree holds them ([References panel](#91-the-references-panel)).

### 16.3 LFS

Needs the `git-lfs` program. When a repository uses LFS and the program is missing, a banner says so once, and LFS files are shown as the small pointer files they are, labelled as such.

- **Marks**: an LFS badge on files stored with LFS, in every file list. A lock badge with the owner's name on locked files.
- **Diffs** compare the real contents when they are present locally; otherwise the page shows sizes and **Download** for that file.
- **Commands**: **Track with LFS…** on a file (offers the file, its extension `*.psd`, or its folder as the pattern, and shows the line it will add to `.gitattributes`), **LFS Patterns…** (list, edit, remove), **Lock**, **Unlock** (and **Force Unlock…**), **Fetch LFS Files**.

### 16.4 Patches

- **Create Patch…** from: a commit or a selection of commits (one file per commit, or one file for the series, in mail format so that authorship survives); one file of a commit; the staged changes; the unstaged changes; selected files on the Changes page. The save sheet starts in the focused pane's folder of Files mode. **Copy as Patch** puts the same text on the clipboard.
- **Apply Patch…** from a file or the clipboard. The sheet shows what the patch touches and whether it applies cleanly (checked without changing anything). A mail-format patch offers *Apply as commits*; any patch offers *Apply to the working tree* and *Apply and stage*. *Use a three-way merge if it doesn't apply* is on by default.
- A `.patch` or `.diff` file selected in a file pane has **Apply as Patch in Git** in its context menu when the pane's folder is in a repository.

### 16.5 Branch workflows

Some teams name branches by convention and start and finish them in fixed ways (the "git flow" scheme: long-lived *main* and *develop*, short-lived *feature/*, *bugfix/*, *release/*, *hotfix/*, *support/*). We support the scheme itself, natively, without requiring the `git-flow` extension:

- **Set Up Branch Workflow…** writes the scheme's settings to the repository's configuration using the same keys the extension uses (`gitflow.branch.*`, `gitflow.prefix.*`), so a repository set up by either works with both.
- **Start…** (kind, name): creates the branch from the right base. **Publish**: pushes it and sets the upstream. **Finish…**: merges it where the scheme says (a feature into *develop*; a release or hotfix into *main* and back into *develop*, with a tag), then deletes it, each step optional in the sheet and shown before it runs. **Rebase on Base**.
- On a branch whose name has one of the prefixes, the context menu offers the Finish, Publish and Rebase that fit.
- The commands are hidden in a repository that has no workflow set up, except **Set Up Branch Workflow…** in the palette.

This is the last thing to build ([Milestones](#26-milestones)). [Custom commands](#176-custom-commands) cover other conventions.

## 17. Commands, keys, menus

### 17.1 Commands and the palette

- Every action in this document is a **command** in the app's catalog, with an ID that starts with `git_` (`git_commit`, `git_stage`, `git_new_branch`, `git_pull`, …), a title, a menu, a help line, and default keys for both presets. The three mode commands are `show_files`, `show_editor` (today's `switch_to_file_commander`, kept as an alias) and `show_git`.
- Commands get a **scope**: *global* (palette, Activity, the mode commands, tabs, Refresh, text size), *files*, or *git*. Today the scope field exists but the app ignores it; with three modes it is enforced: a key is looked up among the global commands and those of the shown mode only.
- **The palette** in Git mode lists global and Git commands, ranked as now. A Git command that can't run at the moment is listed dimmed with the reason ("no repository", "nothing staged", "not on a branch"), not hidden, so that it can be found and rebound.
- **Commands that need a choice** (a branch, a tag, a remote, a stash, a commit) take it from what is selected. Run from the palette with nothing suitable selected, they continue in the palette as a picker of that kind. Pickers match like the palette and show details at the right (a branch's upstream and age, a commit's subject).
- **Commands with options open a sheet**, as Copy and Delete do. Each such sheet has a line at the bottom with the git command it will run, which changes as you change options, and can be copied. Holding `⌥` while choosing a default action (the Pull button, `F5`) opens its sheet instead of running the default.

### 17.2 Keys

Defaults for the two presets. The context column says where the focus must be; the same key means different things in different areas, never different things in the same area. Everything is rebindable in Settings › Keys and from the palette, per preset. Keys of the Files mode keep their meaning where there is an obvious counterpart, so that the hands already know them.

| Command | Context | Commander preset | Mac preset |
| --- | --- | --- | --- |
| Switch to Git, and back to where you were | anywhere | `⇧F10` | `⌃⌘G` |
| Switch to Editor | Git | `F10` | `⌃⌘E` |
| Command palette | anywhere | `F1` | `⇧⌘P` |
| Next area, previous area | Git | `Tab`, `⇧Tab` | `Tab`, `⇧Tab` |
| References, History, Detail | Git | `⌃1`, `⌃2`, `⌃3` | `⌘1`, `⌘2`, `⌘3` |
| New, close, previous, next repository tab | Git | `⌃T`, `⌃W`, `F11`, `F12` | `⌘T`, `⌘W`, `⌃⇧⇥`, `⌃⇥` |
| Switch Repository… | Git | `⌃P` | `⌘P` |
| Refresh | Git | `⌃R` | `⌘R` |
| Search the history | lists | `F3` | `⌘F`; `⇧⌘F` from anywhere |
| Find in the text (Fresh's find) | the live editor: an inline editor with the focus, a text area | `F3` | `⌘F` |
| Filter references | Git | `⌃F` | `⌥⌘F` |
| Rename (branch, tag, remote, tab); Edit Message (commit) | a row | `F2` | `Return` on a name, else menu |
| Open in Editor (the file, on the same line) | a file row, the live editor | `F4` | `⌘O` |
| Show in Files | a file, a repository | `⌃→` / `⌃←` (right or left pane) | `⌥⌘→` / `⌥⌘←` |
| Pull, Fetch | Git | `F5`, `⇧F5` | `⌥⌘↓`, `⌥⇧⌘↓` |
| Push | Git | `F6` | `⌥⌘↑` |
| New Branch… | Git | `F7` | `⇧⌘B` |
| Check Out… (picker) | Git | `⌃⇧B` (`⌃B` is the global Bookmarks) | `⌘B` |
| Delete (branch, tag, remote, stash); Discard (changed file, hunk, lines); Delete (untracked file) | a row, a diff | `F8` | `⌘⌫` |
| Stage or unstage, then move down | a file on the Changes page | `Space` | `Space` |
| Stage or unstage the hunk, or the selected lines | the live inline editor on the Changes page | `Space` | `Space` |
| Stage by pattern…, Unstage by pattern… | Changes page | `+`, `-` | `+`, `-` |
| Stage All, Unstage All | Changes page | `⌃A`, `⌃⇧A` | `⇧⌘A`, `⇧⌘U` |
| Commit | Changes page | `⌘↩` | `⌘↩` |
| Focus the commit message box | Changes page | `⌃M` | `⌃⌘M` |
| Earlier messages | commit message box | `⌃⌥↑` | `⌃⌥↑` |
| Stash Changes, Pop Latest Stash | Git | `⌃S`, `⌃⇧S` | `⌥⌘S`, `⌥⇧⌘S` |
| Undo, Redo the last action | not in the message box or an editable text area | `⌃Z`, `⌃⇧Z` | `⌘Z`, `⇧⌘Z` |
| Open (a commit: go to its files; a file: unfold it and go into its diff; a branch: check out) | a row | `Enter` | `Return` |
| Back to the row, then to the list | an inline editor, a file list | `Esc` | `Esc` |
| Go to parent, child, second parent | History | `⌥↓`, `⌥↑`, `⌥⇧↓` | the same |
| Next, previous change | a diff | `⌥↓`, `⌥↑` | the same |
| Next, previous file | a diff, a file list | `⌥⇧↓`, `⌥⇧↑` | the same |
| Next, previous conflict | merge editor | `⌥↓`, `⌥↑` | the same |
| Take left, take right, take both | merge editor, on a conflict | `⌥←`, `⌥→`, `⌥⇧→` | the same |
| Back, Forward | Git | `⌃[`, `⌃]`, mouse buttons 4 and 5 | `⌘[`, `⌘]`, mouse buttons 4 and 5 |
| Go to HEAD, Go to Working Tree | Git | `⌃H`, `⌃0` | `⌘↑`, `⌘0` |
| Go to Reference…, Go to Commit… | Git | `⌃G`, palette | `⌘J`, palette |
| Unfold, fold | a file row, a group, a merge in History | `→`, `←` | `→`, `←` |
| Unfold All, Fold All | a file list | `⌥→`, `⌥←` | `⌥→`, `⌥←` |
| Unified or side by side | a diff | `⌃D` | `⌃⌘D` |
| More context, less context, whole file | a diff | `⌃=`, `⌃-`, `⌃\` | `⌃⌘=`, `⌃⌘-`, `⌃⌘\` |
| Zoom the text area | a text area | `⌃⇧F` | `⇧⌘↩` |
| Wrap Paragraph | commit message box | palette | palette |
| Pin as a page | a file | `⌥Return` | `⌥Return` |
| Ignore whitespace | a diff | `⌃⇧W` | `⌃⌘W` |
| Ignore unimportant differences | a diff | `⌃⇧U` | `⌃⌘U` |
| Blame, File History | a file | `⌃L`, `⌃⇧L` | `⌃⌘B`, `⌃⌘H` |
| Command log | Git | `⌃⇧E` (`⌃E`, the error list, is global) | `⌥⇧⌘E` (`⌥⌘E` is the error list) |
| Continue the operation in progress | Git, while one is in progress | `⌘↩` | `⌘↩` |

Notes:

- `Esc` goes one level out: from an inline editor to its file's row, from there to the History list. It never discards anything; in an editable text area with unsaved text it asks.
- Typing in a list filters or jumps as it does in a pane ([History](#55-moving-around), [References](#92-filtering-and-visibility), file lists).
- In the Editor, `⇧F10` (or your key for `show_git`) is taken by the app before Fresh sees it, as `F10` is today. In the terminal fallback of the editor only one switch key can be handed to Fresh, so Git is reached with the toolbar switch there.
- Keys the system takes (`F11`, `⌃←`, `⌃→`, function keys without `Fn`) have the same remedies as in [the macOS app](../macos_app.md#keys).
- The table is the proposal ([D8](#2-decisions)). It avoids the shortcuts macOS keeps for itself (`⌥⌘D`, `⌥⌘M`, `⌥⌘W`, `⌥⌘H`, `⌥⌘Q`, `⌃⌘Q`, `⌃⌘F`); it is checked against both presets for clashes when the catalog entries are written.

### 17.3 Menus

While Git is shown the menu bar holds Git's menus, as it holds Fresh's while the Editor is shown:

| Menu | Contents |
| --- | --- |
| **File Commander** | As now. |
| **File** | New Tab, Open Repository…, Clone…, Create Repository…, Switch Repository…, Open Recent, Reopen Closed Tab, Close Tab, Rename Tab… |
| **Edit** | Undo and Redo (the last Git action, or text when the message box or an editable text area has the focus), Cut, Copy, Paste, Select All, Copy Hash, Copy as Patch, Find (Search) |
| **View** | Files, Editor, Git; layout; References panel; History options (order, unfold merges, stashes, current branch only, first parents only, columns); Files as Tree, Unfold All, Fold All; diff options (style, context, whitespace, wrapping, whole file); Command Log; text size; appearance |
| **Repository** | Fetch, Pull, Push and their sheets; Stash commands; Remotes; Submodules; Worktrees; LFS; Apply Patch…; Edit Ignore File, Edit Attributes File; Show in Files; Refresh; Repository Settings… |
| **Branch** | New Branch…, Check Out…, Merge…, Rebase…, Rebase Interactively…, Rename…, Delete…, upstream commands, Compare with Current Branch, New Tag…, workflow commands |
| **Commit** | Commit, Amend, Commit Without Hooks, Amend Without Hooks, Commit with Options…, Stage and Unstage commands, Discard…, Edit Message, Edit Contents, Squash, Fix Up, Move, Drop, Cherry-pick, Revert, Reset…, Create Patch… |
| **Go** | Back, Forward, parent, child, HEAD, Working Tree, Go to Reference…, Go to Commit…, next and previous change, file, conflict; File History, Blame, Tree at This Commit |
| **Transfers**, **Window**, **Help** | As now. Help lists the Git chapter of the tutorial. |

Context menus hold the same commands, filtered to the thing clicked. Every context menu can be opened from the keyboard with `⌃Return`.

### 17.4 Mouse

Single click selects, double-click opens (the Open row of the keys table). File rows and hunk header lines carry their buttons (Stage, Unstage, Discard, Delete); the eye of a reference row shows on hover. All of them are also reached by key or menu. Mouse buttons 4 and 5 go back and forward. Right-click opens the context menu of the row under the pointer without changing a multi-selection it is part of.

### 17.5 Dragging

Dragging is a shortcut to commands that exist elsewhere; each drop opens the same sheet as the command, so nothing happens by a slip of the hand.

- A branch onto another branch, in the References panel or as labels in the History list: **Merge** or **Rebase** (a small menu at the drop).
- A commit or a selection of commits onto the working tree row: **Cherry-pick**.
- A local branch onto a remote: **Push**.
- File rows between the sections of the Changes page: stage and unstage, without a sheet.
- Files dragged out of a file list to the Finder or another app are copies of that version.
- A folder dropped on the repository tabs opens it.

### 17.6 Custom commands

Users add their own Git commands in `git_commands.json` in the profile; **Repository › Custom Commands…** edits it with a form.

```json
[
  {
    "id": "prune_remote",
    "title": "Prune {remote}",
    "where": ["remote"],
    "run": ["remote", "prune", "{remote}"],
    "confirm": false
  },
  {
    "id": "fixup_into",
    "title": "Commit as Fixup of…",
    "where": ["palette", "changes"],
    "run": ["commit", "--fixup", "{pick:commit}"],
    "confirm": true
  }
]
```

- `run` is the argument list given to `git`; it is never passed to a shell. Other programs can't be run.
- **Placeholders** from the selection: `{repo}`, `{git_dir}`, `{head}`, `{branch}` (current), `{commit}`, `{short}`, `{ref}`, `{remote}`, `{tag}`, `{stash}`, `{path}`, `{line}`, `{message}` (the message box's text), `{submodule}`, `{worktree}`. A placeholder inside a longer argument is filled in place (`"origin/{branch}"`).
- **Questions**: `{pick:branch}`, `{pick:local_branch}`, `{pick:remote_branch}`, `{pick:tag}`, `{pick:ref}`, `{pick:commit}`, `{pick:remote}`, `{pick:stash}`, `{ask:Label}` for free text. Each opens the matching picker before the command runs.
- `where` places it: `palette` always; and the context menus `branch`, `remote_branch`, `remote`, `tag`, `stash`, `commit`, `file`, `changes`, `submodule`, `worktree`. A command is offered only where all its selection placeholders can be filled.
- Custom commands appear in the palette as *Git: title*, can be given keys, run in the repository's queue, and are logged like built-in ones. `confirm` shows the filled-in command first. After any custom command everything is read again.
- A command that needs an editor or a terminal (`git rebase -i` without a plan, `git add -p`) fails with a message saying so; there is no terminal in the Git view.

### 17.7 Command line

The app bundle's `fc` program gains subcommands that talk to a running File Commander, or start it:

| Command | Does |
| --- | --- |
| `fc git [path]` | Shows the Git view on the repository of `path` (default: the current folder). |
| `fc git log <file>` | File history. `fc git log <file>:<from>-<to>` for a line range. |
| `fc git blame <file>[:<line>]` | Blame, at that line. |
| `fc git search <query>` | The search with that query. |
| `fc git mergetool <base> <ours> <theirs> -o <merged>` | Opens the merge editor on those files and waits until it is saved or cancelled; exit status 0 only when saved with no conflict left. Set up with `git config merge.tool fc` and `git config mergetool.fc.cmd 'fc git mergetool "$BASE" "$LOCAL" "$REMOTE" -o "$MERGED"'`; **Settings › Git** has a button that writes those. |

## 18. Command log and status

### 18.1 Status

- A **status strip** at the bottom of the Git view, above the app's error lines, shows the command that is running: its name ("Pushing master to origin"), Git's own progress when it reports one (objects received, percentage, speed), elapsed time, and **Cancel**. With nothing running it shows the last command's result for a few seconds, then the repository's state in a few words (branch, ahead and behind, change counts).
- **Cancel** interrupts Git (its whole process group) and then reads the state again. If cancelling leaves an operation half done (a rebase stopped mid-way), the operation banner explains it.
- **Git commands are not file jobs.** The file job queue runs one job at a time and a paused job holds it; Git commands must not wait behind a copy. Each repository has its own queue: one changing command at a time, reads alongside. Running Git commands of all repositories are listed in the **Activity** window under their own heading, with Cancel, so a long clone or fetch can be watched from Files.
- **Failure** puts one line in the app's error lines ("Push failed: the remote has commits you don't have") with **Details**, which opens the log entry. Known failures are translated into what to do next: a rejected push, no upstream, a failed hook (with the hook's output), authentication refused, a lock file, an untrusted repository, uncommitted changes in the way, a detached HEAD about to lose commits. Unknown failures show Git's message unchanged.

### 18.2 The log

**View › Command Log** opens a panel at the bottom of the Git view (or a window, from the panel's menu).

- One entry per command File Commander ran in this repository: the command line exactly as run (quoted for pasting into a shell), the folder, who asked for it (the action's name, or *automatic*), start time, duration, exit status, and the output of both streams in order.
- **Shown by default**: commands that change something, and network commands. **Show Reads** adds the status, log and diff commands the engine runs to draw the view; they are many, so they are kept only in memory, the last 500.
- **On an entry**: **Copy Command**, **Copy Output**, **Run Again** (asks first for a changing command).
- Secrets never reach the log: URLs are stored with any password removed, and askpass answers are not output.
- The log of changing commands is kept per repository in the profile, the last 1 000 entries or 30 days.
- **Recent Actions** is the second tab of the panel: the undo list of [section 12.6](#126-undo-and-redo), each action with the commands it ran.

### 18.3 Showing the command first

Sheets show their command ([17.1](#171-commands-and-the-palette)). Buttons and menu items whose command is fixed show it as a tooltip. `git.confirm_commands` set to *always* shows a confirmation with the full command before every changing command; it is off by default and meant for learning and for careful work on important repositories.

## 19. Credentials, SSH and signing

File Commander stores no password, token or passphrase. Git, its credential helpers, the SSH agent and the Keychain do what they do for the user's terminal.

### 19.1 Prompts

- When Git or SSH needs an answer, it asks through File Commander's existing askpass helper, and the question appears as a sheet over the window, whatever mode is shown: a user name (plain text), a password or token (hidden), a key passphrase (hidden), or whether to trust a host key (the fingerprint shown, **Trust** and **Cancel**). The sheet names the repository, the remote and the command that is waiting.
- The helper learns two things for Git: it is set as `GIT_ASKPASS` as well as `SSH_ASKPASS`, and it tells the app which kind of question it is, so that a user name is not hidden and a password is. Git's prompt text is shown as the sheet's question.
- **Cancel** fails that one command with "cancelled", not with an authentication error.
- If no credential helper is configured and a password was just typed for an HTTPS remote, the sheet has *Remember with the macOS Keychain helper* which sets `credential.helper` to `osxkeychain` for the user. It is not ticked by default.
- A wrong password is reported as Git reports it; the next attempt asks again. File Commander does not retry by itself.

### 19.2 Background commands

Automatic fetch, the fetch that a force push does first, and status reads run with prompting switched off (`GIT_TERMINAL_PROMPT=0`, no askpass). A command that would have needed an answer fails quietly and leaves a mark on the Fetch button: *sign-in needed*; clicking it runs a normal fetch, which may prompt.

### 19.3 Signing

- Commits and tags are signed when Git's configuration says so (`commit.gpgSign`, `tag.gpgSign`, `gpg.format`, `user.signingKey`). The author line shows a signing mark when the next commit will be signed; **Commit with Options…** ([7.6](#76-the-commit-button)) can override it for one commit.
- Rewritten commits ([section 12](#12-editing-history)) are signed again under the same rule.
- A passphrase for an SSH signing key comes through the askpass sheet. GnuPG asks through its own pinentry; when signing fails because no pinentry could show a window, the error says that and points to `pinentry-mac`.
- **Verification** is shown per commit and tag: *good*, *good, key not trusted*, *bad*, *expired*, *revoked*, *key not available*, *can't check* (SSH signatures without an allowed-signers file), or *none*. It is computed for visible rows only. `git.signature_problems` chooses which of these are drawn as problems: none of them, bad only (default), bad and unknown key, or those and unsigned.

### 19.4 Repositories on SSH hosts

For a repository in an SSH tab ([D3](#2-decisions)), `git` runs on that host through the connection File Commander already has, and Git's own remotes are reached *from that host* with that host's keys and helpers. Prompts from there come back to the same sheets where the host allows it ([20.6](#206-repositories-on-ssh-hosts)). Agent forwarding is whatever the user's SSH configuration says; File Commander does not add it.

## 20. Architecture

This section fixes the parts, their borders and the rules between them. It names existing code where the Git view plugs in; it does not prescribe classes beyond that.

### 20.1 The git program

- **Which one**: `git.binary`, else the first `git` on the user's login-shell `PATH` (resolved once at launch, since an app started from the Finder has a bare `PATH`), else `/opt/homebrew/bin/git`, `/usr/local/bin/git`, `/usr/bin/git`. On a Mac without the developer tools `/usr/bin/git` is a placeholder; that is detected, and the start page explains it with **Install Command Line Tools**.
- **Minimum version 2.39.** The version is read once. Flags newer than the minimum are used through a small table with a fallback each: ahead-and-behind in `for-each-ref` (else `rev-list --left-right --count`), dropping empty cherry-picks (else skip when Git stops on one), `--force-if-includes` (else lease only), switching off lazy fetch for background reads (else those reads are skipped in partial clones).
- **How it is started**: an argument list, never a shell; the repository given with `-C`; `--no-pager`; standard input closed unless the command is fed; its own process group so that Cancel reaches children (hooks, ssh); both output streams captured as bytes.
- **Environment**: the app's, with Git's messages forced to English (`LC_MESSAGES=C`, `LANGUAGE` unset, a set `LC_ALL` moved to `LANG`) so that the few messages we must recognize are stable while hooks keep the character set they have in a terminal; `GIT_TERMINAL_PROMPT=0`; the askpass variables ([19](#19-credentials-ssh-and-signing)); `GIT_EDITOR` and `GIT_SEQUENCE_EDITOR` pointing at our helper; `GIT_OPTIONAL_LOCKS=0` for reads; then `git.env`. Per command: `-c core.quotePath=false -c color.ui=false -c log.showSignature=false`.
- **Parsing**: only formats meant for programs (`--porcelain`, `-z`, `--format` with separators we choose). Paths are bytes; they are kept as bytes for arguments and decoded as UTF-8 only for display. Success is the exit status; messages on the error stream are classified into error kinds by a table of patterns, with the full text always kept for the log.
- **No Git state is cached on trust**: after any changing command, what it can have changed is read again.

### 20.2 Parts

```text
 Swift: macos/Sources/FileCommander/Git, GitKit            Fresh, the Git session
 +-------------------------------------------------+        +------------------------+
 | Git view: tabs, References, History, pages,     | scene  | fc_git plugin:         |
 | sheets, menus, status strip, pickers            |<------>| documents -> buffers,  |
 | Text surface host: a second native editor view  | socket | overlays, modes, keys  |
 | on the Git session's scene                      |        +------------------------+
 +-----------------------^-------------------------+
                         | snapshots (values), wake and drain
 +-----------------------+-------------------------+
 | fc_engine facade: fce::git                      |
 | fc_git (C++): repository model, parsers, graph, |---> git, a local process
 | queries, patches, actions, undo, log, watcher,  |---> git on an SSH host (M7)
 | process runner                                  |
 +-------------------------------------------------+
```

| Part | Where | Responsibility |
| --- | --- | --- |
| **`fc_git`** | New static library in the core, sources beside the others, added to the engine bundle | Everything that knows Git: running it, parsing, the model, the graph, queries, patch building, actions with their safety rules, undo, the log, watching, persistence under `git/` in the profile. No UI, no Swift, no Fresh. |
| **Facade** | `fc_engine.hpp` / `fc_engine.cpp`, namespace `fce::git` | Value types and functions for Swift, in the facade's existing style: no Boost or core headers in the header, calls on the main thread, changes announced through the wake callback and collected by `drain()`. |
| **`GitKit`** | New Swift target | View models built from snapshots, the option-to-command mapping of sheets, document descriptors, key and menu tables. Testable without a window. |
| **Git views** | `FileCommander/Git/` | SwiftUI and AppKit views. The History list and the file lists are table views like the pane listing, for the same reasons (speed, keyboard). |
| **Text surface host** | `FileCommander/Git/`, on `FreshKit` | Takes pictures through the Git session's scene and draws them in the page's scroll, with the native controls that sit on rows. Puts the live scene over the editor that has the focus, or over a pinned page's text area, keeps it in step with the page's scrolling, draws native headers, routes keys and focus. Exchanges messages with the plugin. |
| **`fc_git` plugin** | TypeScript, loaded into the Git session | Turns documents into Fresh buffers and decorations; shows and scrolls them on request; reports the live editor's cursor, selection and edits; defines the modes and their keys. Runs no Git. |
| **Editor entry points** | A few commands of the same plugin, loaded into the editing session | *Git: Blame This File* and the like ([3.3](#33-going-to-files-and-the-editor)): they only tell the app what was asked. |
| **Helpers** | Small executables in the app bundle | `fc-askpass` learns Git's prompts. A new `fc-git-editor` is what `GIT_EDITOR` and `GIT_SEQUENCE_EDITOR` point at: it copies the text the engine prepared into the file Git names, and exits. |

No new third-party dependency is needed.

### 20.3 The engine

- **One repository object per open tab**, created on open and kept while the tab lives. It owns: a small pool for reads, which run side by side; a queue for changing commands, one at a time ([Safety](#23-safety) rule 7); one long-lived `git cat-file --batch` for objects; its watchers; its tables.
- **Tables**, each with a revision number that goes up when it changes: configuration, references, history, status, stashes, submodules, worktrees, the operation in progress, the command log, the undo list. `drain()` reports which revisions moved; Swift fetches what it shows.
- **The history table** is compact: fixed-size records (hash, parent positions, author and committer ids, both times, flags, an offset to the subject), names stored once, lanes computed as records arrive. Message bodies are read on demand. The table is never copied across the facade: Swift asks for the rows of a window (`rows(from, count)`), already laid out for drawing.
- **Requests and answers.** A read request (the files of a commit, a diff document, blame) returns a ticket at once; the answer arrives with a later `drain()`. Each request names what it was for (the selection's generation), and an answer for something no longer shown is dropped: latest wins, as the panes do it.
- **Actions.** Every command of sections 7 to 16 is an action with the same life: check preconditions and say why not; build the plan (the git commands, which is also what sheets display); take a snapshot when the plan can lose work; write the undo entry; run in the queue with progress; classify the result; refresh. An action never half-reports: it ends as *done*, *stopped* (an operation is now in progress), *failed* (with a kind, Git's text, and suggestions) or *cancelled*.
- **Refresh.** Triggers (the watcher, the end of a command, Refresh, the app coming forward) set flags; flags are served by the cheapest read that covers them, coalesced as in [4.3](#43-keeping-up-with-changes).
- **Watching.** Today's file change funnel reports direct children of one folder. The Git view needs a recursive mode for the working tree and the listed parts of the Git directory; FSEvents delivers that natively, so the change is in what the funnel filters and reports. Paths under `objects/` and lock files are dropped before they reach the engine's flags.
- **Threads.** Engine threads never call into Swift. They post to the engine's mailbox and wake the main thread, exactly as jobs and pane reads do. Nothing in `fc_git` blocks the main thread: `fce::git` calls only enqueue or copy.
- **Persistence**: small JSON files under `git/` in the profile, written atomically like the settings.
- **Errors** cross the facade as values, never as exceptions.

### 20.4 Text surfaces

**As built (decided 2026-12-02):** diffs are drawn by File Commander's own view (`macos/Sources/FileCommander/Git/GitDiffView.swift`), the native fallback described below, which wraps and scrolls sideways as [8.3](#83-whitespace-and-wrapping) says. The Fresh surfaces in the rest of this section are not built.

**Syntax colors in the native view (2026-12-03):** they come from File Commander's own tokenizer (`syntax.cpp`), driven by language definitions that are data (`syntax/*.json`, built into the engine), not from Fresh's code. The engine reads each document's new text once (the working-tree file, `git cat-file blob` for the index or a commit; nothing for a new or deleted file), rebuilds the old text from it and the hunks, tokenizes both, and the document arrives with its colors, marks and rule results in one step. The colors are the `syntax.*` colors of the Editor's Fresh theme, resolved as Fresh resolves its `theme` setting (`~/.config/fresh/config.json`, `config_macos.json` over it); Fresh's built-in themes are copied into the app (`Contents/Resources/FreshThemes`) since Fresh keeps them only in its binary. When the theme's lightness differs from the window's, Fresh's built-in theme of the window's lightness is used. Numbers take `syntax.constant` and directives `syntax.keyword`, as in Fresh.

File text in the Git view is Fresh's. A Fresh session shows one buffer at a time, and the design accepts that instead of working around it: **one editor is live, the others are pictures of it.**

| Form | What it is | Used for |
| --- | --- | --- |
| **Inline editor** | Unfolds under a file row, as tall as its text, in the page's scroll. Many can be unfolded. Each is a **picture** of what Fresh drew until it gets the focus; the one with the focus is **live**: a real Fresh editor, read-only. | Every diff and every file's contents that unfolds in a list: the Changes page, Commit pages, comparisons, stashes, the tree at a commit. |
| **Text area** | The live Fresh editor filling the detail area, as one pane or three. | Pinned pages: blame, a file at a revision, a pinned file's diff, the staged-version editor, the merge editor. |

The commit message box is neither; it is a native text box ([7.5](#75-the-commit-message-box)).

**The Git session.** The Git view has its own Fresh session, as the tutorial has its own: a separate identity, started the first time a page needs text and never on the main thread (today's `fresh` command calls are synchronous; the Git view must not inherit that). It is set up bare: no tab bar, status bar, file explorer or menus in its grid, no workspace to restore, no language servers. It is always a *local* session, also for a repository on an SSH host, because it only displays what the engine hands it. **Window › Restart Editor Backend** restarts it together with the editing session; a restart loses nothing, since every document can be handed over again and editable text is mirrored to the app as it changes.

**One live editor.** The session has one scene: one grid of cells showing its active buffer, the same for every client. At any moment that scene is exactly one thing in the Git view: the inline editor that has the focus, or the text area of the pinned page on screen, or nothing. Everything else that is visible is a picture.

**Pictures.** A picture is what Fresh drew for a document: rows of the scene's grid, text and style runs, kept by the app and drawn with the editor's own cell drawing. So a picture looks exactly like the live editor, at any text size. It is taken through the scene itself and asks no new rendering of Fresh:

1. The engine builds the document (below) and writes it to the spool folder.
2. The plugin opens it as a buffer in the Git session, set up as for any pane: the diff language or the file's language, the diff gutter, overlays for changed spans.
3. While the scene is free, the host sizes the grid to the detail area's width and a page of rows; the plugin shows the buffer and scrolls it page by page; the host keeps the rows of each frame. The pages around what is visible are taken first, the rest follow.
4. The host draws the kept rows in a view as tall as the document, inside the page's native scroll view. Scrolling through pictures does not involve Fresh at all.
5. Because the app places the rows, it knows where each one is, and puts native controls on them: the buttons on a hunk's header line, the gap lines that open on a click, the pinned file row. In an unwrapped unified diff a row is a document line by construction: the engine writes gap lines as real lines and uses no folds there. For wrapped and side-by-side documents the rows must say which line they show ([20.5](#205-additions-to-the-fresh-fork)).
6. A picture is retaken when its document changes (after an action, after a change from outside), when the width changes for a wrapped or side-by-side document, and when the theme or the text size changes. The old picture stays until the new one is there; an unfolded editor is never blank.

**Becoming live.** `Return` on the row, or a click into the picture, gives an inline editor the focus:

- The plugin makes that buffer the scene's, at the rows now on screen. The host sizes the grid to the part of the editor that is visible and puts the scene exactly over the picture; a click is passed on, so the cursor lands under the pointer. Nothing moves on screen; a cursor appears.
- While live it is Fresh: its cursor, selection, movement keys, find and copy, in a read-only mode. Fresh's prompts (find, go to line) are drawn natively at the editor's bottom edge, as in the Editor. The Git keys (`Space`, `F8`, `F4`) go to the app, which knows the cursor's line and the selection from the plugin.
- The live editor covers only the part of the document that is on screen. When the page scrolls, the host moves Fresh's view along. During a fast scroll the picture shows, and the live rows return when the scroll settles.
- `↓` on the last line and `↑` on the first leave the editor for the neighboring row.
- Losing the focus (`Esc`, a click elsewhere, the focus going to another editor, another page or another face) freezes it: its picture is retaken without cursor and selection, and the scene is free again.

**Lending the scene.** Sometimes a picture is needed while an editor is live: a hunk staged in the live editor changes the same file's row in Staged Files, or a file changes on disk. The live editor then lends the scene: for that moment it shows its own last frame, the pictures on screen are taken, and it gets the scene back with cursor and selection where they were. Keys typed in between wait. Pictures that are off screen wait until the scene is free.

What needs no focus: reading and scrolling, the buttons on hunk and gap lines, the file rows' buttons, folding, the context menu (which offers **Open in Editor** for the line clicked). What needs the focus: a cursor, selecting and copying text, find, and the keys that stage or discard a hunk or lines.

**A text area is the same live scene, filling the page**, in one of two arrangements of Fresh panes:

| Arrangement | Panes | Used by |
| --- | --- | --- |
| *single* | one | Blame, a file at a revision, a pinned file's diff, the staged-version editor |
| *three-way* | left, result, right; optionally the base under the result | The merge editor |

A pinned page and the page that follows the selection are never on screen together, so a text area and a live inline editor never compete for the scene. Buffers of a page that is not shown stay open in the session (an unsaved merge result is kept); only the scene moves. The host (a second instance of the native editor view, which today exists once) draws the scene's cells in place, puts native header strips above panes, and leaves out whatever chrome is in the grid. Keys bound in the Git scope for the context "a diff", "blame" or "merge editor" go to the app; all other keys go to Fresh, so moving and selecting feel exactly like the Editor. The menu bar stays Git's.

**Documents.** The engine builds a document for whatever is to be shown and writes it to a spool folder (private to this run of the app, removed when the row folds or the page closes). The host sends the plugin a short description with the spool file's path; large text never travels inside scene messages.

| Kind | Made of | Shown with | Inline |
| --- | --- | --- | --- |
| `text` | A file's bytes at a revision, its path, optional line marks | A read-only virtual buffer named after the path, so Fresh picks the language | yes |
| `unified` | Git's unified diff of one file with gap lines written in, plus a line table (kind, old and new numbers, hunk, changed spans, staged or not) | A read-only buffer in Fresh's diff language, which colors each hunk in the file's own language; the diff gutter for numbers; overlays for changed spans | yes |
| `side_by_side` | Old text, new text, the hunks | Fresh's composite view of two hidden buffers, aligned by the hunks, with its changed-span marking | yes |
| `blame` | Text plus runs (commit, author, time, age step) | A read-only buffer with the margin as styled virtual text at the line starts and age strips in the gutter | no |
| `staged_edit` | The staged bytes and the path | An editable buffer named after the path | no |
| `merge` | Left, right, base and starting result texts, plus the block table | Three or four split panes with filler lines for alignment and synchronized scrolling; the result editable | no |

**Messages.** Host to plugin, as scene actions with a JSON argument: `open` (make the buffer for a document), `show` (make a document, or an arrangement of documents, the scene's, from a given row), `scroll` (move the view to a row: for taking a picture page by page, and for following the page's scroll), `update` (a new version of a document), `reveal` (a line, hunk or block), `options` (style, wrapping, whitespace, context, theme colors), `get_text`, `set_text`, `run` (a command such as *take left* or *next change*), `close`. Plugin to host, as a new scene message: `ready`; `shown` (the frames from here on show this document from this row, which is how the host knows what a frame is a picture of); `cursor` (the document, the line's record from the line table, the selection as a range of document lines); `changed` (an editable document's text, sent shortly after typing stops, which is what survives restarts); `text` (the answer to `get_text`); `invoke` (a key of a mode asks for an app command); `activate` (a click on the blame margin or a link); `edge` (the cursor tried to leave by the top or the bottom); `failed`.

**Rules of the border:**

- The host never works out document positions from the look of cells. A picture's rows are document lines by construction or say which line they show; the live editor's positions come from the plugin, in document terms.
- The plugin never runs Git and never reads the repository. Everything on screen is something the engine produced, so it is in the log's reach, obeys the queue, and works the same for an SSH host.
- All changes go through the app: a key or a button in a diff runs an action, the engine answers with an updated document.
- Colors for diff, conflict and blame decoration come from the app's theme with every `options`; text colors are Fresh's theme, as in the Editor.
- **If the Git session can't run** (no usable Fresh), inline editors and text areas fall back to plain native text of the same documents, without syntax colors, with a banner saying so. Committing never depends on the editor being healthy: the message box is native.

### 20.5 Additions to the Fresh fork

Fresh already has what the text surfaces are made of: virtual buffers, read-only modes, the diff grammar with embedded languages, the composite side-by-side view with hunk alignment and changed-span marking, overlays, line indicators, virtual lines and text, scroll synchronization, per-buffer modes with their own keys; and what taking pictures needs: a client can size the grid, and a plugin can show a buffer and scroll it to a line. No new rendering is asked of Fresh. What it lacks for surfaces driven and placed by a host, as work on `fc_main`:

| | Addition | Needed for | Milestone |
| --- | --- | --- | --- |
| 1 | Pass the scene action's JSON argument to plugin handlers (the plugin manager already accepts one; the scene path drops it) | Every host-to-plugin message | M0 |
| 2 | A plugin API and scene message for plugin-to-host events | Every plugin-to-host message | M0 |
| 3 | A session mode or client capability without tab bar, status bar and explorer | The bare Git session | M0 |
| 4 | Pane identity in the scene: the split's label, focus, read-only | Placing the live editor and the panes of a text area | M0 |
| 5 | Each row of a frame names the buffer line it shows; for a composite, the line of each side | Pictures of wrapped and side-by-side documents and the controls on their rows; until then inline editors are unified and unwrapped | M1 |
| 6 | Line and column in FC's open-location routing | Open in Editor on the same line, also on SSH | M1 |
| 7 | Scroll synchronization across three and four panes | The merge editor | M4 |
| 8 | Per-client views of one session | Would let more than one editor be live, and the Git surfaces share the editing session's process | later |

The plugin's source lives in File Commander's repository and is installed into the Git session's plugin folder at start, so that plugin and app change together and only the protocol additions move the Fresh pin; if Fresh can't load it from there, it is bundled in the fork like the other plugins. Fresh's own Git plugins (gutter marks, live diff, its blame and log panels) are untouched and stay what they are in the Editor.

### 20.6 Repositories on SSH hosts

- **The runner is an interface** from the first day: *start this argument list in this folder, stream its output, cancel it*. The local runner spawns a process. The SSH runner (M7) starts `git` on the host through `ssh`, reusing File Commander's control connection for that host, so no new login happens. The remote helper keeps its file-only protocol; Git does not go through it.
- **Reads are batched** to keep the number of round trips per refresh small, and the object reader is one long-lived channel.
- **Watching** is polling: the state of `HEAD` and the index every few seconds while the repository is shown, as SSH tabs are polled today, plus the refresh after each of our own commands.
- **Prompts** on the host (a password for one of *its* remotes) are brought back to the Mac's sheets through a forwarded socket when the host's SSH server allows it; otherwise the command fails with an explanation.
- **Requirements**: `git` of the minimum version on the host. What is missing is said on the start page of that tab.
- **Not different**: the model, the actions, undo, the log, the documents, the UI. Open in Editor uses the editor's existing SSH editing.

### 20.7 What changes in existing code

For M0, before any Git feature:

- **The mode.** The editor's *shown* flag becomes an app-level mode with three values. Every place that asks "is the editor shown" decides three ways: the key router's early return, command dispatch, the listing's focus requests, the sidebar's folding, the editor's menu installation, the saved "editor was open" preference (now "last mode"), the explainer condition, the palette overlay, the window title, and the toolbar's contents.
- **Scopes.** The catalog's scope field is enforced in the key map and the palette; the rebinding check for clashes becomes per scope. The command contract test and the explainer checker learn the *git* scope ([25.4](#254-rules-of-the-existing-gates-that-change)).
- **Menus.** A Git menu set is installed while Git is shown, with the same hold on SwiftUI's command updates that protects Fresh's menu bar.
- **The editor view** becomes instantiable twice (editing session, Git session); only the editing one installs menus and chrome. Its row drawing becomes usable on its own, for drawing the kept rows of pictures.
- **The editor manager** learns a second session identity and a non-blocking "ensure".
- **The file change funnel** gets the recursive mode.
- **Askpass** tells the app the kind of Git's question.
- **Activity** lists Git commands.
- **Build**: the new library in the engine bundle, the new Swift target, the new helper in the app-building and app-updating scripts.

## 21. Settings

**Settings › Git** is a new tab. Its values are app-only, saved at once in `app_settings.json` under `git`, like the other app preferences. Git's own configuration is not duplicated here: where Git has a setting (`pull.rebase`, `fetch.prune`, `commit.gpgSign`, `diff.algorithm`, `init.defaultBranch`, `user.name`, …) we honor it, and **Repository Settings…** is a form over the common keys of the repository's and the user's Git configuration that says for each value where it comes from.

| Key | Default | Meaning |
| --- | --- | --- |
| `git.binary` | empty | Path of the `git` program. Empty: the first `git` on the login shell's `PATH`. The tab shows the version found and refuses one older than the minimum. |
| `git.env` | `{}` | Extra environment variables for every Git process (`GIT_SSH`, a proxy, …). |
| `git.follow_pane` | on | Switching to Git opens the repository of the focused pane's folder. |
| `git.layout` | `auto` | `auto`, `three`, `two`, `one` columns ([Layout](#32-layout)). |
| `git.unfold_changes` | `never` | Which rows of the Changes page start unfolded: `never`, `small` (when the page has at most 10 files and 1 000 changed lines), `always`. Each row starts so once, when it arrives in its group. |
| `git.unfold_commit_files` | `small` | The same for Commit pages; `small` is at most 10 files and 1 000 changed lines. |
| `git.history_rows` | `roomy` | `roomy` (two lines) or `compact` (one line with columns). |
| `git.history_columns` | author, date | Columns shown in compact rows. |
| `git.history_order` | `commit_date` | `commit_date`, `author_date`, `topological`. |
| `git.history_limit` | 2 000 000 | Commits loaded before **Load More**. |
| `git.unfold_merges` | off | Show side branches of merges unfolded. |
| `git.stashes_in_history` | on | Draw stashes in the History list. |
| `git.diff_style` | `auto` | `auto`, `unified`, `side_by_side`. |
| `git.side_by_side_min_columns` | 160 | Width of the detail area, in characters, from which `auto` means side by side. |
| `git.diff_context` | 3 | Context lines to start with. |
| `git.diff_algorithm` | `git` | `git` (what `diff.algorithm` says), `myers`, `minimal`, `patience`, `histogram`. |
| `git.ignore_whitespace` | off | Remembered state of the Ignore Whitespace switch. |
| `git.syntax_colors` | on | Diff text colored by the file's language ([8.1](#81-styles)). |
| `git.diff_rules` | *All other files*, nothing ignored | The rule sets of [8.3](#83-whitespace-and-wrapping): name, file masks, the switches, the two pattern lists. |
| `git.ignore_unimportant` | off | Remembered state of the Ignore Unimportant Differences switch. |
| `git.wrap` | `auto` | `auto` (wrap in unified, not in side by side), `on`, `off`. |
| `git.show_whitespace` | `selection` | `never`, `selection`, `always`. |
| `git.image_diff` | `side_by_side` | `side_by_side`, `swipe`, `blend`, `difference`. |
| `git.large_diff_lines`, `git.large_file_mb` | 20 000, 5 | Limits of [section 8.7](#87-limits). |
| `git.message_rulers` | 50, 72 | Columns of the guides in the commit message box. |
| `git.message_spellcheck` | on | Spelling check in the commit message box. |
| `git.message_history` | 30 | Earlier messages kept per repository. |
| `git.auto_fetch_minutes` | 0 | 0 is off. |
| `git.update_submodules` | `ask` | `ask`, `always`, `never` after a checkout, pull or merge. |
| `git.signature_problems` | `bad` | `none`, `bad`, `bad_or_unknown`, `bad_unknown_or_unsigned`. |
| `git.confirm_commands` | `destructive` | `destructive` (the confirmations of [section 23](#23-safety)), or `always`. |
| `git.snapshot_max_file_mb`, `git.snapshot_max_total_mb` | 50, 500 | Limits of snapshots. |
| `git.undo_days`, `git.undo_entries` | 30, 200 | How long the undo list is kept. |
| `git.time_format` | system | `system`, `12`, `24`. |
| `git.trim_on_merge_save` | off | Remove trailing spaces when the merge editor saves. |

Fonts and colors are not here; they are theme elements.

**Kept per repository**, in the profile under `git/<id>/` (the id is a hash of the repository's path; a moved repository starts fresh): hidden references, open folders of the References panel, the selection and scroll position, earlier commit messages and the message draft, folded groups and unfolded files, recent and saved searches, the undo list, the command log, the tab alias. **Kept for the Git view** in `git/tabs.json`: open tabs in order, the closed-tab list, recent repositories. Nothing of this is written into a repository.

## 22. Theme elements

A new group **Git** in the theme, with a light and a dark color for each element, and fonts where marked. The built-in themes get values for all of them; a custom theme that says nothing uses its base theme's. Text inside text surfaces keeps Fresh's syntax colors; the elements marked *surface* are handed to Fresh as overlays so that both agree.

| Element | Used for |
| --- | --- |
| `git.graph.lane1` … `git.graph.lane8` | Graph lanes, and the reference labels on them |
| `git.graph.line`, `git.graph.node`, `git.graph.fold` | Edge thickness tint, commit dots, the folded-merge mark |
| `git.history.subject`, `git.history.author`, `git.history.date`, `git.history.hash` | Row texts (fonts and colors) |
| `git.history.working_tree` | The working tree row |
| `git.ref.branch`, `git.ref.current`, `git.ref.remote`, `git.ref.tag`, `git.ref.stash`, `git.ref.head` | Label text and fills where a lane color doesn't apply (the References panel) |
| `git.ref.ahead`, `git.ref.behind`, `git.ref.gone` | The counts and the dimmed state |
| `git.status.added`, `git.status.modified`, `git.status.deleted`, `git.status.renamed`, `git.status.untracked`, `git.status.conflicted`, `git.status.ignored` | The status letter and tint of a file row |
| `git.section.header` | Section headers of file lists and of the References panel (font and color) |
| `git.diff.added.line`, `git.diff.removed.line` | Line backgrounds (*surface*) |
| `git.diff.added.text`, `git.diff.removed.text` | The changed part inside a line (*surface*) |
| `git.diff.unimportant.text`, `git.diff.unimportant.mark` | The text of unimportant changes, and the background of an unimportant change inside a line ([8.3](#83-whitespace-and-wrapping)) |
| `git.diff.hunk`, `git.diff.gap`, `git.diff.line_number` | Hunk headers, the folded gap between hunks, line numbers (*surface*) |
| `git.diff.staged_mark`, `git.diff.selected_lines` | The mark on staged lines, the background of lines chosen for staging (*surface*) |
| `git.conflict.ours`, `git.conflict.theirs`, `git.conflict.base`, `git.conflict.unresolved`, `git.conflict.resolved`, `git.conflict.edited` | The merge editor (*surface*) |
| `git.blame.age1` … `git.blame.age8` | Blame margins, newest to oldest (*surface*) |
| `git.blame.text` | The margin's text (font and color) |
| `git.signature.good`, `git.signature.unknown`, `git.signature.bad` | Signature marks |
| `git.banner.info`, `git.banner.warning`, `git.banner.danger` | Banners and the confirm buttons of destructive sheets |
| `git.composer.text`, `git.composer.ruler`, `git.composer.over_limit` | The commit message box (font; guides; the part of a subject past the first guide) |
| `git.status_strip` | The status strip (font and color) |
| `git.search.match` | Matched text in lists and surfaces |

The defaults of the *Default* theme use system colors where one fits (`system:systemGreen`, `systemRed`, `systemOrange`, …) so that accent, contrast and appearance settings are followed. Added and removed are never told apart by color alone: file rows carry a letter, diff lines carry `+` and `-`, the graph uses position.

## 23. Safety

These rules outrank convenience everywhere in this document.

1. **Uncommitted work is never lost silently.** A command that can destroy changes that exist nowhere else (Discard, Delete Untracked, a hard reset, dropping or clearing stashes, Cancel in the merge editor, aborting an operation) first asks, naming what goes ("Discard changes to 3 files? 212 lines"), and first takes a **snapshot**: the affected files written into Git's object store and held by a reference under `refs/file-commander/snapshots/`. [Undo](#126-undo-and-redo) restores from it. Snapshots skip files over `git.snapshot_max_file_mb` (default 50) and stop at `git.snapshot_max_total_mb` (default 500); the confirmation then says exactly which files can't be brought back.
2. **Confirmation buttons say what they do** (**Discard 3 Files**, **Delete Anyway**, **Replace Remote Branch**), never OK or Yes. For destructive actions Cancel is the default button and `Return` does not confirm.
3. **Nothing on a remote changes without a sheet** that names the remote and the branch or tag. Force is always with a lease ([Push](#103-push)).
4. **Git is run with an argument list, never through a shell.** Paths go after `--`. Names that start with `-` are refused as names. Text from the repository (branch names, messages, paths) is never interpolated into a command line.
5. **Hooks, filters and signing run as Git runs them.** We skip a hook only when the user ticks *Skip hooks* for that one command.
6. **We trust a repository exactly as far as the `git` program does.** Opening a repository in the Git view is the same act as running `git status` in it: Git's own ownership check (`safe.directory`) applies and is surfaced ([Trust](#45-trust-and-unusual-repositories)); we add no sandbox of our own and do not weaken Git's. See [D9](#2-decisions).
7. **One changing command per repository at a time.** A second one waits in the repository's queue; it does not race for `index.lock`. A stale `index.lock` with no live Git process is reported with **Remove Lock and Retry**, never removed silently.
8. **Background work only reads.** Refreshes, automatic fetch and the lines-changed marks never take a lock that could make the user's own `git` in a terminal fail (`--no-optional-locks`), and automatic fetch never prompts.
9. **What File Commander writes outside the working tree** is limited to: references under `refs/file-commander/`, the objects they hold, and configuration keys the user changed through a sheet. Everything else it stores (visibility, recent queries, undo list, tabs) is in the profile, not in the repository.
10. **A failed command changes nothing in our model by assumption.** After every command, success or failure, the state is read again from Git.

## 24. Performance

Targets on the reference machine (an Apple silicon Mac, local SSD), measured by benchmarks that live in the repository and run in CI ([Testing](#25-testing-and-explainers)). The reference repositories: *small* (File Commander itself, about 450 commits), *medium* (Git's own repository, about 80 000 commits), *large* (the Linux kernel, over 1 300 000 commits and 90 000 files).

| What | Target |
| --- | --- |
| Switch to Git with the repository already open | Next frame; nothing is recomputed |
| Open a repository: first screen of History and the References panel | 150 ms small and medium, 400 ms large |
| Working tree row and Changes page after opening | 200 ms small, 1 s large (cold cache excluded) |
| History fully loaded | 1 s medium, 10 s large, in the background with the list usable throughout |
| Scroll the History list | Every frame at the display's rate; a row never waits for Git |
| Select a commit: header and file list | 50 ms |
| Unfold a file (up to 5 000 changed lines) | The first page as a picture within 100 ms, syntax colors may follow |
| Scroll a page with unfolded diffs | Every frame at the display's rate; pictures are local, Fresh is not involved |
| Give an inline editor the focus | Live within 50 ms, with nothing on screen moving |
| Stage or unstage a file, hunk or lines | The row moves within 100 ms; the list never flickers through an empty state |
| Type in search, terms answered from memory | Results within 50 ms on medium, 200 ms on large |
| Refresh after an outside change (a save in the editor, a command in a terminal) | Visible within 500 ms of the change |
| Blame of a 5 000-line file | First lines in 200 ms, filled in progressively |
| Memory for loaded history | Under 120 bytes per commit plus message text; the large repository under 400 MB |

How the targets are met is the engine's business ([section 20](#20-architecture)); the rules that follow from them for the UI:

- Lists are virtual: a row is built when it scrolls into view and costs nothing before.
- Anything Git must compute per row (lines changed, signature, LFS state) is requested for visible rows only, after scrolling settles, and cached.
- No Git process is started on the main thread, and no result is applied to a view that has since moved on (each request carries the selection it was made for).
- A diff over the limits in [section 8.7](#87-limits) is not computed until asked for.

## 25. Testing and explainers

The Git view follows the project's rules ([testing](testing.md)): every behavior has a test in the cheapest lane that can hold it, and every command is exercised by an explainer.

### 25.1 Engine tests (C++)

A new executable `fc_git_tests`, in the `fast` and `integration` lanes, registered like the model tests.

- **Hermetic Git.** Tests run the real `git` with a private `HOME`, `GIT_CONFIG_GLOBAL` and `GIT_CONFIG_SYSTEM` pointing at fixture files, fixed author and committer dates, `GIT_TERMINAL_PROMPT=0`, and no access to the user's keys or helpers. The Git version found is printed; a version below the minimum fails the lane instead of skipping.
- **Fixture repositories** are built by small scripts into a temporary folder, each named for what it contains: *linear*, *merges* (octopus, criss-cross, unrelated roots), *renames*, *conflict* (text, binary, delete-versus-modify, both-added, a renamed file on one side), *submodules*, *worktrees*, *shallow*, *partial*, *sha256*, *huge-status* (50 000 untracked files), *odd-names* (spaces, quotes, newlines, non-UTF-8 bytes, a leading dash, very long paths), *no-commits*, *bare*, *detached*, *in-progress* (one per operation kind), with a bare repository beside them as the remote.
- **Parsers** have table tests on recorded output of every command in [Appendix B](#appendix-b-the-git-commands-behind-each-action), including truncated and malformed input; a parser never crashes and never guesses.
- **Actions**: for each command of sections 7 to 16, a test that builds a state, runs the engine's action, and compares the repository afterwards with the expected state read through plumbing. Every action is also run when it must fail (dirty tree, missing upstream, hook exit 1, lock present) and the test checks the error kind and that nothing changed.
- **Patch building** (hunk and line staging, discarding, reverting a hunk) is checked by property: for random files, random edits and a random subset of changed lines, staging that subset must leave the index equal to "old file plus exactly those changes", and unstaging it must restore the index. The same for files without a final newline, with CRLF, with mixed endings and with an encoding attribute.
- **Graph layout** has golden tests: a history in, lanes and edges out, for each ordering, with folded and unfolded merges, and after an incremental update.
- **The query language**: parser tests (every field, quoting, errors with positions) and evaluation tests against the fixtures, comparing with the equivalent hand-written `git log`.
- **Undo**: for every recorded action, action then undo must give back the starting repository (references, index tree, working tree contents); action, undo, redo must give the state after the action; and undo after an outside change to a reference must refuse.
- **Safety**: each destructive action is run with the confirmation declined (nothing changes) and accepted (a snapshot exists and restores the files byte for byte). A test greps the engine for any way to start Git through a shell.
- **Concurrency**: a changing action while another runs must queue; an outside `git commit` during a refresh must not corrupt the model; a stale lock is reported, not removed.
- **Diff detail**: `detail` (pairing and marks on hand-made blocks and real `git diff` output, the old text rebuilt from the new one for several hunks, `-w`, CRLF, new and deleted files, syntax runs on the right lines); `syntax` (each language's hard cases against expected categories, detection by name, extension and `#!`, long lines); `rules` (each rule alone, comments edited, added, reflowed and commented-out code, patterns, a hostile pattern and the time budget, masks); `syntax_speed` (labelled `benchmark`: the tokenizer must reach 100 MB/s).
- The address and thread sanitizer builds run this executable too.

### 25.2 Performance tests

Benchmarks for the targets of [section 24](#24-performance) sit next to the existing benchmarks and run on the self-hosted machine against cached copies of the medium and large reference repositories (fetched once, pinned by commit). A regression of more than 20 % on a target fails the `extended` lane. The small repository's numbers run in the `integration` lane.

### 25.3 App tests (Swift)

- View models (History rows from engine snapshots, the Changes page's sections, the sheets' option-to-command mapping) are tested without windows in a new `GitKitTests` target, run by CTest like the editor suites.
- The key table of [17.2](#172-keys) is tested for clashes within each scope and against global commands, for both presets.
- The text-surface host is covered by the editor suites: a diff document in, the expected picture (rows, overlays, gutter) out; and for the swap, a picture and the live scene over it must be the same cells at the same place.

### 25.4 Rules of the existing gates that change

- **Command availability.** The model's contract test requires every catalog command to be available in its fixture. Git commands are unavailable without a repository, so the fixture gains a repository, and the test learns the *git* scope: such commands must be available there and must report a reason when unavailable elsewhere.
- **Explainer coverage.** Every command that isn't hidden must be exercised by an explainer. That holds for Git commands too, so each milestone ships the explainers for its commands; a milestone is not done until `check_explainers.py` passes.
- **Release list.** New CTest names are added to the release list with the code that adds them.

### 25.5 Explainers

A new chapter **Git** in the tutorial. As everywhere, an explainer builds its own demo world, does real operations in it and removes it.

- **The demo world gains repositories.** A builder creates, under the tutorial folder, a small project with a few commits, two branches, a tag, and a bare repository next to it that serves as its remote, all with fixed names and dates, and with `HOME`-independent identity set in the repository itself. Variants: *with changes* (modified, untracked, a file with several hunks), *diverged* (local and remote each one commit ahead), *conflict* (a merge that stops), *long history*.
- **New explainer conditions**, added to the coordinator and to the checker together: `git` with sub-conditions such as `mode` (Git is shown), `repo` (the tab's folder name), `branch`, `clean`, `staged`, `changed`, `untracked`, `conflicts` (counts), `head_subject`, `ahead`, `behind`, `operation`, `selected` (what the detail area shows), `stash_count`. New anchors for every control named in this document, with resolver families for rows (`git.history.row.<n>`, `git.ref.<kind>.<name>`, `git.file.<path>`).
- **The explainers**, in the order of the milestones: *Three faces of one window*; *Reading history*; *A commit, file by file*; *Staging files, hunks and lines*; *Writing a commit*; *Putting work aside* (stash); *Branches*; *Fetch, pull and push*; *Tags*; *When branches diverge*; *Resolving a conflict*; *Fixing up commits*; *Undo*; *Finding a commit*; *Who wrote this line*; *A file through time*; *Submodules and worktrees*; *Patches*; *Your own commands*.
- They double as end-to-end tests, run headless with `--run-explainer` in a scratch profile as today.
- Nothing in an explainer touches a network or a repository of the user's.

## 26. Milestones

Each milestone ends with something usable, its tests, its explainers and its part of the user documentation (`doc/git.md`, linked from the user guide and the macOS app page). The plan for a milestone is written when it starts, as `doc/dev/git_<milestone>_plan.md`.

| | Name | What works at the end |
| --- | --- | --- |
| **M0** | Foundations | The mode becomes a three-way choice with the **Files, Editor, Git** switch and `show_git`; scoped keys and the Git menu set; the engine's process runner, repository discovery, queue and command log; recursive watching; an inline editor showing one read-only document, as a picture and live when it has the focus. The Git view opens the repository of the focused pane and shows its name and branch. |
| **M1** | Read | Repository tabs and the start page; the References panel with filter and visibility; the History list with graph, folding, ordering and navigation; Commit pages with file rows that unfold to diffs (styles, context, whitespace, wrapping); comparison of two commits; the working tree row with a read-only Changes page; the status strip and the log; Git theme elements and settings. |
| **M2** | Commit | Staging and unstaging of files, hunks and lines; discard and delete with snapshots; the commit message box with history, template and spelling; the Commit button with its four forms and the options sheet; editing what is staged; stashes. |
| **M3** | Branch and sync | Checkout, create, rename, delete; merge with preview; upstreams; remotes; tags; fetch, pull, push with their sheets; credentials sheets; automatic fetch; the diverged banner; clone and create. |
| **M4** | Conflicts and rewriting | The operation banner; conflicted files; the merge editor; rebase and the planner; reword, edit contents, squash, fix up, move, drop; cherry-pick, revert, reset; undo and redo with Recent Actions. |
| **M5** | Find | The query language with completion and saved queries; file, folder and line history; blame; the tree at a commit; the entry points from Files and from the Editor. |
| **M6** | More of Git | Submodules; worktrees; LFS; patches; image and binary comparison; custom commands; Repository Settings. |
| **M7** | Further | Repositories on SSH hosts; branch workflows; the `fc git` command line and use as `git mergetool`. |

M0 to M2 together are the first version worth using every day; M3 makes it sufficient for one's own repositories; M4 for shared ones.

## Appendix A: what we looked at

This is the inventory taken from Sublime Merge build 2132 (its menus, command list, key map, preferences, search help, changelog, website and documentation) on 2026-11-24. It exists so that nothing gets lost; it is a checklist, not a design. Every row says where this spec covers the capability in our own terms and in which milestone. **No** means we decided not to build it, with the reason. Once every row is ticked off, this appendix can be deleted and Sublime Merge is no longer a reference for anything.

### Application and repositories

| Observed | Ours | Milestone |
| --- | --- | --- |
| Open a repository from a folder; quick switcher over open and recent repositories | [Repositories](#4-repositories) | M1 |
| Several repositories open as tabs in one window; reopen a closed tab; a tab alias; a mark on tabs with uncommitted changes; full path in the tooltip | [Repository tabs](#42-repository-tabs) | M1 |
| Recent repositories list with *clear all* and *clear missing*; offer to remove an entry whose folder is gone | [Repository tabs](#42-repository-tabs) | M1 |
| Create a repository in a folder; clone from a URL with destination and folder name | [Creating and cloning](#44-creating-and-cloning) | M3 |
| Several windows; native window tabs | **No**: File Commander has one main window | – |
| Dialog for a repository Git refuses as unsafe, with *mark safe and run again* | [Trust](#45-trust-and-unusual-repositories) | M1 |
| SHA-256 object names, reftable, split index, partial clone, `core.worktree`, `includeIf`, `GIT_CONFIG_GLOBAL`/`GIT_CONFIG_SYSTEM`, unabsorbed submodules | Free with the `git` program ([D1](#2-decisions)); notes in [Trust and unusual repositories](#45-trust-and-unusual-repositories) | M1 |
| Bundled Git or system Git; extra environment variables for Git | [Settings](#21-settings): `git.binary`, `git.env`. We don't bundle Git. | M1 |
| Open the repository folder in the file manager, in an external editor, in a terminal; copy the repository path | [Going to Files and the Editor](#33-going-to-files-and-the-editor): the folder opens in a pane, files open in Fresh; no terminal | M1 |
| Command-line helper: open a path, search, blame a file, a file's log, act as `git mergetool` | [Command line](#177-command-line) | M7 |
| Session restored on launch: open repositories, selection, layout | [What is remembered](#34-what-is-remembered) | M1 |
| License, update check, changelog and attribution windows | **No**: not applicable | – |

### Layout

| Observed | Ours | Milestone |
| --- | --- | --- |
| Three areas: a reference list, a commit list or file list, and details; arranged as one, two or three columns | [Layout](#32-layout) | M1 |
| Show or hide the side panel; keys to focus each area | [Layout](#32-layout), [Keys](#172-keys) | M1 |
| Light, dark and follow-the-system looks; theme files | File Commander's theme system gains Git elements: [Theme elements](#22-theme-elements) | M1 |
| A toolbar with the current branch, pull and push with options, stash and pop, search, an actions menu, back and forward | [Toolbar](#31-the-mode-switch-and-toolbar) | M1–M3 |

### References panel

| Observed | Ours | Milestone |
| --- | --- | --- |
| Sections for branches, remotes, tags, stashes, submodules and worktrees, each with a count | [The References panel](#91-the-references-panel) | M1 |
| Names with slashes shown as folders; natural sort order; the current branch and its folders emphasized | [The References panel](#91-the-references-panel) | M1 |
| Ahead and behind counts on a branch; clicking them pushes or pulls; a branch whose upstream is gone is dimmed | [The References panel](#91-the-references-panel) | M3 |
| A filter field with `and`, `or`, `not`, and date limits | [Filtering references](#92-filtering-and-visibility) | M1 |
| Hide a branch or folder from the graph, show it again, show only this one, show everything | [Filtering references](#92-filtering-and-visibility) | M1 |
| Context menus on every item, folder and section header | [Reference commands](#93-branch-commands) and the sections after it | M3 |
| Double-click: check out a branch, make a local branch from a remote one, open a submodule or worktree | [The References panel](#91-the-references-panel) | M3 |

### History list

| Observed | Ours | Milestone |
| --- | --- | --- |
| Commit graph with colored lanes; reference labels colored like their lane | [The graph](#52-the-graph) | M1 |
| A row at the top for uncommitted changes | [Rows](#51-rows) | M1 |
| Merge commits fold their side branch away; Left and Right fold and unfold; a setting to unfold all | [Folded merges](#53-folded-merges) | M1 |
| Order by commit date or author date | [Order](#54-order-and-loading) | M1 |
| A lines-changed mark per commit; signature state; stashes shown in the graph | [Rows](#51-rows) | M1 |
| Back and forward through what you looked at (also mouse buttons 4 and 5); go to parent, second parent, child, HEAD; go to a commit, branch, tag or stash by name | [Moving around](#55-moving-around) | M1 |
| Select several commits; two selected commits are compared | [Selecting commits](#56-selecting-commits) | M1 |
| A banner when local and upstream have diverged, offering pull, rebase or reset, showing the exact commands; a clear detached-HEAD state | [Banners](#35-banners) | M3 |
| Space or double-click moves to the first file of the commit | [Moving around](#55-moving-around) | M1 |

### Commit page

| Observed | Ours | Milestone |
| --- | --- | --- |
| Hash, tree, author, committer, dates, parents (with the parent's subject on hover), references, signature state, totals; click or menu to copy each | [The commit header](#61-header) | M1 |
| Message with links: URLs open, commit hashes go to the commit | [Message](#62-message) | M1 |
| List of the commit's files, flat or as a tree, with a filter; switch between changed files and every file at that commit | [Files of a commit](#63-files), [The tree at a commit](#153-the-tree-at-a-commit) | M1, M5 |
| File diffs stacked in one scroll under the summary, each foldable; a tab per opened file next to the summary tab | [Files](#63-files), unfolding in place; [Pinned pages](#64-pinned-pages) | M1 |
| Commit menu: check out, revert, cherry-pick, rebase onto, copy hash, create branch, tag or patch, edit message, edit contents, squash with parent, squash or fix up the selection, move up or down, drop, reset in four modes | [Commit commands](#65-commit-commands), [Editing history](#12-editing-history) | M3, M4 |
| File menu in a commit: history, blame, open in editor, show in folder, copy path, revert this file's change, cherry-pick this file's change, create patch | [File commands](#66-file-and-hunk-commands) | M4, M5 |
| Hunk menu in a commit: revert the hunk, cherry-pick the hunk | [File commands](#66-file-and-hunk-commands) | M4 |

### Changes and committing

| Observed | Ours | Milestone |
| --- | --- | --- |
| Sections for unmerged, staged, modified and untracked files with counts; fold a section | [File groups](#71-file-groups) | M2 |
| Stage, unstage, discard a file; delete an untracked file; the same for a multi-selection, for a whole section, and for the files left by the filter | [Staging](#72-staging-files) | M2 |
| Stage everything, stage tracked changes only, unstage everything, delete all untracked files | [Staging](#72-staging-files) | M2 |
| Stage, unstage or discard a hunk; the same for selected lines, also in untracked files | [Hunks and lines](#73-hunks-and-lines) | M2 |
| Edit the staged version of a file directly | [Editing what is staged](#74-editing-what-is-staged) | M2 |
| File mode changes, intent-to-add entries, submodule pointer changes, renames | [File groups](#71-file-groups) | M2 |
| Untracked files newest first; untracked diffs folded by default; big files compared only on request | [File groups](#71-file-groups) (`git.unfold_changes`), [Limits](#87-limits) | M2 |
| Message field with spelling check, rulers, comment coloring, wrap paragraph, line and column, earlier messages per repository | [The commit message box](#75-the-commit-message-box) | M2 |
| `commit.template`, `commit.cleanup`, `core.commentChar`; a warning for a message of only comments | [The commit message box](#75-the-commit-message-box) | M2 |
| Commit; amend; skip hooks; combinations; sign | [The Commit button](#76-the-commit-button) | M2 |
| The identity that will author the commit is shown | [The commit message box](#75-the-commit-message-box) | M2 |
| Message position above or below the files | **No**: the message box is always first on the Changes page ([3.2](#32-layout)) | – |

### Diffs

| Observed | Ours | Milestone |
| --- | --- | --- |
| Unified and side-by-side; automatic choice by width; added and deleted files always unified | [Diff styles](#81-styles) | M1 |
| Syntax colors; changes inside a line marked to the character | [Diff styles](#81-styles) | M1 |
| Drag a hunk's edge for more context; double-click for a few lines; a switch to the whole file | [Context](#82-context), as gap lines that open and context commands | M1 |
| Ignore whitespace (spaces and tabs only); word wrap auto, on, off; show whitespace; tab width; carriage returns; odd Unicode spaces and bidi controls made visible | [Whitespace and wrapping](#83-whitespace-and-wrapping) | M1 |
| Diff algorithm: Git's, Myers, minimal, patience, histogram | [Settings](#21-settings): `git.diff_algorithm` | M1 |
| Image comparison in several styles with a blend slider; many formats; images stored with LFS; facts about changed binary files | [Images and binary files](#85-images-and-binary-files) | M6 |
| Fold one file's diff; open the line in the editor; copy text | [Diff commands](#86-commands-in-a-diff) | M1 |
| `working-tree-encoding` and other attributes honored | [Text](#84-text-encoding-and-line-ends) | M2 |

### Branches, remotes, tags, sync

| Observed | Ours | Milestone |
| --- | --- | --- |
| Check out a branch, remote branch, tag or commit from one picker | [Checkout](#93-branch-commands) | M3 |
| Create a branch at HEAD, a commit, a tag or a remote branch; spaces become hyphens; rename; delete, with a forced delete and deleting the remote branch too | [Branch commands](#93-branch-commands) | M3 |
| Merge with a choice of fast-forward, always a merge commit, stage without committing, squash, unrelated histories | [Merge](#94-merge) | M3 |
| Rebase the current branch onto a branch or commit | [Rebase](#95-rebase) | M4 |
| Set and unset the upstream; the current one is marked in the list | [Branch commands](#93-branch-commands) | M3 |
| Add, rename, delete a remote; change its URL; copy its URL; a name suggested from the URL | [Remotes](#96-remotes) | M3 |
| Create a tag with an optional message; delete; push; delete on a remote; check out; branch from it | [Tags](#97-tags) | M3 |
| Fetch one remote or all, with prune and tags; fetch automatically every so often | [Fetch](#101-fetch) | M3 |
| Pull by merge, fast-forward only, or rebase, with autostash | [Pull](#102-pull) | M3 |
| Push; force with lease; skip the hook; set the upstream; honors `push.default`, `pushRemote`, `branch.*.merge`; asks when the names differ | [Push](#103-push) | M3 |
| Progress for network commands | [Command status](#181-status) | M3 |
| Prompts for an SSH passphrase, an HTTPS user and password, a host fingerprint; a menu to set credential caching | [Credentials](#19-credentials-ssh-and-signing) | M3 |
| Preference for the SSH program | [Settings](#21-settings): `git.env` covers `GIT_SSH` | M3 |

### Stashes

| Observed | Ours | Milestone |
| --- | --- | --- |
| Stash with an optional message; include untracked files; keep the staged changes in place; stash only what is staged | [Stashes](#11-stashes) | M2 |
| Apply, pop, drop with confirmation, clear all with confirmation; go to a stash | [Stashes](#11-stashes) | M2 |

### Editing history, undo

| Observed | Ours | Milestone |
| --- | --- | --- |
| Reword a commit; edit a commit's contents, then continue or abort | [Editing history](#12-editing-history) | M4 |
| Squash with the parent; squash a selection; fix up a selection; move a commit up or down; drop commits | [Editing history](#12-editing-history) | M4 |
| Revert one or several commits, also merges; cherry-pick one or several, with `-x`, without committing, skipping empty ones | [Revert and cherry-pick](#124-revert-and-cherry-pick) | M4 |
| Reset the branch to a commit: soft, mixed, keep, hard | [Reset](#125-reset) | M4 |
| Edited commits stay signed | [Signing](#193-signing) | M4 |
| Undo and redo of repository actions | [Undo](#126-undo-and-redo) | M4 |

### Conflicts

| Observed | Ours | Milestone |
| --- | --- | --- |
| Unmerged files listed with *resolve*, *take ours*, *take theirs* | [Conflicted files](#132-conflicted-files) | M4 |
| A three-column merge editor: ours, result, theirs; the base on request; accept a side per conflict; next and previous conflict; lines edited by hand are marked | [The merge editor](#133-the-merge-editor) | M4 |
| Save and stage, or save only; a warning when conflicts remain or when leaving with unsaved work; trim trailing spaces on save | [The merge editor](#133-the-merge-editor) | M4 |
| Continue, skip and abort for a rebase, merge, cherry-pick or revert in progress | [The operation banner](#131-the-operation-banner) | M4 |
| The merge editor usable from `git mergetool` | [Command line](#177-command-line) | M7 |

### Search, history of a file, blame

| Observed | Ours | Milestone |
| --- | --- | --- |
| Search as you type over messages, with fields for author, branch, path pattern, file (following renames), line range, inserted or deleted text, commit and tree hash, parent counts, dates, visibility; `and`, `or`, `not`, brackets; completion; earlier queries | [Search](#14-search), our own query language | M5 |
| File history; folder history; history of a line range | [File and line history](#151-file-and-line-history) | M5 |
| Blame with age colors; Enter goes to the commit of a line; blame from an older commit | [Blame](#152-blame) | M5 |
| Browse every file as of a commit | [The tree at a commit](#153-the-tree-at-a-commit) | M5 |

### Submodules, worktrees, LFS, patches, Git Flow

| Observed | Ours | Milestone |
| --- | --- | --- |
| Submodules listed with their HEAD and counts of changed files; add, initialize, update, sync, each for one or all; open as a repository | [Submodules](#161-submodules) | M6 |
| Worktrees listed; add, open, lock, unlock, remove | [Worktrees](#162-worktrees) | M6 |
| LFS: a mark on LFS files; track a file or pattern; edit tracked patterns; lock and unlock | [LFS](#163-lfs) | M6 |
| Create a patch from a commit, a file, staged or unstaged changes; apply a patch | [Patches](#164-patches) | M6 |
| Git Flow: initialize, configure; start, finish, publish and rebase feature, bugfix, release, hotfix and support branches | [Branch workflows](#165-branch-workflows) | M7 |

### Commands and feedback

| Observed | Ours | Milestone |
| --- | --- | --- |
| A command palette holding every action; actions that need an argument ask for it in the palette | [Commands](#171-commands-and-the-palette) | M1 |
| User-defined Git commands with placeholders for the selection and prompts for a branch, commit, tag, stash, remote or text; placed in the palette and in menus | [Custom commands](#176-custom-commands) | M6 |
| Rebindable keys with conditions | File Commander's key binding system, per mode: [Keys](#172-keys) | M1 |
| A status for the running command with its output; a history of commands with *run again* for failures | [Command log](#18-command-log-and-status) | M1 |
| A debug console | **No**: File Commander has its log file | – |
| Edit `.gitignore` and `.gitattributes` | [Going to Files and the Editor](#33-going-to-files-and-the-editor) | M2 |
| Preferences dialog for all of the above | [Settings](#21-settings) | per feature |

## Appendix B: the git commands behind each action

Every row is what the engine runs through the `git` program ([D1](#2-decisions)). All reads add `--no-optional-locks`, `-c color.ui=false`, `-c core.quotePath=false` and ask for NUL-separated output where the command has it. Written against Git 2.54. The output formats of `status`, `for-each-ref`, `log` and `worktree list` were checked by hand on File Commander's own repository; the rest is from Git's documentation and is confirmed by the parser tests of [25.1](#251-engine-tests-c). Where a flag needs a newer Git than the minimum in [the git program](#201-the-git-program), the engine has a fallback named in that section.

### Reading

| What | Command |
| --- | --- |
| Find the repository | `git rev-parse --absolute-git-dir --git-common-dir --is-bare-repository --is-shallow-repository --show-object-format`, then `--show-toplevel --show-superproject-working-tree` when it is not bare |
| Working tree state | `git status --porcelain=v2 --branch --show-stash -z --untracked-files=all --ignore-submodules=none`, with `--untracked-files=normal` first in a huge tree |
| References | `git for-each-ref --format=…` over `refs/heads`, `refs/remotes`, `refs/tags`, with `%(objectname)`, `%(*objectname)`, `%(upstream)`, `%(upstream:track)`, `%(push)`, `%(HEAD)`, `%(worktreepath)`, `%(creatordate:unix)`, `%(contents:subject)` |
| Ahead and behind | From `status` for HEAD; `%(ahead-behind:<ref>)` for the rest, `git rev-list --left-right --count A...B` as the fallback |
| History | `git log --format=<NUL-separated fields> --date-order` (or `--author-date-order`, `--topo-order`) `--parents` over the visible references, read as a stream |
| One commit | `git cat-file --batch` kept open; header and message parsed by the engine |
| Files of a commit | `git diff-tree -r -z --raw --numstat -M -C --root <commit>`; for a merge, against each parent, plus `--cc` for the combined view |
| Diff text | `git diff` or `git diff-tree -p` with `--no-ext-diff --no-color --full-index -U<n> -M -C --diff-algorithm=<setting>`, `-w` when ignoring whitespace; one path at a time |
| Staged, unstaged | `git diff --cached …`, `git diff …`; untracked files are compared with nothing by the engine |
| File at a revision | `git cat-file --batch` with `<rev>:<path>`; `git cat-file --filters` when the working-tree form is wanted |
| Signature | `%G?`, `%GS`, `%GK` from `git log`, asked for only the commits on screen; `git verify-commit --raw` and `git verify-tag --raw` for the detail |
| Stashes | `git stash list --format=…`; `git show --format= -p <stash>`, and `<stash>^3` for its untracked files |
| Blame | `git blame --incremental -M -C <rev> -- <path>`, `-w` and `--ignore-revs-file` as set |
| File history | `git log --follow --format=… -- <path>`; a line range with `git log -L <a>,<b>:<path>` |
| Tree at a commit | `git ls-tree -z -l <tree>` one folder at a time |
| Search | `git log` with `--author`, `--committer`, `--grep`, `-S`, `-G`, `--since`, `--until`, `--min-parents`, `--max-parents`, path limits; see [how a query runs](#143-how-a-query-runs) |
| Submodules | `git submodule status --recursive`, `git config -f .gitmodules -l -z` |
| Worktrees | `git worktree list --porcelain -z` |
| Configuration | `git config --list --show-origin --show-scope -z`, read once per refresh of `config` |
| Ignored or not | `git check-ignore -z --stdin` |
| LFS | `git lfs ls-files`, `git lfs locks --json`, `git check-attr filter -z --stdin` |

### Changing the index and the working tree

| What | Command |
| --- | --- |
| Stage files | `git add -- <paths>`; `git add -A`; `git add -u`; a deletion with `git rm --cached` only when needed |
| Unstage files | `git restore --staged -- <paths>`; in a repository with no commit yet, `git rm --cached` |
| Stage or unstage a hunk or lines | The engine writes a patch and feeds it to `git apply --cached --unidiff-zero --whitespace=nowarn -`, with `-R` to unstage |
| Partly stage an untracked file | `git add -N -- <path>`, then the patch as above |
| Discard a file | Snapshot first ([Safety](#23-safety)), then `git restore --worktree -- <paths>` |
| Discard a hunk or lines | Snapshot, then the reversed patch through `git apply -R -` on the working tree |
| Delete untracked files | Snapshot, then the engine deletes the listed paths itself; `git clean` is never run with a pattern |
| Replace the staged file | `git hash-object -w --stdin --path <path>`, then `git update-index --cacheinfo <mode>,<oid>,<path>` |
| Commit | `git commit -F <file>` with `--cleanup=<mode>`, and as chosen `--amend`, `--no-verify`, `-S` or `--no-gpg-sign`, `--signoff`, `--author=`, `--date=`, `--allow-empty` |
| Stash | `git stash push -m <msg>` with `--include-untracked`, `--keep-index`, `--staged`, `-- <paths>` |
| Use a stash | `git stash apply --index <stash>`, `git stash pop --index <stash>`, `git stash drop <stash>`, `git stash clear`, `git stash branch <name> <stash>` |

### Branches, tags, remotes

| What | Command |
| --- | --- |
| Check out | `git switch <branch>`; `git switch --detach <commit>`; `git switch -c <new> --track <remote/branch>` |
| Create, rename, delete a branch | `git branch <name> <start>`; `git branch -m <old> <new>`; `git branch -d <name>`, `-D` after confirmation |
| Upstream | `git branch --set-upstream-to=<remote/branch> <branch>`; `git branch --unset-upstream <branch>` |
| Merge | `git merge <ref>` with `--ff`, `--no-ff`, `--ff-only`, `--squash`, `--no-commit`, `--allow-unrelated-histories`, `-m` |
| Tag | `git tag <name> <commit>`; `git tag -a -F <file>`; `git tag -s`; `git tag -d <name>` |
| Remotes | `git remote add`, `rename`, `remove`, `set-url` (`--push` for the push URL), `git remote prune` |
| Fetch | `git fetch --progress <remote>` or `--all`, with `--prune`, `--tags`, `--recurse-submodules=<setting>` |
| Pull | `git pull --progress` with `--ff-only`, `--no-rebase`, `--rebase`, `--autostash`; never bare `git pull` when the user chose a way |
| Push | `git push --progress --porcelain <remote> <src>:<dst>` with `--set-upstream`, `--force-with-lease=<dst>:<expected>` plus `--force-if-includes`, `--no-verify`, `--tags`, `--follow-tags`; delete with `--delete` |

### History

| What | Command |
| --- | --- |
| Cherry-pick | `git cherry-pick <commits>` with `-x`, `--no-commit`, `-m 1` for a merge, `--empty=drop` or `--keep-redundant-commits` |
| Revert | `git revert <commits>` with `--no-commit`, `-m 1` for a merge |
| Reset | `git reset --soft`, `--mixed`, `--keep`, `--hard` `<commit>`; hard only after a snapshot |
| Rebase | `git rebase <upstream>` with `--onto`, `--autostash`, `--rebase-merges`, `--update-refs` as set |
| Reword, squash, fix up, move, drop, edit | `git rebase -i <base>` with `GIT_SEQUENCE_EDITOR` set to a File Commander helper that writes the prepared to-do list, and `GIT_EDITOR` set to a helper that supplies the prepared message |
| Continue, skip, abort | `git rebase --continue`, `--skip`, `--abort`, and the same for `merge`, `cherry-pick`, `revert` and `am` (a merge has no skip) |
| Conflict sides | `git checkout --ours -- <path>`, `--theirs`; the three stages read with `git cat-file` on `:1:path`, `:2:path`, `:3:path` |
| Undo records | `git rev-parse` of every reference before a change; restore with `git update-ref` and `git reset`; see [Undo and redo](#126-undo-and-redo) |
| Patches | `git format-patch --stdout <range>`; `git diff --binary` for uncommitted work; `git apply --check`, `git apply --3way`, `git am --3way` |

### Other

| What | Command |
| --- | --- |
| Clone | `git clone --progress <url> <dir>` with `--branch`, `--depth`, `--recurse-submodules`, `--bare`, `--filter=blob:none` |
| Create | `git init --initial-branch=<name> <dir>` |
| Submodules | `git submodule add`, `update --init --recursive --progress`, `sync --recursive`, `deinit`, then `git rm` to remove |
| Worktrees | `git worktree add <path> <branch>` or `-b <new>`; `lock --reason`, `unlock`, `remove`, `prune` |
| LFS | `git lfs track`, `untrack`, `lock`, `unlock`, `pull`, `fetch` |
| Trust a repository | `git config --global --add safe.directory <path>` |
| Custom command | Exactly the argument list the user wrote, placeholders filled in; never through a shell |
