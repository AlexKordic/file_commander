#pragma once

// The Git view's engine: the git program, the open repositories in tab order,
// recent repositories, and what is kept in the profile (spec 4, 21). Lives on
// the main thread; repositories run git on their own workers.

#include "git_repo.hpp"

#include <boost/filesystem/path.hpp>

#include <chrono>
#include <map>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace fcgit {

struct GitTab {
  enum class State { Opening, Ready, Failed };
  uint64_t                    id = 0;
  std::string                 requested;  // The folder it was opened for.
  std::string                 alias;
  State                       state = State::Opening;
  ErrorKind                   kind = ErrorKind::None;
  std::string                 error, owner;
  std::shared_ptr<Repository> repo;
  std::string                 path() const;  // The repository's folder when known, else the requested one.
};

struct RecentRepo {
  std::string path;
  double      opened = 0;
};

class GitService {
 public:
  GitService(Post post, std::function<void()> signal, boost::filesystem::path profile_dir);
  ~GitService();

  // Which git to use and how to run it (Settings › Git); finds the program again on a worker.
  void configure(const std::string& binary, std::vector<std::pair<std::string, std::string>> env, const std::string& askpass,
                 const std::string& editor);
  bool              program_ready() const { return _program_ready; }
  const GitProgram& program() const { return _context->program; }

  // Changes when tabs, the program or any repository change.
  uint64_t revision() const { return _revision; }

  // Opens the repository containing `folder` in a tab (or activates the tab that has it). Returns the tab.
  uint64_t                   open(const std::string& folder, bool activate = true);
  void                       close(uint64_t tab);
  void                       activate(uint64_t tab);
  void                       move(uint64_t tab, int to);
  void                       rename(uint64_t tab, const std::string& alias);
  uint64_t                   reopen_closed();
  // Adds the tab's repository to the user's safe.directory and opens it again.
  void                       trust(uint64_t tab);
  const std::vector<GitTab>& tabs() const { return _tabs; }
  const GitTab*              tab(uint64_t id) const;
  uint64_t                   active() const { return _active; }
  Repository*                repository(uint64_t tab) const;
  std::vector<RecentRepo>    recent() const { return _recent; }
  void                       forget(const std::string& path);
  // The tab of the repository that contains `folder`, if one is open.
  uint64_t                   tab_for(const std::string& folder) const;

  CommandLog&                 log() { return _context->log; }
  const boost::filesystem::path& profile() const { return _profile; }
  std::shared_ptr<GitContext> context() { return _context; }

  void save();
  void stop();

 private:
  void      discover(uint64_t tab);
  void      finish_open(uint64_t tab, DiscoverResult result);
  void      bump();
  void      load();
  void      remember(const std::string& path);
  GitTab*   find(uint64_t id);
  void      schedule(uint64_t repo, std::chrono::steady_clock::time_point when);

  std::shared_ptr<GitContext>        _context = std::make_shared<GitContext>();
  std::function<void()>              _signal;
  boost::filesystem::path            _profile;
  std::vector<GitTab>                _tabs;
  std::vector<std::string>           _closed;  // Paths, most recent last.
  std::vector<RecentRepo>            _recent;
  uint64_t                           _active = 0, _next_tab = 1, _revision = 1;
  bool                               _program_ready = false;
  uint64_t                           _program_generation = 0;
  std::string                        _login_path;
  std::shared_ptr<std::atomic<bool>> _alive = std::make_shared<std::atomic<bool>>(true);
  WorkQueue                          _work{"git-service", 2};
  // The scheduler of debounced refreshes.
  std::mutex                                                 _timer_mutex;
  std::condition_variable                                    _timer_wake;
  std::multimap<std::chrono::steady_clock::time_point, uint64_t> _timers;
  bool                                                       _timer_stop = false;
  std::thread                                                _timer;
};

}  // namespace fcgit
