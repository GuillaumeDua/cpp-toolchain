#include "greeting.hpp"

#ifdef GREETING_USES_FMT
#  include <fmt/format.h>
namespace formatting = fmt;
#else
#  include <format>
namespace formatting = std;
#endif

std::string greeting(std::string_view name) {
    return formatting::format("hello {}", name);
}
