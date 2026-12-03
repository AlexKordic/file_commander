#pragma once

// One open repository (spec 20.3): its tables, each with a revision, kept
// current from git; a pool for reads and a queue for changing commands; the
// command log they share. All state lives on the main thread; workers run git
// and post their results back.

#include "git_actions.hpp"
#include "git_core.hpp"
#include "git_documents.hpp"
#include "git_history.hpp"

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

struct FileChangeFunnel;

namespace fcgit {

using Post = std::function<void(std::function<void()>)>;

double now_seconds();

// --- The command log (spec 18.2)
struct LogEntry {
  uint64_t    id = 0, repo = 0;
  std::string display, cwd, purpose;
  bool        changing = false, running = true, cancelled = false;
  double      started = 0, ms = 0;
  int         exit_code = -1;
  std::string out, err, error_kind;
};

class CommandLog {
 public:
  uint64_t              begin(LogEntry entry);
  void                  output(uint64_t id, std::string_view chunk, bool error);
  void                  end(uint64_t id, const ProcessResult& result, ErrorKind kind);
  std::vector<LogEntry> entries(uint64_t repo, bool reads) const;  // Newest first.
  std::optional<LogEntry> entry(uint64_t id) const;
  uint64_t              revision() const { return _revision.load(); }
  std::function<void()> on_change;  // Any thread.

 private:
  LogEntry*                find(uint64_t id);
  mutable std::mutex       _mutex;
  std::deque<LogEntry>     _changing, _reads;
  uint64_t                 _next = 1;
  std::atomic<uint64_t>    _revision{1};
};

// --- What every repository shares: the program, the environment, the log, the way back to the main thread.
struct GitContext {
  GitProgram            program;
  GitEnvironment        environment;
  CommandLog            log;
  Post                  post;          // Runs a closure on the main thread.
  std::function<void()> changed;       // Any thread: something the app shows changed.
};

// Runs one git command and records it in the log. Any thread.
ProcessResult run_git(GitContext& context, const GitCommand& command, uint64_t repo, const std::string& purpose, bool changing,
                      CancelToken* cancel = nullptr, const OutputSink& sink = {});

// --- A worker thread with a FIFO of tasks.
class WorkQueue {
 public:
  explicit WorkQueue(std::string name, int threads = 1);
  ~WorkQueue();
  void submit(std::function<void()> task);
  void stop();  // Drops what has not started; waits for running tasks.

 private:
  std::mutex                        _mutex;
  std::condition_variable           _wake;
  std::deque<std::function<void()>> _tasks;
  std::vector<std::thread>          _threads;
  bool                              _stopped = false;
};

// --- Repository discovery
struct RepoPaths {
  std::string work;          // Top of the working tree; empty for a bare repository.
  std::string git_dir, common_dir;
  bool        bare = false, shallow = false;
  std::string object_format, superproject;
};
struct DiscoverResult {
  std::optional<RepoPaths> paths;
  ErrorKind                kind = ErrorKind::None;
  std::string              error, owner;    // owner: who owns an untrusted repository.
  std::string              untrusted_path;  // The folder git named as not trusted.
};
// Blocking: runs git rev-parse in `folder`.
DiscoverResult discover_repository(GitContext& context, const std::string& folder);

// --- An operation that stopped half-way (spec 13.1)
struct Operation {
  enum class Kind { None, Merge, Rebase, CherryPick, Revert, ApplyMailbox, Bisect };
  Kind        kind = Kind::None;
  int         step = 0, total = 0;  // For a rebase.
  std::string head_name, onto;      // Rebase: the branch being rebased, and onto what.
  std::string message;              // The message Git prepared (MERGE_MSG), if any.
  std::string incoming;             // The commit being merged, applied or reverted (MERGE_HEAD, CHERRY_PICK_HEAD, the rebase's step).
  std::string stop;                 // Rebase: the command it stopped at (pick, edit, break, reword, squash, fixup, exec).
  std::vector<std::string> done, todo;  // Rebase: the steps done (the current last) and those to come, as git wrote them.
};
const char* operation_name(Operation::Kind kind);
// Reads the marker files of the Git directory (the only Git internals we read).
Operation read_operation(const RepoPaths& paths);
// The same for a repository on an SSH host too (one call there).
Operation read_operation(GitContext& context, const RepoPaths& paths, uint64_t repo);

// --- The tables
struct StatusTable {
  StatusBranch                        branch;
  std::vector<StatusEntry>            entries;
  std::map<std::string, NumstatEntry> staged_counts, unstaged_counts;  // By path.
  uint64_t                            revision = 0;
  bool                                loaded = false;
  std::string                         error;
};
struct RefsTable {
  std::vector<RefRecord> refs;
  std::string            head_ref;  // refs/heads/main, or empty when detached.
  std::string            head_oid;
  uint64_t               revision = 0;
  bool                   loaded = false;
};
struct StashTable {
  std::vector<StashRecord> stashes;
  uint64_t                 revision = 0;
};
struct ConfigTable {
  std::vector<ConfigEntry> entries;
  uint64_t                 revision = 0;
  bool                     loaded = false;
  // The value git would use (the last one), keys compared without case.
  const ConfigEntry* find(const std::string& key) const;
};

// How the History list is loaded (spec 5.4).
struct HistoryOptions {
  enum class Order { CommitDate, AuthorDate, Topological };
  Order                    order = Order::CommitDate;
  int64_t                  limit = 2000000;
  bool                     first_parent = false;
  bool                     current_only = false;  // Only what HEAD reaches.
  std::vector<std::string> hidden;                // Refs (or patterns) left out of the graph.
  // Folded merges (spec 5.3): a merge hides what came in through its other parents, except the merges in `unfolded`.
  bool                     fold_merges = false;
  std::set<std::string>    unfolded;
  bool                     operator==(const HistoryOptions&) const = default;
};

enum RefreshFlags : unsigned {
  RefreshStatus    = 1u << 0,
  RefreshRefs      = 1u << 1,
  RefreshStashes   = 1u << 2,
  RefreshOperation = 1u << 3,
  RefreshConfig    = 1u << 4,
  RefreshHistory   = 1u << 5,
  RefreshAll       = 0xffffu,
};

class Repository : public std::enable_shared_from_this<Repository> {
 public:
  Repository(uint64_t id, RepoPaths paths, std::shared_ptr<GitContext> context);
  ~Repository();
  void start();  // Starts watching and the first refresh (main thread).
  void stop();

  uint64_t           id() const { return _id; }
  const RepoPaths&   paths() const { return _paths; }
  std::string        name() const;
  uint64_t           revision() const { return _revision; }
  const StatusTable& status() const { return _status; }
  const RefsTable&   refs() const { return _refs; }
  const StashTable&  stashes() const { return _stashes; }
  const ConfigTable& config() const { return _config; }
  const Operation&   operation() const { return _operation; }
  bool               refreshing() const { return _refreshing; }
  double             last_status_ms() const { return _last_status_ms; }

  // Asks for a refresh of the given tables; coalesced (main thread).
  void refresh(unsigned flags);
  // A change seen by the watcher: path is absolute (any thread).
  void file_changed(const std::string& path);
  // Called by the service's scheduler on the main thread when a debounced refresh is due.
  void run_due_refresh();
  // A repository on an SSH host: schedules the next read of its state.
  void poll();
  bool refresh_due(std::chrono::steady_clock::time_point now) const;
  std::chrono::steady_clock::time_point due_at() const;

  // Runs a read on the read pool and posts `done` with the result to the main thread.
  void read(const GitCommand& command, const std::string& purpose, std::function<void(ProcessResult)> done);
  // Queues a changing command; `done` runs on the main thread. Everything it can affect is refreshed after.
  void change(GitCommand command, const std::string& purpose, std::function<void(ProcessResult)> done, unsigned refresh_after = RefreshAll);
  // Runs a changing action (several git commands) on the write queue; `done` runs on the main thread.
  using ActionSteps = std::function<ActionResult(GitContext&, const RepoPaths&, uint64_t)>;
  void action(const std::string& name, ActionSteps steps, std::function<void(ActionResult)> done, unsigned refresh_after = RefreshAll);
  // Runs a task on the read pool; `apply` runs on the main thread with the task's result.
  template <class T> void background(std::function<T()> work, std::function<void(T)> apply);

  GitContext& context() { return *_context; }
  bool        busy() const { return _changes_running > 0; }

  // --- History (spec 5)
  const HistoryTable&   history() const { return _history; }
  const HistoryOptions& history_options() const { return _history_options; }
  void                  set_history_options(HistoryOptions options);
  void                  reload_history();

  // --- Commits and diffs, loaded on request; the revision moves when one arrives.
  const CommitDetail* commit(const std::string& oid, int against_parent = 0) const;
  void                request_commit(const std::string& oid, int against_parent = 0);
  const DiffDocument* diff(const std::string& key) const;
  std::string         request_diff(const DiffRequest& request);  // Returns the key.
  uint64_t            diff_version(const std::string& key) const {
    auto at = _diff_versions.find(key);
    return at == _diff_versions.end() ? 0 : at->second;
  }
  void                set_diff_limits(DiffLimits limits) { _limits = limits; }
  // Tells the app something it shows changed (a document that arrived outside the tables).
  void                notify() { bump(); }

 private:
  struct Snapshot;
  void start_refresh();
  void apply(std::unique_ptr<Snapshot> snapshot, unsigned flags);
  void bump();

  uint64_t                          _id;
  RepoPaths                         _paths;
  std::shared_ptr<GitContext>       _context;
  WorkQueue                         _reads{"git-read", 2};
  WorkQueue                         _writes{"git-write", 1};
  std::unique_ptr<FileChangeFunnel> _watch_tree, _watch_git;
  uint64_t                          _revision = 1;
  StatusTable                       _status;
  RefsTable                         _refs;
  StashTable                        _stashes;
  ConfigTable                       _config;
  Operation                         _operation;
  unsigned                          _pending = 0;
  bool                              _refreshing = false;
  int                               _changes_running = 0;
  double                            _last_status_ms = 0;
  // Debounce (spec 4.3): start 150 ms after the last change, at the latest 1 s after the first.
  std::mutex                            _due_mutex;
  unsigned                              _due_flags = 0;
  std::chrono::steady_clock::time_point _due{}, _first_change{};
  std::shared_ptr<std::atomic<bool>>    _alive = std::make_shared<std::atomic<bool>>(true);
  // History
  HistoryTable                 _history;
  HistoryOptions               _history_options;
  WorkQueue                    _history_work{"git-history", 1};
  std::shared_ptr<CancelToken> _history_cancel;
  uint64_t                     _history_generation = 0;
  std::string                  _history_signature;  // The refs the loaded history was read from.
  // Commits and diffs
  std::map<std::string, CommitDetail> _commits;
  std::set<std::string>               _commits_pending;
  std::deque<std::string>             _commit_order;
  std::map<std::string, DiffDocument> _diffs;
  std::map<std::string, DiffRequest>  _diff_requests;
  std::set<std::string>               _diffs_pending;
  std::deque<std::string>             _diff_order;
  std::map<std::string, uint64_t>     _diff_versions;
  uint64_t                            _next_diff_version = 1;
  DiffLimits                          _limits;
  void                                refresh_working_diffs();
  void                                remake_diff(const std::string& key, const DiffRequest& request);  // The old one stays until it arrives.
  std::string                         refs_signature() const;
 public:
  // Set by the service before start(): asks its scheduler to call run_due_refresh() at that time (any thread).
  std::function<void(std::chrono::steady_clock::time_point)> schedule;
};

template <class T> void Repository::background(std::function<T()> work, std::function<void(T)> apply) {
  auto alive = _alive;
  auto post  = _context->post;
  _reads.submit([alive, post, work = std::move(work), apply = std::move(apply)]() mutable {
    if (!alive->load()) return;
    auto result = std::make_shared<T>(work());
    post([alive, apply = std::move(apply), result] {
      if (alive->load()) apply(std::move(*result));
    });
  });
}

}  // namespace fcgit
