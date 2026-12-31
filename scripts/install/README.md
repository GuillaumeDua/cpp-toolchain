# Toolchain installation scripts

Scripts to install `CMake`, `GCC`, `LLVM/Clang`, cross-compilation `binutils` (+ cross-libc), `Doxygen`, `Bazel` and `build2`, reusable on any Debian/Ubuntu-based system.  
All take no dependency on each other and describe themselves with `--help`.
Each release publishes them as self-contained files; the copies here source their shared helpers from [../lib/shared.sh](../lib/shared.sh), so fetch the published one to run it outside a checkout - [scripts/README.md](../README.md#using-a-public-script-on-its-own) has the detail.
Installing needs root. The exceptions run as any user: the `--list-installed` and `--list-targets` query modes, answered from `dpkg`, and `doxygen.sh --prefix=<directory>`, which installs under a directory of the caller's choosing.

- `gcc.sh` and `llvm.sh` can install **multiple compiler versions side by side** in the same environment (one `apt-get install` per requested version, wired together with `update-alternatives`) - see their `--versions` option below.  
  Both default to `latest-stable`, i.e. a single version; pass a range (`>=11`), a list (`'11 12 13'`), or `all` to get more.
- `cmake.sh` does not have this multi-version story - see its own section below.
- `--silent` suppresses progress logs only: warnings and failures always reach `stderr`, and steps that touch the network are retried before giving up.

---

## `cmake.sh`

```bash
sudo ./cmake.sh [options]
```

Registers the [Kitware apt repository](https://apt.kitware.com/) (via its `kitware-archive.sh` bootstrap), then installs a single `cmake` version.
Unlike `gcc.sh`/`llvm.sh`, CMake has no side-by-side multi-version story (no `update-alternatives`) - the Kitware repo only ever exposes whichever versions are currently published.

| Option                   | Type    | Default  | Description                                                                                                                                                      |
| ------------------------ | ------- | -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `-v`, `--versions`       | string  | `latest` | `latest` \| an upstream version (e.g. `'4.4.0'`) \| an exact apt version string as reported by `--list-available` (e.g. `'3.29.6-0kitware1ubuntu24.04.1'`) |
| `-l`, `--list-available` | boolean | `0`      | Only list the versions available via `apt-cache madison cmake`, without installing anything                                                                      |
| `-s`, `--silent`         | boolean | `1`      | Suppress log output                                                                                                                                              |
| `-a`, `--alias`          | boolean | `0`      | Append the resulting `cmake_version` variable to `/etc/bash.bashrc` and `/etc/zsh/zshrc`                                                                         |
| `-r`, `--rc`             | boolean | `0`      | Also register the Kitware release-candidate apt repository                                                                                                       |
| `-h`, `--help`           | -       | -        | Display usage                                                                                                                                                    |

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

**Example**: list available versions, then install a specific one:

```bash
sudo ./cmake.sh --list-available
sudo ./cmake.sh --versions="4.4.0"                                  # upstream version, resolved against apt
sudo ./cmake.sh --versions="3.29.6-0kitware1ubuntu24.04.1"          # exact apt version, used verbatim
```

An upstream version (`4.4.0`) is resolved to the `Kitware` apt version that carries it (`4.4.0-0kitware1ubuntu24.04.1`), newest first if several qualify.
A pin therefore stays free of the suffix, which differs per Ubuntu release (`ubuntu24.04`) and per Kitware rebuild (`0kitware1`, `0kitware2`).

---

## `gcc.sh`

```bash
sudo ./gcc.sh [options]
```

Installs one or more GCC versions from the Ubuntu toolchain team's PPAs, sets up `update-alternatives` for `gcc`/`g++`/`gcov`/`gcov-tool`, and (by default) installs the matching `-multilib` packages.

| Option                   | Type    | Default         | Description                                                                                              |
| ------------------------ | ------- | --------------- | -------------------------------------------------------------------------------------------------------- |
| `-v`, `--versions`       | string  | `latest-stable` | `all` \| `latest` \| `latest-stable` \| `>=<number>` \| space-separated version numbers (e.g. `'13 14'`) |
| `-l`, `--list-available` | boolean | `0`             | Only list the versions that `--versions` resolves to, without installing anything                        |
| `--list-installed`       | boolean | `0`             | Only list the major versions already installed, filtered by `--versions` when that is given explicitly.  |
| `--format`               | string  | `majors`        | What the two list modes print: `majors` \| `full` - see [Listing versions](#listing-versions)            |
| `-s`, `--silent`         | boolean | `1`             | Suppress log output                                                                                      |
| `-a`, `--alias`          | boolean | `0`             | Append the resulting `gcc_versions` variable to `/etc/bash.bashrc` and `/etc/zsh/zshrc`                  |
| `--multilib`             | boolean | `1`             | Install `gcc-<N>-multilib` / `g++-<N>-multilib` (secondary ABIs: `-m32`, `-mx32`)                        |
| `--mode`                 | string  | `full`          | How much of the toolchain to install: `runtime` \| `minimalistic` \| `full` - see below                  |
| `-m`, `--minimalistic`   | boolean | `0`             | Alias for `--mode=minimalistic`, kept for compatibility                                                  |
| `-h`, `--help`           | -       | -               | Display usage                                                                                            |

| `--mode`       | Installs                                                                |
| -------------- | ----------------------------------------------------------------------- |
| `runtime`      | `libstdc++6` `libgcc-s1` - the shared libraries, no compiler            |
| `minimalistic` | `gcc-<N>` `g++-<N>`; disables `--multilib` unless it was set explicitly |
| `full`         | the above plus `gcc-<N>-multilib` / `g++-<N>-multilib`                  |

`runtime` takes no `--versions`: `libstdc++6` and `libgcc-s1` carry no major in their name, one install serves every compiler, and there is nothing for a version selector to choose between.
It is what the [Dockerfile](../../Dockerfile)'s `runtime` stage installs, and it names the two packages the [validation gate](../../docs/IMAGES_VALIDATION.md) expects from these PPAs - so that expectation is written down once rather than in both places.

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

**Two PPAs are checked**: [`ubuntu-toolchain-r/ppa`](https://launchpad.net/~ubuntu-toolchain-r/+archive/ubuntu/ppa) and [`ubuntu-toolchain-r/test`](https://launchpad.net/~ubuntu-toolchain-r/+archive/ubuntu/test).  
Which majors each one serves depends on the Ubuntu release, so the script registers those that serve GCC for the host's, and `apt` installs the highest version among them.  
It stops when neither does: the distribution's own, older GCC would be installed instead.  
A PPA that cannot be reached to find out stops it too, unless `apt` already holds the index of one of the two, from an earlier run for instance: it then warns and carries on with that index.

**A PPA the script registers provides GCC only**, cross compilers included.  
`ubuntu-toolchain-r/ppa` also carries newer builds of the system Python and of LLVM, which `apt upgrade` would otherwise install.
A file in `/etc/apt/preferences.d/`, `toolchain-gcc-ppa.pref` or `toolchain-gcc-test.pref`, prevents it.
A PPA that was already registered is left as it is.

The PPAs, their pinning rules and their signing key are the `gcc*` files of [apt/](apt/), which the script installs under `/etc/apt/` with a `toolchain-` prefix; the published copy carries them inside.  
The only package it needs beforehand is `ca-certificates`.

**Do not run `add-apt-repository` for a PPA the script registered.**  
From Ubuntu 22.04 on, `apt` rejects one repository registered twice with different keys: every `apt` command stops with `Conflicting values set for option Signed-By`, and `gcc.sh` fails too.  
Deleting the file `add-apt-repository` wrote repairs it:

```bash
sudo rm /etc/apt/sources.list.d/ubuntu-toolchain-r-ubuntu-*
```

The other order is safe: the script does not register a PPA that already is.  
A disabled entry does not count as registered, so enabling it again after the script ran causes the same conflict.

**`latest-stable` is the newest major the PPAs serve as a release.**  
A PPA can serve a major as a dated trunk snapshot (`16-20260315-1ubuntu1~24~ppa1`, which reports itself as `16.0.1 (experimental)`) long after upstream released it; `latest` picks that one, `latest-stable` skips it.

**Re-running upgrades.**  
Every run refreshes the apt index, so naming a major that is already installed moves it to the build the PPAs serve now, `16.1` to `16.2` for instance.  
A refresh that fails, for any source, is a warning; apt holding no index for a PPA it needs after the refresh is an error, whatever the refresh returned.

**Snapshots are installed with a warning**, which names every package built from one.  
That includes the runtime libraries - `libstdc++6`, `libgcc-s1`, `libasan8`, their `lib32` / `libx32` builds - which are one package each per system and come from the newest GCC the PPAs carry, whichever majors are installed.
A snapshot runtime still runs what an older `g++` compiled, but it is unreleased code.

**Multilib is best-effort by default**: the packages lag for brand-new GCC versions and do not exist on non-`amd64` hosts, so an unavailable one is skipped with a warning.  
An *explicit* `--multilib=yes` is honored strictly and fails hard instead - the default resolution is resilient, an explicit request is not silently ignored.  
Multilib also links the kernel's `<asm/...>` headers into `/usr/include/i386-linux-gnu/asm` and `/usr/include/x86_64-linux-gnux32/asm`, without which `-m32` and `-mx32` compile no program that includes `<iostream>`.

**Example**: install the two latest available versions:

```bash
sudo ./gcc.sh --versions="$(sudo ./gcc.sh --list-available --versions='all' | tail -2)"
sudo ./gcc.sh --mode=minimalistic                 # compilers only, no multilib
sudo ./gcc.sh --mode=minimalistic --multilib=yes  # explicit multilib still wins
sudo ./gcc.sh --mode=runtime                      # libstdc++6 + libgcc-s1, no compiler
```

---

## `llvm.sh`

```bash
sudo ./llvm.sh [options]
```

Wraps the upstream [`apt.llvm.org/llvm.sh`](https://apt.llvm.org/llvm.sh) installer:

- fetches it (and the LLVM apt signing key) into a temporary `impl.sh`
- resolves the requested version(s)
- installs the package set `--mode` selects
- then sets up `update-alternatives` for `clang`/`clang++` and, in `--mode=full`, the rest of the toolchain (`clang-format`, `clang-tidy`, `clangd`, `lldb`, `scan-build`, `llvm-cov`, `llvm-profdata`, ...)
- *The temporary `impl.sh` is removed before exit*

| Option                   | Type    | Default         | Description                                                                                              |
| ------------------------ | ------- | --------------- | -------------------------------------------------------------------------------------------------------- |
| `-v`, `--versions`       | string  | `latest-stable` | `all` \| `latest` \| `latest-stable` \| `>=<number>` \| space-separated version numbers (e.g. `'17 18'`) |
| `-l`, `--list-available` | boolean | `0`             | Only list the versions that `--versions` resolves to, without installing anything                        |
| `--list-installed`       | boolean | `0`             | Only list the major versions already installed, filtered by `--versions` when that is given explicitly   |
| `--format`               | string  | `majors`        | What the two list modes print: `majors` \| `full` - see [Listing versions](#listing-versions)            |
| `-s`, `--silent`         | boolean | `1`             | Suppress log output                                                                                      |
| `-a`, `--alias`          | boolean | `0`             | Append the resulting `llvm_versions` variable to `/etc/bash.bashrc` and `/etc/zsh/zshrc`                 |
| `--mode`                 | string  | `full`          | How much of the toolchain to install: `runtime` \| `minimalistic` \| `coverage` \| `full` - see below    |
| `-c`, `--cleanup`        | boolean | `0`             | Purge any pre-existing `llvm-*`/`lldb-*`/`clang-*`/`python3-lldb-*` packages before installing           |
| `-h`, `--help`           | -       | -               | Display usage                                                                                            |

The available versions are **per codename**: the suites [apt.llvm.org](https://apt.llvm.org) publishes for the host's codename, development major included, so `latest` resolves to the development major.  
Old majors are pruned per codename - on `noble`, 16 is not served, while `jammy` still has it.  
A requested major that is not served is refused before anything is installed, with the majors that are.  
When the server's directory index cannot be read, the script warns and falls back to every major the upstream installer supports, which may include unserved ones; `--format=full` refuses to list then.

The three modes are tiered, and each one selects both the **packages installed** and the **`update-alternatives` registered**:

| `--mode`       | Installs                                                                     | Registers unversioned                                               |
| -------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------- |
| `runtime`      | `libc++1` `libc++abi1` - the shared libraries, no compiler and no headers    | nothing                                                             |
| `minimalistic` | `clang` `lld` `lldb` `clangd` + the compiler runtimes                        | `clang`, `clang++`                                                  |
| `coverage`     | the above + `llvm-<N>`                                                       | + `llvm-cov`, `llvm-profdata`                                       |
| `full`         | the upstream `all` set - analysis tools, `libclang` development headers, ... | + `clang-tidy`, `clang-format`, `clangd`, `lldb`, `scan-build`, ... |

`runtime` is the only mode that does not run the upstream installer at all - its smallest package set still starts with `clang-<N>`.  
It registers the same apt.llvm.org repository upstream would have, then installs those two packages and stops.  
`--versions` still selects which suite, because that is what decides the libc++ release,  
but nothing is registered under an unversioned name: there is no binary to alternate between.

It needs **LLVM 20 or later**, and says so rather than guessing: apt.llvm.org carried the major in these package names until then, and spelled it inconsistently - `libc++1-18` and `libc++1-19`, but `libc++1-17t64` across the `time_t` transition.  
`libunwind` is deliberately absent, since `apt.llvm.org` builds `libc++abi` against `libgcc_s`, which every Debian-derived image already has.

The *compiler runtimes* are the libc++ stack (`libc++-<N>-dev`, `libc++abi-<N>-dev`, `libunwind-<N>-dev`), OpenMP (`libomp-<N>-dev`) and, from LLVM 15, the sanitizer and Polly runtimes (`libclang-rt-<N>-dev`, `libpolly-<N>-dev`).
Every mode that installs a compiler installs them: they are compiler capabilities - `-stdlib=libc++`, `-fopenmp`, `-fsanitize=...` - rather than tools, so a `minimalistic` install still compiles everything a `full` one does.

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

`update-alternatives` priority is the version number, so the **highest major the run installs** wins the unversioned `clang`/`clang++`.  
Each run first clears the LLVM alternatives: a major installed by an earlier run stays callable as `clang-<N>`, but `update-alternatives --config clang` no longer offers it.  
`gcc.sh` keeps every major it ever registered, so there the highest of all of them wins, whichever run installed it.

**One `lldb` at a time.**  
Every `lldb-<N>` depends on a `python3-lldb-<N>`, and apt.llvm.org makes those conflict with each other, so installing several majors leaves only the highest one's `lldb`.
In `--mode=full`, `/usr/bin/lldb` is registered for that major only.

The modes are meant to be **layered**: a first `--mode=minimalistic` run installs and registers only the compilers, and a later `--mode=full` run over the same environment adds `clang-tidy`/`clang-format`/`clangd`/`lldb`/`scan-build` without touching them.
Useful when a compile-only environment and a full analysis one are built from a common base - which is exactly how the [Dockerfile](../../Dockerfile)'s `build` and `static-analysis` stages relate.

`runtime` layers the same way, from underneath: it puts `libc++1` in place, and a later `--mode=minimalistic` run over it adds the compiler and headers that match.  
That is how `build` sits on `runtime` - one library, installed once, at the bottom of the stack where the image that only has to *run* things can stop.

Example: install the two latest available versions:

```bash
sudo ./llvm.sh --versions="$(sudo ./llvm.sh --list-available --versions='all' | tail -2)"
```

---

## Listing versions

`gcc.sh` and `llvm.sh` answer `--list-available` and `--list-installed` with one major per line, the form `--versions` takes back.
`--format=full` prints one row per major instead: the Debian version, and whether it is a release or a pre-release build.

```console
$ sudo ./gcc.sh --list-available --versions=all --format=full
14 14.3.0-12ubuntu1~24~ppa1 release
15 15.2.0-14ubuntu1~24~ppa1 release
16 16-20260315-1ubuntu1~24~ppa1 snapshot
```

The version is the installed one for `--list-installed`, and for `--list-available` the one that would be installed: apt's candidate for `gcc.sh`, the suite's own index for `llvm.sh`.
A version is a `release` when its upstream part opens with `<major>.<minor>.<patch>`, which a PPA trunk snapshot (`16-20260315-...`) and the apt.llvm.org development suite (`1:24~++20261219...`) do not.
For LLVM that is the whole test: apt.llvm.org serves dated builds of each release branch (`1:23.1.8~++20261215...`), so a build made before the branch's final tag - a release candidate - is listed as `release` too.

---

## `binutils.sh`

```bash
sudo ./binutils.sh [options]
```

Installs a **complete cross toolchain** for each target.  
An empty target list (`--targets=''`) installs nothing and exits successfully, so a caller can make cross support conditional without branching around the call.

By default (`--with-gcc=1`) installs `g++-<triplet>`, which transitively pulls the whole set - cross **binutils** (`as`, `ld`, `objdump`, `readelf`, `strip`),  
cross **glibc**, cross **libgcc** and cross **libstdc++** - laid out under `/usr/lib/gcc-cross/<triplet>/`.  
That is enough to compile *and link* C and C++ for the target, and Clang's driver **auto-detects** the cross-GCC install, so `clang --target=<triplet>` works (with libstdc++) too.

With `--with-gcc=0`, or for targets that have no cross-`g++`, it falls back to bare `binutils-<triplet>` + `libc6-dev-<debarch>-cross`:

- enough to compile to objects and inspect/strip
- but **not** to link a full executable (no target `libgcc` / `libstdc++`).

This fallback is compiler-agnostic - the bare binutils serve any toolchain emitting that arch, which is why cross tooling lives here rather than in `gcc.sh` (`gcc.sh` owns `--multilib`, a secondary ABI of the *host* arch - a different thing).

| Option                   | Type    | Default    | Description                                                                                                                                  |
| ------------------------ | ------- | ---------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `-t`, `--targets`        | string  | `'common'` | Space-separated GNU target triplets, or `common`, or `all`                                                                                   |
| `--list-targets`         | boolean | `0`        | Only print the triplets `--targets` resolves to, without consulting apt. A pure query, and how anything downstream resolves `common`         |
| `--with-gcc`             | boolean | `1`        | Install `g++-<triplet>` (full toolchain, links C/C++); `0` = bare binutils + libc                                                            |
| `--gcc-versions`         | string  | `''`       | Space-separated GCC majors to install for each target; empty = the distribution's default major - see below                                  |
| `-l`, `--list-available` | boolean | `0`        | Only list the cross target triplets available on this host, restricted to `--targets`. Use `--targets=all` for every triplet the host offers |
| `--list-installed`       | boolean | `0`        | Only list the cross target triplets already installed, restricted to `--targets` when that is given explicitly.                              |
| `-s`, `--silent`         | boolean | `1`        | Suppress log output                                                                                                                          |
| `-h`, `--help`           | -       | -          | Display usage                                                                                                                                |

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

**`--gcc-versions` installs `g++-<N>-<triplet>` for each major it names**, which provides `<triplet>-g++-<N>`.  
The unversioned `<triplet>-gcc`, `-g++`, `-gcov` and `-gcov-tool` are then `update-alternatives` links to the highest major installed that way.
When the distribution's `gcc-<triplet>` or `g++-<triplet>` is installed, those commands are its own: the script leaves them alone, with a warning.  
A major `apt` does not offer for a target is an error, without the binutils fallback, and so is combining the option with `--with-gcc=no`.

Availability is host/arch dependent, so a package `apt` does not offer is skipped with a warning.
One it offers and cannot install, after a failed download for instance, fails the run.  
A refresh of the apt index that fails, for any source, is a warning; a requested package missing from the index is then an error, and so is `--targets=all`.  
A package built from a GCC trunk snapshot is installed with a warning, as [gcc.sh](#gccsh) does.  
Targets without a cross-`g++` automatically use the binutils + libc fallback. Which ones depends on the Ubuntu release, here on `amd64`:

| Ubuntu       | With a cross-`g++` | Without                                                       |
| ------------ | ------------------ | ------------------------------------------------------------- |
| 20.04, 22.04 | 23 of 30           | `ia64`, `hppa64`, `x86-64`, the four mips-`n32` variants      |
| 24.04        | 25 of 32           | `ia64`, `hppa64`, `loongarch64`, the four mips-`n32` variants |
| 26.04        | 18 of 32           | `hppa64`, `sparc`, all twelve mips variants                   |

**CPU, FPU and ABI variants are encoded in the triplet** - there is no separate switch:

| Axis       | Example triplets                                                           |
| ---------- | -------------------------------------------------------------------------- |
| FPU        | `arm-linux-gnueabi` (soft-float) vs `arm-linux-gnueabihf` (hard-float VFP) |
| ABI        | `mips64-linux-gnuabi64` (n64) vs `mips64-linux-gnuabin32` (n32)            |
| ABI        | `x86-64-linux-gnu` (LP64) vs `x86-64-linux-gnux32` (x32)                   |
| CPU / ISA  | `mipsisa32r6-linux-gnu`, `mipsisa64r6el-linux-gnuabi64` (MIPS release 6)   |
| Endianness | `powerpc64` vs `powerpc64le`, `mips` vs `mipsel`                           |

In the fallback path, cross-libc packages key off the **Debian architecture alias**, not the GNU triplet (`aarch64-linux-gnu` → `arm64`, `mipsisa64r6el-linux-gnuabin32` → `mipsn32r6el`), so the script carries an internal `triplet_to_deb_arch` lookup table (29 triplets; `alpha`, `hppa64`, `ia64` have no cross-libc and get binutils only).

`common` is the set these images ship - `aarch64-linux-gnu`, `arm-linux-gnueabihf`, `riscv64-linux-gnu`, `x86-64-linux-gnu` - and `binutils.sh` is where that list lives.
Nothing else in the repository repeats it: the workflows pass `common` through as `BINUTILS_TARGETS`, and the validation gate expands it with `--list-targets`.

**Example**: discover the available targets, then install a couple:

```bash
sudo ./binutils.sh --list-available --targets=all
sudo ./binutils.sh --targets='powerpc64le-linux-gnu s390x-linux-gnu'
sudo ./binutils.sh --targets=common --gcc-versions="$(./gcc.sh --list-installed)"
sudo ./binutils.sh --targets='aarch64-linux-gnu' --with-gcc=no   # bare binutils + libc only

./binutils.sh --list-installed                                   # what this host already carries
./binutils.sh --list-installed --targets='aarch64-linux-gnu riscv64-linux-gnu'
```

`--list-available` without `--targets` answers "which of the defaults exist here", the same way `gcc.sh --list-available` answers for its default `--versions`.
`--targets=all` is what lists every triplet the host offers.

With a cross-`g++` (the default), C and C++ both compile *and link* for the target, with GNU cross tools or with Clang:

```bash
aarch64-linux-gnu-g++ main.cpp -o app        # GNU cross g++
clang++ --target=aarch64-linux-gnu main.cpp  # Clang, libstdc++ (auto-detected)
```

> [!IMPORTANT]
> **Current limitation**: The **GCC-free** cross path - Clang with **libc++** *for the target* (`-stdlib=libc++`) - is **not** bundled:  
> `libc++` has no portable apt cross package and requires an LLVM `runtimes` source build (tracked as a future `libcxx.sh`).  
> The *host* libc++ **is** installed by `llvm.sh`, so native `clang++ -stdlib=libc++` works without GCC - only the cross case is missing.

---

## `doxygen.sh`

```bash
sudo ./doxygen.sh <release-tag>
```

On `amd64`, installs the official pre-built binary from the GitHub release, because Ubuntu's `doxygen` package lags upstream by years: `mermaid` fences render as diagrams only from 1.17.0 on ([doxygen PR #12069](https://github.com/doxygen/doxygen/pull/12069)).
Only the `doxygen` binary is taken out of the tarball; `dot` still comes from the `graphviz` package.

On every other architecture, upstream publishes no pre-built binary, so the distro package is installed instead - older, but the only portable option short of a source build.

The tag carries upstream's underscored spelling, and the dotted form the download asset uses (`doxygen-1.17.0.linux.bin.tar.gz`) is derived from it.

| Option                  | Type   | Default      | Description                                                        |
| ----------------------- | ------ | ------------ | ------------------------------------------------------------------ |
| `<release-tag>`         | string | -            | Required, positional. A published doxygen release, `Release_1_17_0` |
| `--prefix=<directory>`  | string | `/usr/local` | Install to `<directory>/bin/doxygen`                               |
| `-h`, `--help`          | -      | -            | Display usage                                                      |

`--prefix` needs no root and writes nothing outside the directory given, which is how [docs/details/generate.sh](../../docs/details/generate.sh) renders the documentation site.
Under a prefix the apt fallback is refused rather than taken: `apt` writes `/usr/bin` whatever was asked for, and an older doxygen installed somewhere other than where the caller pointed is worse than a failure.

**Example**: the images' system-wide install, and a private one:

```bash
sudo ./doxygen.sh Release_1_17_0                        # -> /usr/local/bin/doxygen
./doxygen.sh --prefix="${HOME}/.local" Release_1_17_0   # -> ~/.local/bin/doxygen, no root
```

---

## `ninja.sh`

```bash
sudo ./ninja.sh [options]
```

Installs the pre-built `ninja` binary upstream publishes per platform, as `/usr/local/bin/ninja`.
The alternative is the distribution's `ninja-build` package, which lags: Ubuntu 24.04 carries 1.11.1, released in August 2022.
Unpacking the release asset needs the `unzip` package.

`x86_64` and `aarch64` are the architectures upstream builds for.
On any other, the `ninja-build` package is installed instead - older, but the only portable option short of a source build.

| Option             | Type    | Default  | Description                                                                           |
| ------------------ | ------- | -------- | ------------------------------------------------------------------------------------- |
| `-v`, `--versions` | string  | `latest` | `latest` \| a published release, with or without the tag's `v` prefix (e.g. `1.13.2`) |
| `-s`, `--silent`   | boolean | `1`      | Suppress log output                                                                   |
| `-h`, `--help`     | -       | -        | Display usage                                                                         |

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

`latest` resolves through the redirect `github.com` serves on `/releases/latest/download/`, so no API call and no token are involved.
It is what a host wanting the newest Ninja asks for; a pinned build names the version instead, as the [Dockerfile](../../Dockerfile)'s `ARG NINJA_VERSION` does.

**Example**: the newest release, then a pinned one:

```bash
sudo ./ninja.sh
sudo ./ninja.sh --versions=1.13.2
```

---

## `bazel.sh`

```bash
sudo ./bazel.sh [options]
```

Registers the [Bazel apt repository](https://bazel.build/install/ubuntu) - signing key under `/usr/share/keyrings`, source under `/etc/apt/sources.list.d` - then installs the `bazel` package from it.
No version is requested, so apt resolves whatever the repository currently serves.

`amd64` only. The repository publishes no deb for another architecture, so there the script says so and installs nothing rather than failing: it backs an optional build-system integration, and refusing the whole build over it would be the wrong trade.
[Bazelisk](https://github.com/bazelbuild/bazelisk) is the portable route on those hosts.

| Option           | Type    | Default | Description        |
| ---------------- | ------- | ------- | ------------------ |
| `-s`, `--silent` | boolean | `1`     | Suppress log output |
| `-h`, `--help`   | -       | -       | Display usage      |

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

**Example**: what the images do behind `OPT_IN_INTEGRATE_BAZEL`, which is off by default - see [Build your own image](../../docs/IMAGES.md#build-your-own-image):

```bash
sudo ./bazel.sh --silent=yes
```

---

## `build2.sh`

```bash
sudo ./build2.sh --versions=<version> [options]
```

Installs `b`, `bpkg`, `bdep` and `bx`, by whichever of two routes answers for the host:

1. the **binary package** upstream publishes under `bindist/`, per distribution, release and architecture.
2. the **source installer**, which compiles build2 and so needs a C++ compiler already present - `gcc.sh` and `llvm.sh` next door install one.

Compiling is the fallback rather than the default: it is minutes of CPU for an artifact upstream already produced.
It is not dead code either - the binary packages cover `x86_64` alone, and only some releases carry them, so an `arm64` host or an older version still takes it.

Either route checks what it downloaded against the `sha256` sidecar published beside it before installing or running it.
No hash is pinned here, which is what keeps a version bump a one-line change.

A `404` on the package is the signal to fall back. Anything else - a timeout, a `5xx` - fails instead: spending minutes on a source build over a transient network failure is not a recovery.

There is no `latest`: build2 publishes no index a version could be resolved from, so `--versions` is required.

| Option             | Type    | Default   | Description                                                        |
| ------------------ | ------- | --------- | ------------------------------------------------------------------ |
| `-v`, `--versions` | string  | -         | Required. A published build2 release, `0.18.1`                      |
| `-c`, `--cxx`      | string  | `clang++` | The compiler the source fallback builds with; unread on the package route |
| `-s`, `--silent`   | boolean | `1`       | Suppress log output                                                 |
| `-h`, `--help`     | -       | -         | Display usage                                                       |

Boolean values accept `y|yes|1|true` / `n|no|0|false` (case-insensitive).

**Example**: the two routes, on an `x86_64` Ubuntu host:

```bash
sudo ./build2.sh --versions=0.18.1             # a package exists -> installed with apt
sudo ./build2.sh --versions=0.16.0 --cxx=g++   # none published   -> compiled from source
```
