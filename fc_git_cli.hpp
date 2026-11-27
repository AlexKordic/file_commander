#pragma once

// `fc git …` (spec 17.7): asks the File Commander app to show the Git view on a repository, a file's
// history, a blame, a search, or to act as git's merge tool, which waits for the merge to be saved.

namespace fc_git_cli {

// Handles `fc git …`; returns the process's exit status.
int run(int argc, char** argv);

}  // namespace fc_git_cli
