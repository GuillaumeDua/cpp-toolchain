// Deliberately wrong, and in no CMake target: clang-tidy has to report bugprone-use-after-move here.

#include <string>
#include <utility>

auto use_after_move(std::string text) -> std::string::size_type {
    const std::string stolen = std::move(text);
    return stolen.size() + text.size();
}
