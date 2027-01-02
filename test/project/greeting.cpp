#include "greeting.hpp"

#ifdef GREETING_USES_FMT
#  include <fmt/format.h>
namespace formatting = fmt;
#else
#  include <format>
namespace formatting = std;
#endif

auto greeting(std::string_view name) -> std::string {
    return formatting::format("hello {}", name);
}
