#pragma once

#include <string>
#include <string_view>

[[nodiscard]] auto greeting(std::string_view name) -> std::string;
