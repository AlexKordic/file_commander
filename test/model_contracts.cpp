// Contracts of the UI-free application model (fc_model) and the facade the
// macOS app imports (fc_engine). Each case runs alone: model_contracts <case>.
#include <cstdlib>
#include <iostream>
#include <map>
#include "app_model.hpp"
#include "editor_manager.hpp"
#include "fc_engine.hpp"
#include "file_io_jobs.hpp"
#include "pane_model.hpp"
#include "support/contracts.hpp"
#include "ui_dispatcher.hpp"
using namespace test;
using namespace Perun;

namespace {
// Runs posted closures on this thread until the predicate holds.
template <class F> void pump(UiDispatcher& dispatcher, F predicate, const std::string& message) {
  auto end = std::chrono::steady_clock::now() + std::chrono::seconds(5);
  while (!predicate() && std::chrono::steady_clock::now() < end) {
    dispatcher.drain();
    dispatcher.wait(std::chrono::milliseconds(5));
  }
  dispatcher.drain();
  require(predicate(), message);
}
std::vector<std::string> names(PaneModel& pane) {
  std::vector<std::string> out;
  for (int item : pane.visible_rows()) out.push_back(pane.dir().items[item].filename_ref());
  return out;
}
void world(const Fixture& f) {
  fs::create_directories(f / "photos");
  for (auto name : {"lighthouse.jpg", "night-ferry.jpg", "notes.txt"}) write(f / "photos" / name, name);
  write(f / "README.md", "demo");
}
}  // namespace

void panes() {
  Fixture      f;
  world(f);
  UiDispatcher dispatcher;
  PaneModel    pane(f.root, dispatcher.poster(), {});
  pane.restart_initial_load();
  pump(dispatcher, [&] { return !pane.loading() && pane.dir().items.size() == 2; }, "initial listing missing");
  int photos = -1;
  for (int item : pane.visible_rows())
    if (pane.dir().items[item].filename_ref() == "photos") photos = item;
  require(pane.enter(photos) == PaneModel::EnterResult::Entered, "entering photos failed");
  pump(dispatcher, [&] { return !pane.loading() && pane.dir().items.size() == 3; }, "photos listing missing");
  pane.set_filter("JPG");
  require(names(pane).size() == 2, "filter must ignore case and hide notes.txt");
  pane.set_filter("");
  require(pane.glob_select("*.JPG", true) == 2 && pane.dir().stats().items_selected == 2, "glob select must match two photos");
  auto args = pane.command_args();
  require(args->selected.size() == 2 && args->selected[0].filename() == "lighthouse.jpg", "selection must be in display order");
  pane.clear_selection();
  pane.set_cursor(pane.visible_rows()[2]);
  require(pane.command_args()->selected.size() == 1 && pane.command_args()->selected[0].filename() == "notes.txt",
          "with nothing selected, commands act on the cursor item");
  pane.set_sort(Orderby::NAME_DESC);
  require(names(pane).front() == "notes.txt" && pane.cursor_item()->filename_ref() == "notes.txt", "sorting keeps the cursor item");
  pane.new_tab(f.root, true);
  pump(dispatcher, [&] { return !pane.loading() && pane.tab_count() == 2 && pane.dir().items.size() == 2; }, "tutorial tab missing");
  require(pane.capture_workspace().tabs.size() == 1, "tutorial tabs are never saved in the workspace");
  pane.close_tutorial_tabs();
  require(pane.tab_count() == 1 && !pane.active().tutorial, "tutorial tabs must close");
  pane.leave();
  pump(dispatcher, [&] { return !pane.loading() && pane.dir().path == f.root; }, "leave must return to the parent");
  require(pane.cursor_item() && pane.cursor_item()->filename_ref() == "photos", "leaving focuses the folder we came from");
}

void commands() {
  Fixture f;
  setenv("XDG_CONFIG_HOME", (f / "config").c_str(), 1);
  world(f);
  UiDispatcher dispatcher;
  AppModel     app(f.root, f / "photos", dispatcher.poster());
  app.pane(0).restart_initial_load();
  app.pane(1).restart_initial_load();
  pump(dispatcher, [&] { return !app.pane(0).loading() && !app.pane(1).loading() && app.pane(1).dir().items.size() == 3; }, "panes not loaded");
  for (const auto& command : app_commands()) require(app.available(command.id) || command.id == "tab_close", "no handler for " + command.id);
  // Default keys: a key may run a pane command and a Git command, never two commands that work at the same time.
  for (bool mac : {false, true}) {
    std::map<std::string, std::vector<const AppCommand*>> by_key;
    for (const auto& command : app_commands()) {
      auto key = mac ? command.mac_key : command.commander_key;
      if (key.empty() || command.hidden) continue;
      for (auto& c : key) c = char(std::tolower((unsigned char)c));
      by_key[key].push_back(&command);
    }
    for (const auto& [key, users] : by_key)
      for (size_t i = 0; i < users.size(); ++i)
        for (size_t j = i + 1; j < users.size(); ++j) {
          const auto& a = *users[i];
          const auto& b = *users[j];
          const bool clash = a.scope == "global" || b.scope == "global" || a.scope == b.scope;
          require(!clash, std::string(mac ? "Mac" : "Commander") + " key " + key + " runs both " + a.id + " and " + b.id);
        }
  }
  require(app.palette("ssh").front() == "connect_ssh", "typing ssh must rank Connect to Server first");
  require(app.palette("").size() + 1 == app_commands().size(), "the palette lists every visible command");
  app.set_focused_side(1);
  require(app.execute("select_toggle") && app.pane(1).dir().stats().items_selected == 1, "Space marks the cursor item");
  require(app.pane(1).cursor_item()->filename_ref() == "night-ferry.jpg", "Space moves the cursor down");
  require(app.execute("copy"), "copy must open its dialog");
  auto requests = app.take_dialog_requests();
  require(requests.size() == 1 && requests[0].name == "Copy" && requests[0].selected.size() == 1 && requests[0].target == f.root,
          "copy asks for the dialog with the selection and the other pane as target");
  require(app.use_count("copy") == 1, "running a command counts its use");
  app.set_single_pane(true);
  require(app.execute("switch_panel") && app.focused_side() == 0 && app.single_pane(),
          "in single-pane mode Switch Pane shows the other pane, still alone");
  auto content = app.pane(1).content_revision();
  app.pane(1).set_cursor(0);
  require(app.pane(1).content_revision() == content, "a cursor move is not a content change");
  auto marks = app.pane(1).marks_revision();
  app.pane(1).toggle_select(0);
  require(app.pane(1).marks_revision() != marks && app.pane(1).content_revision() == content, "marking changes only the marks");
  app.set_single_pane(false);
  app.add_bookmark(f / "photos");
  app.save_settings();
  require(fs::exists(f / "config" / "file_commander" / "settings.json"), "settings must be saved");
}

void new_file() {
  Fixture f;
  fs::create_directories(f / "left");
  fs::create_directories(f / "right");
  write(f / "left/marked.txt", "keep this selection");
  setenv("XDG_CONFIG_HOME", (f / "config").c_str(), 1);
  setenv("FC_FRESH_FAKE_LOG", (f / "fresh.log").c_str(), 1);
  setenv("FC_FRESH_BIN", (std::string(FC_TEST_SOURCE_DIR) + "/test/fakes/fresh_fake.sh").c_str(), 1);
  fce::StartOptions options;
  options.left = (f / "left").native(); options.right = (f / "right").native(); options.restore = false;
  auto started = fce::start(options);
  require(started.ok, "new file engine start: " + started.error);
  auto settle = [&](auto predicate, const std::string& message) {
    until([&] { fce::drain(); return predicate(); }, message);
  };
  settle([&] { return !fce::pane(0).loading && !fce::pane(1).loading; }, "new file panes not loaded");
  require(fce::glob_select(0, "marked*", true) == 1, "new file selection fixture");
  fce::set_filter(0, "marked");
  for (const auto& name : std::vector<std::string>{"", ".", "..", "a/b", "/absolute", std::string("bad\0name", 8)}) {
    auto invalid = fce::submit_new_file(options.left, name);
    require(!invalid.error.empty() && !invalid.job, "invalid new file name was queued");
  }
  auto archive = fce::submit_new_file(archive_root(f / "fake.zip").native(), "new.md");
  require(!archive.error.empty() && !archive.job, "archive accepted new file creation");
  auto create = [&](const std::string& name, bool success = true, std::string directory = "") {
    auto result = fce::submit_new_file(directory.empty() ? options.left : directory, name);
    require(result.error.empty() && result.job, "valid new file was not queued: " + result.error);
    settle([&] { return fce::job_detail(result.job).info.stopped; }, "new file job did not stop");
    auto detail = fce::job_detail(result.job);
    require(detail.info.type == "CREATE_FILE", "new file activity type missing");
    require(detail.info.state == (success ? "completed" : "completed_with_errors"), "new file state: " + detail.info.state);
    return result;
  };
  auto created = create("new café file.md");
  require(fs::file_size(Filepath(created.path)) == 0 && !fs::exists(f / "fresh.log"), "creation was not empty or opened before UI completion");
  create("new café file.md", false);
  require(fs::file_size(Filepath(created.path)) == 0, "collision changed the existing empty file");
  create("marked.txt", false);
  require(read(f / "left/marked.txt") == "keep this selection", "collision truncated selected data");
  fs::create_directory(f / "left/folder");
  create("folder", false);
  fs::create_symlink("marked.txt", f / "left/link");
  fs::create_symlink("missing.txt", f / "left/dangling");
  create("link", false); create("dangling", false);
  require(fs::is_symlink(f / "left/link") && fs::is_symlink(f / "left/dangling") && !fs::exists(f / "left/missing.txt"), "exclusive creation followed a symlink");
  fs::permissions(f / "left/folder", fs::owner_read | fs::owner_exe);
  create("denied.md", false, (f / "left/folder").native());
  fs::permissions(f / "left/folder", fs::owner_all);
  require(!fs::exists(f / "left/folder/denied.md"), "permission failure created a file");
  fce::set_focused_side(1);
  require(fce::execute("new_file"), "new file is unavailable in an empty pane");
  auto changes = fce::drain();
  require(changes.dialogs.size() == 1 && changes.dialogs[0].origin == options.right && changes.dialogs[0].selected.empty(), "empty pane dialog captured the wrong directory");
  auto empty_pane = create("empty-pane.md", true, options.right);
  require(fs::file_size(Filepath(empty_pane.path)) == 0, "empty pane creation failed");
  setenv("FC_FRESH_FAKE_OPEN_RC", "1", 1);
  require(!fce::open_file_in_editor(created.path, 0).empty(), "editor failure was hidden");
  settle([&] { return fce::row_named(0, "new café file.md") >= 0; }, "new file was hidden by the previous filter");
  write(Filepath(created.path), "keep after editor failure");
  unsetenv("FC_FRESH_FAKE_OPEN_RC");
  fce::set_filter(0, "file");
  require(fce::open_file_in_editor(created.path, 0).empty(), "created file retry could not open");
  require(fce::pane(0).filter == "file", "opening the created file discarded a matching filter");
  require(read(Filepath(created.path)) == "keep after editor failure", "editor retry recreated the file");
  const auto editor_log = read(f / "fresh.log");
  require(editor_log.find("[" + fs::canonical(Filepath(created.path)).native() + "]") != std::string::npos && editor_log.find("[" + fs::canonical(f / "left/marked.txt").native() + "]") == std::string::npos,
          "editor opened the selection instead of the new path: " + editor_log);
  require(!fs::exists(f / ("config/file_commander/transfers/" + std::to_string(created.job) + ".plan.json")), "new file must not be replayable transfer recovery");
  fce::stop();
}

void rate() {
  Fixture f;
  write(f / "big.bin", std::string(3 * 1024 * 1024, 'x'));
  auto jobs = make_file_jobs();
  jobs->set_transfer_rate(512 * 1024);
  require(jobs->transfer_rate() == 512 * 1024, "rate must be readable");
  auto start = std::chrono::steady_clock::now();
  OperationPlan plan;
  plan.type = OperationType::COPY;
  plan.steps.push_back({Operation::Kind::CopyFile, f / "big.bin", f / "out.bin", {}, {}, 3 * 1024 * 1024});
  auto job = std::make_shared<JobSpec>(std::make_shared<const OperationPlan>(std::move(plan)));
  require(jobs->add_job(job) != 0, "copy not queued");
  std::this_thread::sleep_for(std::chrono::milliseconds(400));
  require(!job->is_stopped(), "a 3 MiB copy at 512 KiB/s must still run");
  jobs->set_transfer_rate(0);  // Lifting the limit applies within the running file.
  until([&] { return job->is_stopped(); }, "copy did not finish after lifting the limit");
  auto seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
  require(seconds < 3.0, "a raised limit must apply mid-file, took " + std::to_string(seconds) + " s");
  require(fs::file_size(f / "out.bin") == 3 * 1024 * 1024, "copy incomplete");
  jobs->shutdown();
}

void engine() {
  Fixture f;
  setenv("XDG_CONFIG_HOME", (f / "config").c_str(), 1);
  world(f);
  static std::atomic<int> wakes{0};
  fce::set_wake([](void*) { ++wakes; }, nullptr);
  fce::StartOptions options;
  options.left  = f.root.native();
  options.right = (f / "photos").native();
  auto started  = fce::start(options);
  require(started.ok, "engine start failed: " + started.error);
  auto settle = [](auto predicate, const std::string& message) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(5);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    require(predicate(), message);
  };
  settle([] { return !fce::pane(1).loading && fce::row_count(1) == 3; }, "right pane not listed");
  require(wakes > 0, "workers must wake the app");
  require(fce::row(1, 0).name == "lighthouse.jpg" && !fce::row(1, 0).is_dir, "rows must describe items");
  require(fce::row_named(1, "notes.txt") == 2, "rows can be found by name");
  fce::set_focused_side(1);
  require(fce::glob_select(1, "*.jpg", true) == 2, "glob through the facade");
  auto made = fce::submit_mkdir((f / "photos").native(), "2026");
  require(made.error.empty() && made.job, "mkdir must be queued");
  settle([&] { return fce::job_detail(made.job).info.state == "completed"; }, "mkdir job must complete");
  fce::refresh(1);
  settle([&] { return fce::row_named(1, "2026") >= 0; }, "the new folder must be listed");
  auto second = fce::start(options);
  require(!second.ok, "a second start must be refused");
  fce::stop();
  require(!fce::started(), "engine must stop");
}

// Attaching hands the app Fresh's scene socket when the session serves one, and
// the terminal command otherwise (an older Fresh, or a host without native view).
void editor() {
  Fixture f;
  world(f);
  setenv("FC_FRESH_FAKE_LOG", (f / "fresh.log").c_str(), 1);
  setenv("FC_FRESH_BIN", (std::string(FC_TEST_SOURCE_DIR) + "/test/fakes/fresh_fake.sh").c_str(), 1);
  unsetenv("FC_FRESH_FAKE_SCENE");
  EditorManager editor;
  editor.set_session_store(f / "editor_session.json");
  std::vector<EditorManager::AttachRequest> attaches;
  editor.set_attach_handler([&](const EditorManager::AttachRequest& request, std::string&) {
    attaches.push_back(request);
    return true;
  });
  std::string error;
  require(editor.switch_to_editor(f.root, error), "terminal attach failed: " + error);
  require(attaches.size() == 1 && attaches[0].scene_socket.empty() && attaches[0].argv.size() == 3 && attaches[0].argv[1] == "-a",
          "without a native host the attach is the terminal command");
  require(!fs::exists(f / "fresh.log"), "a terminal host must not ask for the scene");

  editor.set_scene_attach(true);
  require(editor.switch_to_editor(f.root, error), "attach without a scene failed: " + error);
  require(attaches.size() == 2 && attaches[1].scene_socket.empty() && attaches[1].argv.size() == 3,
          "a session without a scene falls back to the terminal command");

  setenv("FC_FRESH_FAKE_SCENE", "/tmp/fresh-test/fc-x.scene.sock", 1);
  require(editor.open_files_in_last_session({f / "README.md"}, error), "native open failed: " + error);
  require(attaches.size() == 3 && attaches[2].scene_socket == "/tmp/fresh-test/fc-x.scene.sock" && attaches[2].argv.empty(),
          "a session with a scene attaches natively");
  auto log = read(f / "fresh.log");
  require(log.rfind("[open-location]") < log.rfind("[ensure]"), "files are routed before the window attaches");
  unsetenv("FC_FRESH_FAKE_SCENE");
}

// Enter on an ordinary file sends the selection's files (or the cursor's file) to the front end, which opens them in their apps.
// Folders, bundles and compressed files keep what Enter did before.
void open_files() {
  Fixture f;
  setenv("XDG_CONFIG_HOME", (f / "config").c_str(), 1);
  world(f);
  fs::create_directories(f / "photos" / "Viewer.app" / "Contents");
  write(f / "photos" / "dump.gz", "not really gzip");
  UiDispatcher dispatcher;
  AppModel     app(f / "photos", f.root, dispatcher.poster());
  app.pane(0).restart_initial_load();
  app.pane(1).restart_initial_load();
  pump(dispatcher, [&] { return !app.pane(0).loading() && !app.pane(1).loading() && app.pane(0).dir().items.size() == 5; }, "panes not loaded");
  auto& pane = app.pane(0);
  auto  item = [&](const std::string& name) {
    for (int row : pane.visible_rows())
      if (pane.dir().items[row].filename_ref() == name) return row;
    throw std::runtime_error("no item " + name);
  };
  const auto photos = pane.dir().path;
  pane.set_cursor(item("notes.txt"));
  require(app.execute("enter_dir"), "Enter on a file must run");
  auto requests = app.take_dialog_requests();
  require(requests.size() == 1 && requests[0].name == "OpenDefault" && requests[0].selected.size() == 1 && requests[0].selected[0].filename() == "notes.txt",
          "Enter on a file asks the front end to open it");
  require(pane.dir().path == photos && pane.cursor_item()->filename_ref() == "notes.txt", "opening a file leaves the pane as it was");

  pane.toggle_select(item("night-ferry.jpg"));
  pane.toggle_select(item("Viewer.app"));
  pane.toggle_select(item("lighthouse.jpg"));
  pane.set_cursor(item("lighthouse.jpg"));
  require(app.execute("enter_dir"), "Enter on a selected file must run");
  requests = app.take_dialog_requests();
  require(requests.size() == 1 && requests[0].name == "OpenDefault" && requests[0].selected.size() == 2 &&
            requests[0].selected[0].filename() == "lighthouse.jpg" && requests[0].selected[1].filename() == "night-ferry.jpg",
          "Enter opens the selected files in display order and leaves the selected folder out");

  pane.set_cursor(item("dump.gz"));
  app.execute("enter_dir");
  requests = app.take_dialog_requests();
  require(requests.size() == 1 && requests[0].name == "Extract", "Enter on a compressed file still offers extraction");

  pane.clear_selection();
  pane.toggle_select(item("Viewer.app"));
  app.take_notices();
  require(app.execute("open_default"), "Open in App must run");
  require(app.take_dialog_requests().empty(), "a selection of folders opens nothing");
  auto notices = app.take_notices();
  require(notices.size() == 1 && notices[0] == "No files to open", "a selection of folders says there is nothing to open");

  pane.clear_selection();
  pane.set_cursor(item("Viewer.app"));
  require(app.execute("enter_dir"), "Enter on a bundle must run");
  require(app.take_dialog_requests().empty(), "Enter on an app bundle opens no app");
  pump(dispatcher, [&] { return !pane.loading() && pane.dir().path.filename() == "Viewer.app"; }, "Enter goes into an app bundle");
}

// 100,000 entries: the listing must load, and filtering and sorting must stay
// interactive (the app re-reads rows lazily, so the model is what costs).
void large() {
  Fixture f;
  fs::create_directories(f / "big");
  for (int i = 0; i < 100000; ++i) {
    std::ofstream(((f / "big") / ("file-" + std::to_string(i) + (i % 10 ? ".txt" : ".jpg"))).string());
  }
  UiDispatcher dispatcher;
  PaneModel    pane(f / "big", dispatcher.poster(), {});
  auto         start = std::chrono::steady_clock::now();
  pane.restart_initial_load();
  auto end = std::chrono::steady_clock::now() + std::chrono::seconds(30);
  while ((pane.loading() || pane.dir().items.size() < 100000) && std::chrono::steady_clock::now() < end) {
    dispatcher.drain();
    dispatcher.wait(std::chrono::milliseconds(5));
  }
  require(pane.dir().items.size() == 100000, "100,000 entries must load");
  auto ms = [](auto from) { return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - from).count(); };
  std::cout << "load " << ms(start) << " ms\n";
  auto t = std::chrono::steady_clock::now();
  pane.set_filter("jpg");
  auto rows = pane.visible_rows().size();
  double filter = ms(t);
  std::cout << "filter " << filter << " ms, " << rows << " rows\n";
  require(rows == 10000, "the filter must leave the .jpg files");
  require(filter < 100, "filtering 100,000 entries took " + std::to_string(filter) + " ms");
  t = std::chrono::steady_clock::now();
  pane.set_sort(Orderby::NAME_DESC);
  double sort = ms(t);
  std::cout << "sort " << sort << " ms\n";
  require(sort < 500, "sorting 100,000 entries took " + std::to_string(sort) + " ms");
}

int main(int argc, char** argv) {
  try {
    std::string name = argc > 1 ? argv[1] : "all";
    bool        found = false;
#define RUN(n)                                                                                                                                                 \
  if (name == #n || name == "all") {                                                                                                                           \
    n();                                                                                                                                                       \
    found = true;                                                                                                                                              \
  }
    RUN(panes) RUN(commands) RUN(rate) RUN(engine) RUN(editor) RUN(new_file) RUN(open_files)
    if (name == "large") {  // Not part of "all": it writes 100,000 files.
      large();
      found = true;
    }
    require(found, "unknown model case");
    std::cout << "PASS model " << name << "\n";
  } catch (const std::exception& e) {
    std::cerr << e.what() << "\n";
    return 1;
  }
}
