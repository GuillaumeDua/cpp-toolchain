# =============================================================================================
# This file is part of https://github.com/GuillaumeDua/cpp-toolchain
# License: see https://github.com/GuillaumeDua/cpp-toolchain/blob/main/LICENSE
#
# One copy of each helper the scripts under scripts/ share.
#
# The public scripts - scripts/install/*.sh, and the three that scripts/checks/README.md tells you to
# wget - have to work as standalone scripts. Each carries its own copy of the helpers it uses.
# The internal scripts already read their siblings by relative path, so they source this file instead.
#
# compose_standalone.py, beside this file, builds them:
#     python3 scripts/internal/host/compose_standalone.py scripts/install/gcc.sh > gcc.sh
# It inlines only the helpers a script calls. The build gate composes all of them and runs each one
# in an empty directory, and each release attaches the results.
#
# What a caller brings itself:
#
#   retry_backoff_seconds   required by run_with_retries. How long to wait between attempts, which
#                           has to outlast the throttling window of the host that script downloads
#                           from, and those differ. Deliberately left undefined here: under
#                           `set -u`, a script that forgets it stops at the first retry instead of
#                           retrying with no wait.
#   error_diagnosis()       optional. error() calls it before exiting, to print the repository and
#                           the arguments that script works with. A no-op when nothing defines it.
#                           Cleanup is not a hook: register `trap <your cleanup> EXIT`, which covers
#                           the paths that never reach error() as well.
#
# Sourced, never executed, hence no shebang.
# =============================================================================================

# A caller that sets one of these before sourcing keeps its value, and an option parser below the
# source line overwrites arg_silent the same way.
: "${this_script_name:=$(basename "$0")}"
: "${arg_silent:=1}"

# dpkg is the authority inside the images, and absent outside them - package_of answers [-] there.
has_dpkg=0
command -v dpkg-query >/dev/null 2>&1 && has_dpkg=1

# For the gate scripts, which tally rather than stop at the first problem.
failures=0

die() { echo "[${this_script_name}] error: $*" >&2; exit 1; }

fail() { echo "[${this_script_name}] FAIL: $*" >&2; failures=$((failures + 1)); }

pass() { echo "[${this_script_name}] ok:   $*"; }

finish(){
    local noun="$1" context="$2" success="$3"

    [ "${failures}" -eq 0 ] || die "${failures} ${noun} check(s) failed ${context}"

    echo "[${this_script_name}] ${success}"
    exit 0
}

error(){
    echo -e "[${this_script_name}]: $*" >&2
    # The customization point: a script defines error_diagnosis to report the repository and the
    # arguments it works with. Tested here rather than defaulted above, so the hook works whichever
    # side of the source line the script defines it on, and survives being inlined by
    # compose_standalone.py, which carries functions and not the statements between them.
    declare -F error_diagnosis >/dev/null && error_diagnosis
    exit 1
}

warning(){
    echo -e "[${this_script_name}]: $*" >&2
}

log(){
    if [[ "${arg_silent}" == 1 ]]; then
        return 0;
    fi
    echo -e "[${this_script_name}]: $*"
    return 0
}

to_boolean(){
    if [[ $# != 1 ]]; then
        error "$0: missing argument"
    fi
    case "$1" in
        [Yy]|[Yy][Ee][Ss]|1|[Tt][Rr][Uu][Ee]) echo 1;;
        [Nn]|[Nn][Oo]|0|[Ff][Aa][Ll][Ss][Ee]) echo 0;;
        *)
            error "to_boolean: invalid conversion from [$1] to boolean"
            ;;
    esac
}

# Runs a command quietly, replaying its output only if it fails.
run(){
    local what="$1"; shift
    local output streamed=0 status=0

    output=$(mktemp)
    if [[ "${arg_silent}" == 0 ]]; then
        # stderr, because stdout carries the result to the caller.
        streamed=1
        "$@" 2>&1 | tee "${output}" >&2
        status=${PIPESTATUS[0]}
    else
        "$@" > "${output}" 2>&1 || status=$?
    fi

    if [ "${status}" -eq 0 ]; then
        rm -f "${output}"
        return 0
    fi

    {
        echo -e "[${this_script_name}]: ${what} failed - exit status [${status}]"
        echo -e "[${this_script_name}]: command: [$*]"
        if [ "${streamed}" -eq 0 ]; then
            echo -e "[${this_script_name}]: --- output ---"
            cat "${output}"
            echo -e "[${this_script_name}]: --- end of output ---"
        fi
    } >&2
    rm -f "${output}"
    return "${status}"
}

# `run`, timed. Reported on failure too, and through echo so a silent caller still gets the number.
timed(){
    local started=${SECONDS} status=0

    run "$@" || status=$?
    echo "[${this_script_name}]: $1 took $(( SECONDS - started ))s"
    return "${status}"
}

# A third-party host can refuse a request transiently - that should not sink a whole image build.
# Every step retried here is idempotent, and only the last attempt reports.
run_with_retries(){
    local attempts="$1" what="$2"; shift 2
    local attempt=1

    while [ "${attempt}" -lt "${attempts}" ]; do
        "$@" > /dev/null 2>&1 && return 0
        warning "${what} failed - retrying in $(( attempt * retry_backoff_seconds ))s (attempt $(( attempt + 1 ))/${attempts})"
        sleep $(( attempt * retry_backoff_seconds ))
        attempt=$(( attempt + 1 ))
    done
    run "${what}" "$@"
}

# The majors a --versions selector picks out of the ones actually available, one per line.
# `latest-stable` resolves as `latest` here: a caller narrows the list to releases first (release_majors),
# or refuses the selector when its list cannot tell - llvm.sh reading dpkg rather than the upstream index.
select_versions(){
    local selector="$1"
    local versions="$2"

    case "${selector}" in
        all )
            echo "${versions}" ;;
        latest | latest-stable )
            echo "${versions}" | tail -1 ;;
        '>='[0-9]* )
            local from
            from=$(echo "${selector}" | grep -oP '^>=\K[0-9]+$')
            [ -n "${from}" ] || error "invalid version='>=[0-9]+' value: [${selector}]"
            echo "${versions}" | awk -v from="${from}" '$1 >= from' ;;
        * )
            [[ "${selector}" =~ ^[0-9]+( [0-9]+)*$ ]] \
                || error "invalid value for argument version [${selector}]"
            local requested
            for requested in ${selector}; do
                if grep -qx -- "${requested}" <<< "${versions}"; then
                    echo "${requested}"
                fi
            done ;;
    esac
}

# A Debian version names a release when its upstream part opens with <major>.<minor>.<patch>.
# The two compiler repositories spell a pre-release build otherwise:
#   the toolchain PPA a trunk snapshot as `16-20260315-1ubuntu1~24~ppa1`,
#   apt.llvm.org its development suite as `1:24~++20261219082410+f11cb31a3155-1~exp1~...`.
is_release_version(){
    [[ "${1#*:}" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]
}

# The version dpkg has installed for a package, or nothing when it is not installed.
installed_package_version(){
    dpkg-query --show --showformat='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null \
      | awk '$1 == "installed" { print $2; exit }'
}

# release_majors <majors> <version_reader> - those of <majors> whose version is a release, one per line.
#   <version_reader> is a function that prints the version of the major it is given.
release_majors(){
    local major
    for major in $1; do
        if is_release_version "$("$2" "${major}")"; then
            echo "${major}"
        fi
    done
}

# print_versions <majors|full> <majors> <version_reader> - a --list-* answer, in the --format asked for.
#   majors: <majors> as given.
#   full:   one `<major> <Debian version> <release|snapshot>` row per major.
print_versions(){
    local format="$1" majors="$2" reader="$3"
    local major version status

    [ -n "${majors}" ] || return 0
    if [ "${format}" = 'majors' ]; then
        echo "${majors}"
        return 0
    fi
    for major in ${majors}; do
        version=$("${reader}" "${major}")
        # Classifying an empty version would report it as a snapshot.
        [ -n "${version}" ] || error "no version found for major [${major}]"
        status='snapshot'
        is_release_version "${version}" && status='release'
        echo "${major} ${version} ${status}"
    done
}

# Warns, once per GCC source version, about the installed packages built from a GCC source that is not a release.
#   The runtime libraries (libstdc++6, libgcc-s1, libasan8, their lib32/libx32 builds, ...) are one package
#   each per system, and per target for the cross ones, and the toolchain PPA builds them only from the newest GCC source it carries,
#   so they can be a trunk snapshot while every compiler installed is a release.
#   A warning and not a failure: the PPA serves no other build of them, and a newer runtime still runs
#   what an older g++ compiled.
warn_on_gcc_snapshots(){
    local snapshots version
    snapshots=$(dpkg-query --show --showformat='${db:Status-Status} ${source:Package} ${Version} ${Package}\n' 2>/dev/null \
      | awk '$1 == "installed" && $2 ~ /^gcc-[0-9]+(-cross(-ports)?)?$/ { print $3, $4 }')

    for version in $(awk '{ print $1 }' <<< "${snapshots}" | sort -u); do
        is_release_version "${version}" && continue
        warning "built from a GCC trunk snapshot [${version}], not a release:" \
                "[$(awk -v version="${version}" '$1 == version { print $2 }' <<< "${snapshots}" | paste -sd' ' -)]"
    done
}

# apt_file <name> - prints a file of the apt/ directory beside the calling script.
#   compose_standalone.py replaces this body with one that carries the files, so a caller reads them through here only.
apt_file(){
    cat -- "$(dirname -- "$(readlink -f -- "$0")")/apt/$1"
}

# install_apt_source <name> <key> <codename> - registers the repository <name> describes, signed by <key>.
#   Both land under /etc/apt prefixed with `toolchain-`, the path the `Signed-By` in <name> has to spell.
#   The key is a file of its own: apt before 2.3.10 - focal has 2.0 - does not read one embedded in `Signed-By`.
install_apt_source(){
    local name="$1" key="$2" codename="$3"
    local content

    install -d -m 0755 /etc/apt/keyrings || return 1
    content=$(apt_file "${key}") || return 1
    write_apt_file "/etc/apt/keyrings/toolchain-${key}" "${content}" || return 1
    content=$(apt_file "${name}") || return 1
    write_apt_file "/etc/apt/sources.list.d/toolchain-${name}" "${content//@CODENAME@/${codename}}"
}

# install_apt_preferences <name> - installs the pinning rules <name> holds.
install_apt_preferences(){
    local content

    content=$(apt_file "$1") || return 1
    write_apt_file "/etc/apt/preferences.d/toolchain-$1" "${content}"
}

# Readable by all whatever the umask: apt drops to an unprivileged user to verify an index.
write_apt_file(){
    printf '%s\n' "$2" > "$1" && chmod 0644 "$1"
}

# binutils reads the SONAME straight out of the ELF. A runtime image ships none of it, so the name
# up to the major stands in - an approximation, whose limits scripts/checks/README.md states.
soname_of(){
    [ -f "$1" ] || { printf '%s' '-'; return; }

    local soname=''
    command -v objdump >/dev/null 2>&1 \
      && soname=$(objdump -p "$1" 2>/dev/null | awk '$1 == "SONAME" { print $2; exit }')

    [ -n "${soname}" ] \
      || { command -v readelf >/dev/null 2>&1 \
        && soname=$(readelf -d "$1" 2>/dev/null \
          | sed -n 's/.*SONAME.*\[\(.*\)\].*/\1/p' | head -n 1); }

    [ -n "${soname}" ] \
      || soname=$(sed 's|.*/||; s|\(\.so\.[0-9][0-9]*\).*|\1|' <<< "$1")

    printf '%s' "${soname:--}"
}

# The greatest symbol version an ELF exposes. readelf is the direct read, but a runtime image
# ships no binutils, and grepping the binary for the same strings agrees with it exactly.
max_symbol_version(){
    local found=''
    command -v readelf >/dev/null 2>&1 \
      && found=$(readelf --version-info "$1" 2>/dev/null \
        | grep -oE "$2_[0-9][0-9.]*" | sort -uV | tail -n 1)

    [ -n "${found}" ] \
      || found=$(LC_ALL=C grep -ao "$2_[0-9][0-9.]*" "$1" 2>/dev/null | sort -uV | tail -n 1)

    printf '%s' "${found:--}"
}

# The architecture as dpkg names it, the spelling an upstream release asset is keyed by.
# dpkg is the authority inside the images; outside them the kernel's own name stands in, mapped
# where the two spellings differ and passed through where they do not.
host_architecture(){
    if command -v dpkg >/dev/null 2>&1; then
        dpkg --print-architecture
        return
    fi

    case "$(uname -m)" in
        x86_64 )  echo 'amd64' ;;
        aarch64 ) echo 'arm64' ;;
        * )       uname -m ;;
    esac
}

package_of(){
    [ "${has_dpkg}" -eq 1 ] || { printf '%s' '-'; return; }

    local package
    package=$(dpkg -S "$1" 2>/dev/null | head -n 1 | sed 's/:.*//')
    printf '%s' "${package:--}"
}

# Debian versions carry an epoch and a revision around the upstream release,
# and only the release in the middle is what a developer calls the version.
upstream_version(){
    local version="${1#*:}"
    printf '%s' "${version%%[-~]*}"
}

version_of_package(){
    [ "$1" != '-' ] || { printf '%s' '-'; return; }

    local version
    version=$(dpkg-query -W -f='${Version}' "$1" 2>/dev/null)
    version=$(upstream_version "${version}")
    printf '%s' "${version:--}"
}

# Candidate library paths on stdin, resolved and deduplicated, one real file per line.
# Resolving first is what stops /lib and /usr/lib - the same directory on a merged-usr host -
# reporting one library twice.
unique_library_files(){
    local file real
    local -A seen=()

    while read -r file; do
        real=$(readlink -f "${file}" 2>/dev/null)
        [ -f "${real}" ] || continue
        [ -z "${seen[${real}]:-}" ] || continue
        seen[${real}]=1
        printf '%s\n' "${real}"
    done
}
