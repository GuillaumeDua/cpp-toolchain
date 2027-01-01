# Images validation

A gate that answers one question: **do the published images still fill their purpose?**

Multiple things can quietly take that away, and neither shows up as a failed build:

| Where | What it can do |
| --- | --- |
| [`Dockerfile`](../Dockerfile) - the snapshot realignment | `apt-get dist-upgrade --allow-downgrades` can hand a package back to the Ubuntu archive, replacing a PPA version with a much older one |
| [`Dockerfile`](../Dockerfile) - the runtime cleanup | `apt-get purge --auto-remove` can take more than it was asked to |
| [`scripts/install/binutils.sh`](../scripts/install/binutils.sh) | without `--gcc-versions`, a cross package `apt` does not offer is skipped with a warning, and the build still succeeds |
| any stage installing an apt package over a registered command | `update-alternatives` records a link group and never looks at the path again, so a package shipping `/usr/bin/clang` has dpkg overwrite the link with no conflict and no warning |

The [Dockerfile](../Dockerfile) passes `--gcc-versions`, and the gate does not rely on it: it looks for every requested cross toolchain itself.

## The two rules

### Rule 1 - No version number is written down

`Renovate` owns every version, through the annotated `ARG` block at the top of the [`Dockerfile`](../Dockerfile).  
A validation suite that repeated those versions would be a second source of truth to keep in step, so this one never states a version.  
It asserts **origin** instead: *the installed version of a package must come from the repository that is supposed to provide it*.

That is what catches a downgrade, with nothing to maintain:

```console
$ apt-cache policy libstdc++6
  Installed: 16.2.0-9ubuntu1~26.04
 *** 16.2.0-9ubuntu1~26.04 500
          1 https://ppa.launchpadcontent.net/ubuntu-toolchain-r/ppa/ubuntu resolute/main amd64
     16-20260322-1ubuntu1.1 500                      <-- what the archive would give instead
        500 https://snapshot.ubuntu.com/ubuntu/20261225T000000Z resolute-updates/main amd64
```

Letting the archive win here swaps the PPA's libstdc++ for the archive's older one, a pre-release snapshot, in `runtime`, silently, while `build` still compiles against the newer one.

### Rule 2 - What is installed is discovered, not declared

The compilers to exercise are obtained by asking the installers that put them there:

```sh
scripts/install/gcc.sh  --list-installed
scripts/install/llvm.sh --list-installed
```

`gcc.sh` and `llvm.sh` own how their packages are named, so they are the ones that can tell a compiler apart from the `gcc-<major>-base` and `gcc-<major>-multilib` packages that `libgcc-s1` and `libstdc++6` drag in.
The gate holds no second opinion about it, and no helper of its own - the checks invoke those two scripts directly.

`--list-installed` is a pure query: it is dispatched before the root precondition, before `gcc.sh` adds the toolchain PPA, and before `llvm.sh` fetches the apt.llvm.org signing key.
A check that asks what is installed must not modify what it is asking about.

The gate passes no `--versions`, which is what makes it report *every* installed major.
Given one explicitly, `--list-installed` narrows to it - `--versions=">=13"` reports only the installed majors from 13 up.

So a `GCC_VERSIONS=">=15"` that resolved to two majors is exercised as two majors, and the selector is re-implemented nowhere.

**Origin is asserted only for the majors the build argument names.**  
The distribution's own GCC arrives as a `build-essential` dependency, from the Ubuntu archive, and is a legitimate inhabitant of the image - demanding that *every* installed compiler come from the PPA would fail on it.
It still gets compiled and run: it is in the image, so it should work.

When a build argument is a selector (`>=15`, `latest-stable`) rather than bare majors, which majors it produced cannot be recomputed, so the check falls back to requiring that at least one installed compiler comes from the expected repository.

**A GCC major the build argument names must be a release.**  
The toolchain PPA can serve a major as a dated trunk snapshot (`16-20260315-1ubuntu1~24~ppa1`) months after upstream tagged its release.
Renovate proposes only majors the PPA serves as a release, so the check catches a `GCC_VERSIONS` set by hand, or looked up for a different Ubuntu release from the image's.
The check fails unless the installed `g++-N` version opens with `<major>.<minor>.<patch>`, which a snapshot's does not: a property of that version rather than one written down, so rule 1 holds.
Selector builds are not checked, for the reason above.

**A runtime library built from a GCC snapshot is a warning, not a failure.**  
`libstdc++6`, `libgcc-s1` and the other GCC runtime libraries are one package each per system, built from the newest GCC source the PPA carries, whatever `GCC_VERSIONS` names.
While that source is a trunk snapshot, the PPA serves no release build of them, so failing would block every build until it publishes one.
The warning names each such package, on both stages; it shows in the build log only.

## Where it runs

Five throwaway stages.  
Nothing published inherits them, so no image gains a layer.  
The [Dockerfile](../Dockerfile) ends with an unnamed `FROM dev`, so a bare `docker build .` builds `dev` and not a validate stage.

```mermaid
graph LR
    base["BASE_IMAGE"] --> runtime
    runtime --> build
    build --> sa["static-analysis"]
    build --> doc["documentation"]
    sa --> dev
    doc --> dev

    build --> vb["validate-build"]
    runtime --> vr["validate-runtime"]
    sa --> vsa["validate-static-analysis"]
    doc --> vdoc["validate-documentation"]
    dev --> vdev["validate-dev"]
    vb -. "COPY --from<br/>/validate" .-> vr

    classDef gate fill:#2d6a4f,stroke:#95d5b2,color:#ffffff
    class vb,vr,vsa,vdoc,vdev gate
```

The dotted edge compiles binaries in `build` and executes them in `runtime`, the only arrangement that proves what `runtime` ships can still run what `build` produces.  
`COPY --from` is a native BuildKit cross-stage copy, so this costs one compile and one exec - no image is loaded onto the host, nothing is pulled from a registry.

## What is checked

```mermaid
flowchart TD
    subgraph vb["validate-build (from build)"]
        origins1["package-origins.sh build"]
        compile["cxx-runtime.sh compile"]
        libstdcxx["/validate/libstdcxx<br/>g++-N, clang++-N"]
        libcxx["/validate/libcxx<br/>clang++-N -stdlib=libc++"]
        libstdcxx_m32["/validate/libstdcxx-m32<br/>g++-N -m32"]
        libstdcxx_cross["/validate/libstdcxx-cross<br/>&lt;triplet&gt;-g++, &lt;triplet&gt;-g++-N"]
        inspect["cxx-runtime.sh inspect<br/>readelf -d: the expected runtime is NEEDED"]
        record["cxx-stdlib-parity.sh record<br/>/validate/stdlib.expected"]

        compile --> libstdcxx
        compile --> libcxx
        compile --> libstdcxx_m32
        compile --> libstdcxx_cross
        libstdcxx --> inspect
        libcxx --> inspect
        libstdcxx_m32 --> inspect
        libstdcxx_cross --> inspect
    end

    subgraph vr["validate-runtime (from runtime)"]
        origins2["package-origins.sh runtime"]
        verify["cxx-stdlib-parity.sh verify<br/>same SONAME, version, ABI"]
        runr["cxx-runtime.sh run<br/>ldd resolves, binary exits 0,<br/>and reports the expected stdlib"]
    end

    src["test/cxx_runtime.cpp<br/>one payload, C++98-clean"] --> compile
    libstdcxx ==>|"COPY --from"| runr
    libcxx ==>|"COPY --from"| runr
    record ==>|"COPY --from"| verify
```

The payload is compiled once per stable standard the compiler reports, for every installed compiler.  
It is deliberately trivial and deliberately C++98-clean: its job is not to exercise language features - the compiler already guarantees those - but to produce a binary that dynamically links the C++ runtime and then resolves it.

`inspect` exists because a statically linked payload would resolve nothing at run time, which would make the whole runtime check pass while proving nothing.

| Directory | Holds | Inspected in | Executed in |
| --- | --- | --- | --- |
| `libstdcxx/` | `g++-N` and `clang++-N`, native | `build` | **`runtime`** |
| `libcxx/` | `clang++-N -stdlib=libc++`, native | `build` | **`runtime`** |
| `libstdcxx-m32/` | `g++-N -m32`, for the majors `GCC_VERSIONS` names, `amd64` only | `build` | nowhere: `runtime` has no 32-bit libraries |
| `libstdcxx-cross/` | `<triplet>-g++`, and `<triplet>-g++-N` for the majors `GCC_VERSIONS` names | `build` | nowhere yet |

A tree is named `<stdlib>[-<variant>]`, after the **standard library its binaries link** and not the compiler that produced them: what has to be present at run time is the library, and one tree can hold both compilers.
That is why `clang++` appears twice - left alone it links libstdc++, GCC's being the Linux default, so libc++ is reached only through an explicit `-stdlib=libc++`.

The name is then the expectation, checked in the `NEEDED` entry `inspect` reads and in the `stdlib=` line the payload prints.
Accepting either implementation in either tree is what would let a `-stdlib=libc++` that quietly fell back to libstdc++ pass both.  
A binary in a tree whose name matches no known standard library fails.

`validate-build` ends by running `conan --version` as `nobody`: conan is installed by `pipx`, whose default location only the installing user can reach.

### A project built with the tools

`validate-dev` runs `project-build.sh`, which builds [`test/project/`](../test/project/) the way a user of the image would, once with `g++` and once with `clang++`:

| Step | Proves |
| --- | --- |
| CMake, Ninja, CTest | the project configures, builds, and its tests run |
| the same, with `{fmt}` from vcpkg | vcpkg fetches and builds a port, and CMake finds it |
| the same, with `{fmt}` from Conan | Conan accepts the compiler version, provides the package, and CMake finds it |
| clang-tidy | it parses the standard library headers, and reports the mistake in `use_after_move.cpp` |

The vcpkg and Conan steps need the network.
Each download is attempted three times, then CI retries the whole stage when the log names a transient failure, as it does for every stage.
`project-build.sh` runs for the normal variant only: a `-cross` `dev` ships the same native tools.

vcpkg takes the `{fmt}` version its own release carries.
Conan takes the one [`conanfile.txt`](../test/project/conanfile.txt) pins, the one exception to rule 1: a floating version would let a bad `{fmt}` release fail every build.
Renovate bumps it, which is why `renovate.json` empties `ignorePaths`: its recommended preset skips every `test/` directory.

### Parity: the same library on both sides

Running the binaries proves the runtime works.
It does not say *why* when it does not, because a version skew surfaces as an unresolved symbol and names nothing useful.

So `validate-build` records what it compiled against and `validate-runtime` checks it still has it:

```console
$ cxx-stdlib-parity.sh record /validate/stdlib.expected
  libc++ libc++.so.1 22.1.8 LIBCPP_ABI_1
  libstdc++ libstdc++.so.6 16 GLIBCXX_3.4.35
```

The `SONAME` is the key, because it carries the whole contract: it is what the linker writes into a binary and the only name the loader ever looks up.
Two libc++ releases coexist exactly when their SONAMEs differ, so counting installed libraries would report a conflict where the `SONAME` reports none - [`scripts/checks/README.md`](../scripts/checks/README.md) covers how apt.llvm.org arranges that.
It also collapses multilib for free: the 32-bit and x32 libstdc++ share a `SONAME` with the 64-bit one, so `build`'s three rows and `runtime`'s one are the same single line.

The two implementations are then compared differently, because only one of them is ordered:

| Implementation | `version` | `abi` | Why |
| --- | --- | --- | --- |
| `libstdc++` | equal | `runtime` **>=** `build` | GNU symbol versions are backward compatible: a library above the recorded `GLIBCXX_` still defines everything below it |
| `libc++` | equal | equal | no symbol versions at all, so there is no ordering to be lenient with |

Both sides read their answer from [`cxx-stdlibs.sh`](../scripts/checks/cxx-stdlibs.sh), whose library view needs no compiler, no binutils and no headers - which is what lets it answer inside `runtime` at all.

Two things it will not pretend to know:

- **The Debian revision is stripped**, so two apt.llvm.org snapshots of one upstream release both read `22.1.8`.
  Parity is the *precise* signal; `run` remains the ground truth.
- **One `SONAME` answered by two releases is refused, not collapsed.** Which of them a binary loads is the loader's decision, so neither side of the comparison would mean anything.
  A binutils-less image is where that can arise: `cxx-stdlibs.sh` then approximates the `SONAME` from the file name, and the name alone cannot tell `libc++.so.1.0.20` from `libc++.so.1`.
  These images install one libc++ and never meet it - `llvm.sh --mode=runtime` refuses the majors whose packages carried one, and apt refuses two libc++ `-dev` at once - but the check says so rather than picking one.

Cross targets are the one thing taken from the build argument rather than from the image.
`BINUTILS_TARGETS` is expanded by `binutils.sh --list-targets`, so an alias such as `common` resolves to the triplets it names.
Asking the image what it installed would agree with whatever happened - including a target [binutils.sh](../scripts/install/binutils.sh) skipped silently, which is the failure this is here to catch.

## The scripts

All live under [`scripts/checks/`](../scripts/checks/), and the gate runs them from inside a built image.

Two of them are implementation details of this repository - they know its package origins and ask its installers what is present - so they sit in [`scripts/checks/details/`](../scripts/checks/details/):

| Script in [`details/`](../scripts/checks/details/) | Purpose |
| --- | --- |
| <code>package-origins.sh &lt;build\|runtime&gt;</code> | every toolchain package comes from the repository that owns it, and every GCC major `GCC_VERSIONS` names is a release; warns on a GCC runtime library built from a snapshot |
| `toolchain-commands.sh` | every toolchain command still resolves through the alternative its installer registered |
| <code>cxx-runtime.sh &lt;compile\|inspect\|run&gt; &lt;directory&gt;</code> | build the payload, prove it links dynamically, prove it runs |
| <code>cxx-stdlib-parity.sh &lt;record\|verify&gt; &lt;file&gt;</code> | the stage that runs the binaries has the libraries the stage that built them used |
| `project-build.sh` | CMake, Ninja, CTest, clang-tidy, vcpkg and Conan work together on a small project |

One level up sit the two that depend on nothing here.
The gate uses both, but they answer on any machine, checkout or not:

| Script in [`checks/`](../scripts/checks/) | Purpose | Used by |
| --- | --- | --- |
| <code>cxx-standards.sh [\-\-stable] [\-\-greatest] [\-\-format=&lt;default\|std\|cplusplus&gt;] [compiler]</code> | which C++ standards a compiler accepts | `cxx-runtime.sh compile` |
| `cxx-stdlibs.sh [--view] [--stdlib] [--compilers] [--format]` | which standard libraries are installed, and what ABI they expose | `cxx-stdlib-parity.sh`, `package-origins.sh` |
| `c-stdlibs.sh [--format]` | which C standard library is installed, and what ABI it exposes | `cxx-toolchain-versions.sh` |

`package-origins.sh` uses it for the one thing it cannot write down: apt.llvm.org has spelled the libc++ runtime three ways - `libc++1-17t64`, `libc++1-18`, then plain `libc++1` from LLVM 20, where the major left the name altogether.
A check naming one of those keeps passing on the two it cannot see, so the package is discovered from the installed library instead and origin asserted on whatever answer comes back.

The `details/` pair reaches [`scripts/install/`](../scripts/install/) by relative path, which is why the validate stages copy `scripts/` whole rather than `scripts/checks/details/` alone.
A layout that separates the two fails with `cannot find scripts/install two levels above scripts/checks/details` rather than silently finding no compilers.

This is not [`scripts/internal/`](../scripts/internal/), which holds the repository's own tooling and which `.dockerignore` keeps out of the build context.
These checks have to ship *into* the image in order to validate it.
The helpers both sets of scripts source live in [`scripts/lib/`](../scripts/lib/), which is in the build context like `install/` and `checks/` and needs no exception of its own.

Each reports **every** failure before exiting, so one run tells you everything that is wrong.

### Standards detection

`cxx-standards.sh` probes the compiler and reports what it accepts, ordered by `__cplusplus`:

```console
$ scripts/checks/cxx-standards.sh --stable g++-16
c++03 -> __cplusplus=199711
c++11 -> __cplusplus=201103
...
c++26 -> __cplusplus=202400
```

Order by `__cplusplus`, never by the flag name: sorting `c++98 c++11 c++26` as text or as versions puts `c++98` last, because 98 is greater than 26.

`--stable` keeps only final spellings, dropping drafts such as `c++2c`.
A draft and the final name it anticipates share a `__cplusplus` value, so the payload is compiled once per distinct value rather than once per spelling.

Which standards are reported and how they are reported are two separate choices.
`--stable` and `--greatest` pick the rows; `--format` narrows each row to one field, which is what makes the output usable as a value rather than as a report:

```console
$ scripts/checks/cxx-standards.sh --greatest --stable --format=std g++-16
c++26

$ scripts/checks/cxx-standards.sh --greatest --stable --format=cplusplus g++-16
202400
```

| `--format` | Reports | Example |
| --- | --- | --- |
| `default` | both fields | `c++23 -> __cplusplus=202302` |
| `std` | the standard spelling alone | `c++23` |
| `cplusplus` | the `__cplusplus` value alone | `202302` |

`std` is spelled the way the compiler spells it, so it can be fed straight back to it as `-std=$(... --greatest --stable --format=std g++-16)`.
`cplusplus` reports distinct values only: `c++98` and `c++03` both answer `199711`, and a draft repeats the value of the final name it anticipates.

## In CI

```mermaid
flowchart LR
    pr["pull request<br/>push to main"] --> dbuild["docker-build.yml"]
    dbuild --> g1["the validate stages<br/>normal and cross variants"]

    trigger["release<br/>schedule<br/>dispatch"] --> dpub["docker-publish.yml"]
    dpub --> g2["the validate stages<br/>--output type=cacheonly"]
    g2 --> push["build + push"]

    classDef gate fill:#2d6a4f,stroke:#95d5b2,color:#ffffff
    class g1,g2 gate
```

On a pull request the validate stages are appended to the stage list the job already builds, so they cost a cache hit plus their own `RUN`.  
The cross variant is the exception: above `validate-build`, its validate stages run on a push to `main` and before publishing, because a pull request builds no cross stage past `build`.  
Before publishing they run as `cacheonly` solves - only the exit status matters, and the layers they build are the ones the pushes then reuse from the local cache.  
A stage that lost a package never reaches a registry.

## Running it locally

```sh
docker buildx build --target validate-build .
docker buildx build --target validate-runtime .
docker buildx build --target validate-static-analysis .
docker buildx build --target validate-documentation .
docker buildx build --target validate-dev .

# The cross variant, which is where a silently skipped triplet shows up
docker buildx build --target validate-build \
  --build-arg BINUTILS_TARGETS=common .
docker buildx build --target validate-dev \
  --build-arg BINUTILS_TARGETS=common .
```

The scripts also run against a plain checkout, which is the quickest way to iterate on them.
They discover whatever compilers the host has, so expect a wider matrix than an image produces:

```sh
scripts/checks/details/cxx-runtime.sh compile /tmp/validate
scripts/checks/details/cxx-runtime.sh inspect /tmp/validate
scripts/checks/details/cxx-runtime.sh run     /tmp/validate/libstdcxx
scripts/checks/details/cxx-runtime.sh run     /tmp/validate/libcxx

scripts/checks/details/cxx-stdlib-parity.sh record /tmp/validate/stdlib.expected
scripts/checks/details/cxx-stdlib-parity.sh verify /tmp/validate/stdlib.expected

GCC_VERSIONS=15 LLVM_VERSIONS=22 scripts/checks/details/package-origins.sh build

scripts/checks/details/toolchain-commands.sh

# Needs every tool `dev` ships
scripts/checks/details/project-build.sh
```

`toolchain-commands.sh` answers for the host it runs on, so on a machine whose `clang` was installed
from the distribution rather than through an alternative it reports exactly the fault it exists to catch.

`record` and `verify` back to back on one host trivially agree - what they are for is running either side of the `COPY --from`.
To watch one fail, edit a version in the recorded file and verify again.

To narrow the matrix, copy `scripts/` elsewhere and stub `gcc.sh`/`llvm.sh` `--list-installed` to return only the majors you care about.

## Proving the gate can fail

Each fault below must turn the corresponding check red:

| Inject | Caught by |
| --- | --- |
| `apt-get install -y --allow-downgrades libstdc++6=<archive version>` in `runtime` | the origin check, then parity on `GLIBCXX_`, then `run` |
| `apt-get purge -y libstdc++-15-dev` in `build` | `compile` |
| `rm -r /usr/include/i386-linux-gnu/asm`, or `apt-get purge -y g++-15-multilib lib32stdc++-15-dev`, in `build` | `compile`, on the `libstdcxx-m32/` binaries |
| add `-static` to the compile line | `inspect`, with no expected standard library in `NEEDED` |
| remove a triplet from `binutils.sh` | `inspect`, on the cross binaries |
| drop `libc++1` from `llvm.sh`'s `runtime_libraries_for` | the origin check, then parity, then `run /validate/libcxx` |
| drop `-stdlib=libc++` from the `libcxx/` compile line | `inspect` and `run`, both naming the implementation they expected |
| edit a version in `/validate/stdlib.expected` | parity alone, before a single binary runs |
| drop `PIPX_HOME` and `PIPX_BIN_DIR` from the conan install in `build` | the `conan --version` step of `validate-build` |
| `apt-get install -y clang` in `static-analysis` | the command check, naming `/usr/bin/clang` and the major it points at |
| `apt-get install -y g++-aarch64-linux-gnu` at the end of a `-cross` `build` | the command check, naming `/usr/bin/aarch64-linux-gnu-g++` |
| `rm -rf /opt/pipx`, or `rm -rf /opt/vcpkg/ports/fmt`, in `dev` | `project-build.sh`, on the steps of that package manager alone |
| replace `clang-tidy` with a script that exits 0, in `dev` | `project-build.sh`, on the mistake it did not report |
| `GCC_VERSIONS` naming a major the PPA serves only as a snapshot | the release check, naming the snapshot version |

## What this deliberately does not check

- **That language features work.**  
  The compiler guarantees those.
  Testing them would grow a payload per standard and catch nothing this gate is for.
- **Cross binaries are linked and inspected, never executed.**  
  `runtime` is x86-64 only; running foreign binaries needs QEMU and a multi-platform `runtime` (see issue #33).
  Linking already proves the cross libc and libstdc++ survived.
- **`-mx32`, and running what `-m32` builds.**  
  `build` carries `lib32stdc++6` and `libx32stdc++6` through `gcc.sh --multilib`; `runtime` carries neither, so `-m32` binaries are linked and inspected only.
  Running them means a `--multilib` runtime.
- **`static-analysis`, `documentation`, `dev`, for the package checks.**  
  All inherit `build`, and every operation that can remove or downgrade a package happens at or below `build`.
  A package *added* above `build` is a separate matter: it cannot downgrade a library, and it can take a command over, which is why the command check runs where it does.
- **Published images, by digest.**  
  These are build-time stages: they validate what the build produced, not what a registry currently serves.
