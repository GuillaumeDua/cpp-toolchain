# =============================================================================================
# cpp-toolchain - multi-stage build
#
#   Published stages, each selectable via `docker build --target <stage>`:
#     runtime         : minimal C++ runtime (libc/libgcc/libstdc++/libc++) - deploy base for compiled binaries
#     build           : runtime + compilers, build systems and dependency managers - CI/compile image
#     static-analysis : build   + the full LLVM toolchain, cppcheck, iwyu
#     documentation   : build   + doxygen, graphviz, lcov
#     dev             : the whole set + dynamic analysis, debugger, editors, shells - full dev environment
#
#   The stages form a diamond rather than a chain: `static-analysis` and `documentation` both sit on
#   `build`, and `dev` inherits `static-analysis` and installs the documentation tools on top.
#   The file ends with an unnamed `FROM dev`, so a bare `docker build .` builds `dev`.
#
#   The validate-* stages are the image validation gate.
#   Nothing published inherits them - see docs/IMAGES_VALIDATION.md.
#
#   SSH remote access is an opt-in extra layer, built separately on top of the `dev` image via
#   .devcontainer/ssh_support.dockerfile (its docker-compose.yaml `ssh` profile; docs/IMAGES.md#remote-ssh).
# =============================================================================================

# ---------------------------------------------------------------------------------------------
# Pinned versions - the single source of truth for the versions these images request.
#
#   Every version is pinned and `# renovate:`-annotated,
#   so Renovate owns the updates and this block is what each release note lists: scripts/internal/host/render_manifest.py reads these same lines.
#   A pin is not always an exact version: GCC_VERSIONS and LLVM_VERSIONS name a major, and apt resolves the patch level at build time.
#
#   Declared once, before the first FROM, and re-declared bare (`ARG LLVM_VERSIONS`) in each stage that needs one.
#   A per-stage default would be a second value for Renovate to keep in step.
#
#   The annotation must sit directly above its ARG,
#   and follow the field order datasource / depName / versioning / extractVersion - that is what renovate.json's custom manager matches.
#   Values must be unquoted: it captures `\S+`, so quotes would be read as part of them.
# ---------------------------------------------------------------------------------------------

# Base image.
#   Tracked by its own renovate.json manager rather than the annotation above,
#   because a digest pin needs currentValue and currentDigest captured separately.
ARG BASE_IMAGE=ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd

# Ubuntu archive snapshot (https://snapshot.ubuntu.com).
#   freezes apt to a point in time, so the distro packages installed below resolve identically on every rebuild without pinning each one.
#   The only pin Renovate cannot own - a datasource must enumerate available versions,
#   and the service accepts any timestamp without publishing an index.
#   Bumped by .github/workflows/ubuntu-snapshot.yml.
ARG UBUNTU_SNAPSHOT=20261225T000000Z

# GCC, from ppa:ubuntu-toolchain-r/ppa.
#   Only major versions exist as packages (g++-15).
#   Renovate reads the PPA's published sources (renovate.json's `toolchain-ppa-gcc` custom datasource) rather than gcc-mirror's release tags:
#   the PPA can serve a major as a dated trunk snapshot (16-20260315) months after upstream tagged its release,
#   and the datasource proposes a major only once the PPA serves a release of it.
#   The PPA and the `distro_series` in its URL have to move with BASE_IMAGE's Ubuntu release.
# renovate: datasource=custom.toolchain-ppa-gcc depName=gcc-mirror/gcc
ARG GCC_VERSIONS=15

# LLVM/Clang, from apt.llvm.org.
#   Major only, released tags only - llvm-project publishes release candidates (llvmorg-23.1.0-rc1) that would otherwise propose a major the apt repo lacks.
# renovate: datasource=github-releases depName=llvm/llvm-project extractVersion=^llvmorg-(?<version>\d+)\.\d+\.\d+$
ARG LLVM_VERSIONS=23

# include-what-you-use, built from source by scripts/build/iwyu.sh.
#   One release builds against one clang major, so this moves with LLVM_VERSIONS above.
#   A bump of one without the other fails the compile rather than shipping a mismatch.
# renovate: datasource=github-tags depName=include-what-you-use/include-what-you-use
ARG IWYU_VERSION=0.27

# CMake, from apt.kitware.com.
#   Renovate reads the apt index cmake.sh installs from, so it proposes a version only once Kitware has packaged it.
#   A GitHub release comes out before that package, and a bump tracked from it fails the build in between.
#   renovate.json's Kitware/CMake rule names the index, and its suite has to move with BASE_IMAGE's Ubuntu release.
#   extractVersion keeps the upstream x.y.z of an apt version, which cmake.sh resolves back against `apt-cache madison`.
# renovate: datasource=deb depName=Kitware/CMake extractVersion=^(?<version>\d+\.\d+\.\d+)-0kitware
ARG CMAKE_VERSION=4.5.2

# Ninja, from the pre-built binary upstream publishes per platform.
#   The archive's `ninja-build` stays at the version its Ubuntu release shipped, and the snapshot above freezes it there.
# renovate: datasource=github-releases depName=ninja-build/ninja extractVersion=^v(?<version>\d+\.\d+\.\d+)$
ARG NINJA_VERSION=1.13.2

# vcpkg release tag - dated, so loose versioning rather than semver.
# renovate: datasource=github-tags depName=microsoft/vcpkg versioning=loose
ARG VCPKG_VERSION=2026.10.16

# renovate: datasource=pypi depName=conan
ARG CONAN_VERSION=2.36.0

# Doxygen tags use underscores (Release_1_18_0) while the download asset uses dots - doxygen.sh derives both.
# renovate: datasource=github-releases depName=doxygen/doxygen versioning=regex:^Release_(?<major>\d+)_(?<minor>\d+)_(?<patch>\d+)$
ARG DOXYGEN_RELEASE=Release_1_19_0

# build2, from download.build2.org.
#   Renovate reads the version directories listed there (renovate.json's `build2` custom datasource) rather than GitHub tags:
#   v0.18.0 was tagged and never published, and no CI build turns OPT_IN_INTEGRATE_BUILD2 on to catch a bump to a version like it.
#   What build2.sh downloads is verified against the `sha256` sidecar published beside it rather than a hash pinned here, so a version bump stays a one-line change.
# renovate: datasource=custom.build2 depName=build2/build2-toolchain extractVersion=^(?<version>\d+\.\d+\.\d+)/$
ARG BUILD2_VERSION=0.18.1

# oh-my-zsh publishes no releases and no tags - a commit is the only stable identifier it has, so it
#   is pinned by SHA and Renovate follows the branch head via the git-refs datasource.
#   Matched by its own renovate.json manager: a digest pin needs currentDigest rather than
#   currentValue, which the annotation manager above cannot express.
# renovate: datasource=git-refs depName=https://github.com/ohmyzsh/ohmyzsh currentValue=master
ARG OHMYZSH_COMMIT=aa66aabd6b64e90c66d9e177bcd0d8e01c0201a5

# renovate: datasource=github-tags depName=romkatv/powerlevel10k extractVersion=^v(?<version>.+)$
ARG POWERLEVEL10K_VERSION=1.21.0

# An ARG rather than an ENV: an ENV would publish this staging path in the environment of every
# image from `build` up, and `dev` deletes the directory it names.
ARG TOOLCHAIN_TMP_DIR=/tmp/install_toolchain

# ---------------------------------------------------------------------------------------------
# Stage: runtime - minimal image able to run binaries produced by the `build` stage.
# ---------------------------------------------------------------------------------------------
FROM ${BASE_IMAGE} AS runtime
ARG DEBIAN_FRONTEND=noninteractive
ARG UBUNTU_SNAPSHOT
SHELL ["/bin/bash", "-c"]

# DESIGN: Every stage installs from one host, snapshot.ubuntu.com, which answers 503 under load.
#   `APT::Update::Error-Mode "any"` makes a transient fetch failure an error.
#   Its default, `persistent`, warns and carries on with the indices it fetched,
#   leaving the install to fail on a package the partial index never named, or to resolve against a stale one.
#   `Acquire::Retries` (apt.conf(5)) re-fetches a refused file.
#   The pause between attempts is `1 << n` seconds capped at `Acquire::Retries::Delay::Maximum`, default 30s,
#   so six attempts span a minute.
#   `Acquire::http::Timeout` (apt-transport-http(1)) "applies to the connection as well as the data timeout",
#   so a connection that stops delivering is dropped for the retry to replace,
#   while one that is merely slow keeps going.
#   Neither the backoff nor Error-Mode is in apt.conf(5): see `pkgAcquire::Worker::HandleFailure` and apt-pkg/update.cc.
#   Written as configuration rather than as flags on each `apt-get` line,
#   so a stage added later inherits it.
#   The scripts under scripts/install pass their own `-o Acquire::Retries=${max_attempts}`, which wins
#   for the installs they drive: `Retries` here is what the apt-get lines in this file get.
RUN printf 'APT::Update::Error-Mode "any";\nAcquire::Retries "6";\nAcquire::http::Timeout "30";\n' > /etc/apt/apt.conf.d/99-fetch-resilience

# DESIGN: every apt-get below that installs a package mounts /var/cache/apt as a build cache, so a
#   package already downloaded for this snapshot installs from the mount rather than from the pool
#   that answered 503.
#   WARNING: the two `apt-get clean` lines and the two validate stages must stay unmounted.
#   `clean` would empty the shared archive on every build, and the validate stages only refresh an
#   index, so a mount added there for consistency breaks the cache with nothing to show for it.
#   apt checks every file there against the index it just fetched, so an archive carried over from an
#   earlier build cannot change which bytes are installed.
#   The base image ships /etc/apt/apt.conf.d/docker-clean, whose post-invoke hooks delete
#   /var/cache/apt/archives/*.deb after every apt-get run, which would leave the mount empty.
#   Hook lists are additive, so the file has to be absent rather than overridden - it is moved aside
#   instead of deleted, and `dev` and `documentation` put the original bytes back at their tails.
#   /etc/apt is not a config directory, so nothing reads it where it lands and apt reports no notice.
#   Only that deletion is in the way, so the two Dir::Cache settings the same file carries are restated:
#   pkgcache.bin and srcpkgcache.bin stay off, and the mount holds nothing but the .debs it exists for.
#   Docker's example pairs the removal with `Binary::apt::APT::Keep-Downloaded-Packages "true"`
#   (https://docs.docker.com/reference/dockerfile/#run---mounttypecache) instead. That one is scoped to
#   the `apt` binary, which nothing here calls, and `apt-get` already keeps what it downloads.
RUN mv /etc/apt/apt.conf.d/docker-clean /etc/apt/docker-clean.disabled \
    && printf 'Dir::Cache::pkgcache "";\nDir::Cache::srcpkgcache "";\n' > /etc/apt/apt.conf.d/99-no-binary-caches

# apt -> Ubuntu archive snapshot, so every stage below installs from a frozen archive.
#
#   snapshot.ubuntu.com is HTTPS-only and the base image has no CA bundle, so ca-certificates comes from the live archive first.
#   That bootstrap drags openssl forward, and libssl-dev pins its runtime with `=`,
#   so every package is realigned onto the snapshot afterwards - downgrades included.
#
#   The temporary pin is what makes the downgrades possible:
#       at apt's default priority of 500 a repository never wins against an installed higher version,
#       so the realignment would degrade into an upgrade-only pass and leave the skew it exists to remove.
#   Only a priority above 1000 lets apt pick a lower version (apt_preferences(5)).
#
#   The pin is dropped again immediately: kept around, it would outrank the toolchain PPA added below,
#   and drag libstdc++6 and friends back down to their Ubuntu archive versions.
#
#   This is what prevents build failures such as "The following packages have unmet dependencies: libssl-dev : Depends: libssl3t64 (= 3.0.13-0ubuntu3.11) but 3.0.13-0ubuntu3.12 is to be installed"
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy                                                                             \
    && apt-get install -qqy --no-install-recommends ca-certificates                                 \
    && for src in /etc/apt/sources.list /etc/apt/sources.list.d/ubuntu.sources; do                  \
           [[ -f "${src}" ]] && sed -i -E                                                           \
               -e "s#https?://(archive|security)\.ubuntu\.com/ubuntu/?#https://snapshot.ubuntu.com/ubuntu/${UBUNTU_SNAPSHOT}/#g" \
               -e "s#https?://ports\.ubuntu\.com/ubuntu-ports/?#https://snapshot.ubuntu.com/ubuntu/${UBUNTU_SNAPSHOT}/#g" \
               "${src}";                                                                            \
           true;                                                                                    \
       done                                                                                         \
    && printf 'Package: *\nPin: origin "snapshot.ubuntu.com"\nPin-Priority: 1001\n'                 \
           > /etc/apt/preferences.d/99-snapshot-realign                                              \
    && apt-get update -qqy                                                                          \
    && apt-get dist-upgrade -qqy --allow-downgrades --no-remove                                     \
    && rm -f /etc/apt/preferences.d/99-snapshot-realign                                             \
    && echo "[C++ toolchain] apt frozen at snapshot ${UBUNTU_SNAPSHOT}"

# C++ runtime libraries:
#   both implementations (scripts/install/<compiler>.sh --mode=runtime),
#   each from the repository the `build` stage installs its compiler from:
#   - libstdc++ from the toolchain PPA
#   - libc++ from apt.llvm.org
#
#   Both are needed because `build` produces binaries against both:
#   - g++ and clang++ linking with libstdc++,
#   - `clang++ -stdlib=libc++` linking with libc++.
ARG TOOLCHAIN_TMP_DIR
# The helpers the installer below sources. Its own directory is ${TOOLCHAIN_TMP_DIR}/scripts,
#   so `../lib/shared.sh` resolves here - the same relative path the repository uses, which is why
#   this destination mirrors scripts/lib rather than naming a directory of its own.
COPY ./scripts/lib/shared.sh ${TOOLCHAIN_TMP_DIR}/lib/shared.sh

COPY ./scripts/install/gcc.sh  ${TOOLCHAIN_TMP_DIR}/scripts/gcc.sh
COPY ./scripts/install/apt/gcc* ${TOOLCHAIN_TMP_DIR}/scripts/apt/
COPY ./scripts/install/llvm.sh ${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG LLVM_VERSIONS
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    scripts_dir=${TOOLCHAIN_TMP_DIR}/scripts;                                               \
    echo -e "[C++ toolchain] Installing the C++ runtimes, libc++ from LLVM_VERSIONS=[$LLVM_VERSIONS] ..."; \
    apt-get update -qqy                                                                     \
    && apt-get install -qqy --no-install-recommends                                         \
        tzdata libc6                                                                        \
        gnupg software-properties-common wget lsb-release                                   \
    && chmod +x ${scripts_dir}/gcc.sh ${scripts_dir}/llvm.sh                                \
    && ${scripts_dir}/gcc.sh  --silent=yes --mode=runtime                                   \
    && ${scripts_dir}/llvm.sh --silent=yes --mode=runtime --versions="$LLVM_VERSIONS"       \
    && apt-get purge -y --auto-remove gnupg software-properties-common wget lsb-release     \
    && rm -rf ${TOOLCHAIN_TMP_DIR} /var/lib/apt/lists/*

WORKDIR /

CMD ["/bin/bash"]

# ---------------------------------------------------------------------------------------------
# Stage: build - everything required to compile C++ (compilers, build systems, dep managers).
# ---------------------------------------------------------------------------------------------
FROM runtime AS build
ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]

ARG TOOLCHAIN_TMP_DIR

# Basics / installation prerequisites
#   openssh-client (not the `ssh` metapackage) so no SSH server is shipped here:
#   remote access is an opt-in layer (see ssh_support.dockerfile).
#   sudo serves that same layer and has no caller in any published image:
#   it backs the sudoer `vscodeuser` that ssh_support.dockerfile adds.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends \
        ca-certificates debian-keyring                      \
        gpg gpg-agent gnupg                                 \
        software-properties-common lsb-release apt-utils    \
        python3                                             \
        wget openssh-client                                 \
        sudo tzdata curl libssl-dev                         \
        less tar zip unzip gzip                             \
        build-essential pkg-config                          \
        make                                                \
        ccache                                              \
        git                                                 \
    && rm -rf /var/lib/apt/lists/*

# Git: trust any bind-mounted repository regardless of its owner (disables Git's "dubious ownership" check).
#   Written system-wide to /etc/gitconfig, so it applies to every user and every downstream stage:
#       consumer CI that mounts a checkout owned by another UID can then run git with no extra setup.
#   Acceptable for an ephemeral CI/build image.
RUN git config --system --add safe.directory '*'

# C++ toolchain: native libc dev headers.
#   Cross-arch toolchains (opt-in, per target) are installed at the end of this stage by binutils.sh,
#   so the expensive layers below stay shared between the normal and cross-arch image variants.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends \
        libc6-dev                                              \
    && rm -rf /var/lib/apt/lists/*

# Build: CMake (https://apt.kitware.com/)
# The helpers the installer below sources. The `runtime` stage explains the destination path.
#   Copied again because `runtime` removes ${TOOLCHAIN_TMP_DIR} once its own install finishes.
COPY ./scripts/lib/shared.sh ${TOOLCHAIN_TMP_DIR}/lib/shared.sh

COPY ./scripts/install/cmake.sh ${TOOLCHAIN_TMP_DIR}/scripts/cmake.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG CMAKE_VERSION
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    script_path=${TOOLCHAIN_TMP_DIR}/scripts/cmake.sh;                          \
    echo -e "[C++ toolchain] Installing CMAKE_VERSION=[$CMAKE_VERSION] ..." ;   \
    chmod +x ${script_path}                                                     \
    && ${script_path} --silent=yes --alias=yes --versions="$CMAKE_VERSION"      \
    && rm -rf /var/lib/apt/lists/*

# Build: Ninja (https://ninja-build.org)
COPY ./scripts/install/ninja.sh ${TOOLCHAIN_TMP_DIR}/scripts/ninja.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG NINJA_VERSION
RUN script_path=${TOOLCHAIN_TMP_DIR}/scripts/ninja.sh;                          \
    echo -e "[C++ toolchain] Installing NINJA_VERSION=[$NINJA_VERSION] ..." ;   \
    chmod +x ${script_path}                                                     \
    && ${script_path} --silent=yes --versions="$NINJA_VERSION"

# Build: Bazel (https://bazel.build/install/ubuntu)
#   bazel.sh owns the apt repository registration and the amd64-only guard: the repository ships no
#   arm64 debs, so on another architecture the script installs nothing and the build carries on.
COPY ./scripts/install/bazel.sh ${TOOLCHAIN_TMP_DIR}/scripts/bazel.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG OPT_IN_INTEGRATE_BAZEL='no'
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    if [[ "${OPT_IN_INTEGRATE_BAZEL}" =~ ^([Yy]|[Yy][Ee][Ss]|1|[Tt][Rr][Uu][Ee])$ ]]; then    \
        script_path=${TOOLCHAIN_TMP_DIR}/scripts/bazel.sh;                                    \
        echo -e "[C++ toolchain] Installing Bazel ...";                                       \
        chmod +x ${script_path}                                                               \
        && ${script_path} --silent=yes                                                        \
        && rm -rf /var/lib/apt/lists/*;                                                       \
    fi

# Dependency managers
ARG VCPKG_VERSION
RUN \
    # vcpkg, from a release tag rather than `master`: GitHub's tarball for a tag is immutable,
    # so the same VCPKG_VERSION always yields the same tree.
    curl --fail --silent --show-error --location --retry 3 --output vcpkg.tar.gz \
        "https://github.com/microsoft/vcpkg/archive/refs/tags/${VCPKG_VERSION}.tar.gz" \
    && mkdir /opt/vcpkg                                         \
    && tar xf vcpkg.tar.gz --strip-components=1 -C /opt/vcpkg   \
    && /opt/vcpkg/bootstrap-vcpkg.sh -disableMetrics            \
    && ln -s /opt/vcpkg/vcpkg /usr/local/bin/vcpkg
ARG CONAN_VERSION
# conan through pipx, which works around pip's "error: externally-managed-environment".
#   pipx defaults to the installing user's ~/.local, which is /root/.local here: off the image's PATH,
#   and unreadable for any other user. PIPX_HOME and PIPX_BIN_DIR move the venv to /opt and the command to /usr/local/bin.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends \
        pipx                                                    \
    && (PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install "conan==${CONAN_VERSION}" > /dev/null) \
    && rm -rf /var/lib/apt/lists/*

# C++ toolchain: GNU/GCC
#   The apt-get update below fails the build when any source fails to refresh; gcc.sh's own refresh does not.
#   gcc.sh only needs its PPA to have an index, and the lists were wiped above,
#   so a failed Ubuntu archive would leave no index for libc6-dev-i386, which gcc-<N>-multilib depends on.
#   Multilib is requested explicitly on amd64, the only architecture here that has it:
#   gcc.sh skips a default request it cannot serve, and a download that fails once would publish an image without -m32.
COPY ./scripts/install/gcc.sh ${TOOLCHAIN_TMP_DIR}/scripts/gcc.sh
COPY ./scripts/install/apt/gcc* ${TOOLCHAIN_TMP_DIR}/scripts/apt/
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG GCC_VERSIONS
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy                                                       \
    && script_path=${TOOLCHAIN_TMP_DIR}/scripts/gcc.sh                        \
    && echo -e "[C++ toolchain] Installing GCC_VERSIONS=[$GCC_VERSIONS] ..."  \
    && chmod +x ${script_path}                                               \
    && multilib=$([[ "$(dpkg --print-architecture)" == amd64 ]] && echo yes || echo no) \
    && ${script_path} --silent=yes --alias=yes --multilib=${multilib} --versions="$GCC_VERSIONS"

# C++ toolchain: LLVM/Clang (https://apt.llvm.org/)
#   `--mode=minimalistic`: the compilers and their runtimes (libc++, sanitizers, OpenMP), nothing else.
#   The rest of the LLVM toolchain (clang-tidy, clang-format, clangd, lldb, scan-build, ...) is a static-analysis concern, wired up in that stage below and inherited by `dev`.
#   It is neither installed nor registered here, so this stage carries only what compiling needs.
COPY ./scripts/install/llvm.sh ${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG LLVM_VERSIONS
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    script_path=${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh;                           \
    echo -e "[C++ toolchain] Installing LLVM_VERSIONS=[$LLVM_VERSIONS] ..." ;   \
    chmod +x ${script_path}                                                     \
    && ${script_path} --silent=yes --alias=yes --mode=minimalistic --versions="$LLVM_VERSIONS"

# Build: Build2 (https://build2.org)
#   build2.sh prefers the binary package upstream publishes, and compiles from source where there is none.
#   Kept below the compilers because that fallback needs one.
#   BUILD2_VERSION is declared once at the top of this file (bumped by Renovate).
COPY ./scripts/install/build2.sh ${TOOLCHAIN_TMP_DIR}/scripts/build2.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG BUILD2_VERSION
ARG OPT_IN_INTEGRATE_BUILD2='no'
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    if [[ "${OPT_IN_INTEGRATE_BUILD2}" =~ ^([Yy]|[Yy][Ee][Ss]|1|[Tt][Rr][Uu][Ee])$ ]]; then    \
        script_path=${TOOLCHAIN_TMP_DIR}/scripts/build2.sh;                                   \
        echo -e "[C++ toolchain] Installing BUILD2_VERSION=[$BUILD2_VERSION] ...";            \
        chmod +x ${script_path}                                                               \
        && ${script_path} --silent=yes --versions="$BUILD2_VERSION";                          \
    fi

# C++ toolchain: per-target cross toolchain(s) via g++-<major>-<triplet>, for the majors GCC_VERSIONS resolves to
#   Pulls cross binutils + libc + libgcc + libstdc++, so C/C++ cross-compilation links; clang auto-detects it.
#   A target that has no cross-g++ of one of those majors fails the build.
#   Owned by binutils.sh, not gcc.sh (which owns --multilib).
#   Kept last in the stage so it is a single opt-in layer on top of the shared toolchain:
#       BINUTILS_TARGETS='' (the default) installs nothing - the lean/normal variant - while a triplet list builds the cross-arch variant.
COPY ./scripts/install/binutils.sh ${TOOLCHAIN_TMP_DIR}/scripts/binutils.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG BINUTILS_TARGETS=''
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    script_path=${TOOLCHAIN_TMP_DIR}/scripts/binutils.sh;                                              \
    echo -e "[C++ toolchain] Installing cross toolchains BINUTILS_TARGETS=[$BINUTILS_TARGETS] ...";    \
    chmod +x ${script_path}                                                                            \
    && gcc_versions=$(${TOOLCHAIN_TMP_DIR}/scripts/gcc.sh --list-installed --versions="$GCC_VERSIONS") \
    && ${script_path} --silent=yes --targets="$BINUTILS_TARGETS" --gcc-versions="${gcc_versions}"      \
    && rm -rf /var/lib/apt/lists/*

# Cleanup (keeps the published `build` image lean; `dev` re-runs `apt-get update` on top)
RUN apt-get clean && rm -rf /var/lib/apt/lists/*

WORKDIR /

CMD ["/bin/bash"]

# ---------------------------------------------------------------------------------------------
# Stages: validate-build / validate-runtime - the image validation gate. See docs/IMAGES_VALIDATION.md
#
#   Throwaway: nothing published inherits them, so no image gains a layer.
#
#   `apt-get update` is needed because each stage above ends by wiping /var/lib/apt/lists,
#   and the origin check reads what apt reports about the repository behind each installed package.
# ---------------------------------------------------------------------------------------------
#   scripts/ is copied whole rather than scripts/checks/details alone:
#       the checks ask gcc.sh and llvm.sh which compilers are installed (--list-installed),
#       and that only resolves if both directories keep their relative positions.
#   .dockerignore keeps scripts/internal out; scripts/lib, which the checks source, stays in.
#   It does not match scripts/checks/details, which is why the checks below are still in the build context.
FROM build AS validate-build
ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]
ARG GCC_VERSIONS
ARG LLVM_VERSIONS
ARG BINUTILS_TARGETS
COPY ./scripts/ /opt/cpp-toolchain-scripts/
COPY ./test/cxx_runtime.cpp /opt/cpp-toolchain-scripts/checks/details/
# This stage compiles and inspects; it executes nothing.
#   Every tree it produces is either run in `runtime`, the only place that proves anything, or not runnable there (`libstdcxx-cross`, `libstdcxx-m32`).
#   It leaves the standard libraries it compiled against behind,
#   so the stage that runs the binaries can name the missing library rather than only an unresolved symbol.
RUN apt-get update -qqy --error-on=any                                                                      \
    && bash /opt/cpp-toolchain-scripts/checks/details/package-origins.sh build                              \
    && bash /opt/cpp-toolchain-scripts/checks/details/toolchain-commands.sh                                 \
    && bash /opt/cpp-toolchain-scripts/checks/details/cxx-runtime.sh compile /validate                      \
    && bash /opt/cpp-toolchain-scripts/checks/details/cxx-runtime.sh inspect /validate                      \
    && bash /opt/cpp-toolchain-scripts/checks/details/cxx-stdlib-parity.sh record /validate/stdlib.expected \
    && rm -rf /var/lib/apt/lists/*
# Not root: a conan under /root answers for root alone. HOME, because conan creates its cache before it answers.
USER nobody
RUN HOME=/tmp conan --version

# The binaries are built by `build` and executed here,
#   the only arrangement that proves what `runtime` ships can still run what `build` produces.
#
#   Both stdlib sets cross over, `runtime` carrying libstdc++ and libc++,
#   so the whole matrix `build` can produce (g++, clang++, clang++ -stdlib=libc++) is exercised where it has to work.
FROM runtime AS validate-runtime
ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]
COPY --from=validate-build /validate/libstdcxx/      /validate/libstdcxx/
COPY --from=validate-build /validate/libcxx/         /validate/libcxx/
COPY --from=validate-build /validate/stdlib.expected /validate/stdlib.expected
COPY ./scripts/ /opt/cpp-toolchain-scripts/
# Parity first:
#   it names a version or ABI that drifted,
#   while the runs below would only report the same drift as a symbol that failed to resolve.
RUN apt-get update -qqy --error-on=any                                                                      \
    && bash /opt/cpp-toolchain-scripts/checks/details/package-origins.sh runtime                            \
    && bash /opt/cpp-toolchain-scripts/checks/details/cxx-stdlib-parity.sh verify /validate/stdlib.expected \
    && bash /opt/cpp-toolchain-scripts/checks/details/cxx-runtime.sh run /validate/libstdcxx                \
    && bash /opt/cpp-toolchain-scripts/checks/details/cxx-runtime.sh run /validate/libcxx                   \
    && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------------------------
# Stage: static-analysis - static-analysis tooling for CI / PR evaluation, on top of `build`.
#   Installs and registers the full LLVM toolchain - clang-tidy, etc. (the `build` stage took the
#   compilers only), and adds the dedicated static analyzers (cppcheck, iwyu).
# ---------------------------------------------------------------------------------------------
FROM build AS static-analysis
ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]
ARG TOOLCHAIN_TMP_DIR

# Dedicated static analyzers.
# TODO: sonarlint
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends \
        cppcheck \
    && rm -rf /var/lib/apt/lists/*

# C++ toolchain: LLVM/Clang - full toolchain (clang-tidy, clang-format, clangd, lldb, scan-build).
#   Re-runs llvm.sh in `--mode=full` to install the analysis tools and register them alongside the
#   clang/clang++ compilers the `build` stage already installed.
#   It fetches and runs the apt.llvm.org installer, which refreshes the apt index itself,
#    so the `rm -rf /var/lib/apt/lists/*` above costs it nothing.
# The helpers the installer below sources. The `runtime` stage explains the destination path.
#   `build` copies the same file and runs no cleanup, so this one overwrites it with the same bytes.
#   Kept so a later cleanup in `build` breaks neither this install nor `dev`'s, which sources these
#   helpers through doxygen.sh with no copy of its own.
COPY ./scripts/lib/shared.sh ${TOOLCHAIN_TMP_DIR}/lib/shared.sh

COPY ./scripts/install/llvm.sh ${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG LLVM_VERSIONS
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    script_path=${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh;                                   \
    echo -e "[C++ analysis] Installing LLVM tools LLVM_VERSIONS=[$LLVM_VERSIONS] ..." ; \
    chmod +x ${script_path}                                                             \
    && ${script_path} --silent=yes --alias=yes --mode=full --versions="$LLVM_VERSIONS"  \
    && rm -rf /var/lib/apt/lists/*

# Static analysis: include-what-you-use, from source.
#   The apt package is built against the archive's own clang, so it drags two more frontends in,
#   ~0.46 GB, to answer for a compiler this image does not have.
#   Here rather than in a builder stage: `--mode=full` above already installed the three -dev
#   packages the build reads, and they ship in this image anyway.
COPY ./scripts/build/iwyu.sh ${TOOLCHAIN_TMP_DIR}/scripts/iwyu.sh
ARG IWYU_VERSION
RUN script_path=${TOOLCHAIN_TMP_DIR}/scripts/iwyu.sh;                                        \
    echo -e "[C++ analysis] Building include-what-you-use IWYU_VERSION=[$IWYU_VERSION] ..." ; \
    chmod +x ${script_path}                                                                   \
    && ${script_path} --silent=yes --version="$IWYU_VERSION" --llvm-version="$LLVM_VERSIONS"

WORKDIR /

CMD ["/bin/bash"]

# ---------------------------------------------------------------------------------------------
# Stage: validate-static-analysis - the command half of the gate, on the stage that installs
#   analyzers over an already-registered toolchain. See docs/IMAGES_VALIDATION.md
#
#   Reads and exits, so it needs neither an apt index nor the test sources validate-build copies.
# ---------------------------------------------------------------------------------------------
FROM static-analysis AS validate-static-analysis
SHELL ["/bin/bash", "-c"]
ARG BINUTILS_TARGETS
COPY ./scripts/ /opt/cpp-toolchain-scripts/
RUN bash /opt/cpp-toolchain-scripts/checks/details/toolchain-commands.sh

# ---------------------------------------------------------------------------------------------
# Stage: documentation - documentation generation for CI, on top of `build`.
#   Needs the `build` toolchain (CMake `doc` targets, processing the checked-out sources) plus the
#   doxygen/graphviz generators and the coverage tooling both toolchains' `doc` targets can call.
# ---------------------------------------------------------------------------------------------
FROM build AS documentation
ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]
ARG TOOLCHAIN_TMP_DIR

# Coverage: install and register the unversioned Clang coverage commands (llvm-cov, llvm-profdata).
#   The `build` stage took the compilers only; re-run llvm.sh in `--mode=coverage` to add llvm-<N>
#   and its alternatives - the GCC side (gcov) already ships with GCC and lcov (`genhtml`) is
#   installed below.
# The helpers the installer below sources. The `runtime` stage explains the destination path.
#   Redundant with `build`'s copy, for the reason the `static-analysis` stage gives.
COPY ./scripts/lib/shared.sh ${TOOLCHAIN_TMP_DIR}/lib/shared.sh

COPY ./scripts/install/llvm.sh ${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh
WORKDIR ${TOOLCHAIN_TMP_DIR}
ARG LLVM_VERSIONS
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    script_path=${TOOLCHAIN_TMP_DIR}/scripts/llvm.sh;                                            \
    echo -e "[C++ coverage] Installing LLVM coverage tools LLVM_VERSIONS=[$LLVM_VERSIONS] ...";  \
    chmod +x ${script_path}                                                                      \
    && ${script_path} --silent=yes --alias=yes --mode=coverage --versions="$LLVM_VERSIONS"       \
    && rm -rf /var/lib/apt/lists/*

# Documentation: Doxygen (pre-built binary - Ubuntu's apt package lags upstream) + graphviz (`dot`).
#   lcov (`genhtml`) covers the GCC coverage path of CMake `doc` targets; gcov ships with GCC already.
ARG DOXYGEN_RELEASE
COPY ./scripts/install/doxygen.sh ${TOOLCHAIN_TMP_DIR}/scripts/doxygen.sh
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends graphviz lcov \
    && rm -rf /var/lib/apt/lists/*                                                    \
    && chmod +x ${TOOLCHAIN_TMP_DIR}/scripts/doxygen.sh                               \
    && ${TOOLCHAIN_TMP_DIR}/scripts/doxygen.sh "${DOXYGEN_RELEASE}"                   \
    && rm -rf /var/lib/apt/lists/*

# The base image's apt cleanup, restored for whoever runs apt in the published image: without it their
#   own installs keep every .deb, which is what it exists to prevent.
#   Only here and in `dev`, the two published stages nothing builds on top of - a stage with children
#   would re-arm the post-invoke deletion for their mounted installs and empty the archive.
#   Last layer of the stage, so no mounted apt-get runs under it. `validate-documentation` installs nothing.
RUN cp /etc/apt/docker-clean.disabled /etc/apt/apt.conf.d/docker-clean

WORKDIR /

CMD ["/bin/bash"]

# ---------------------------------------------------------------------------------------------
# Stage: validate-documentation - the same check over the sibling branch, which registers the
#   coverage commands (llvm-cov, llvm-profdata) through a third llvm.sh mode. See docs/IMAGES_VALIDATION.md
# ---------------------------------------------------------------------------------------------
FROM documentation AS validate-documentation
SHELL ["/bin/bash", "-c"]
ARG BINUTILS_TARGETS
COPY ./scripts/ /opt/cpp-toolchain-scripts/
RUN bash /opt/cpp-toolchain-scripts/checks/details/toolchain-commands.sh

# ---------------------------------------------------------------------------------------------
# Stage: dev - full development environment.
#   Inherits `static-analysis`, re-adds the `documentation` tools,
#   and layers on the interactive dev tooling (dynamic analysis, debugger, editors, shells, misc).
#   Published `-dev` / devcontainer.
# ---------------------------------------------------------------------------------------------
FROM static-analysis AS dev
ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-c"]
ARG TOOLCHAIN_TMP_DIR

# Tooling: documentation, dynamic analysis, debug, versioning extras, editors, misc.
#   `dev` inherits `static-analysis`, not its `documentation` sibling, so the documentation tools are installed here too.
#   A stage has a single FROM, and apt packages cannot be cleanly COPY --from'd.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends \
        # doxygen itself is installed as a pre-built binary below; graphviz -> `dot`, lcov -> coverage `genhtml`
        graphviz lcov                                       \
        valgrind                                            \
        gdb                                                 \
        subversion                                          \
        nano vim                                            \
        docker-compose-v2 jq ripgrep                        \
    # The package ships Compose as a docker CLI plugin, and this image has no docker CLI. The plugin also runs on its own.
    && ln -s /usr/libexec/docker/cli-plugins/docker-compose /usr/local/bin/docker-compose \
    && rm -rf /var/lib/apt/lists/*

# Documentation: Doxygen pre-built binary, for the same reason graphviz is installed above.
ARG DOXYGEN_RELEASE
COPY ./scripts/install/doxygen.sh ${TOOLCHAIN_TMP_DIR}/scripts/doxygen.sh
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    chmod +x ${TOOLCHAIN_TMP_DIR}/scripts/doxygen.sh \
    && ${TOOLCHAIN_TMP_DIR}/scripts/doxygen.sh "${DOXYGEN_RELEASE}" \
    && rm -rf /var/lib/apt/lists/*

# Tooling: shells - bash, zsh, with oh-my-zsh + the powerlevel10k theme and no plugins.
#   Installed directly rather than through zsh-in-docker, which hardcodes oh-my-zsh to `master` and
#   powerlevel10k to its default branch with no way to pin either - the two pieces most likely to move under a rebuild.
#   Which shell a dev container opens with is the client's setting, not this image's:
#   https://stackoverflow.com/questions/55987337/visual-studio-code-remote-containers-change-shell
#   TODO: compare this .zshrc against what zsh-in-docker generates for this configuration.
ARG OHMYZSH_COMMIT
ARG POWERLEVEL10K_VERSION
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    apt-get update -qqy && apt-get install -qqy --no-install-recommends \
        bash zsh locales                                                \
    && rm -rf /var/lib/apt/lists/*                                      \
    # oh-my-zsh, pinned by commit: the repository publishes no tags at all.
    && git clone --quiet https://github.com/ohmyzsh/ohmyzsh.git "${HOME}/.oh-my-zsh"                 \
    && git -C "${HOME}/.oh-my-zsh" checkout --quiet "${OHMYZSH_COMMIT}"                              \
    # powerlevel10k, pinned by release tag.
    && git clone --quiet --depth 1 --branch "v${POWERLEVEL10K_VERSION}"                              \
        https://github.com/romkatv/powerlevel10k.git                                                 \
        "${HOME}/.oh-my-zsh/custom/themes/powerlevel10k"                                             \
    && printf '%s\n'                                                    \
        "export LANG='en_US.UTF-8'"                                     \
        "export LANGUAGE='en_US:en'"                                    \
        "export LC_ALL='en_US.UTF-8'"                                   \
        "export TERM=xterm"                                             \
        ""                                                              \
        "##### Zsh/Oh-my-Zsh Configuration"                             \
        "export ZSH=\"${HOME}/.oh-my-zsh\""                             \
        ""                                                              \
        "ZSH_THEME=\"powerlevel10k/powerlevel10k\""                     \
        "plugins=()"                                                    \
        ""                                                              \
        "source \$ZSH/oh-my-zsh.sh"                                     \
        "POWERLEVEL9K_SHORTEN_STRATEGY=\"truncate_to_last\""            \
        "POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=(user dir vcs status)"       \
        "POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=()"                         \
        "POWERLEVEL9K_STATUS_OK=false"                                  \
        "POWERLEVEL9K_STATUS_CROSS=true"                                \
        > "${HOME}/.zshrc"

# Cleanup, and the base image's apt cleanup restored - see the `documentation` stage for why these two.
RUN apt-get clean \
    && rm -rf ${TOOLCHAIN_TMP_DIR} \
    && rm -rf /var/lib/apt/lists/* \
    && cp /etc/apt/docker-clean.disabled /etc/apt/apt.conf.d/docker-clean

WORKDIR /

CMD ["/bin/bash"]

# ---------------------------------------------------------------------------------------------
# Stage: validate-dev - the same check over the packages `dev` installs,
#   then a project built, tested and analyzed with the tools it ships. See docs/IMAGES_VALIDATION.md
# ---------------------------------------------------------------------------------------------
FROM dev AS validate-dev
SHELL ["/bin/bash", "-c"]
ARG BINUTILS_TARGETS
COPY ./scripts/ /opt/cpp-toolchain-scripts/
COPY ./test/project/ /opt/cpp-toolchain-scripts/checks/details/project/
RUN bash /opt/cpp-toolchain-scripts/checks/details/toolchain-commands.sh
# Normal variant only: a cross `dev` ships the same native tools, so a second run adds nothing but downloads that can fail.
RUN [ -n "${BINUTILS_TARGETS}" ] || bash /opt/cpp-toolchain-scripts/checks/details/project-build.sh

# A build that names no target builds the last stage in the file, which would otherwise be the check above.
FROM dev
