#ifndef _PERUN_FC_SHARED_STATE_
#define _PERUN_FC_SHARED_STATE_

#include "bfs.hpp"

#include <ftxui/component/component.hpp>

#include <cstdint>
#include <functional>
#include <memory>

namespace Perun { class FileJobs; }
class Dir;
class DirItem;
struct CommandArgs;

// struct RowInfo {
//   const bool     is_menu_focused;
//   const float    max_size;
//   int            index    = 0;
//   bool           focused  = false;
//   bool           selected = false;
//   ftxui::Box*    box      = nullptr;
//   const DirItem* data     = nullptr;

//   RowInfo(bool menu_focused, float max_size);
// };

struct PanelSharedState {
  using P = std::shared_ptr<PanelSharedState>;

  Dir*             dir;
  std::function<void()> notify = [] {};
  std::function<void(std::function<void()>)> post = [](auto fn) { fn(); };
  Perun::FileJobs* jobs = nullptr;
  std::function<bool(const std::string&)> dispatch_command;
  std::function<std::string(const Filepath&)> open_file_in_editor = [](const auto&) { return "Editor is not available"; };
  std::function<void(std::string,std::string,uint64_t)> emit = [](auto,auto,auto) {};
  ftxui::Component filter;
  std::string      filter_txt;
  struct Action {
    std::shared_ptr<CommandArgs> arguments;
    std::string                  dialog;
    std::function<void()>        show_dialog;
    std::function<void()>        close_dialog;
  } action;
  // bool    commands_enabled = true;
  int64_t render_count     = 0;
  bool    show_permissions_column = false;
  bool    show_owner_group_column = false;

  // std::function<ftxui::Element(RowInfo&)> transform;
  std::function<void(Filepath, Filepath)> move_to;
  // 0: not an archive; 1: the panel went into it; 2: handled where it is (a dialog, or a refusal).
  std::function<int(const Filepath&)>     enter_archive;
  std::function<bool(const Filepath&)>    browse_archive;  // Open as archive, whatever the name.
  std::function<bool(int64_t&)>           leave_virtual_dir;
  std::function<void(int)>                set_min_y;
  std::function<Filepath const*()>        get_focused_item;
  std::function<void(int)>                set_focused_index;
  std::function<int()>                    get_focused_index;
  // Whether a directory read is in flight, and stopping it.
  std::function<bool()>                   loading      = [] { return false; };
  std::function<int()>                    load_percent = [] { return -1; };
  std::function<void()>                   stop_loading = [] {};

  explicit PanelSharedState(Dir* d);
  PanelSharedState() = delete;
};

#endif  // _PERUN_FC_SHARED_STATE_
