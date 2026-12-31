#!/bin/bash

set -eu

# =============================================================================================
# This file is part of https://github.com/GuillaumeDua/cpp-toolchain
# License: see https://github.com/GuillaumeDua/cpp-toolchain/blob/main/LICENSE
#
# Cross-compilation GNU toolchain(s) for one or more target architectures.
#
#   Primary path (per target):
#       install `g++-<triplet>`, which pulls the complete cross toolchain:
#       - cross binutils (as/ld/objdump)
#       - cross glibc
#       - cross libgcc AND cross libstdc++
#       all laid out under /usr/lib/gcc-cross/<triplet>/.
#
#       That is enough to compile and link C and C++ for the target.
#       Clang's driver auto-detects the cross-GCC install, so `clang --target=<triplet>` works too (using libstdc++, no extra flags).
#       This is the "with GCC" cross path.
#       `--gcc-versions` installs `g++-<major>-<triplet>` instead, for each major it names.
#
#   Fallback (targets with no `g++-<triplet>` - e.g. hppa64 / mips-n32 variants, or when `--with-gcc=no`):
#       install `binutils-<triplet>` + `libc6-dev-<debarch>-cross` only.
#       Enough to compile to objects and inspect/strip, but NOT to link a full C/C++ executable (no target libgcc / libstdc++).
#       Kept compiler-agnostic - the bare binutils serve any toolchain.
#
#   NOT bundled - the "without GCC" cross path (Clang + libc++ for the target, no GNU runtime):
#       it has no portable apt package and needs an LLVM `runtimes` source build - tracked as a future scripts/libcxx.sh.
#       (Host libc++ is installed by llvm.sh, so native `clang++ -stdlib=libc++` already works without GCC - only the cross case is missing.)
# =============================================================================================

this_script_name=$(basename "$0")

# The triplets a cross build targets unless told otherwise, and the only place they are listed.
# Referred to as `common` so nothing downstream has to repeat them.
#
# Which triplets belong here is a judgment call rather than a fixed set:
# these are the architectures most cross builds are likely to want today, so expect the value to change as that answer does.
# No code repeats it - callers pass `common` through and let this script resolve it.
common_targets='aarch64-linux-gnu arm-linux-gnueabihf riscv64-linux-gnu x86-64-linux-gnu'

arg_targets='common'
arg_with_gcc=1
arg_gcc_versions=''
arg_targets_explicit=0
arg_list_available=0
arg_list_installed=0
arg_list_targets=0
arg_silent=1

# How many times a network-facing step is attempted - through apt.
max_attempts=3

# The Ubuntu snapshot service has no published throttling window; this is a plain transient-failure backoff.
retry_backoff_seconds=5

help(){
    echo "Usage: ${this_script_name}" >&2
    echo "
    Boolean values: y|yes|1|true or n|no|0|false (case insensitive)

        [ -l | --list-available ] : Only list the cross target triplets available on this host, restricted to [targets].
                                    Use --targets=all to list every triplet this host offers.                               Boolean -> default is [0]
        [ --list-installed ]      : Only list the cross target triplets already installed, restricted to [targets] when given explicitly.
                                                                                                                            Boolean -> default is [0]
        [ --list-targets ]        : Only print the triplets [targets] resolves to, without consulting apt.                  Boolean -> default is [0]
        [ -t | --targets ]        : Target triplets to install a cross toolchain for (space-separated),                     String -> default is ['${arg_targets}']
                                    or 'common' (${common_targets}),
                                    or 'all' (every triplet this host offers).
                                    Ex: 'aarch64-linux-gnu powerpc64le-linux-gnu s390x-linux-gnu'
        [ --with-gcc ]            : Install \`g++-<triplet>\` -> full cross toolchain (binutils+libc+libgcc+libstdc++).     Boolean -> default is [1]
                                    When [0], or when no cross-g++ exists: \`binutils-<triplet>\` + \`libc6-dev-<debarch>-cross\` only.
        [ --gcc-versions ]        : GCC majors to install for each target (space-separated).                                String -> default is ['']
                                    Empty: the major the distribution defaults to.
                                    A major apt does not offer for a target is an error.
                                    Ex: '15 16'
        [ -s | --silent ]         : Run in silent mod.                                                                      Boolean -> default is [1]
        [ -h | --help ]           : Display usage/help

    For instance, to install only the aarch64 cross-binutils, use:
        sudo ./${this_script_name} --targets='aarch64-linux-gnu'
        " >&2
    exit 0
}

error_diagnosis(){
    {
        echo -e "[${this_script_name}]: diagnosis helper:"
        if command -v lsb_release >/dev/null 2>&1; then
            echo -e "\t- distribution:       [$(lsb_release -ds 2>/dev/null)]"
        fi
        echo -e "\t- host architecture:  [$(dpkg --print-architecture 2>/dev/null)]"
        echo -e "\t- targets requested:  [${arg_targets}]"
        echo -e "\t- with gcc:           [${arg_with_gcc}]"
        echo -e "\t- gcc versions:       [${arg_gcc_versions}]"
    } >&2
}

# The helpers shared with the other scripts. The standalone copy published for each release
# carries them inlined here instead - scripts/internal/host/compose_standalone.py.
source "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/shared.sh"

# Map a GNU target triplet (as used by `binutils-<triplet>`) to the Debian architecture alias (as used by `libc6-dev-<debarch>-cross`).
# Empty output => no known cross-libc for that target.
triplet_to_deb_arch(){
    case "$1" in
        # --- arm ---
        aarch64-linux-gnu)                   echo arm64      ;;
        arm-linux-gnueabihf)                 echo armhf      ;;  # hard-float FPU ABI
        arm-linux-gnueabi)                   echo armel      ;;  # soft-float FPU ABI
        # --- x86 ---
        x86-64-linux-gnu | x86_64-linux-gnu) echo amd64      ;;
        x86-64-linux-gnux32)                 echo x32        ;;  # x32 ABI
        i686-linux-gnu | i386-linux-gnu)     echo i386       ;;
        # --- powerpc ---
        powerpc-linux-gnu)                   echo powerpc    ;;
        powerpc64-linux-gnu)                 echo ppc64      ;;  # big-endian
        powerpc64le-linux-gnu)               echo ppc64el    ;;  # little-endian
        # --- mips: o32 / n32 / n64 ABIs, r6 ISA, both endiannesses ---
        mips-linux-gnu)                      echo mips       ;;
        mipsel-linux-gnu)                    echo mipsel     ;;
        mips64-linux-gnuabi64)               echo mips64     ;;
        mips64el-linux-gnuabi64)             echo mips64el   ;;
        mips64-linux-gnuabin32)              echo mipsn32    ;;
        mips64el-linux-gnuabin32)            echo mipsn32el  ;;
        mipsisa32r6-linux-gnu)               echo mipsr6     ;;
        mipsisa32r6el-linux-gnu)             echo mipsr6el   ;;
        mipsisa64r6-linux-gnuabi64)          echo mips64r6   ;;
        mipsisa64r6el-linux-gnuabi64)        echo mips64r6el ;;
        mipsisa64r6-linux-gnuabin32)         echo mipsn32r6  ;;
        mipsisa64r6el-linux-gnuabin32)       echo mipsn32r6el;;
        # --- others ---
        riscv64-linux-gnu)                   echo riscv64    ;;
        s390x-linux-gnu)                     echo s390x      ;;
        loongarch64-linux-gnu)               echo loong64    ;;
        sparc64-linux-gnu)                   echo sparc64    ;;
        hppa-linux-gnu)                      echo hppa       ;;
        m68k-linux-gnu)                      echo m68k       ;;
        sh4-linux-gnu)                       echo sh4        ;;
        arc-linux-gnu)                       echo arc        ;;
        # no cross-libc published for these, binutils only: alpha, hppa64, ia64
        *)                                   echo ''         ;;
    esac
}

# --- list targets ---
#   `-dbg`/`-dev` are debug-symbol / side packages of a target, not targets themselves.
#   Neither is `binutils-gold-<triplet>`, the gold linker, which Ubuntu 26.04 packages on its own.
target_triplets(){
    grep -oP '^binutils-\K.*-linux-gnu.*$' | grep -vE -- '^gold-|-(dbg|dev)$' | sort -u
}

# The triplets the current apt index offers.
offered_targets(){
    apt-cache search --names-only '^binutils-.*-linux-gnu' | awk '{print $1}' | target_triplets
}

list_available_targets(){
    run_with_retries "${max_attempts}" "refreshing the apt index" \
        apt-get update -q -y -o Acquire::Retries=${max_attempts} \
    || warning "refreshing the apt index failed - the target list below may be incomplete or empty"
    offered_targets
}

list_installed_targets(){
    dpkg-query --show --showformat='${Package} ${Status}\n' 2>/dev/null \
      | awk '$2 == "install" && $4 == "installed" { print $1 }' | target_triplets
}

# Resolve the `common` alias. `all` needs the apt index, so it is left to the modes that have one.
expand_targets(){
    if [ "$1" = 'common' ]; then
        echo "${common_targets}"
    else
        echo "$1"
    fi
}

# Restrict a set of triplets to a --targets selector.
#   'all' keeps the set as-is, an explicit list is intersected with it.
select_targets(){
    local selector="$1"
    local targets="$2"

    if [ "${selector}" = 'all' ]; then
        echo "${targets}"
        return
    fi
    local requested
    for requested in ${selector}; do
        grep -qx -- "${requested}" <<< "${targets}" && echo "${requested}"
    done
}

# --- options management ---

options_short=s:,t:,l,h
options_long=silent:,targets:,with-gcc:,gcc-versions:,help,list-available,list-installed,list-targets
getopt_result=$(getopt -a -n ${this_script_name} --options ${options_short} --longoptions ${options_long} -- "$@")

eval set -- "$getopt_result"

while :
do
  case "$1" in
    -s | --silent )
      arg_silent="$2"
      shift 2
      ;;
    -t | --targets )
      arg_targets=$(echo $2 | tr -d '\n' | tr '\n' ' ')
      arg_targets_explicit=1
      shift 2
      ;;
    --with-gcc )
      arg_with_gcc="$2"
      shift 2
      ;;
    --gcc-versions )
      arg_gcc_versions=$(printf '%s' "$2" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//')
      shift 2
      ;;
    -l | --list-available )
      arg_list_available=1
      shift;
      ;;
    --list-installed )
      arg_list_installed=1
      shift;
      ;;
    --list-targets )
      arg_list_targets=1
      shift;
      ;;
    -h | --help)
      help
      exit 0
      shift
      ;;
    --)
      shift;
      break
      ;;
    *)
      echo "${this_script_name}: Unexpected option: [$1]" >&2
      help
      ;;
  esac
done

arg_silent=$(to_boolean "${arg_silent}")

arg_list_available=$(to_boolean "${arg_list_available}")

arg_list_installed=$(to_boolean "${arg_list_installed}")

arg_list_targets=$(to_boolean "${arg_list_targets}")

arg_with_gcc=$(to_boolean "${arg_with_gcc}")

if [ -n "${arg_gcc_versions}" ]; then
    [[ "${arg_gcc_versions}" =~ ^[0-9]+( [0-9]+)*$ ]] \
        || error "invalid --gcc-versions=[${arg_gcc_versions}] - expected space-separated majors"
    [[ ${arg_with_gcc} == 1 ]] \
        || error "--gcc-versions=[${arg_gcc_versions}] contradicts --with-gcc=no"
fi

log "arguments - targets:           [${arg_targets}]"
log "arguments - with-gcc:          [${arg_with_gcc}]"
log "arguments - gcc-versions:      [${arg_gcc_versions}]"
log "arguments - silent:            [${arg_silent}]"
log "arguments - list-available:    [${arg_list_available}]"
log "arguments - list-installed:    [${arg_list_installed}]"
log "arguments - list-targets:      [${arg_list_targets}]"

# Resolved once, so every mode below sees a plain triplet list rather than an alias.
if [ "${arg_targets}" != 'all' ]; then
    arg_targets=$(expand_targets "${arg_targets}")
fi

# --- list targets mod ? ---
#   Pure expansion: no root, no apt, so anything downstream can resolve `common` for itself.
if [[ ${arg_list_targets} == 1 ]]; then
    [ "${arg_targets}" != 'all' ] \
      || error "--list-targets cannot expand [all] without the apt index - use --list-available --targets=all"
    for target in ${arg_targets}; do
        echo "${target}"
    done
    exit 0
fi

# --- list installed mod ? ---
#   Answered from dpkg alone, so this stays a query: no root, no apt index refresh.
if [[ ${arg_list_installed} == 1 ]]; then
    installed_targets=$(list_installed_targets)
    if [[ ${arg_targets_explicit} == 1 ]]; then
        select_targets "${arg_targets}" "${installed_targets}"
    elif [ -n "${installed_targets}" ]; then
        echo "${installed_targets}"
    fi
    exit 0
fi

# --- precondition: sudoer ---

if [ "$EUID" -ne 0 ]; then
  error "Requires root privileges"
fi

# --- list mod ? ---
if [[ ${arg_list_available} == 1 ]]; then
    select_targets "${arg_targets}" "$(list_available_targets)"
    exit 0
fi

# --- installations ---
# A failed refresh is a warning: any one source fails it, and an unrelated broken repository must not block a target apt offers.
#   What it leaves unknown is fatal instead: a package that reads as not offered, and what `all` stands for.
# APT::Update::Error-Mode=any: by default a source that fails transiently is a W: line and exit status 0.
index_is_fresh=1
run_with_retries "${max_attempts}" "refreshing the apt index" \
    apt-get update -q -y -o Acquire::Retries=${max_attempts} -o APT::Update::Error-Mode=any \
|| { index_is_fresh=0; warning "refreshing the apt index failed - the sources that failed keep their previous index, if any"; }

if [ "${arg_targets}" = 'all' ]; then
    [[ ${index_is_fresh} == 1 ]] || error "cannot tell which targets [all] stands for: refreshing the apt index failed"
    arg_targets=$(offered_targets | tr '\n' ' ')
fi

# apt translates the `Candidate:` label.
is_offered(){
    LC_ALL=C apt-cache policy "$1" 2>/dev/null | grep -qE '^ +Candidate: [^(]'
}

# install_if_offered <package> - 0: installed, 1: apt offers no such package.
#   A package apt offers and cannot install is fatal: skipping it would turn a failed download into a missing toolchain.
install_if_offered(){
    if ! is_offered "$1"; then
        [[ ${index_is_fresh} == 1 ]] || error "cannot tell whether apt offers [$1]: refreshing the apt index failed"
        return 1
    fi
    log "installing [$1] ..."
    run_with_retries "${max_attempts}" "installing [$1]" \
        apt-get install -qq -y --no-install-recommends -o Acquire::Retries=${max_attempts} "$1" \
    || error "installing [$1] failed"
}

# register_cross_alternatives <target> <major> - the unversioned commands, which no `g++-<major>-<triplet>` ships.
#   The distribution's `gcc-<triplet>` and `g++-<triplet>` ship those same paths, and dpkg overwrites an alternative without a word:
#   where one is installed, the commands stay its own.
register_cross_alternatives(){
    local target="$1" version="$2"
    local package command_prefix

    for package in "gcc-${target}" "g++-${target}"; do
        if [ -n "$(installed_package_version "${package}")" ]; then
            warning "[${package}] owns the unversioned commands of [${target}], so they do not select GCC ${version}"
            return 0
        fi
    done

    # Debian names the packages with x86-64 and the commands with x86_64.
    command_prefix="/usr/bin/${target/x86-64/x86_64}"
    update-alternatives --quiet                                                                                                             \
            --install "${command_prefix}-gcc"       "${command_prefix##*/}-gcc"       "${command_prefix}-gcc-${version}"       "${version}" \
            --slave   "${command_prefix}-g++"       "${command_prefix##*/}-g++"       "${command_prefix}-g++-${version}"                    \
            --slave   "${command_prefix}-gcov"      "${command_prefix##*/}-gcov"      "${command_prefix}-gcov-${version}"                   \
            --slave   "${command_prefix}-gcov-tool" "${command_prefix##*/}-gcov-tool" "${command_prefix}-gcov-tool-${version}"              \
        || error "update-alternatives of [${target}] for GCC ${version} failed"
}

for target in ${arg_targets}; do

    # No fallback for a major named explicitly: bare binutils would not be the compiler asked for.
    if [ -n "${arg_gcc_versions}" ]; then
        for version in ${arg_gcc_versions}; do
            install_if_offered "g++-${version}-${target}" \
                || error "[g++-${version}-${target}] is not offered by apt"
            register_cross_alternatives "${target}" "${version}"
        done
        continue
    fi

    # Primary: the cross g++ transitively pulls the whole toolchain (binutils + libc + libgcc + libstdc++),
    #   so this single package makes C and C++ cross-compilation actually link,
    #   and Clang auto-detects the cross-GCC install, so `clang --target=${target}` works too.
    if [[ ${arg_with_gcc} == 1 ]] && install_if_offered "g++-${target}"; then
        log "[g++-${target}] installed - full cross toolchain (binutils + libc + libgcc + libstdc++)"
        continue
    fi
    if [[ ${arg_with_gcc} == 1 ]]; then
        warning "[g++-${target}] not offered by apt, falling back to binutils + cross-libc only"
    fi

    # Fallback: bare cross binutils (+ cross libc, keyed off the Debian arch).
    #   Enough to compile to objects and inspect/strip; NOT to link a full executable (no target libgcc / libstdc++).
    pkg_binutils="binutils-${target}"
    install_if_offered "${pkg_binutils}" \
        || warning "[${pkg_binutils}] not offered by apt, skipping"

    debarch=$(triplet_to_deb_arch "${target}")
    if [ -z "${debarch}" ]; then
        log "no known cross-libc mapping for target [${target}], skipping its libc"
        continue
    fi
    pkg_libc="libc6-dev-${debarch}-cross"
    install_if_offered "${pkg_libc}" \
        || warning "[${pkg_libc}] not offered by apt, skipping"

done

# An empty target list installs nothing, so it has nothing to report.
[ -z "${arg_targets}" ] || warn_on_gcc_snapshots

exit 0;
