#pragma once

// The undo list of a repository (spec 12.6): what File Commander did there, with
// where the references were before and after, kept in the profile under git/<id>/.

#include "git_actions.hpp"

#include <boost/filesystem/path.hpp>

#include <string>
#include <vector>

namespace fcgit {

// How undo treats an action, in UndoEntry::kind:
//   normal  references and HEAD go back; the working tree follows (reset --keep)
//   soft    a commit: the branch goes back and the changes stay staged (reset --soft)
//   mixed   a mixed reset: undone with reset --mixed
//   hard    a hard reset: reset --keep, then the snapshot's files
//   remote  changed a remote: listed, never undone
//   stash   stash push: undo pops it
//   pop     stash pop or stash branch: undo stores it again and takes its changes out
//   apply   stash apply: undo takes its changes out
//   discard, delete  only files: the snapshot brings them back

struct UndoBook {
  std::vector<UndoEntry> entries;  // Oldest first.
  size_t                 done = 0; // entries[0, done) are in effect; the rest were undone and can be redone.
  uint64_t               next = 1;

  // Adds an entry after an action; anything that was undone can no longer be redone.
  void add(UndoEntry entry, int days, int limit);
  const UndoEntry* undo_target() const { return done == 0 ? nullptr : &entries[done - 1]; }
  const UndoEntry* redo_target() const { return done >= entries.size() ? nullptr : &entries[done]; }
};

// git/<id>/ in the profile for a repository (id: a hash of its path).
boost::filesystem::path repo_profile_dir(const boost::filesystem::path& profile, const std::string& repo_path);
UndoBook load_undo(const boost::filesystem::path& file);
void     save_undo(const boost::filesystem::path& file, const UndoBook& book);

// Reverses a stash pop: the popped stash's changes leave the working tree and the index, and its untracked files go.
ActionResult unpop(GitContext& context, const RepoPaths& paths, uint64_t repo, const std::string& stash);
// Brings the stash list from where it is to `undo ? entry.before : entry.after`, with the working tree as the kind says.
ActionResult restore_stashes(GitContext& context, const RepoPaths& paths, uint64_t repo, const UndoEntry& entry, bool undo);
// Undoes (undo) or redoes an entry. Redoing a hard reset, a discard or a delete takes a new snapshot first; its id is in `value`.
ActionResult undo_entry(GitContext& context, const RepoPaths& paths, uint64_t repo, const UndoEntry& entry, bool undo);
// Removes files and folders inside the working tree (never the repository itself). Returns how many went.
int remove_inside(const std::string& work, const std::vector<std::string>& paths, std::string& error);

}  // namespace fcgit
