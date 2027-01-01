// Deliberately wrong, and in no CMake target: clang-tidy has to report bugprone-use-after-move here.

#include <string>
#include <utility>

std::string::size_type use_after_move(std::string text) {
    const std::string stolen = std::move(text);
    return stolen.size() + text.size();
}
