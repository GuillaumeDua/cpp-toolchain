#!/bin/bash

set -eu

# =============================================================================================
# This file is part of https://github.com/GuillaumeDua/cpp-toolchain
# License: see https://github.com/GuillaumeDua/cpp-toolchain/blob/main/LICENSE
# =============================================================================================

this_script_name=$(basename "$0")

arg_versions='latest-stable'
arg_versions_explicit=0
arg_list_available=0
arg_list_installed=0
arg_format='majors'
arg_silent=1
arg_alias=0
arg_multilib=1
arg_multilib_explicit=0
arg_minimalistic=0
arg_mode='full'

# How many times a network-facing step is attempted
max_attempts=3

# Launchpad has no published throttling window; this is a plain transient-failure backoff.
retry_backoff_seconds=5

help(){
    echo "Usage: ${this_script_name}" >&2
    echo "
    Boolean values: y|yes|1|true or n|no|0|false (case insensitive)

        [ -l | --list-available ]: Only list available versions, expanding [versions].              Boolean -> default is [0]
        [ --list-installed ]     : Only list the major versions already installed.                  Boolean -> default is [0]
                                   Filtered by [versions] when given explicitly, otherwise every installed major is listed.
        [ --format ]             : What --list-available and --list-installed print.               String: majors|full -> default is [majors]
            - [majors]           : one major per line
            - [full]             : one '<major> <Debian version> <release|snapshot>' row per major
                                   The version is the installed one for --list-installed, the one apt would install for --list-available.
        [ -v | --versions ]      : Versions to install.                                             String: all|latest|latest-stable|>=(number)|(space-separated-numbers...) -> default is [latest-stable]
            - [all]              : all versions availables                                              Ex: 'all'
            - [latest]           : only the latest        version available                             Ex: 'latest'
            - [latest-stable]    : only the latest version the PPAs serve as a release, not a trunk snapshot   Ex: 'latest-stable'
            - [>=(number)]       : all versions greater or equal to <number>.                           Ex: '>=42'
            - [numbers...]       : only listed versions.                                                Ex: '13 25 42' (space-separated)
        [ -s | --silent ]        : Run in silent mod.                                               Boolean -> default is [1]
        [ -a | --alias]          : Set bash/zsh-rc aliases.                                         Boolean -> default is [0]
        [ --multilib ]           : install gcc/g++ multilib (32-bit / x32 secondary ABI).           Boolean -> default is [1]
        [ --mode ]               : How much of the toolchain to install.                            String: runtime|minimalistic|full -> default is [full]
            - [runtime]          : the C++ runtime alone (libstdc++6, libgcc-s1) - no compiler.
                                   For an image that runs what another one built.
            - [minimalistic]     : compilers only - disables multilib unless it is explicitly set
            - [full]             : compilers and multilib
        [ -m | --minimalistic]   : Alias for --mode=minimalistic, kept for compatibility.           Boolean -> default is [0]
        [ -h | --help ]          : Display usage/help

    Re-running for an installed major upgrades it to the build the toolchain PPAs currently serve.
    A package built from a GCC trunk snapshot is installed with a warning naming it.

    For instance, to only install the two latest versions available, use:
        sudo ./${this_script_name} --versions=\"\$(sudo ./${this_script_name} --list-available --versions='all' | tail -2)\"
        " >&2
    exit 0
}
error_diagnosis(){
    local sources
    sources=$(grep -rl 'ubuntu-toolchain-r' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | paste -sd' ' -)
    {
        echo -e "[${this_script_name}]: diagnosis helper:"
        if command -v lsb_release >/dev/null 2>&1; then
            echo -e "\t- distribution:         [$(lsb_release -ds 2>/dev/null)]"
        fi
        echo -e "\t- mode:                 [${arg_mode}]"
        echo -e "\t- versions requested:   [${arg_versions}]"
        echo -e "\t- toolchain PPA sources: [${sources:-<none registered>}]"
    } >&2
}

# The helpers shared with the other scripts. The standalone copy published for each release
# carries them inlined here instead - scripts/internal/host/compose_standalone.py.
source "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/shared.sh"

# --- options management ---

options_short=s:,v:,a:,m,l,h
options_long=silent:,versions:,alias:,multilib:,minimalistic,mode:,format:,help,list-available,list-installed
getopt_result=$(getopt -a -n ${this_script_name} --options ${options_short} --longoptions ${options_long} -- "$@")

eval set -- "$getopt_result"

while :
do
  case "$1" in
    -s | --silent )
      arg_silent="$2"
      shift 2
      ;;
    -a | --alias )
      arg_alias="$2"
      shift 2
      ;;
    -v | --versions )
      arg_versions=$(printf '%s' "$2" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//')
      arg_versions_explicit=1
      shift 2
      ;;
    --multilib )
      arg_multilib="$2"
      arg_multilib_explicit=1
      shift 2
      ;;
    -m | --minimalistic )
      arg_minimalistic=1
      shift;
      ;;
    --mode )
      arg_mode="$2"
      shift 2
      ;;
    --format )
      arg_format="$2"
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

arg_multilib=$(to_boolean "${arg_multilib}")

arg_minimalistic=$(to_boolean "${arg_minimalistic}")

# --minimalistic is an alias for --mode=minimalistic, so it folds into the mode.
#   It only wins where --mode is defaulted, the same way it treats --multilib below:
#       naming both is a caller being explicit about the mode, and that is the one that is honored.
if [[ ${arg_minimalistic} == 1 ]] && [[ "${arg_mode}" == 'full' ]]; then
    arg_mode='minimalistic'
fi

case "${arg_mode}" in
    runtime | minimalistic | full ) ;;
    * ) error "invalid --mode=[${arg_mode}] - expected one of: runtime, minimalistic, full" ;;
esac

case "${arg_format}" in
    majors | full ) ;;
    * ) error "invalid --format=[${arg_format}] - expected one of: majors, full" ;;
esac

# Only `minimalistic` trims multilib, and only where --multilib is defaulted: an explicit --multilib=yes still wins.
#   `runtime` installs no compiler at all, so it has no secondary ABI to install one for.
if [[ "${arg_mode}" == 'minimalistic' ]] && [[ ${arg_multilib_explicit} == 0 ]]; then
    arg_multilib=0
fi

# --- list installed versions ---
#   Answered from dpkg alone, so this stays a query: no root, no repository added, nothing fetched.
#   The trailing anchor keeps gcc-<major>-base and gcc-<major>-multilib out.
#   Those are metadata and secondary-ABI packages that libgcc-s1 and libstdc++6 drag in,
#   so an image can carry them for a major it has no compiler for.
gcc_version_installed_regex='^gcc-\K[0-9]+(?=(:.*)?$)'
list_installed_gcc_versions(){
    dpkg -l | grep ^ii | awk '{print $2}' | grep -oP "${gcc_version_installed_regex}" | sort -n -u
}

installed_gcc_version(){
    installed_package_version "gcc-$1"
}

# --list-installed reports what is present rather than what could be installed,
# so an explicit list is intersected with the set rather than passed through.
if [[ ${arg_list_installed} == 1 ]]; then
    installed_versions=$(list_installed_gcc_versions)
    if [[ ${arg_versions_explicit} == 1 ]]; then
        if [ "${arg_versions}" = 'latest-stable' ]; then
            installed_versions=$(release_majors "${installed_versions}" installed_gcc_version)
        fi
        installed_versions=$(select_versions "${arg_versions}" "${installed_versions}")
    fi
    print_versions "${arg_format}" "${installed_versions}" installed_gcc_version
    exit 0
fi

# --- precondition: sudoer ---

if [ "$EUID" -ne 0 ]; then
  error "Requires root privileges"
fi

log "arguments - versions:       [${arg_versions}]"
log "arguments - silent:         [${arg_silent}]"
log "arguments - alias:          [${arg_alias}]"
log "arguments - list-available: [${arg_list_available}]"
log "arguments - multilib:       [${arg_multilib}]"
log "arguments - mode:           [${arg_mode}]"

# --- toolchain PPAs ---

# Launchpad PPAs, each described by apt/<name>.sources and apt/<name>.pref beside this script.
#   Each serves its own majors, and which ones differs per codename.
#   apt resolves a major served by several to its highest version, so the order carries no meaning.
gcc_apt_sources=(
    gcc-ppa
    gcc-test
)

# The repository URL in apt/<name>.sources.
apt_source_uri(){
    apt_file "$1.sources" | sed -n 's/^URIs: //p'
}

# The codename of the Ubuntu release, or of the one a derivative is built on.
ubuntu_codename(){
    ( . /etc/os-release && echo "${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}" )
}

# apt-helper ships with apt, where curl and wget may both be missing.
# A 404 is an answer rather than a failure: the PPA has nothing for that codename or architecture, and no file is written.
# A file gzip cannot read, truncated or a proxy's own page, is a failure: it says nothing about what the PPA serves.
download_ppa_index(){
    local url="$1" destination="$2"
    local output

    output=$(LC_ALL=C /usr/lib/apt/apt-helper download-file "${url}" "${destination}" 2>&1 \
        && gzip -t "${destination}" 2>&1) && return 0
    rm -f "${destination}"
    grep -qE '^ +404 ' <<< "${output}" && return 0
    echo "${output}"
    return 1
}

# ppa_serves_gcc <uri> <codename> - 0: yes, 1: no, 2: could not be determined.
ppa_serves_gcc(){
    local uri="$1" codename="$2"
    local directory index status=1

    index="${uri}/dists/${codename}/main/binary-$(host_architecture)/Packages.gz"
    directory=$(mktemp -d)
    if ! run_with_retries "${max_attempts}" "reading the index of ppa [${uri}]" \
            download_ppa_index "${index}" "${directory}/Packages.gz"
    then
        status=2
    elif [ -f "${directory}/Packages.gz" ] \
      && gzip -dc "${directory}/Packages.gz" | grep -qE '^Package: gcc-[0-9]+$'
    then
        status=0
    fi
    rm -rf "${directory}"
    return "${status}"
}

# The part of a PPA's URL that does not change with its host: a PPA registered long ago can name ppa.launchpad.net.
ppa_path(){
    echo "${1#https://ppa.launchpadcontent.net}"
}

# Whether a file other than the one this script writes registers the PPA for this codename.
#   A file can name the PPA and not register it: an entry commented out, or disabled as a release upgrade leaves it.
#   So apt reads each file that names it. `--print-uris` fetches nothing, and `apt-get indextargets` omits a PPA never fetched.
is_ppa_registered_elsewhere(){
    local name="$1" uri="$2"
    local index file

    index="$(ppa_path "${uri}")/dists/${codename}/main/binary-$(host_architecture)/Packages"
    while read -r file; do
        apt-get update --print-uris -o Dir::Etc::sourcelist="${file}" -o Dir::Etc::sourceparts=/dev/null 2>/dev/null \
            | grep -F "${index}" > /dev/null && return 0
    done < <(grep -rlF --include='*.list' --include='*.sources' --exclude="toolchain-${name}.sources" \
        "$(ppa_path "${uri}")" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null)
    return 1
}

# A PPA registered by other means keeps the priorities its owner gave it.
#   Registering it twice is also an error to apt, which refuses one repository signed by two different keyrings.
register_ppa(){
    local name="$1" uri="$2"

    is_ppa_registered_elsewhere "${name}" "${uri}" && return 0
    log "adding ppa: [${uri}] ..."
    install_apt_preferences "${name}.pref" \
        || error "restricting ppa [${uri}] to GCC failed"
    install_apt_source "${name}.sources" gcc.asc "${codename}" \
        || error "adding ppa [${uri}] failed"
}

# Whether apt holds the PPA's index for this codename.
has_ppa_index(){
    LC_ALL=C apt-cache policy 2>/dev/null | grep -F "$(ppa_path "$1") ${codename}/" > /dev/null
}

# Without one of these PPAs the distribution's own gcc is the only candidate,
#   so an unknown answer is fatal: carrying on could install an older compiler than the one the PPA serves.
# Unless apt already holds the index of one of them: a run that got an answer for each registered those that serve GCC,
#   so an outage must not block a re-run.
# That is why nothing is registered before every PPA is checked.
codename=$(ubuntu_codename)
checked_ppas=()
selected_ppas=()
unknown_ppas=()
declare -A names_to_register=()
for name in "${gcc_apt_sources[@]}"; do
    uri=$(apt_source_uri "${name}")
    [ -n "${uri}" ] || error "no repository URL in [${name}.sources]"
    checked_ppas+=("${uri}")
    ppa_status=0
    ppa_serves_gcc "${uri}" "${codename}" || ppa_status=$?
    case "${ppa_status}" in
        0 ) selected_ppas+=("${uri}")
            names_to_register["${uri}"]="${name}" ;;
        1 ) log "ppa [${uri}] serves no GCC for [${codename}], skipping" ;;
        * ) unknown_ppas+=("${uri}")
            if has_ppa_index "${uri}"; then selected_ppas+=("${uri}"); fi ;;
    esac
done
if [ ${#unknown_ppas[@]} -gt 0 ]; then
    indexed_ppas=()
    for uri in "${selected_ppas[@]}"; do
        if has_ppa_index "${uri}"; then indexed_ppas+=("${uri}"); fi
    done
    [ ${#indexed_ppas[@]} -gt 0 ] \
        || error "cannot tell whether [${unknown_ppas[*]}] serves GCC for [${codename}]"
    warning "cannot tell whether [${unknown_ppas[*]}] serves GCC for [${codename}] - carrying on with the index apt holds for [${indexed_ppas[*]}]"
fi
[ ${#selected_ppas[@]} -gt 0 ] \
    || error "no PPA serves GCC for [${codename}] on [$(host_architecture)]. PPAs checked: [${checked_ppas[*]}]"
for uri in "${!names_to_register[@]}"; do
    register_ppa "${names_to_register[${uri}]}" "${uri}"
done

# Refreshed on every run, not only when a PPA was just added:
#   re-running for an installed major is how it moves to the build the PPAs serve now,
#   and against a stale index apt would resolve the version already installed.
# A failed refresh is a warning: apt-get update fails when any one source does, after refreshing every source it could reach,
#   so an unrelated broken repository must not block a re-run.
# APT::Update::Error-Mode=any, the setting behind --error-on=any, makes a transient error (a timeout, a 5xx) fail the refresh:
#   by default apt-get update only prints a W: line and exits 0, so a stale index would pass for a fresh one.
#   Passed as a key rather than the flag: apt before 2.1.16 - focal has 2.0 - ignores an unknown key and rejects an unknown flag,
#   and on such apt a transient error still passes as a refresh.
# No index for a selected PPA is fatal, and retried as a failed refresh:
#   a PPA registered but never fetched - just added, or its lists wiped as an image stage does - leaves its majors to an older source.
ppas_without_index(){
    local ppa
    for ppa in "${selected_ppas[@]}"; do
        has_ppa_index "${ppa}" || echo "${ppa}"
    done
}
refresh_apt_index(){
    apt-get update -qqy -o Acquire::Retries=${max_attempts} -o APT::Update::Error-Mode=any && [ -z "$(ppas_without_index)" ]
}
if ! run_with_retries "${max_attempts}" "refreshing the apt index" refresh_apt_index; then
    missing_ppas=$(ppas_without_index)
    [ -z "${missing_ppas}" ] || error "apt holds no index for [$(echo ${missing_ppas})] after refreshing the apt index"
    warning "refreshing the apt index failed - the sources that failed keep their previous index, so an installed major may not move to its newest build"
fi

# --- runtime mode ---
#   Answered here, above the version machinery, because it has no version to resolve:
#       libstdc++6 and libgcc-s1 are one-per-system packages carrying no major in their name,
#       so `--versions` selects nothing, and the "empty versions range" error would fire on a well-formed request.
#   These are the two packages the image validation gate expects from these PPAs,
#   so naming them here keeps that one fact in one place (scripts/checks/details/package-origins.sh).
if [[ "${arg_mode}" == 'runtime' ]]; then
    log "installing the C++ runtime libraries ..."
    apt-get install -qq -y --no-install-recommends -o Acquire::Retries=${max_attempts} \
            libstdc++6 libgcc-s1                                                       \
        || error "installation of the runtime libraries failed"
    warn_on_gcc_snapshots
    exit 0
fi

# --- list versions ---
gcc_version_available_regex='^gcc-\K([0-9]{1,2})(?=/)'

# apt translates the `Candidate:` label.
candidate_gcc_version(){
    LC_ALL=C apt-cache policy "gcc-$1" 2>/dev/null | awk '$1 == "Candidate:" { print $2; exit }'
}

# --- which versions ---
# The one `apt` left in this script: apt-get has no `list` subcommand.
#   Its stderr is discarded, which is where `apt` puts its unstable-CLI warning.
all_gcc_versions_available=$(apt list --all-versions 2>/dev/null | grep -oP "${gcc_version_available_regex}" | sort -n -u)
if [ "$arg_versions" = 'all' ]; then
    gcc_versions=$all_gcc_versions_available
elif [ "$arg_versions" = 'latest' ]; then
    gcc_versions=$(echo ${all_gcc_versions_available} | tr " " "\n" | tail -1)
elif [ "$arg_versions" = 'latest-stable' ]; then
    # The newest major served can be a trunk snapshot (16-20260315-...) long after upstream released it.
    gcc_versions=$(release_majors "${all_gcc_versions_available}" candidate_gcc_version | tail -1)
elif [[ "$arg_versions" =~  ^\>=[0-9]+$ ]]; then
    from_version=$(echo "${arg_versions}" | grep -oP '^>=\K([0-9])+$')
    log "using user-provided rule: >=[$from_version]"
    if [ -z "$from_version" ]; then
        error "invalid version='>=[0-9]+' value"
    fi
    gcc_versions=$(echo "$all_gcc_versions_available" | awk "\$1 >= ${from_version}")
elif [[ "$arg_versions" =~  ^[0-9]+( [0-9]+)*$ ]]; then
    log "using user-provided version(s) list: [${arg_versions}]"
    # One per line, as the selectors resolve them: the install loop reads one major per line.
    gcc_versions=$(tr ' ' '\n' <<< "${arg_versions}")
elif [ ! -z "$arg_versions" ]; then
    error "invalid value for argument version [${arg_versions}]"
fi

# Fatal here, unlike llvm.sh, which logs and exits 0: apt holds an index for every selected PPA, checked above,
# so an empty range means they serve nothing the request selects - `latest-stable` while they serve no release.
if [ -z "$gcc_versions" ]; then
    error "empty request versions range, nothing to do. Available versions: [$(echo ${all_gcc_versions_available})], requested versions: [${arg_versions}]"
fi
if [[ ! $(echo -n $gcc_versions) =~  ^[0-9]+( [0-9]+)*$ ]]; then
    error "invalid versions range: [$gcc_versions]"
fi

## --- list mod ? ---
if [[ ${arg_list_available} == 1 ]]; then
    print_versions "${arg_format}" "${gcc_versions}" candidate_gcc_version
    exit 0
fi

log "GCC version(s) to be installed: [${gcc_versions}]"

# The kernel headers sit in a per-architecture directory that -m32 and -mx32 do not search,
#   so any header that reaches <asm/...>, <iostream> included, fails to compile there.
# Debian's `gcc-multilib` links /usr/include/asm instead, and conflicts with every cross compiler binutils.sh installs.
#   Those search /usr/include too, so that link hands them the x86 version of a header their target lacks.
# One link per header, in a real directory: `linux-libc-dev:i386` ships the same paths,
#   and through a link to the directory, removing that package deletes the host's own headers.
link_asm_headers(){
    local compiler="gcc-$1"
    local headers abi directory header

    headers="/usr/include/$("${compiler}" -print-multiarch)/asm"
    for abi in -m32 -mx32; do
        directory="/usr/include/$("${compiler}" "${abi}" -print-multiarch)/asm"
        install -d -m 0755 "${directory}" || return 1
        for header in "${headers}"/*; do
            [ -e "${directory}/${header##*/}" ] || ln -sfn "${header}" "${directory}/" || return 1
        done
    done
}

# --- installations ---
mapfile -t gcc_versions_to_install < <(echo -n "$gcc_versions")

for version in "${gcc_versions_to_install[@]}"; do
    log "installing ${version} ..."

    previous_version=$(installed_gcc_version "${version}")
    apt-get install -qq -y --no-install-recommends -o Acquire::Retries=${max_attempts} \
            gcc-${version} g++-${version}                                              \
        || error "installation of [${version}] failed"
    current_version=$(installed_gcc_version "${version}")
    if [ -n "${previous_version}" ] && [ "${previous_version}" != "${current_version}" ]; then
        log "gcc-${version} upgraded: [${previous_version}] -> [${current_version}]"
    fi
    if [[ ${arg_multilib} == 1 ]]; then
        # multilib availability is environmental:
        #   It lags for brand-new toolchain versions, and does not exist on non-amd64 hosts.
        #   So a default (implicit) request is best-effort - skip with a warning - while an explicit --multilib=yes is honored strictly and fails hard if unavailable.
        if ! apt-get install -qq -y --no-install-recommends -o Acquire::Retries=${max_attempts} \
                gcc-${version}-multilib g++-${version}-multilib                                 \
        ; then
            if [[ ${arg_multilib_explicit} == 1 ]]; then
                error "multilib for [${version}] explicitly requested (--multilib) but not available"
            fi
            warning "multilib for [${version}] not available, skipping"
        else
            link_asm_headers "${version}" || error "linking the <asm/...> headers for multilib failed"
        fi
    fi
    # NOTE: no cross-target alternative is registered here.
    #   The per-target `g++-<triplet>` toolchains are binutils.sh's, and they are not published uniformly across majors.
    update-alternatives --quiet                                                        \
            --install /usr/bin/gcc       gcc       /usr/bin/gcc-${version} ${version}  \
            --slave   /usr/bin/g++       g++       /usr/bin/g++-${version}             \
            --slave   /usr/bin/gcov      gcov      /usr/bin/gcov-${version}            \
            --slave   /usr/bin/gcov-tool gcov-tool /usr/bin/gcov-tool-${version}       \
        || error "update-alternatives of [${version}] failed"

done

warn_on_gcc_snapshots

# --- summary ---
gcc_versions=$(list_installed_gcc_versions)
log "GCC versions now detected: [$(echo -e $(list_installed_gcc_versions))]" 
echo -e "${gcc_versions}" # result for the caller

# --- Create aliases ---
arg_alias=$(to_boolean "${arg_alias}")

if [[ "${arg_alias}" == 1 ]]; then
    log "alias: adding aliases for [bash zsh]"
    [[ -f '/etc/bash.bashrc' ]] && echo gcc_versions=\'${gcc_versions}\' >> /etc/bash.bashrc;
    [[ -f '/etc/zsh/zshrc' ]]   && echo gcc_versions=\'${gcc_versions}\' >> /etc/zsh/zshrc;
fi

exit 0;
