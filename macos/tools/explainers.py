#!/usr/bin/env python3
"""Writes the explainer scripts in Sources/FileCommander/Explainers/.

The scripts are data; this file is only a convenient way to author them with
less JSON noise. Run it after editing, then check them with check_explainers.py.
Keys written "@command" press whatever key the user's preset binds to it.
"""
import json
import re
from pathlib import Path

OUT = Path(__file__).resolve().parents[1] / 'Sources/FileCommander/Explainers'
# Regression checks written like lessons but kept out of the app's list and of recordings; the app runs one by its path
# (--run-explainer macos/checks/ID.json).
CHECKS_OUT = Path(__file__).resolve().parents[1] / 'checks'

# Spoken explanations can differ from short on-screen captions. The remaining
# captions use their title and explanatory subtitle as the authored first draft.
NARRATION = {
    'navigate.introduction': 'Let us explore how to move through folders with the keyboard and the path bar.',
    'navigate.open-a-folder': 'Move the cursor to a folder and press Enter to open it. You can also open folders with a double click.',
    'navigate.back-up': 'Go to the enclosing folder to move up one level. The cursor returns to the folder you just left.',
    'navigate.the-path-bar': 'The path bar shows where you are. Click any folder in the path to jump directly to that level.',
    'navigate.show-it-in-the-other-pane': 'Keep your current pane in place and open the folder under the cursor in the opposite pane.',
    'navigate.and-the-other-way': 'The same command works in either direction, so you can arrange a source and destination quickly.',
    'navigate.folders-keep-themselves-up-to-date': 'File Commander watches folders for changes. Refresh also reads the directory again when you need it.',
    'navigate.page-by-page': 'Page Up and Page Down move through a long list a screen at a time. Home and End jump to its beginning and end.',
    'navigate.archives-open-like-folders': 'Open a zip archive just like a folder to browse its contents. The archive lesson covers extraction and creation.',
    'copy.introduction': 'We will copy photos to a backup folder while continuing to use the file manager.',
    'copy.copy-to-the-other-pane': 'Select the photos you want to copy. The folder in the other pane becomes the initial destination.',
    'copy.see-it-before-it-happens': 'Before the transfer starts, review exactly which files will be copied and their total size.',
    'copy.where-and-how': 'You can change the destination, choose how links are handled, and decide what to do with files that already exist.',
    'copy.it-runs-in-the-background': 'The copy runs as a background job. Its progress appears below the panes, while browsing stays available.',
    'copy.copy-again-skip-existing': 'When you copy the same selection again, Skip Existing keeps files that are already in the backup.',
    'copy.safe-by-design': 'A copied file is written under a temporary name, then renamed into place when complete. An incomplete copy does not replace a finished file.',
    'editor_basics.introduction': 'Fresh shares File Commander’s window and keeps its own tabs and unsaved text.',
    'editor_basics.open-files-in-the-editor': 'Open a file in Fresh to replace the file panes with the editor. The file opens as an editor tab.',
    'editor_basics.edit': 'Edit normally with syntax colors, search, and multiple cursors. File Commander leaves the lifetime of editor tabs to Fresh.',
    'editor_basics.switch-back': 'Press F10 to return to the file panes. Switching back keeps the editor session running.',
    'editor_basics.unsaved-text-survives': 'Return to the editor and your unsaved changes are still there. Switching views hides the editor without closing its tabs.',
}


def cap(title, sub='', **kw):
    return {'caption': title, 'sub': sub, **kw}


def keys(*k, **kw):
    return {'keys': list(k), **kw}


def wait(cond, **kw):
    return {'wait': cond, **kw}


def hl(*anchors, hold=1800):
    return {'highlight': list(anchors) if len(anchors) > 1 else anchors[0], 'hold': hold}


def glob(pattern, select=True):
    return [keys('@glob_select' if select else '@glob_deselect'), wait({'glob': True}), wait({'text_focus': True}),
            {'type': pattern}, keys('Enter'), wait({'glob': False})]


def cursor(side, name):
    return {'cursor': {'side': side, 'name': name}}


def tabs(left, right, focus='left'):
    return {'open_tabs': {'left': left, 'right': right, 'focus': focus}}


def copy_sheet(job):
    return [wait({'sheet': 'copy'}), wait({'anchor': 'sheet.copy.start'}), {'click': 'sheet.copy.start', 'as_job': job},
            wait({'sheet': None}, timeout=30)]


E = {}

E['welcome'] = dict(
    title='The window', order=1, duration=45, chapter='basics',
    summary='Panes, tabs, the path bar, the filter, the status line, the toolbar and Help.',
    covers={'commands': ['switch_panel', 'help'], 'anchors': ['pane.left', 'pane.right', 'toolbar.help']},
    steps=[tabs('{home}', '{home}/camera'), {'chapter': 'Basics'},
           cap('Two panes', 'Each pane has its own tabs, folder, selection and sort order'), hl('pane.left', 'pane.right', hold=2000),
           cap('Tabs', "Every pane keeps its own tabs. The graduation cap marks the tutorial's tabs"),
           hl('pane.left.tabs', 'pane.right.tabs', hold=2000),
           cap('Path bar and filter', 'Click a folder in the path to go there; type to filter the list'),
           hl('pane.left.path', 'pane.left.filter', hold=2200),
           cap('Status line', 'What is selected, how many bytes, and how long the folder took to read'),
           hl('pane.left.status', hold=2000), {'unhighlight': True},
           cap('The focused pane', 'Keys go to the pane with the accent line. Switch Pane moves the focus'),
           keys('@switch_panel', hold=900), {'expect': {'focused': 'right'}}, keys('@switch_panel', hold=700),
           {'expect': {'focused': 'left'}},
           cap('Toolbar and menus', 'Every command is in the menu bar with its key, and in the command palette'),
           hl('toolbar.copy', 'toolbar.command_palette', hold=2200),
           cap('Help is always here', 'The graduation cap, or Help in the palette, explains any feature again'),
           hl('toolbar.help', hold=2400), {'unhighlight': True}, {'uncaption': True}])

E['navigate'] = dict(
    title='Move around', order=2, duration=50, chapter='basics',
    summary='Open folders and archives, go back up, use the path bar, and show a folder in the other pane.',
    covers={'commands': ['enter_dir', 'leave_dir', 'target_right', 'target_left', 'refresh_dir']},
    steps=[tabs('{home}', '{home}/projects'), {'chapter': 'Basics'},
           cap('Open a folder', 'Move the cursor with the arrow keys, then Open. Double-click works too'),
           cursor('left', 'photos'), {'pause': 600}, keys('@enter_dir'), wait({'path': {'side': 'left', 'ends_with': '/photos'}}),
           {'expect': {'rows': {'side': 'left', 'contains': '2026'}}},
           cap('Back up', 'Enclosing Folder goes to the parent and puts the cursor on the folder you came from'),
           keys('@leave_dir'), wait({'path': {'side': 'left', 'ends_with': '/home'}}), wait({'cursor': {'side': 'left', 'name': 'photos'}}),
           cap('The path bar', 'Click any folder in the path to jump straight there'), hl('pane.left.path', hold=1800),
           {'unhighlight': True},
           cap('Show it in the other pane', 'Show in Right Pane opens the folder under the cursor on the right'),
           cursor('left', 'music'), keys('@target_right'), wait({'path': {'side': 'right', 'ends_with': '/music'}}),
           {'focus': 'right'}, cursor('right', 'Field Notes'),
           cap('And the other way', 'Show in Left Pane does the same for the left pane'),
           keys('@target_left'), wait({'path': {'side': 'left', 'ends_with': '/Field Notes'}}), {'focus': 'left'},
           cap('Folders keep themselves up to date', 'FC watches the folder; Refresh reads it again on demand'),
           keys('@refresh_dir'), wait({'loaded': 'left'}),
           cap('Page by page', 'Page Up and Page Down (fn+↑ ↓ on a laptop) move the cursor a screenful; Home and End jump to the ends'),
           {'navigate': {'side': 'left', 'to': '{home}/projects/logs'}}, wait({'rows': {'side': 'left', 'count': 120}}),
           keys('PageDown', 'PageDown', gap=600), wait({'cursor_visible': {'side': 'left'}}),
           keys('End'), wait({'cursor': {'side': 'left', 'name': '2026-08-28.log'}}), wait({'cursor_visible': {'side': 'left'}}), {'pause': 500},
           keys('Home'), wait({'cursor': {'side': 'left', 'name': '2026-05-01.log'}}), wait({'cursor_visible': {'side': 'left'}}),
           cap('Archives open like folders', 'Open on a .zip file browses it, read-only. The Archives explainer shows more'),
           {'navigate': {'side': 'left', 'to': '{home}', 'focus': '{home}/website-2025.zip'}}, cursor('left', 'website-2025.zip'),
           keys('@enter_dir'), wait({'rows': {'side': 'left', 'contains': 'app.js'}}, timeout=20), hl('pane.left.path', hold=1800),
           {'unhighlight': True}, keys('@leave_dir'), wait({'path': {'side': 'left', 'ends_with': '/home'}}), {'uncaption': True}])

E['filter'] = dict(
    title='Filter the list', order=3, duration=35, chapter='basics',
    summary='Type to show only matching names; Backspace edits; a new folder clears the filter.',
    covers={'anchors': ['pane.left.filter']},
    steps=[tabs('{home}/camera', '{home}/photos/2026'), {'chapter': 'Basics'},
           cap('Type to filter', 'Typing in a list shows only the names containing what you type. Case is ignored'),
           {'type': 'night'}, wait({'filter': {'side': 'left', 'is': 'night'}}), {'expect': {'rows': {'side': 'left', 'count': 1}}},
           hl('pane.left.filter', hold=1600), {'unhighlight': True},
           cap('Backspace edits it'), keys('Backspace', 'Backspace', 'Backspace', 'Backspace', 'Backspace', gap=160),
           wait({'filter': {'side': 'left', 'is': ''}}), {'type': 'jpg'}, wait({'rows': {'side': 'left', 'count': 8}}),
           hl('pane.left.status', hold=1800), {'unhighlight': True},
           cap('Some keys are commands', 'Keys bound to commands, such as Space, + and ?, run them instead. Rebind them to filter with them', hold=2600),
           cap('A new folder starts unfiltered'), keys('@leave_dir'), wait({'path': {'side': 'left', 'ends_with': '/home'}}),
           {'expect': {'filter': {'side': 'left', 'is': ''}}}, {'uncaption': True}])

E['select'] = dict(
    title='Select files', order=4, duration=55, chapter='basics',
    summary='Mark items with Space, by pattern, or all at once; commands act on the selection.',
    covers={'commands': ['select_toggle', 'clear_selection', 'glob_select', 'glob_deselect', 'select_all']},
    steps=[tabs('{home}/camera', '{home}/backup'), {'chapter': 'Basics'}, {'set_preference': {'selection': 'commander'}},
           cap('Mark items', 'Select or Deselect marks the item under the cursor and moves down'),
           cursor('left', 'cathedral-steps.jpg'), keys('@select_toggle', '@select_toggle', '@select_toggle', gap=380),
           wait({'selected': {'side': 'left', 'count': 3}}), hl('pane.left.status.selection', hold=1600), {'unhighlight': True},
           cap('Deselect All clears it'), keys('@clear_selection'), wait({'selected': {'side': 'left', 'count': 0}}),
           cap('Select by pattern', 'Every name that matches *.mov. Case is ignored'), *glob('*.mov'),
           wait({'selected': {'side': 'left', 'count': 6}}),
           cap('Deselect by pattern', 'Takes matches out of the selection again'), *glob('MOV_0031*', select=False),
           wait({'selected': {'side': 'left', 'count': 5}}), keys('@clear_selection'),
           cap('Select All respects the filter', 'With a filter, Select All marks only what you see'),
           {'type': 'harbour'}, keys('@select_all'), wait({'selected': {'side': 'left', 'count': 1}}),
           keys(*['Backspace'] * 7, gap=90), wait({'filter': {'side': 'left', 'is': ''}}),
           cap('Commands act on the selection', 'With nothing selected, they act on the item under the cursor', hold=2400),
           cap('Prefer Finder-style selection?', 'Settings › General › Selection style: arrow keys select, ⌘-click adds'),
           {'set_preference': {'selection': 'finder'}, 'hold': 1800}, {'set_preference': {'selection': 'commander'}},
           keys('@clear_selection'), {'uncaption': True}])

E['tabs'] = dict(
    title='Tabs', order=5, duration=40, chapter='basics',
    summary='Open, switch, reorder and close tabs; a tab can show a folder, a server or an archive.',
    covers={'commands': ['tab_new', 'tab_close', 'tab_next', 'tab_prev'], 'anchors': ['pane.left.tabs']},
    steps=[tabs('{home}/camera', '{home}/music'), {'chapter': 'Basics'}, {'remember': True},
           cap('New tab', 'New Tab opens a tab beside the current one, in the focused pane'),
           keys('@tab_new'), wait({'tabs': {'side': 'left', 'added': 1}}),
           {'navigate': {'side': 'left', 'to': '{home}/photos'}}, hl('pane.left.tabs', hold=1500), {'unhighlight': True},
           cap('Switch tabs', 'Previous Tab and Next Tab cycle through them; a click works too'),
           keys('@tab_prev'), wait({'path': {'side': 'left', 'ends_with': '/camera'}}), {'pause': 700},
           keys('@tab_next'), wait({'path': {'side': 'left', 'ends_with': '/photos'}}),
           cap('Close a tab'), keys('@tab_close'), wait({'tabs': {'side': 'left', 'added': 0}}),
           cap('Any kind of place', 'A tab shows a local folder, an SSH server or an archive. Drag a tab to reorder it'),
           hl('pane.left.tabs', 'pane.right.tabs', hold=2400), {'unhighlight': True}, {'uncaption': True}])

E['view'] = dict(
    title='Sort and columns', order=6, duration=45, chapter='basics',
    summary='Sort by name, size or date, show more columns, use one pane, and resize the panes.',
    covers={'commands': ['sort_by_name', 'sort_by_size', 'sort_by_date', 'toggle_permissions_column',
                         'toggle_owner_group_column', 'toggle_single_panel_mode'], 'anchors': ['panes.divider']},
    steps=[tabs('{home}/camera', '{home}/music/Night Drive'), {'chapter': 'Basics'},
           cap('Sort by size', 'Click a column header, or use View › Sort By. Again reverses the order'),
           keys('@sort_by_size'), wait({'sort': {'side': 'left', 'is': 'size'}}), {'pause': 1200},
           keys('@sort_by_size'), wait({'sort': {'side': 'left', 'is': 'size_desc'}}), {'pause': 1200},
           cap('Or by date'), keys('@sort_by_date'), wait({'sort': {'side': 'left', 'is': 'date'}}), {'pause': 1200},
           keys('@sort_by_name'), wait({'sort': {'side': 'left', 'is': 'name'}}),
           cap('More columns', 'Show permissions and owner:group, or right-click a column header'),
           keys('@toggle_permissions_column'), wait({'columns': {'side': 'left', 'permissions': True}}),
           keys('@toggle_owner_group_column'), wait({'columns': {'side': 'left', 'owner': True}}), {'pause': 1800},
           keys('@toggle_permissions_column'), keys('@toggle_owner_group_column'),
           wait({'columns': {'side': 'left', 'permissions': False, 'owner': False}}),
           cap('One pane, full width', 'Single Pane shows only the focused pane. Again brings both back'),
           keys('@toggle_single_panel_mode'), wait({'single': True}), {'pause': 1200},
           cap('The other pane is still the destination', 'The bar above the path says where copies and moves go'),
           hl('pane.target', hold=2000), {'unhighlight': True},
           cap('Switch Pane shows it', 'Still one pane, full width'), keys('@switch_panel'), wait({'focused': 'right'}),
           {'expect': {'single': True}}, {'pause': 1400}, keys('@switch_panel'), wait({'focused': 'left'}),
           keys('@toggle_single_panel_mode'), wait({'single': False}),
           cap('Resize the panes', 'Drag the line between them'), hl('panes.divider', hold=2000), {'unhighlight': True},
           {'uncaption': True}])

E['copy'] = dict(
    title='Copy files', order=7, duration=70, chapter='files', needs={'idle_queue': True},
    summary='The Copy sheet: what will be copied, the destination, links, existing files, and the job bar.',
    covers={'commands': ['copy'], 'anchors': ['sheet.copy.destination', 'sheet.copy.conflict', 'jobs.bar']},
    steps=[tabs('{home}/camera', '{home}/backup'), {'chapter': 'Files'}, {'set_transfer_speed': '25 MiB'},
           cap('Copy to the other pane', 'Select the photos by pattern, then copy them. The other pane is the destination'),
           *glob('*.jpg'), wait({'selected': {'side': 'left', 'count': 8}}), hl('pane.left.status.selection', hold=1400),
           keys('@copy'), wait({'sheet': 'copy'}),
           cap('See it before it happens', 'The sheet lists exactly what will be copied, and how much'),
           hl('sheet.copy.preview', 'sheet.copy.status', hold=2000),
           cap('Where, and how', 'Edit the destination, follow or keep links, and choose what happens to files that already exist'),
           hl('sheet.copy.destination', 'sheet.copy.conflict', hold=2400), {'unhighlight': True},
           {'click': 'sheet.copy.start', 'as_job': 'photos'}, wait({'sheet': None}),
           cap('It runs in the background', 'The job bar shows the copy; you can keep browsing meanwhile'),
           {'highlight': 'jobs.bar'}, wait({'job': {'name': 'photos', 'state': 'finished'}}, timeout=60), {'unhighlight': True},
           wait({'rows': {'side': 'right', 'contains': 'lighthouse.jpg'}}),
           cap('Copy again: Skip existing', 'Files already in the backup can stay as they are'),
           *glob('*.jpg'), keys('@copy'), wait({'sheet': 'copy'}), {'click': 'sheet.copy.conflict[mode=skip]', 'hold': 900},
           {'click': 'sheet.copy.start', 'as_job': 'again'}, wait({'job': {'name': 'again', 'state': 'finished'}}, timeout=30),
           cap('Safe by design', 'Copies are written under a private name and renamed into place when complete', hold=2600),
           {'uncaption': True}])

E['move_rename_mkdir'] = dict(
    title='New folder, rename and move', order=8, duration=50, chapter='files', needs={'idle_queue': True},
    summary='Create a folder, rename files, and move them to the other pane.',
    covers={'commands': ['mkdir', 'rename', 'move'], 'anchors': ['sheet.mkdir.name', 'sheet.move.start']},
    steps=[tabs('{home}/photos/2026', '{home}/backup'), {'chapter': 'Files'},
           cap('New folder'), keys('@mkdir'), wait({'sheet': 'mkdir'}), wait({'text_focus': True}), {'type': 'Summer'},
           keys('Enter'), wait({'sheet': None}), wait({'rows': {'side': 'left', 'contains': 'Summer'}}),
           cap('Rename', 'Rename works on one item or on the whole selection'),
           cursor('left', 'beach.jpg'), keys('@rename'), wait({'sheet': 'rename'}), wait({'text_focus': True}),
           keys('Cmd+A'), {'type': 'beach-day.jpg'}, keys('Enter'), wait({'sheet': None}),
           wait({'rows': {'side': 'left', 'contains': 'beach-day.jpg'}}),
           cap('Move to the other pane', 'Within one disk a move is a rename; across disks FC copies first, then removes'),
           cursor('left', 'city.jpg'), keys('@move'), wait({'sheet': 'move'}), {'pause': 1200}, {'click': 'sheet.move.start'},
           wait({'sheet': None}), wait({'rows': {'side': 'right', 'contains': 'city.jpg'}}),
           wait({'rows': {'side': 'left', 'lacks': 'city.jpg'}}), {'uncaption': True}])

E['delete'] = dict(
    title='Delete', order=9, duration=35, chapter='files', needs={'idle_queue': True},
    summary='Delete asks first and is permanent; links go, not what they point to.',
    covers={'commands': ['delete'], 'anchors': ['sheet.delete.start']},
    steps=[tabs('{home}', '{home}/photos'), {'chapter': 'Files'},
           cap('Delete is permanent', 'There is no trash. FC lists what it will delete and asks first'),
           cursor('left', 'old-link'), keys('@delete'), wait({'sheet': 'delete'}), hl('sheet.delete.start', hold=2200),
           {'click': 'sheet.delete.start'}, wait({'sheet': None}), wait({'rows': {'side': 'left', 'lacks': 'old-link'}}),
           {'unhighlight': True},
           cap('Links go, not what they point to', 'Deleting latest-photos removes the link; photos/2026 stays'),
           cursor('left', 'latest-photos'), keys('@delete'), wait({'sheet': 'delete'}), {'click': 'sheet.delete.start'},
           wait({'rows': {'side': 'left', 'lacks': 'latest-photos'}}), {'expect': {'file': {'exists': '{home}/photos/2026/beach.jpg'}}},
           cap('Folders too', 'A folder is deleted from the inside out, as a background job'),
           {'navigate': {'side': 'left', 'to': '{home}/projects'}}, cursor('left', 'notes'), keys('@delete'),
           wait({'sheet': 'delete'}), {'click': 'sheet.delete.start'}, wait({'rows': {'side': 'left', 'lacks': 'notes'}}),
           {'uncaption': True}])

E['clipboard'] = dict(
    title='Copy names and paths', order=10, duration=30, chapter='files',
    summary='Put the selected names or full paths on the clipboard, in the order you see them.',
    covers={'commands': ['names_to_clipboard', 'paths_to_clipboard'], 'anchors': ['hud']},
    steps=[tabs('{home}/camera', '{home}/backup'), {'chapter': 'Files'},
           cap('Copy paths', 'Copy Paths puts the selected full paths on the clipboard, one per line'),
           *glob('*.jpg'), wait({'selected': {'side': 'left', 'count': 8}}), keys('@paths_to_clipboard'),
           wait({'hud': '8 paths copied'}), wait({'clipboard': {'contains': '{home}/camera/cathedral-steps.jpg'}}),
           hl('hud', hold=1500),
           cap('Or just the names'), keys('@names_to_clipboard'), wait({'hud': '8 names copied'}),
           wait({'clipboard': {'contains': 'street-musicians.jpg'}}),
           cap('In the order you see', 'Sort by size first, and the clipboard lists the photos by size'),
           keys('@sort_by_size'), keys('@paths_to_clipboard'), wait({'hud': '8 paths copied'}), {'pause': 1500},
           keys('@sort_by_name'), keys('@clear_selection'), {'unhighlight': True}, {'uncaption': True}])

E['find'] = dict(
    title='Find files', order=11, duration=40, chapter='files',
    summary='Search names below a folder and show a result in the pane.',
    covers={'commands': ['find'], 'anchors': ['find.pattern', 'find.results', 'find.reveal']},
    steps=[tabs('{home}', '{home}/backup'), {'chapter': 'Files'},
           cap('Find files by name', 'Find searches below the current folder. * and ? work; case is ignored'),
           keys('@find'), wait({'window': 'find'}), wait({'text_focus': True}), {'type': '*.jpg'}, keys('Enter'),
           wait({'anchor': 'find.result[name=lighthouse.jpg]'}, timeout=20), hl('find.results', hold=1800),
           cap('Show it in the pane', 'Show in Pane opens the folder with the cursor on the file'),
           {'click': 'find.result[name=lighthouse.jpg]'}, {'click': 'find.reveal'},
           wait({'path': {'side': 'left', 'ends_with': '/camera'}}), wait({'cursor': {'side': 'left', 'name': 'lighthouse.jpg'}}),
           {'close_window': 'find'}, {'unhighlight': True}, {'uncaption': True}])

E['archives'] = dict(
    title='Archives', order=12, duration=100, chapter='files', needs={'idle_queue': True},
    summary='Browse a zip, copy files out, extract a compressed tar, open any file as an archive, open an encrypted one, and create a zip.',
    covers={'anchors': ['pane.left.path', 'errors.lines', 'sheet.extract.destination', 'sheet.extract.folder', 'sheet.copy.archive']},
    steps=[tabs('{home}', '{home}/backup'), {'chapter': 'Files'},
           cap('Archives open like folders', 'Open on a .zip file browses it, read-only'),
           cursor('left', 'website-2025.zip'), keys('@enter_dir'), wait({'rows': {'side': 'left', 'contains': 'app.js'}}, timeout=20),
           hl('pane.left.path', hold=1600), {'unhighlight': True},
           cap('Copy files out', 'Copy works as anywhere else'), keys('@select_all'), keys('@copy'), *copy_sheet('out'),
           wait({'rows': {'side': 'right', 'contains': 'index.html'}}, timeout=20),
           cap('Read-only', 'Changing files inside an archive is refused; copy them out first'),
           keys('@mkdir'), wait({'errors_at_least': 1}), hl('errors.lines', hold=2000), {'unhighlight': True},
           {'click': 'errors.clear'}, keys('@leave_dir'), wait({'path': {'side': 'left', 'ends_with': '/home'}}),
           cap('Compressed tars ask first', 'Listing a .tar.gz reads all of it, so Enter offers to extract it in one pass'),
           {'navigate': {'side': 'left', 'to': '{home}/downloads'}}, cursor('left', 'logs-2026.tar.gz'), keys('@enter_dir'),
           wait({'sheet': 'extract'}), wait({'anchor': 'sheet.extract.extract'}),
           hl('sheet.extract.destination', hold=1400), {'pause': 1400}, hl('sheet.extract.folder', hold=1400), {'pause': 1400},
           {'unhighlight': True}, {'click': 'sheet.extract.extract', 'as_job': 'logs'}, wait({'sheet': None}, timeout=20),
           wait({'job': {'name': 'logs', 'state': 'finished'}}, timeout=40),
           wait({'rows': {'side': 'right', 'contains': 'logs-2026'}}, timeout=20),
           cap('Open any file as an archive', 'A .docx is a zip inside; Open as Archive browses it'),
           cursor('left', 'report.docx'), keys('@open_as_archive'), wait({'rows': {'side': 'left', 'contains': 'word'}}, timeout=20),
           {'pause': 1400}, keys('@leave_dir'), wait({'path': {'side': 'left', 'ends_with': '/downloads'}}),
           cap('Encrypted archives ask for the password', "When a file's data is read; FC remembers it until you quit"),
           cursor('left', 'private.zip'), keys('@enter_dir'), wait({'rows': {'side': 'left', 'contains': 'backup.sh'}}, timeout=20),
           cursor('left', 'backup.sh'), keys('@copy'), wait({'sheet': 'copy'}), wait({'anchor': 'sheet.copy.start'}),
           {'click': 'sheet.copy.start', 'as_job': 'secret'}, wait({'anchor': 'sheet.askpass.secret'}, timeout=20),
           wait({'text_focus': True}), {'type': 'tutorial'}, keys('Enter'),
           wait({'job': {'name': 'secret', 'state': 'finished'}}, timeout=30),
           wait({'rows': {'side': 'right', 'contains': 'backup.sh'}}, timeout=20),
           keys('@leave_dir'), wait({'path': {'side': 'left', 'ends_with': '/downloads'}}),
           cap('Make an archive', 'Copy to a destination named .zip, .7z or .tar.gz, and FC creates that archive'),
           {'navigate': {'side': 'left', 'to': '{home}/photos/2026'}}, *glob('*.jpg'), keys('@copy'), wait({'sheet': 'copy'}),
           wait({'text_focus': True}), keys('Cmd+A'), {'type': '{home}/backup/photos.zip'}, wait({'anchor': 'sheet.copy.archive'}),
           hl('sheet.copy.archive', hold=1600), {'pause': 1600}, {'unhighlight': True},
           {'click': 'sheet.copy.start', 'as_job': 'archive'}, wait({'sheet': None}, timeout=20),
           wait({'job': {'name': 'archive', 'state': 'finished'}}, timeout=40),
           wait({'rows': {'side': 'right', 'contains': 'photos.zip'}}),
           cap('And it opens like a folder'), {'focus': 'right'}, cursor('right', 'photos.zip'), keys('@enter_dir'),
           wait({'rows': {'side': 'right', 'contains': 'beach.jpg'}}, timeout=20), {'pause': 1200}, keys('@leave_dir'),
           {'uncaption': True}])

E['open_in_apps'] = dict(
    title='Open files in their apps', order=13, duration=50, chapter='files', needs={'editor': True},
    summary='Enter on a file opens it, or the selected files, in its default app when Settings › Apps has that app on; a file type can go to the editor instead.',
    covers={'commands': ['open_default'], 'anchors': ['sheet.open-files.apps', 'sheet.open-files.cancel', 'settings.apps.list']},
    steps=[tabs('{home}/photos/2026', '{home}/projects/tools'), {'chapter': 'Files'},
           cap('Enter opens files', 'Select photos and press Enter: each file goes to its default app, here Preview'),
           *glob('*.jpg'), cursor('left', 'beach.jpg'), keys('@enter_dir'), wait({'hud': 'in Preview'}, timeout=10), {'pause': 1500},
           cap('Only apps you allow', 'An app that is off in Settings › Apps asks first; Terminal would run the file'),
           {'touch': '{home}/projects/tools/deploy.command'}, {'focus': 'right'}, keys('@refresh_dir'),
           wait({'rows': {'side': 'right', 'contains': 'deploy.command'}}, timeout=10),
           cursor('right', 'deploy.command'), keys('@enter_dir'), wait({'sheet': 'open-files'}), hl('sheet.open-files.apps', hold=2200),
           {'click': 'sheet.open-files.cancel'}, wait({'sheet': None}), {'unhighlight': True},
           cap('The list', 'Settings › Apps lists the default apps on this Mac with their file types; each type has its own switch'),
           {'open_window': 'settings', 'note': 'apps'}, wait({'window': 'settings'}), wait({'anchor': 'settings.apps.list'}, timeout=10),
           hl('settings.apps.list', hold=2400), {'close_window': 'settings'}, {'unhighlight': True},
           cap('Or the editor', 'A file type can go to the editor instead; F4 always does. Here Lua scripts go there'),
           {'set_preference': {'open_types': {'lua': 'editor'}}}, cursor('right', 'copy-jpg.lua'), keys('@enter_dir'),
           wait({'editor': {'running': True}}, timeout=25), wait({'editor': {'contains': 'copy-jpg'}}, timeout=25), {'pause': 1500},
           {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10), {'uncaption': True}])

E['background_jobs'] = dict(
    title='Background jobs', order=14, duration=75, chapter='jobs', needs={'idle_queue': True},
    summary='Jobs run in order while you work; Activity shows them; errors are recorded, not fatal.',
    covers={'commands': ['toggle_job_list', 'toggle_errors', 'clear_errors'], 'anchors': ['activity.list', 'errors.lines']},
    steps=[tabs('{home}', '{home}/backup'), {'chapter': 'Jobs'}, {'set_transfer_speed': '12 MiB'},
           cap('Everything runs in the background', 'Start a copy and keep working. Jobs run one at a time, in order'),
           cursor('left', 'camera'), keys('@copy'), *copy_sheet('camera'), wait({'job': {'name': 'camera', 'state': 'running'}}),
           cap('Queue another', 'A second copy waits for the first'), cursor('left', 'photos'), keys('@copy'), *copy_sheet('photos'),
           wait({'queued_at_least': 1}), hl('jobs.bar', hold=1800), {'unhighlight': True},
           cap('Keep browsing', 'The panes stay responsive while jobs run'),
           {'navigate': {'side': 'left', 'to': '{home}/music'}}, {'pause': 900},
           {'navigate': {'side': 'left', 'to': '{home}', 'focus': '{home}/music'}},
           cap('The Activity window', 'Every job, its progress and details; pause, resume, cancel or dismiss'),
           keys('@toggle_job_list'), wait({'window': 'activity'}), hl('activity.list', hold=2600), {'unhighlight': True},
           cap("Errors don't stop a job", 'photos/2025 holds a file nobody can read: the copy records it and goes on'),
           {'set_transfer_speed': 0}, wait({'job': {'name': 'photos', 'state': 'completed_with_errors'}}, timeout=90),
           {'close_window': 'activity'}, wait({'errors_at_least': 1}), hl('errors.lines', hold=2000),
           cap('The Errors window lists them all'), keys('@toggle_errors'), wait({'window': 'errors'}), {'pause': 2000},
           {'close_window': 'errors'}, cap('Clear them when you are done'), {'click': 'errors.clear'}, wait({'no_errors': True}),
           {'unhighlight': True}, {'uncaption': True}])

E['transfer_speed'] = dict(
    title='Transfer speed', order=15, duration=40, chapter='jobs', needs={'idle_queue': True},
    summary='Limit how fast copies run, and change it while a copy is running.',
    covers={'commands': ['transfer_speed'], 'anchors': ['jobs.bar.speed', 'speed']},
    steps=[tabs('{home}/music', '{home}/backup'), {'chapter': 'Jobs'}, {'set_transfer_speed': '6 MiB'},
           cursor('left', 'Night Drive'), keys('@copy'), *copy_sheet('music'), wait({'job': {'name': 'music', 'state': 'running'}}),
           cap('Change the speed while it runs', 'Transfer Speed limits copies, moves between disks and SSH transfers'),
           hl('jobs.bar.speed', hold=1400), keys('@transfer_speed'), wait({'sheet': 'speed'}),
           {'click': 'speed.preset[1 MB/s]'}, wait({'transfer_rate': '1 MiB'}), {'unhighlight': True},
           cap('The copy slows down at once', 'Even in the middle of a file'), {'pause': 2600},
           {'click': 'speed.preset[Unlimited]'}, wait({'transfer_rate': 0}),
           cap('For now or for good', 'Turn off Keep for future sessions to limit only until you quit'), hl('speed', hold=2200),
           keys('Enter'), wait({'sheet': None}), wait({'job': {'name': 'music', 'state': 'finished'}}, timeout=60),
           {'unhighlight': True}, {'uncaption': True}])

E['pause_resume'] = dict(
    title='Pause and resume', order=16, duration=70, chapter='jobs', needs={'idle_queue': True},
    summary='Pausing holds the whole queue; resume continues; cancel keeps what was copied.',
    covers={'anchors': ['jobs.bar.pause', 'jobs.bar.cancel']},
    steps=[tabs('{home}/music', '{home}/backup'), {'chapter': 'Jobs'}, {'set_transfer_speed': '4 MiB'},
           cursor('left', 'Night Drive'), keys('@copy'), *copy_sheet('music'),
           wait({'job': {'name': 'music', 'state': 'running', 'progress_at_least': 0.08}}, timeout=30),
           cap('Pause', 'Pause holds the job between two reads'), {'click': 'jobs.bar.pause'},
           wait({'job': {'name': 'music', 'state': 'paused'}}),
           cap('Queued jobs wait', 'Jobs run one at a time, so a paused job holds the queue'),
           cursor('left', 'Field Notes'), keys('@copy'), *copy_sheet('notes'), wait({'queued_at_least': 1}), {'pause': 1500},
           {'try': {'do': 'Resume the copy with the Resume button', 'hint': 'jobs.bar.pause',
                    'accept': {'job': {'name': 'music', 'state': 'running'}}, 'show': [{'click': 'jobs.bar.pause'}]}},
           wait({'job': {'name': 'music', 'state': 'running'}}, timeout=10),
           wait({'file': {'exists': '{home}/backup/Night Drive/01 Neon Rain.flac'}}, timeout=60),
           cap('Cancel keeps what is done', 'Finished files stay; cancelling is not an undo'), {'click': 'jobs.bar.cancel'},
           wait({'job': {'name': 'music', 'state': 'cancelled'}}),
           {'expect': {'file': {'exists': '{home}/backup/Night Drive/01 Neon Rain.flac'}}},
           cap('The next job starts', 'The queued copy runs now'), {'set_transfer_speed': 0},
           wait({'job': {'name': 'notes', 'state': 'finished'}}, timeout=60), {'uncaption': True}])

E['bookmarks'] = dict(
    title='Bookmarks', order=17, duration=35, chapter='places',
    summary='Bookmark folders, servers and archives, and open them from the sidebar.',
    covers={'commands': ['add_bookmark', 'open_bookmarks'], 'anchors': ['sidebar.bookmarks']},
    steps=[tabs('{home}/photos/2026', '{home}'), {'chapter': 'Places'},
           cap('Bookmark a folder', 'Bookmark This Folder adds the focused pane’s folder to the sidebar'),
           keys('@add_bookmark'), wait({'bookmark': '2026'}),
           cap('Open the sidebar', 'Show the sidebar to use your bookmarked folders'),
           {'set_preference': {'sidebar': True, 'sidebar_sections': []}},
           wait({'anchor': 'sidebar.bookmarks'}), hl('sidebar.bookmarks', hold=1800), {'unhighlight': True},
           cap('Open a bookmark', 'Click it to open it in the focused pane'),
           {'navigate': {'side': 'left', 'to': '{home}'}}, {'click': 'sidebar.bookmark[name=2026]'},
           wait({'path': {'side': 'left', 'ends_with': '/2026'}}),
           cap('Servers and archives too', 'Right-click a bookmark to open it in either pane or a new tab, or to remove it'),
           {'pause': 2200}, {'remove_bookmark': '2026'}, wait({'no_bookmark': '2026'}), {'uncaption': True}])

E['ssh'] = dict(
    title='SSH servers', order=18, duration=80, chapter='places', needs={'idle_queue': True},
    summary='Connect to a server, browse it, upload a folder, and watch it refresh.',
    covers={'commands': ['connect_ssh'], 'anchors': ['sheet.ssh.host', 'sheet.ssh.connect']},
    steps=[tabs('{home}', '{home}/projects'), {'chapter': 'Places'},
           cap('Connect to a server', 'SSH locations open in a tab. The server needs only Python 3'),
           keys('@connect_ssh'), wait({'sheet': 'ssh'}), wait({'text_focus': True}), {'type': 'demo-server'}, keys('Tab'),
           keys('Cmd+A'), {'type': '{server}'}, {'pause': 600}, {'click': 'sheet.ssh.connect'}, wait({'sheet': None}, timeout=25),
           wait({'rows': {'side': 'left', 'contains': 'index.html'}}, timeout=25),
           cap('A demo server', "It runs FC's real remote agent on your Mac instead of over the network"),
           hl('pane.left.tabs', 'pane.left.path', hold=2200), {'unhighlight': True},
           cap('Upload a folder', 'Copy works between local and remote tabs, and between two servers'),
           {'focus': 'right'}, cursor('right', 'website'), keys('@copy'), *copy_sheet('upload'),
           wait({'rows': {'side': 'left', 'contains': 'website'}}, timeout=40),
           cap('It refreshes by itself', 'The active SSH tab is checked every three seconds'),
           {'touch': '{server}/new-page.html'}, wait({'rows': {'side': 'left', 'contains': 'new-page.html'}}, timeout=12),
           cap('Your own servers', 'Hosts, users, keys and jump hosts come from ~/.ssh/config. Passwords are asked in a sheet', hold=2800),
           {'uncaption': True}])

E['editor_basics'] = dict(
    title='The editor', order=19, duration=50, chapter='editor', needs={'editor': True},
    summary='Open files in Fresh, switch back and forth, and keep unsaved text.',
    covers={'commands': ['open_in_editor', 'switch_to_file_commander', 'switch_editor_prev', 'switch_editor_next']},
    steps=[tabs('{home}/projects/website', '{home}/projects/notes'), {'chapter': 'Editor'},
           cap('Open files in the editor', 'Open in Editor shows them in Fresh, in place of the panes'),
           cursor('left', 'index.html'), keys('@open_in_editor'), wait({'editor': {'running': True}}, timeout=25),
           wait({'editor': {'window': 'main'}}, timeout=5),
           wait({'editor': {'contains': 'Field Notes'}}, timeout=25),
           cap('Edit', 'Fresh is a full editor: tabs, search, multiple cursors, syntax colors'),
           {'editor_keys': ['End']}, {'editor_type': ' <!-- draft -->'}, {'pause': 900},
           cap('Switch back', 'F10 in the editor comes back to File Commander'), {'editor_keys': ['F10']},
           wait({'editor': {'running': False}}, timeout=10),
           cap('Unsaved text survives', 'Switching only hides the editor; its tabs and unsaved text stay'),
           keys('@switch_to_file_commander'), wait({'editor': {'running': True}}, timeout=20),
           wait({'editor': {'contains': 'draft'}}, timeout=15), {'pause': 1500},
           {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10), {'uncaption': True}])

E['editor_new_file'] = dict(
    title='A new file', order=20, duration=35, chapter='editor', needs={'editor': True},
    summary='Shift+F4 names a new file in the folder and opens it in the editor; saving writes it there.',
    covers={'commands': ['new_file'], 'anchors': ['sheet.new-file.name']},
    steps=[tabs('{home}/projects/notes', '{home}/projects/website'), {'chapter': 'Editor'},
           cap('A new file', 'Shift+F4 asks for a name, creates the file in this folder and opens it in the editor'),
           keys('@new_file'), wait({'sheet': 'new-file'}), wait({'text_focus': True}), hl('sheet.new-file.name', hold=1200),
           {'type': 'packing.txt'}, keys('Enter'), wait({'sheet': None}, timeout=10),
           wait({'editor': {'running': True}}, timeout=25), wait({'editor': {'window': 'main'}}, timeout=5),
           wait({'editor': {'contains': 'packing.txt'}}, timeout=25),
           cap('Write and save', '\u2318S writes it to the folder it was created in'),
           {'editor_type': 'Camera, water, a hat'}, wait({'editor': {'contains': 'a hat'}}, timeout=10),
           {'editor_keys': ['Cmd+S']}, wait({'file': {'path': '{home}/projects/notes/packing.txt', 'contains': 'a hat'}}, timeout=15),
           cap('In the pane', 'Back in File Commander, the new file is in the folder'),
           {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10),
           wait({'rows': {'side': 'left', 'contains': 'packing.txt'}}, timeout=10), {'pause': 1500}, {'uncaption': True}])

E['editor_window'] = dict(
    title='Files and editor in one window', order=21, duration=80, chapter='editor', needs={'editor': True, 'idle_queue': True},
    summary="F4 turns the window into the editor: Fresh's menus in the menu bar, tabs, the command palette and the file sidebar.",
    covers={'anchors': ['editor.tabs', 'editor.status', 'editor.palette', 'editor.explorer', 'toolbar.mode', 'jobs.bar']},
    steps=[tabs('{home}/photos', '{home}/backup'), {'chapter': 'Editor'},
           cap('Start a copy first', 'At 1 MiB/s it is still running when the editor opens'), {'set_transfer_speed': '1 MiB'},
           cursor('left', '2026'), keys('@copy'), *copy_sheet('photos'), wait({'running_job': True}, timeout=10),
           {'navigate': {'side': 'left', 'to': '{home}/projects/website'}}, cursor('left', 'index.html'),
           keys('@open_in_editor'), wait({'editor': {'contains': 'Field Notes'}}, timeout=25),
           wait({'editor': {'window': 'main'}}, timeout=5),
           cap('One window', 'The editor takes the place of the panes; Fresh edits, the window draws its tabs and status bar'),
           hl('editor.tabs', 'editor.status', hold=2200),
           cap('Jobs keep going', 'The job bar stays below the editor, with its Pause and Cancel buttons'),
           hl('jobs.bar', hold=1800), wait({'running_job': False}, timeout=60),
           cap("Fresh's menus", 'While the editor is shown, the menu bar holds its menus, with \u2318 shortcuts'), {'pause': 2400},
           # The copy ended while the editor was shown; the app's menus must not have come back meanwhile.
           wait({'all': [{'menubar': 'Selection'}, {'not': {'menubar': 'Transfers'}}]}, timeout=5),
           cap('Command palette', '\u21e7\u2318P finds any editor command by name'),
           {'editor_keys': ['Cmd+Shift+P']}, wait({'editor': {'shows': 'palette'}}, timeout=10),
           {'editor_type': 'toggle line'}, hl('editor.palette', hold=2000), {'pause': 2000}, {'editor_keys': ['Esc']},
           wait({'editor': {'hides': 'palette'}}, timeout=10),
           cap('Files beside the text', '\u2318B shows the folder in a sidebar'),
           {'editor_keys': ['Cmd+B']}, wait({'editor': {'shows': 'explorer'}}, timeout=10), hl('editor.explorer', hold=2000),
           {'pause': 2000},
           {'editor_keys': ['Cmd+B']}, {'pause': 300}, {'editor_keys': ['Cmd+B']}, wait({'editor': {'hides': 'explorer'}}, timeout=10),
           cap('Open another file', 'Without the > the palette finds files of the folder by name'),
           {'editor_keys': ['Cmd+P']}, wait({'editor': {'shows': 'palette'}}, timeout=10), {'editor_keys': ['Backspace']},
           {'editor_type': 'style'}, {'pause': 900},
           {'editor_keys': ['Enter']}, wait({'editor': {'contains': 'max-width'}}, timeout=10), {'pause': 1200},
           wait({'all': [{'menubar': 'Selection'}, {'not': {'menubar': 'Transfers'}}]}, timeout=5),
           cap('Files or the editor', 'The switch in the toolbar goes back and forth, as F10 does; the panes stay as you left them'),
           hl('toolbar.mode', hold=1600), {'click': 'toolbar.mode'}, wait({'editor': {'running': False}}, timeout=10),
           wait({'cursor': {'side': 'left', 'name': 'index.html'}}), {'pause': 1400},
           {'click': 'toolbar.mode'}, wait({'editor': {'running': True}}, timeout=10),
           wait({'editor': {'window': 'main'}}, timeout=5), {'pause': 1200},
           {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10), {'uncaption': True}])

E['editor_ssh'] = dict(
    title='Edit files on a server', order=22, duration=55, chapter='editor', needs={'editor': True},
    summary='Open a file of an SSH tab in the editor; Fresh works on the server and saves there.',
    covers={'anchors': ['editor.status']},
    steps=[tabs('{home}', '{home}/projects'), {'chapter': 'Editor'},
           cap('Edit on a server', 'Files in an SSH tab open in the editor too'),
           keys('@connect_ssh'), wait({'sheet': 'ssh'}), wait({'text_focus': True}), {'type': 'demo-server'}, keys('Tab'),
           keys('Cmd+A'), {'type': '{server}'}, {'pause': 400}, {'click': 'sheet.ssh.connect'}, wait({'sheet': None}, timeout=25),
           wait({'rows': {'side': 'left', 'contains': 'index.html'}}, timeout=25),
           cursor('left', 'index.html'), keys('@open_in_editor'), wait({'editor': {'contains': 'Coming soon'}}, timeout=30),
           wait({'editor': {'window': 'main'}}, timeout=5),
           cap('Fresh works on the server', 'Saving, searching and language servers run there; the status bar names it'),
           hl('editor.status', hold=2200), {'pause': 1600},
           {'editor_keys': ['Down', 'Down', 'End']}, {'editor_type': ' (draft)'}, {'pause': 500},
           cap('Save on the server', '\u2318S writes the file on the server, over the same connection'),
           {'editor_keys': ['Cmd+S']}, wait({'file': {'path': '{server}/index.html', 'contains': '(draft)'}}, timeout=15),
           {'pause': 1400}, {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10), {'uncaption': True}])

E['editor_multicursor'] = dict(
    title='Multiple cursors', order=23, duration=60, chapter='editor', needs={'editor': True},
    summary='Paste photo paths into code, then edit every line at once with multiple cursors.',
    covers={'anchors': ['editor.text']},
    steps=[tabs('{home}/camera', '{home}/projects/website'), {'chapter': 'Editor'},
           cap('Copy the photo paths', 'Select the photos and Copy Paths'), *glob('*.jpg'), keys('@paths_to_clipboard'),
           wait({'hud': '8 paths copied'}),
           cap('Open the code', 'app.js builds the photo grid'), {'focus': 'right'}, cursor('right', 'app.js'),
           keys('@open_in_editor'), wait({'editor': {'contains': 'Builds the photo grid'}}, timeout=25),
           wait({'editor': {'window': 'main'}}, timeout=5),
           cap('Paste them as an array'), {'editor_keys': ['Down', 'Down', 'Down']}, {'editor_type': 'const photos = ['},
           {'editor_keys': ['Enter', 'Ctrl+V']}, wait({'editor': {'contains': 'street-musicians\\.jpg'}}),
           {'editor_keys': ['Enter']}, {'editor_type': '];'},
           cap('Select the common prefix with the mouse'), {'drag': {'from': 'editor.text[{home}/camera/]', 'to': 'editor.text[{home}/camera/]'}},
           cap('Every line at once', 'Ctrl+D adds a cursor at the next match'),
           {'editor_keys': ['Ctrl+D'] * 7, 'gap': 280}, {'editor_keys': ['Backspace']},
           cap('End and Home move every cursor', 'Quote each name, whatever its length'),
           {'editor_keys': ['End']}, {'editor_type': '",'}, {'editor_keys': ['Home']}, {'editor_type': '"'},
           {'editor_keys': ['Home', 'Tab', 'Esc']}, wait({'editor': {'contains': '"lighthouse\\.jpg",'}}), {'pause': 1500},
           {'editor_keys': ['Ctrl+S']}, {'pause': 600}, {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10),
           {'uncaption': True}])

E['editor_restart'] = dict(
    title='Restart the editor', order=24, duration=35, chapter='editor', needs={'editor': True},
    summary='After upgrading Fresh, restart its backend; unsaved text survives.',
    covers={'commands': ['restart_editor_backend'], 'anchors': ['sheet.restart.confirm']},
    steps=[tabs('{home}/projects/notes', '{home}'), {'chapter': 'Editor'},
           cursor('left', 'ideas.md'), keys('@open_in_editor'), wait({'editor': {'contains': 'Ideas'}}, timeout=25),
           wait({'editor': {'window': 'main'}}, timeout=5),
           {'editor_keys': ['End']}, {'editor_type': ' (unsaved)'}, {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10),
           cap('Restart the backend', 'A running editor keeps the old Fresh until it restarts'),
           keys('@restart_editor_backend'), wait({'sheet': 'restart'}), {'click': 'sheet.restart.confirm'},
           wait({'editor': {'running': True}}, timeout=30), wait({'editor': {'contains': 'unsaved'}}, timeout=20),
           cap('Your text is still there', 'Fresh saved its recovery data before stopping'), {'pause': 1800},
           {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10), {'uncaption': True}])

E['editor_terminal'] = dict(
    title='The editor as a terminal', order=25, duration=45, chapter='editor', needs={'editor': True},
    summary="Settings \u203a Editor can show Fresh's own terminal interface in place of the native editor.",
    covers={'anchors': ['settings.editor.terminal']},
    steps=[tabs('{home}/projects/notes', '{home}'), {'chapter': 'Editor'},
           cap("Fresh's own look", 'Settings \u203a Editor \u203a Show the editor as a terminal runs its terminal interface instead'),
           {'open_window': 'settings', 'note': 'editor'}, wait({'window': 'settings'}), hl('settings.editor.terminal', hold=2000),
           {'set_preference': {'terminal_editor': True}}, {'pause': 1200}, {'close_window': 'settings'},
           cursor('left', 'ideas.md'), keys('@open_in_editor'), wait({'editor': {'contains': 'Ideas'}}, timeout=25),
           wait({'editor': {'window': 'main'}}, timeout=5),
           cap('Same place, same Fresh', "It takes the panes' place too, with the same tabs and unsaved text"), {'pause': 1500},
           cap('Its own keys', "Typing, F-keys and Control keys go to Fresh, ahead of File Commander's menus"),
           {'editor_keys': ['End']}, {'type': ' (typed)'}, wait({'editor': {'contains': '\\(typed\\)'}}, timeout=10), {'pause': 900},
           cap('F10 comes back', "Fresh's own switch key detaches it, and the panes return"),
           keys('F10'), wait({'editor': {'running': False}}, timeout=10),
           wait({'cursor': {'side': 'left', 'name': 'ideas.md'}}), {'set_preference': {'terminal_editor': False}},
           {'pause': 600}, {'uncaption': True}])

E['editor_compose'] = dict(
    title='Markdown Compose', order=26, duration=65, chapter='editor', needs={'editor': True},
    summary='Read and edit Markdown with proportional text, larger headings, images and tables, using the available pane width.',
    steps=[tabs('{home}/projects/notes', '{home}/camera'), {'chapter': 'Editor'},
           cap('Start with Markdown', 'One file can be read as source or edited as a composed page'),
           cursor('left', 'compose.md'), keys('@open_in_editor'), wait({'editor': {'running': True}}, timeout=25),
           wait({'editor': {'contains': 'Field Notes'}}, timeout=25),
           # Markdown opens composed (the default since Fresh 000cfa4ce).
           wait({'editor': {'compose': True}}, timeout=25),
           cap('Room for the page', 'Markdown opens composed: proportional text and larger headings use the available pane width'), {'pause': 1800},
           cap('Edit in place', 'Typing changes the Markdown document while the composed view stays visible'),
           {'editor_keys': ['End']}, {'editor_type': ' — draft'}, wait({'editor': {'contains': 'draft'}}, timeout=15),
           cap('Follow a link', '⌘-click a link: a web page opens in your browser, a Markdown file in the editor'),
           {'click': 'editor.link[text=the project page]'}, wait({'hud': 'example.com/field-notes'}, timeout=10), {'pause': 900},
           {'click': 'editor.link[text=my ideas]'}, wait({'editor': {'contains': 'Print the harbour photos'}}, timeout=15), {'pause': 1200},
           {'editor_keys': ['Cmd+Shift+P']}, wait({'editor': {'shows': 'palette'}}, timeout=10),
           {'editor_type': 'close tab'}, {'pause': 500}, {'editor_keys': ['Enter']},
           wait({'editor': {'contains': 'room to breathe'}}, timeout=15), wait({'editor': {'compose': True}}, timeout=15),
           cap('Or a heading on this page', 'A link to #the-next-small-steps moves the caret to that heading'),
           {'click': 'editor.link[text=the next small steps]'}, {'pause': 1500},
           cap('Images and tables', 'Images and measured table cells are part of the document flow'),
           {'editor_keys': ['PageDown']}, {'pause': 2000},
           cap('The source', 'The editor palette has Markdown: Toggle Compose/Preview, for this view'),
           {'editor_keys': ['Cmd+Shift+P']}, wait({'editor': {'shows': 'palette'}}, timeout=10),
           {'editor_type': 'toggle compose'}, {'pause': 500}, {'editor_keys': ['Enter']},
           wait({'editor': {'compose': False}}, timeout=25), wait({'editor': {'contains': r'\*\*clear ideas\*\*'}}, timeout=15), {'pause': 1500},
           cap('Back to the files', 'The editor keeps this document and its unsaved changes'),
           {'editor_keys': ['F10']}, wait({'editor': {'running': False}}, timeout=10), {'uncaption': True}])

E['palette_keys'] = dict(
    title='Commands and keys', order=27, duration=55, chapter='yours',
    summary='Find any command in the palette, rebind its key, and pick a key preset.',
    covers={'commands': ['command_palette'], 'anchors': ['palette.field']},
    steps=[tabs('{home}', '{home}/camera'), {'chapter': 'Make It Yours'},
           cap('Every command, one search away', 'The command palette finds commands by any part of their name'),
           keys('@command_palette'), wait({'palette': 'commands'}), wait({'text_focus': True}), {'type': 'ssh'},
           wait({'anchor': 'palette.row[command=connect_ssh]'}), hl('palette.row[command=connect_ssh]', hold=1800),
           cap('Change its key', 'Select a command, press ⌃K, then the new key'), keys('Ctrl+K'), {'pause': 700},
           keys('Ctrl+Opt+S'), wait({'hud': 'Connect to Server'}), {'unhighlight': True}, keys('Esc'), wait({'palette': None}),
           cap('The new key works'), keys('Ctrl+Opt+S'), wait({'sheet': 'ssh'}), {'pause': 900}, keys('Esc'), wait({'sheet': None}),
           cap('Two presets', 'Commander keeps the terminal keys; Mac uses Finder’s shortcuts. Settings › Keys lists every key'),
           {'open_window': 'settings', 'note': 'keys'}, {'pause': 2600}, {'close_window': 'settings'}, {'uncaption': True}])

E['themes'] = dict(
    title='Themes, colors and fonts', order=28, duration=60, chapter='yours', needs={'settings': True},
    summary='Light and dark, colors for both, and a font and size for every element.',
    covers={'commands': ['edit_theme_colors'], 'anchors': ['settings.appearance.preview', 'settings.appearance.font.bigger']},
    steps=[tabs('{home}/camera', '{home}/music'), {'chapter': 'Make It Yours'},
           cap('Light or dark', 'Follow the system, or choose one in Settings › General'),
           {'set_preference': {'appearance': 'dark'}, 'hold': 1800}, {'set_preference': {'appearance': 'light'}, 'hold': 1500},
           {'set_preference': {'appearance': 'system'}},
           cap('The theme editor', 'Every element has a color for light and for dark, and a font and size'),
           keys('@edit_theme_colors'), wait({'window': 'settings'}), {'pause': 800},
           {'click': 'settings.appearance.element[listing.name#font]'},
           cap('Bigger names in the list', 'Changes show at once, in the preview and in the window'),
           {'remember': {'font_size': 'listing.name'}},
           {'click': 'settings.appearance.font.bigger'}, {'click': 'settings.appearance.font.bigger'},
           {'click': 'settings.appearance.font.bigger'}, wait({'font_size': {'element': 'listing.name', 'increased_by': 3}}),
           hl('settings.appearance.preview', hold=2200), {'unhighlight': True},
           cap('Colors', 'Pick a color for light and dark, or a system color that follows your accent color'),
           {'click': 'settings.appearance.element[listing.directory]'}, hl('settings.appearance.color.light', 'settings.appearance.color.dark', hold=2400),
           cap('Save, revert or reset', 'Save keeps it as your own theme; Revert drops the edits'),
           {'click': 'settings.appearance.revert'}, {'pause': 900}, {'close_window': 'settings'}, {'unhighlight': True},
           {'uncaption': True}])

E['scripting'] = dict(
    title='Lua scripts', order=29, duration=40, chapter='yours', needs={'idle_queue': True},
    summary="Automate File Commander with Lua: a script copies the camera's photos.",
    covers={'commands': ['run_script']},
    steps=[tabs('{home}/projects/tools', '{home}/backup'), {'chapter': 'Make It Yours'},
           cap('Scripts drive File Commander', 'A Lua script runs commands, presses keys and waits for jobs'),
           cursor('left', 'copy-jpg.lua'), {'pause': 1200},
           cap('Run Lua Script', 'Runs it with fc run, in a terminal window. This one copies every photo to the backup'),
           {'run_script': '{home}/projects/tools/copy-jpg.lua'}, wait({'window': 'script'}),
           wait({'file': {'exists': '{home}/backup/street-musicians.jpg'}}, timeout=60), {'pause': 2000},
           {'close_window': 'script'}, {'front': True},
           cap('The scripting guide', 'doc/scripting.md describes the API, events and the state table', hold=2400),
           {'uncaption': True}])

E['workspace_restore'] = dict(
    title='Quit and come back', order=30, duration=40, chapter='recovery', needs={'restart': True},
    summary='Tabs, folders, selections and filters come back after a quit.',
    covers={'anchors': ['pane.left.tabs']},
    steps=[tabs('{home}/camera', '{home}/music'), {'chapter': 'Recovery'},
           cap('Leave it as it is', 'Select some photos and filter the list'), *glob('*.jpg'), {'type': 'or'},
           wait({'filter': {'side': 'left', 'is': 'or'}}),
           cap('Quit and open again', 'File Commander saves where you are every half second'), {'relaunch': True},
           cap('Everything is back', 'Tabs, folders, selections, filters, sort order and the layout'),
           wait({'path': {'side': 'left', 'ends_with': '/camera'}}, timeout=20), wait({'filter': {'side': 'left', 'is': 'or'}}),
           hl('pane.left.tabs', 'pane.left.filter', 'pane.left.status', hold=2600), {'unhighlight': True},
           keys(*['Backspace'] * 2, gap=120), keys('@clear_selection'), {'uncaption': True}])

E['crash_recovery'] = dict(
    title='Crash recovery', order=31, duration=75, chapter='recovery', needs={'crash': True, 'idle_queue': True},
    summary='A real crash in the middle of a copy: what comes back, and how the copy continues.',
    covers={'commands': ['simulate_crash'], 'anchors': ['activity.recovery', 'activity.resume']},
    steps=[tabs('{home}/music', '{home}/backup'), {'chapter': 'Recovery'}, {'set_transfer_speed': '3 MiB'},
           cap('A long copy', 'Every copy is journaled on disk before it starts'),
           cursor('left', 'Night Drive'), keys('@copy'), *copy_sheet('music'),
           wait({'job': {'name': 'music', 'state': 'running', 'progress_at_least': 0.3}}, timeout=60),
           cap('Now File Commander is killed', 'SIGKILL: no warning, no chance to save'), {'crash': 'Kill File Commander'},
           cap('Back where you were', 'The tabs came back, and the copy is waiting, paused'),
           keys('@toggle_job_list'), wait({'window': 'activity'}), wait({'job': {'name': 'paused', 'state': 'paused'}}, timeout=10),
           hl('activity.list', hold=2000), {'unhighlight': True},
           cap('Resume checks first', 'FC makes sure the files didn’t change, then continues file by file'),
           {'click': 'activity.resume'}, wait({'running_job': True}, timeout=10),
           wait({'running_job': False}, timeout=90), {'close_window': 'activity'},
           {'expect': {'file': {'exists': '{home}/backup/Night Drive/04 Slow Lights.flac'}}},
           cap('Nothing was lost', 'Finished files were kept; the interrupted one was copied again', hold=2400),
           {'uncaption': True}])


E['git_view'] = dict(
    title='Three faces of one window', order=32, duration=45, chapter='git', needs={'git': True},
    summary='Files, the editor and Git share one window; Git shows the repository of the focused folder.',
    covers={'anchors': ['toolbar.mode', 'git.tabs', 'git.history'], 'commands': ['show_git']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           cap('Three faces of one window', 'Files, the editor and Git: the switch in the toolbar shows one at a time'),
           hl('toolbar.mode', hold=1600),
           cap('The repository you are in', 'Show Git opens the repository of the focused folder'),
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'branch': 'main'}}, timeout=20),
           hl('git.history', hold=2000),
           cap('One tab per repository', 'Repositories stay open in tabs, as folders do in a pane'),
           hl('git.tabs', hold=1800),
           cap('And back again', 'The same key returns to the files, exactly as you left them'),
           keys('@show_git'), wait({'git': {'mode': False}}, timeout=5), wait({'path': {'side': 'left', 'ends_with': 'field-guide'}}),
           {'pause': 900},
           cap('Or click', 'The switch goes to any of the three'),
           {'click': 'toolbar.mode.git'}, wait({'git': {'mode': True, 'repo': 'field-guide'}}, timeout=10), {'pause': 1200},
           {'click': 'toolbar.mode.files'}, wait({'git': {'mode': False}}, timeout=5), {'uncaption': True}])


E['git_history'] = dict(
    title='Reading history', order=33, duration=60, chapter='git', needs={'git': True},
    summary='The history with its graph, a commit page with its files and diffs, and moving around by keyboard.',
    covers={'anchors': ['git.history', 'git.refs', 'git.commit.header', 'git.status.log'],
            'commands': ['git_diff_style', 'git_pin', 'git_unfold_merges', 'git_back', 'git_forward', 'git_go_head', 'git_go_working_tree', 'git_go_parent', 'git_go_child', 'git_go_second_parent',
                         'git_go_reference', 'git_go_commit', 'git_focus_references', 'git_focus_history', 'git_focus_detail',
                         'git_filter_references', 'git_unfold_all', 'git_fold_all', 'git_toggle_whitespace', 'git_toggle_unimportant', 'git_toggle_wrap', 'git_more_context',
                         'git_less_context', 'git_whole_file', 'git_current_branch_only', 'git_first_parents_only', 'git_show_all_refs',
                         'git_command_log', 'git_copy_hash']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide'}}, timeout=20),
           cap('Every commit, with its graph', 'Branches are lanes; labels name the branches and tags on a commit'),
           hl('git.history', hold=2000),
           cap('Branches, remotes and tags', 'Click one to go to its commit'),
           hl('git.refs', hold=1500), {'click': 'git.ref[name=feature/maps]'}, wait({'git': {'page': 'commit'}}, timeout=10),
           cap('A commit, file by file', 'Its message and author, then its files with their diffs'),
           wait({'anchor': 'git.commit.header'}, timeout=10), hl('git.commit.header', hold=1800),
           cap('Move along the graph', 'Go to the parent, and back again'),
           keys('@git_go_parent'), {'pause': 900}, keys('@git_back'), {'pause': 900}, keys('@git_forward'), {'pause': 700},
           cap('The checked-out commit and the working tree', 'Go to HEAD; Go to Working Tree shows what is not committed yet'),
           keys('@git_go_head'), wait({'git': {'page': 'commit'}}), {'pause': 900},
           keys('@git_go_working_tree'), wait({'git': {'selected': 'changes'}}), {'pause': 900},
           cap('What File Commander ran', 'Every git command, with its output, in the command log'),
           keys('@git_command_log'), wait({'anchor': 'git.log'}, timeout=5), {'pause': 1500}, keys('@git_command_log'),
           {'pause': 500}, cap('Reading diffs', 'Unified or side by side, and Pin keeps a file\'s diff as a page of its own, in a tab over this area'),
           {'pause': 1500},
           cap('What changed inside a line', 'The changed characters are marked, and the text has the colors of the Editor\'s theme'),
           {'pause': 1500},
           cap('Unimportant differences', 'Settings › Git › Diff Rules say what doesn\'t matter; Ignore Unimportant Differences hides it'),
           keys('@git_toggle_unimportant'), {'pause': 1200}, keys('@git_toggle_unimportant'), {'pause': 600},
           cap('Folded merges', 'A merge shows as one row; → unfolds the branch it brought in, and View › Unfold All Merges keeps them open'),
           {'pause': 1800}, {'uncaption': True}])

E['git_commit'] = dict(
    title='Staging and committing', order=34, duration=60, chapter='git', needs={'git': True, 'git_changes': True},
    summary='The Changes page: unfold a file to read its diff, stage it, write the message and commit.',
    covers={'anchors': ['git.changes', 'git.composer', 'git.commit.button'],
            'commands': ['git_stage_toggle', 'git_discard', 'git_amend', 'git_commit_no_hooks', 'git_amend_no_hooks', 'git_stage_changed',
                         'git_earlier_messages', 'git_wrap_paragraph', 'git_commit_options', 'git_stage_pattern', 'git_unstage_pattern']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'changed': 2, 'untracked': 1}}, timeout=20),
           keys('@git_go_working_tree'), wait({'git': {'selected': 'changes'}}),
           cap('What is not committed yet', 'The message box, then the working directory, untracked and staged files'),
           hl('git.changes', hold=1800),
           cap('Unfold a file to read its diff', 'Its changes appear right under its row'),
           {'click': 'git.file[path=guide/harbour.md]'}, wait({'git': {'unfolded': 'guide/harbour.md'}}), {'pause': 1500},
           cap('Stage what belongs in the commit', 'Stage moves the file to Staged Files'),
           {'click': 'git.file.stage[path=guide/harbour.md]'}, wait({'git': {'staged': 1, 'changed': 1}}, timeout=10), {'pause': 900},
           cap('Write the message', 'The first line is the subject; guides show where to keep it short'),
           keys('@git_focus_message'), wait({'text_focus': True}, timeout=5), {'type': 'Add the lunch stop at the market'}, {'pause': 600},
           cap('Commit', 'The button commits the staged file; Amend and the forms without hooks are under its arrow'),
           hl('git.commit.button', hold=1400), keys('@git_commit'),
           wait({'git': {'staged': 0, 'changed': 1, 'head_subject': 'Add the lunch stop at the market'}}, timeout=20), {'pause': 900},
           cap('Everything at once', 'Stage Everything, and Unstage Everything again'),
           keys('@git_stage_all'), wait({'git': {'staged': 2, 'changed': 0, 'untracked': 0}}, timeout=10), {'pause': 700},
           keys('@git_unstage_all'), wait({'git': {'staged': 0}}, timeout=10), {'pause': 700}, cap('More ways', 'Stage by Pattern (+) and Unstage by Pattern (−), Commit with Options for signing, sign-off or another author, Edit Staged Version on a staged file'),
           {'pause': 2000}, {'uncaption': True}])


E['git_branches'] = dict(
    title='Branches', order=35, duration=60, chapter='git', needs={'git': True},
    summary='Create a branch, check out another, and merge one into the current branch; every sheet shows its git command.',
    covers={'anchors': ['toolbar.git.branch', 'git.sheet.command'],
            'commands': ['git_rename_branch', 'git_delete_branch', 'git_set_upstream', 'git_unset_upstream', 'git_new_tag']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'branch': 'main'}}, timeout=20),
           cap('A new branch', 'It starts at the selected commit, or at HEAD; the sheet shows the git command it will run'),
           keys('@git_new_branch'), wait({'sheet': 'git-new-branch'}), wait({'text_focus': True}, timeout=5),
           {'type': 'photos'}, hl('git.sheet.command', hold=1600), {'click': 'git.sheet.ok'},
           wait({'git': {'branch': 'photos'}}, timeout=15), {'pause': 900},
           cap('Check out another branch', 'Pick it by name; the branch button in the toolbar does the same'),
           hl('toolbar.git.branch', hold=1200),
           keys('@git_checkout'), wait({'sheet': 'git-pick-checkout'}), wait({'text_focus': True}, timeout=5), {'type': 'main'},
           keys('Enter'), wait({'git': {'branch': 'main'}}, timeout=15), {'pause': 900},
           cap('Merge a branch into the current one', 'Fast-forward when possible, or always a merge commit; the sheet says which'),
           keys('@git_merge'), wait({'sheet': 'git-pick-merge'}), wait({'text_focus': True}, timeout=5), {'type': 'feature/maps'},
           keys('Enter'), wait({'sheet': 'git-merge'}, timeout=5), {'pause': 1200}, {'click': 'git.sheet.ok'},
           wait({'git': {'head_subject': 'Merge feature/maps into main'}}, timeout=20), {'pause': 1200}, {'uncaption': True}])

E['git_sync'] = dict(
    title='Fetch, pull and push', order=36, duration=45, chapter='git', needs={'git': True},
    summary='Send your commits to the remote and bring others in; progress shows below, with Cancel.',
    covers={'anchors': ['toolbar.git.push', 'toolbar.git.fetch', 'toolbar.git.pull', 'git.status'],
            'commands': ['git_fetch_options', 'git_pull_options', 'git_push_options', 'git_add_remote', 'git_clone', 'git_create', 'git_open',
                         'git_cancel']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'ahead': 1}}, timeout=20),
           cap('One commit the remote doesn\'t have', 'Push sends it; the toolbar counts what there is to send and to receive'),
           hl('toolbar.git.push', hold=1600), keys('@git_push'), wait({'git': {'ahead': 0}}, timeout=30), {'pause': 900},
           cap('Fetch and pull', 'Fetch reads what is new on every remote; Pull brings it into the current branch'),
           keys('@git_fetch'), {'pause': 1500}, keys('@git_pull'), {'pause': 1500}, wait({'git': {'behind': 0}}, timeout=20),
           hl('git.status', hold=1400), {'uncaption': True}])


E['git_stash'] = dict(
    title='Putting work aside', order=37, duration=35, chapter='git', needs={'git': True, 'git_changes': True},
    summary='Stash uncommitted changes to get a clean working tree, and pop them back when you return.',
    covers={'anchors': ['git.refs'], 'commands': ['git_stash_options', 'git_clear_stashes']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'changed': 2, 'untracked': 1}}, timeout=20),
           cap('Put the work aside', 'Stash takes every change, untracked files too, and leaves the working tree clean'),
           keys('@git_stash'), wait({'git': {'clean': True, 'stash_count': 1}}, timeout=15), {'pause': 900},
           cap('It waits in the References panel', 'Select it to see its changes; its menu applies, pops or drops it'),
           hl('git.refs', hold=1600),
           cap('And back again', 'Pop applies the newest stash and removes it'),
           keys('@git_pop_stash'), wait({'git': {'changed': 2, 'untracked': 1, 'stash_count': 0}}, timeout=15), {'pause': 900},
           {'uncaption': True}])


E['git_conflict'] = dict(
    title='Resolving a conflict', order=38, duration=50, chapter='git', needs={'git': True, 'git_conflict': True},
    summary='A merge stopped on a conflict: take one side in the merge editor, save, and commit the merge.',
    covers={'anchors': ['git.banner.operation', 'git.merge'], 'commands': ['git_skip', 'git_abort']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'operation': 'merge', 'conflicts': 1}}, timeout=20),
           keys('@git_go_working_tree'), wait({'git': {'selected': 'changes'}}),
           cap('A merge stopped', 'Both branches changed the same line; the banner says what is going on'),
           hl('git.banner.operation', hold=1800),
           cap('The merge editor', 'Each conflict with both sides; take one, both, or write the result. What merged by itself is shown too, to overrule'),
           {'click': 'git.file.resolve[path=guide/cliffs.md]'}, wait({'anchor': 'git.merge'}, timeout=10), {'pause': 1200},
           {'click': 'git.merge.take_theirs[2]'}, {'pause': 900},
           cap('Save and stage', 'The file is written and marked resolved'),
           {'click': 'git.merge.save'}, wait({'git': {'conflicts': 0}}, timeout=15), {'pause': 900},
           cap('Commit the merge', 'The message git prepared is in the box; the button finishes the merge'),
           keys('@git_continue'), wait({'git': {'operation': '', 'head_subject': "Merge branch 'feature/fort'"}}, timeout=20),
           {'pause': 900}, {'uncaption': True}])

E['git_rewrite'] = dict(
    title='Fixing up commits', order=39, duration=55, chapter='git', needs={'git': True, 'git_local_commits': True},
    summary='Squash a commit into its parent, edit messages, move, drop, revert, cherry-pick and reset.',
    covers={'anchors': ['git.history'],
            'commands': ['git_edit_message', 'git_edit_contents', 'git_squash_selected', 'git_fixup_selected', 'git_drop', 'git_move_up',
                         'git_move_down', 'git_revert', 'git_cherry_pick', 'git_reset', 'git_undo', 'git_redo', 'git_recent_actions']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'head_subject': 'Say which month'}}, timeout=20),
           keys('@git_go_head'), wait({'git': {'page': 'commit'}}),
           cap('Squash into its parent', 'The two commits become one; the messages are joined for you to edit'),
           keys('@git_squash_parent'), wait({'sheet': 'git-squash-parent'}, timeout=10), {'pause': 1500}, {'click': 'git.sheet.save'},
           wait({'git': {'head_subject': 'Note the tide times'}}, timeout=20), {'pause': 900},
           cap('Undo', 'Every action can be undone: the two commits are back'),
           keys('@git_undo'), wait({'git': {'head_subject': 'Say which month'}}, timeout=20), {'pause': 900},
           cap('Redo', 'And done again'),
           keys('@git_redo'), wait({'git': {'head_subject': 'Note the tide times'}}, timeout=20), {'pause': 900},
           cap('Recent Actions', 'What was done here, with Undo back to any point'),
           keys('@git_recent_actions'), wait({'anchor': 'git.recent_actions'}, timeout=10), {'pause': 1800},
           keys('@git_command_log'), {'pause': 500},
           cap('And more', 'The commit menu edits messages and contents, moves and drops commits, reverts, cherry-picks and resets'),
           hl('git.history', hold=1800), {'uncaption': True}])


E['git_planner'] = dict(
    title='Planning a rebase', order=40, duration=35, chapter='git', needs={'git': True, 'git_local_commits': True},
    summary='Rebase onto another branch, or plan one: reorder, reword, edit, squash, fix up, drop and pause, then Start.',
    covers={'anchors': ['git.planner'], 'commands': ['git_rebase_interactive', 'git_rebase']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'head_subject': 'Say which month'}}, timeout=20),
           keys('@git_go_head'), wait({'git': {'page': 'commit'}}),
           cap('The rebase planner', 'The commits not pushed yet, oldest at the top; each row says what becomes of it'),
           keys('@git_rebase_interactive'), wait({'sheet': 'git-planner'}, timeout=10), wait({'anchor': 'git.planner'}, timeout=15),
           {'pause': 1500},
           cap('Squash', 'The newer commit joins the older one; their messages are joined for editing'),
           {'click': 'git.planner.squash[2]'}, {'pause': 1500},
           {'click': 'git.sheet.ok'}, wait({'git': {'head_subject': 'Note the tide times'}}, timeout=20), {'pause': 900},
           cap('Rebase onto a branch', 'Branch › Rebase… previews what is replayed and what is skipped, and can open the planner on the same range'),
           {'pause': 2000}, {'uncaption': True}])


E['git_search'] = dict(
    title='Searching history', order=41, duration=45, chapter='git', needs={'git': True},
    summary='Narrow the History list with words and fields: author:, path:, file:, text:, after: and more; Esc brings the graph back.',
    covers={'anchors': ['git.search'], 'commands': ['git_search', 'git_save_query']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide'}}, timeout=20),
           cap('Search', 'A word finds the commits whose message has it'),
           keys('@git_search'), wait({'text_focus': True}), {'type': 'harbour'}, wait({'git': {'search_count': 1}}, timeout=15),
           hl('git.history', hold=1500),
           cap('File history', 'file: lists the commits that changed a file, through renames, each page showing just that file'),
           keys('Escape'), wait({'git': {'search_active': False}}), {'type': 'file:guide/harbour.md'}, wait({'git': {'search_count': 2}}, timeout=15),
           {'pause': 1500},
           cap('Added or removed text', 'text: finds the commit that brought a word in or took it out'),
           keys('Escape'), wait({'git': {'search_active': False}}), {'type': 'text:steep'}, wait({'git': {'search_count': 1}}, timeout=15),
           {'pause': 1500},
           cap('Combined', 'Terms side by side must all hold; or, not and parentheses combine them'),
           keys('Escape'), wait({'git': {'search_active': False}}), {'type': 'path:guide/ -author:nobody after:2026-10-03'},
           wait({'git': {'search_count': 3}}, timeout=15), {'pause': 1500},
           cap('Back to the graph', 'Esc clears the search; the selected commit stays selected'),
           keys('Escape'), wait({'git': {'search_active': False}}), {'pause': 900}, {'uncaption': True}])


E['git_blame'] = dict(
    title='Who changed this line', order=42, duration=35, chapter='git', needs={'git': True},
    summary='Blame shows, for every line of a file, the commit that last changed it; from there, the commit, the line\'s history, or blame before that change.',
    covers={'anchors': ['git.blame'], 'commands': ['git_blame', 'git_file_history']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide'}}, timeout=20),
           keys('@git_go_head'), wait({'git': {'page': 'commit'}}),
           cap('Blame', 'Each line with the commit that last changed it; the strip\'s color says how long ago'),
           {'click': 'git.file.blame[path=guide/cliffs.md]'}, wait({'anchor': 'git.blame'}, timeout=10),
           wait({'git': {'blame_lines': 5}}, timeout=15), hl('git.blame', hold=2200),
           cap('Dig deeper', 'A line\'s menu goes to its commit, its history, or blame before that change, past a reformatting'),
           {'pause': 2200}, {'uncaption': True}])


E['git_tree'] = dict(
    title='Every file of a commit', order=43, duration=35, chapter='git', needs={'git': True},
    summary='All Files shows the whole tree as of a commit: read a file as it was, save a copy, compare it with now, or restore it.',
    covers={'anchors': ['git.tree'], 'commands': ['git_tree_at_commit']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide'}}, timeout=20),
           keys('@git_go_head'), wait({'git': {'page': 'commit'}}),
           cap('All Files', 'The whole tree as of this commit; what the commit changed keeps its letter'),
           {'click': 'git.commit.all_files'}, wait({'anchor': 'git.tree'}, timeout=10),
           wait({'anchor': 'git.tree.row[path=guide]'}, timeout=10), {'click': 'git.tree.row[path=guide]'},
           wait({'anchor': 'git.tree.row[path=guide/harbour.md]'}, timeout=10), {'click': 'git.tree.row[path=guide/harbour.md]'},
           {'pause': 1800},
           cap('A file as it was', 'Its menu opens this version, saves a copy, compares it with the working tree or restores it'),
           hl('git.tree', hold=2000), {'uncaption': True}])


E['git_more'] = dict(
    title='Worktrees, patches and settings', order=44, duration=45, chapter='git', needs={'git': True},
    summary='Another branch checked out in its own folder; patches made and applied; submodules, LFS, your own commands, and the repository\'s settings.',
    covers={'anchors': ['git.refs'],
            'commands': ['git_new_worktree', 'git_prune_worktrees', 'git_add_submodule', 'git_update_submodules', 'git_create_patch', 'git_copy_patch',
                         'git_apply_patch', 'git_lfs_track', 'git_lfs_patterns', 'git_lfs_fetch', 'git_custom_commands', 'git_repo_settings']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide'}}, timeout=20),
           cap('A worktree', 'Another branch checked out in a folder of its own, beside the repository, sharing its history'),
           keys('@git_new_worktree'), wait({'sheet': 'git-new-worktree'}, timeout=10), wait({'text_focus': True}),
           {'type': 'tour'}, {'pause': 900}, {'click': 'git.sheet.ok'},
           wait({'anchor': 'git.worktree[name=field-guide-tour]'}, timeout=20), hl('git.refs', hold=1800),
           cap('Patches', 'Any commit, file or set of changes can be saved or copied as a patch; Apply Patch takes one from a file or the clipboard'),
           {'pause': 2200},
           cap('Repository Settings', 'Git\'s common settings, each with where its value comes from, for this repository or for you'),
           keys('@git_repo_settings'), wait({'sheet': 'git-repo-settings'}, timeout=10), {'pause': 2200},
           {'click': 'git.sheet.done'}, wait({'sheet': None}), {'uncaption': True}])


E['git_from_files'] = dict(
    title='Git from the file panes', order=45, duration=40, chapter='git', needs={'git': True},
    summary='Show in Git, File History and Blame on a file in a pane open the Git view on the right page; .patch files apply from there too.',
    covers={'anchors': ['git.blame'], 'commands': ['git_show_in_git', 'git_files_history', 'git_files_blame', 'git_files_apply_patch']},
    steps=[tabs('{home}/projects/field-guide/guide', '{home}/projects'), {'chapter': 'Git'},
           cap('File History from a pane', 'The commits that changed the file under the cursor'),
           {'cursor': {'side': 'left', 'name': 'harbour.md'}}, {'pause': 600},
           keys('@git_files_history'), wait({'git': {'mode': True, 'repo': 'field-guide', 'search_count': 2}}, timeout=20), {'pause': 1500},
           cap('Back, and Blame', 'The same key goes back to the panes; Blame shows who changed each line of the file'),
           keys('@show_git'), wait({'git': {'mode': False}}), {'cursor': {'side': 'left', 'name': 'cliffs.md'}}, {'pause': 500},
           keys('@git_files_blame'), wait({'git': {'mode': True, 'blame_lines': 5}}, timeout=20), hl('git.blame', hold=1800),
           cap('Show in Git', 'Opens the repository; on a .patch or .diff file, Apply as Patch in Git applies it'),
           keys('@show_git'), wait({'git': {'mode': False}}), {'pause': 900}, {'uncaption': True}])


E['git_workflow'] = dict(
    title='Branch workflows', order=46, duration=40, chapter='git', needs={'git': True},
    summary='Set up main and develop with prefixes for features, releases and hotfixes, then start and finish branches the way the scheme says.',
    covers={'anchors': ['git.refs'], 'commands': ['git_flow_setup', 'git_flow_start', 'git_flow_finish', 'git_flow_publish', 'git_flow_rebase']},
    steps=[tabs('{home}/projects/field-guide', '{home}/projects'), {'chapter': 'Git'},
           keys('@show_git'), wait({'git': {'mode': True, 'repo': 'field-guide', 'branch': 'main'}}, timeout=20),
           cap('Set up the workflow', 'main for releases, develop for work in progress, and a prefix for each kind of branch'),
           keys('@git_flow_setup'), wait({'sheet': 'git-workflow-setup'}, timeout=10), {'pause': 1500}, {'click': 'git.sheet.ok'}, wait({'sheet': None}),
           wait({'git': {'workflow': True}}, timeout=10),
           {'pause': 900},
           cap('Start a feature', 'It begins on develop, named with the feature prefix'),
           keys('@git_flow_start'), wait({'sheet': 'git-workflow-start'}, timeout=10), wait({'text_focus': True}), {'type': 'tides'},
           {'click': 'git.sheet.ok'}, wait({'git': {'branch': 'feature/tides'}}, timeout=20), {'pause': 900},
           cap('Finish it', 'Merged into develop and deleted; each step can be left out, and every command is shown first'),
           keys('@git_flow_finish'), wait({'sheet': 'git-workflow-finish'}, timeout=10), {'pause': 1800}, {'click': 'git.sheet.ok'},
           wait({'git': {'branch': 'develop'}}, timeout=20), hl('git.refs', hold=1500), {'uncaption': True}])


E['git_cli'] = dict(
    title='Git from a terminal', order=47, duration=40, chapter='git', needs={'git': True, 'git_mergetool': True},
    summary='fc git shows a repository, a file\'s history, a blame or a search; fc git mergetool makes File Commander git\'s merge tool.',
    covers={'anchors': ['git.merge'], 'commands': []},
    steps=[tabs('{home}/projects', '{home}/projects'), {'chapter': 'Git'},
           cap('fc git log', 'In a terminal, fc git log guide/harbour.md shows that file\'s history here'),
           {'fc_git': {'action': 'log', 'path': '{home}/projects/field-guide/guide/harbour.md', 'cwd': '{home}/projects/field-guide'}},
           wait({'git': {'mode': True, 'repo': 'field-guide', 'search_count': 2}}, timeout=20), {'pause': 1500},
           cap('fc git mergetool', 'With merge.tool set to fc, git mergetool opens each conflict in the merge editor and waits for Save'),
           {'fc_git': {'action': 'mergetool', 'base': '{home}/projects/field-guide/.merge/base.md', 'ours': '{home}/projects/field-guide/.merge/local.md',
                       'theirs': '{home}/projects/field-guide/.merge/remote.md', 'merged': '{home}/projects/field-guide/.merge/merged.md',
                       'result': '{home}/projects/field-guide/.merge/result', 'cwd': '{home}/projects/field-guide'}},
           wait({'anchor': 'git.merge'}, timeout=20), wait({'anchor': 'git.merge.take_theirs[1]'}, timeout=10), {'pause': 1200},
           {'click': 'git.merge.take_theirs[1]'}, {'pause': 900}, {'click': 'git.merge.save'},
           wait({'file': {'path': '{home}/projects/field-guide/.merge/merged.md', 'contains': 'eight in summer'}}, timeout=10),
           wait({'file': {'path': '{home}/projects/field-guide/.merge/result', 'contains': 'saved'}}, timeout=10),
           cap('Saved', 'git learns the file is merged; Settings › Git sets File Commander up as the merge tool'), {'pause': 1500}, {'uncaption': True}])


E['git_ssh'] = dict(
    title='A repository on a server', order=48, duration=30, chapter='git', needs={'git': True, 'git_ssh': True},
    summary='A folder on an SSH host opens in Git like a local one: git runs there through the pane\'s connection, and the view polls for changes.',
    covers={'anchors': ['git.history'], 'commands': []},
    steps=[tabs('{home}/projects', '{home}/projects'), {'chapter': 'Git'},
           cap('A repository on a server', 'Show Git on a pane that is on an SSH host runs git there, through the same connection'),
           {'fc_git': {'action': 'show', 'path': 'ssh://demo{home}/projects/field-guide', 'cwd': '{home}'}},
           wait({'git': {'mode': True, 'repo': 'field-guide', 'branch': 'main'}}, timeout=30),
           wait({'git': {'head_subject': 'Warn about the steep stretch'}}, timeout=30), hl('git.history', hold=2000),
           cap('The same view', 'History, staging, commits, branches and undo work as they do here; the view looks for changes every few seconds'),
           {'pause': 2200}, {'uncaption': True}])


E['git_editor'] = dict(
    title='Git from the Editor', order=49, duration=40, chapter='git', needs={'git': True, 'editor': True},
    summary='The Editor\'s Git menu shows blame, the history of the file or of the cursor\'s line, and the file\'s changes in the Git view.',
    covers={'anchors': ['git.history'], 'commands': ['git_editor_blame', 'git_editor_history', 'git_editor_line_history', 'git_editor_changes']},
    steps=[tabs('{home}/projects/field-guide/guide', '{home}/projects'), {'chapter': 'Git'},
           cap('Git from the Editor', 'A file opened from a pane in the Editor'),
           {'cursor': {'side': 'left', 'name': 'harbour.md'}}, keys('@open_in_editor'),
           wait({'editor': {'running': True}}, timeout=25), wait({'editor': {'contains': 'Harbour walk'}}, timeout=25),
           {'editor_keys': ['Down', 'Down']}, {'pause': 900},
           cap('History of This Line', 'The Git menu: the commits that changed the line the cursor is on'),
           keys('@git_editor_line_history'), wait({'git': {'mode': True, 'repo': 'field-guide', 'search_count': 2}}, timeout=25),
           hl('git.history', hold=1800),
           cap('Blame This File', 'And who changed each line, at the cursor\'s line'),
           keys('@git_editor_blame'), wait({'git': {'blame_lines': 3}}, timeout=25), {'pause': 1500}, {'uncaption': True}])


# The list keeps the cursor in view while an arrow key repeats, and at the ends: the header once hid row 0
# (ListingView.rowArea, scroll(toKeep:)). Once part of the Move around lesson, whose video it made long.
CHECKS = {}
CHECKS['navigate_scroll'] = dict(
    title='Check: the list keeps the cursor in view', order=901, duration=40, chapter='basics',
    summary='Repeats Down 40 times, jumps to the end and the start, and moves 30 rows down and up, checking the cursor stays visible.',
    steps=[tabs('{home}', '{home}/projects'),
           {'navigate': {'side': 'left', 'to': '{home}/projects/logs'}}, wait({'rows': {'side': 'left', 'count': 120}}),
           keys(*['Down'] * 40, gap=35), wait({'cursor_visible': {'side': 'left'}}),
           keys('End'), wait({'cursor': {'side': 'left', 'name': '2026-08-28.log'}}), wait({'cursor_visible': {'side': 'left'}}),
           keys('Home'), wait({'cursor': {'side': 'left', 'name': '2026-05-01.log'}}), wait({'cursor_visible': {'side': 'left'}}),
           keys(*['Down'] * 30, gap=35), keys(*['Up'] * 30, gap=35), wait({'cursor': {'side': 'left', 'name': '2026-05-01.log'}}),
           wait({'cursor_visible': {'side': 'left'}})])


def main():
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tools'))
    from tutorial_media.authoring import with_presentations, spoken
    OUT.mkdir(parents=True, exist_ok=True)
    for path in OUT.glob('*.json'):
        if path.name != 'chapters.json':
            path.unlink()
    for id, body in E.items():
        script = with_presentations({'id': id, **body}, narration=NARRATION,
                                    speech_transform=lambda text: spoken(re.sub(r'\bFC\b', 'File Commander', text)))
        (OUT / f'{id}.json').write_text(json.dumps(script, indent=2, ensure_ascii=False) + '\n')
    CHECKS_OUT.mkdir(parents=True, exist_ok=True)
    for path in CHECKS_OUT.glob('*.json'):
        path.unlink()
    for id, body in CHECKS.items():
        (CHECKS_OUT / f'{id}.json').write_text(json.dumps({'id': id, **body}, indent=2, ensure_ascii=False) + '\n')
    print(f'wrote {len(E)} explainers to {OUT} and {len(CHECKS)} checks to {CHECKS_OUT}')


if __name__ == '__main__':
    main()
