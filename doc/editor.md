# The editor

FC comes with [Fresh](https://github.com/sinelaw/fresh), a terminal text
editor, and keeps one Fresh session running in the background for you. Files
open as tabs in that session. You switch between FC and the editor with one key,
and the editor keeps its tabs and unsaved text until you close them yourself.

Fresh is a separate program with its own license (GPL-3.0-or-later). FC builds
it from source with a few integration changes; see
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Open files and switch

| Key | Action |
| --- | --- |
| `F4` | Open the selected files (or the focused file) as editor tabs. A file that is already open gets its existing tab. On a directory, `F4` opens it as the editor's workspace folder. |
| `Shift+F4` | Name and create an empty file in the active pane's folder, then open it as an editor tab. |
| `F10` | Switch to the editor. Press `F10` in the editor to come back to FC. |
| `Ctrl+Y`, `Ctrl+U` | Alternative keys for switching to the editor. |

**New File…** is also in the File menu and command palette. Its dialog shows the destination folder and focuses the filename field. Enter or **OK** creates the file; Escape or **Cancel** dismisses the dialog. Files and folders that already have that name are never replaced. This works in local and SSH tabs, including an empty folder; archives are read-only. If the editor cannot open the created file, **Retry Opening Editor** retries that step without recreating the file. Cancelling an operation that has already created its file leaves the file on disk.

Coming back to FC only hides the editor. Its tabs, unsaved changes, cursor
positions and undo history stay as they are, and they are there again on the
next `F10`. In the editor, `Alt+F` opens Fresh's File menu.

Closing tabs, saving and discarding changes all happen in Fresh. FC never
closes an editor tab. To stop the editor, quit Fresh from its own menu.

If you rebind the switch command in FC's palette, the editor uses the same key
to switch back. See [rebinding keys](keys.md#rebinding-keys).

In the macOS app, the editor is drawn natively in the main window, in place of
the panes, instead of in a terminal: Fresh's menus fill the menu bar, its tabs,
sidebar, palette and status bar are Mac controls, and the usual `⌘` shortcuts
work. It is the same Fresh session, so everything on this page applies. See [the editor in the macOS
app](macos_app.md#the-editor).

Remote files from [SSH tabs](ssh.md) open in the same editor. The same path
on two different hosts opens as two different tabs. Files inside 7z archives
can't be opened; copy them out of the archive first.

## Markdown Compose

New `.md` and `.markdown` tabs open in Compose/Preview by default, including uppercase extensions and files on SSH hosts. Compose edits the same Markdown buffer: saving, undo, editor tabs and `F10` switching work as usual.

Press `Ctrl+P` in Fresh, type `>` to show commands, and choose **Markdown: Toggle Compose/Preview** to switch the current view between preview and source. That view keeps your choice when you switch tabs or panes and when the session is restored. Two panes showing the same file can use different modes. Closing and reopening a tab applies the default again.

**Markdown: Toggle Compose/Preview (All Files)** changes the current pane's open Markdown tabs and the default for future views. The preference is saved across sessions. Existing profiles that explicitly selected a Source default keep it; enable the All Files command to select preview for that profile. Older restored tabs retain their saved mode. If the Markdown plugin is disabled, files open as source.

The macOS app uses rich Compose by default, with proportional prose, larger
headings, editable measured tables and inline PNG/JPEG images. Prose wraps to
the available window width. Click rendered text to edit it in place; Markdown
syntax is revealed where needed for editing. Images resolve on the document's
filesystem, including an SSH host, and unavailable images show a placeholder.
The saved file remains Markdown.

In the macOS app, `⌘`-click a link in a composed page to follow it; a plain click still places the caret. Holding `⌘` over a link underlines it and shows the pointing hand, and its tooltip says where it goes. A web (`http`, `https`) or mail (`mailto:`) link opens in your default browser or mail app. A link to a file is found beside the document, on the same Mac or SSH host: a text file opens in the editor in the same pane, at the heading a `#fragment` names (as GitHub names headings) or at the line of `#L12`; another file, such as a PDF or a picture, opens in its app as [Enter does](macos_app.md#opening-files-in-their-apps); a folder opens in the focused panel. On an SSH host only text files open; for a folder or another file the editor says where it is. A link that is only `#heading` moves to that heading in the same document. Other kinds of link, such as `file:` or links that would start an app, are refused. Links in the Markdown source can't be followed yet.

The app bundles the matching Fresh backend. For compatibility troubleshooting,
`FC_NATIVE_RICH_COMPOSE=0` selects grid Compose, and
`FC_NATIVE_MEASURED_TABLES=0` keeps tables as editable source in rich Compose.
See the [rich Compose integration](dev/fresh_integration.md#experimental-rich-compose)
for supported behavior and qualification requirements.

## One editor per profile

Each FC configuration profile has exactly one editor session. When you restart
FC, it reconnects to that session. If the editor stopped in the meantime, FC
starts it again and Fresh restores its tabs and unsaved text.

An editor session with no unsaved changes stops by itself after an hour without
a connected FC. Sessions with unsaved changes keep running.
`FRESH_SESSION_IDLE_TIMEOUT_SECS` changes the idle time.

## What survives a crash

Fresh saves recovery data every two seconds and whenever you switch back to FC.
If the editor or the computer crashes, at most the last two seconds of typing
are lost. Undo history does not survive a crash or restart.

Recovered text is kept apart from your files: Fresh never writes it to the file
until you save. If the file changed on disk in the meantime, Fresh warns you.
Review the text before saving.

## Restart after upgrading Fresh

A running editor keeps using the old Fresh version until it restarts. After
rebuilding or upgrading Fresh:

1. Press `F1` and run **Restart editor backend**.
2. Confirm. Fresh saves its recovery data, stops, and starts again with the new
   version, with the same tabs and unsaved text.

The dialog defaults to **Cancel**. If the editor doesn't answer, or another editor window is attached, it is stopped anyway: it's asked to save its unsaved text and quit, and after 8 seconds it's killed. A killed editor comes back from its last recovery save, made every 2 seconds, so at most the last few seconds of typing can be missing, and FC says so when that happens. Only the editor process of this File Commander session is ever stopped.

The macOS app offers this restart by itself when the editor stops answering (for example "Editor closed location handshake"). It also stops the editor when you quit the app, after saving its unsaved text, so the next launch starts the installed version; an editor that a terminal File Commander or `fresh -a` is attached to keeps running.

## Using another Fresh binary

FC looks for the editor in this order:

1. `fresh_binary_path` in `settings.json`
   (see [configuration files](user_guide.md#configuration-files)).
2. The `FC_FRESH_BIN` environment variable.
3. The `fresh` binary built with FC.

Use an absolute path. The binary must be a Fresh build that includes FC's
integration changes; an unmodified upstream Fresh lacks the commands FC uses.
Details for developers are in [Fresh integration](dev/fresh_integration.md).
