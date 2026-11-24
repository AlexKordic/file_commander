#pragma once

// Between fc_engine.cpp and fc_engine_git.cpp only; not part of what Swift imports.

#include <cstdint>
#include <functional>
#include <string>

namespace fce {
// Starts the Git engine: `post` runs closures on the main thread, `signal` wakes the app.
void     git_start(std::function<void(std::function<void()>)> post, std::function<void()> signal, const std::string& profile_dir);
void     git_stop();
uint64_t git_revision();
}  // namespace fce
