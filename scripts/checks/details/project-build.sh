#!/bin/bash
set -uo pipefail

# See docs/IMAGES_VALIDATION.md

this_script_name=$(basename "$0")
this_script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

source "${this_script_dir}/../../lib/shared.sh"

# ConanCenter and the hosts vcpkg downloads from can refuse a request transiently.
fetch_attempts=3
retry_backoff_seconds=10

# The project sits next to this script inside an image, and under test/ in a checkout.
resolve_project_source(){
    local candidate
    for candidate in \
        "${this_script_dir}/project" \
        "${this_script_dir}/../../../test/project"
    do
        if [ -f "${candidate}/CMakeLists.txt" ]; then
            (cd -- "${candidate}" && pwd)
            return 0
        fi
    done
    die "cannot find project/ next to ${this_script_name} nor under test/"
}

# check <what> <command>... - one step, whose output shows only when it fails.
check(){
    if run "$@"; then pass "$1"; return 0; fi
    fail "$1"
    return 1
}

# check_fetch <what> <command>... - the same, for a step that downloads.
check_fetch(){
    if run_with_retries "${fetch_attempts}" "$@"; then pass "$1"; return 0; fi
    fail "$1"
    return 1
}

build_and_test(){
    local label="$1" build_dir="$2"

    check "${label}: build" cmake --build "${build_dir}" \
      && check "${label}: ctest" ctest --test-dir "${build_dir}" --no-tests=error --output-on-failure
}

check_plain(){
    local label="${CXX}" build_dir="${work_dir}/${CXX}"

    check "${label}: configure" cmake -G Ninja -S "${project_source}" -B "${build_dir}" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
      && build_and_test "${label}" "${build_dir}"
}

# The configure step is what downloads: vcpkg's toolchain file installs the manifest from there.
check_vcpkg(){
    local label="${CXX} + vcpkg" build_dir="${work_dir}/${CXX}-vcpkg"
    local vcpkg_root
    vcpkg_root=$(dirname -- "$(readlink -f -- "$(command -v vcpkg)")")

    check_fetch "${label}: configure" cmake -G Ninja -S "${project_source}" -B "${build_dir}" \
        -DCMAKE_BUILD_TYPE=Release -DGREETING_USES_FMT=ON \
        -DCMAKE_TOOLCHAIN_FILE="${vcpkg_root}/scripts/buildsystems/vcpkg.cmake" \
      && build_and_test "${label}" "${build_dir}"
}

check_conan(){
    local label="${CXX} + conan" build_dir="${work_dir}/${CXX}-conan"

    check "${label}: profile detect" conan profile detect --name "${CXX}" \
      && check_fetch "${label}: install" conan install "${project_source}" --output-folder "${build_dir}" \
            --profile:all "${CXX}" --build missing \
      && check "${label}: configure" cmake -G Ninja -S "${project_source}" -B "${build_dir}" \
            -DCMAKE_BUILD_TYPE=Release -DGREETING_USES_FMT=ON \
            -DCMAKE_TOOLCHAIN_FILE="${build_dir}/conan_toolchain.cmake" \
      && build_and_test "${label}" "${build_dir}"
}

# A clang-tidy that parses nothing and one that finds nothing both look like a pass on sound code,
# so the second file holds a mistake it has to name.
check_clang_tidy(){
    # One check by name: a group would fail a build over whatever the next LLVM release adds to it.
    local checks='-*,bugprone-use-after-move' output

    check 'clang-tidy: accepts sound code' clang-tidy -p "${work_dir}/clang++" \
        --checks="${checks}" --warnings-as-errors='*' \
        "${project_source}/greeting.cpp" "${project_source}/main.cpp"

    output=$(clang-tidy --checks="${checks}" "${project_source}/use_after_move.cpp" -- -std=c++23 2>&1)
    if grep -q '\[bugprone-use-after-move\]' <<< "${output}"; then
        pass 'clang-tidy: reports a use after move'
    else
        fail "clang-tidy: missed the use after move in use_after_move.cpp: ${output}"
    fi
}

original_source=$(resolve_project_source) || exit 1
work_dir=$(mktemp -d)
trap 'rm -rf -- "${work_dir}"' EXIT

# A copy, because `conan install` writes a CMakeUserPresets.json beside the conanfile.
project_source="${work_dir}/source"
cp -r -- "${original_source}" "${project_source}" || die "cannot copy [${original_source}]"

# Profiles and packages land here instead of in the caller's own conan cache.
export CONAN_HOME="${work_dir}/conan-home"

# CC and CXX rather than CMAKE_CXX_COMPILER: vcpkg and conan also build the dependency with them.
for compilers in 'gcc g++' 'clang clang++'; do
    read -r CC CXX <<< "${compilers}"
    export CC CXX
    check_plain
    check_vcpkg
    check_conan
done
check_clang_tidy

finish 'project' 'in this image' 'every project check passed'
