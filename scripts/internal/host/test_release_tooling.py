#!/usr/bin/env python3
"""Tests for the four scripts the release path depends on:
render_manifest.py, check_release_file.py, compose_standalone.py and check_dependencies_pins.py.

The first two write every public release page and the `bumps:` half of an immutable releases/v*.yaml record;
the third writes the standalone scripts a release attaches,
and the fourth guards the pins the first one reads out of the Dockerfile.
Nothing else exercises any of them outside a real rc build.

Scoped to the behavior the release-note work changes.
`check_supersession` and the `--print-*` accessors are left out on purpose:
nothing there changes them, and asserting that `--print-stages normal` returns the tuple it is
defined as proves nothing.
`parse` is covered for the base image's digest alone.

Fixtures are inline rather than the live Dockerfile and releases/, so a pin bump never turns a
test red.

Usage, from the repository root:
    python3 scripts/internal/host/test_release_tooling.py
"""

import contextlib
import io
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest

# Importing the scripts below would drop a scripts/internal/host/__pycache__/ next to the sources,
# on every local run and every CI run - the same reason check_dependencies_pins.py sets this.
sys.dont_write_bytecode = True

# Below that line rather than with the imports above it, or the first thing cached is the sibling itself.
import check_dependencies_pins
import check_release_file
import compose_standalone
import render_manifest

HERE = pathlib.Path(__file__).resolve().parent


DOXYGEN_SCHEME = r"regex:^Release_(?<major>\d+)_(?<minor>\d+)_(?<patch>\d+)$"

DOCKERFILE = """\
ARG UBUNTU_SNAPSHOT=20260825T000000Z
# renovate: datasource=custom.toolchain-ppa-gcc depName=gcc-mirror/gcc
ARG GCC_VERSIONS=15
# renovate: datasource=github-releases depName=llvm/llvm-project extractVersion=^llvmorg-(?<version>\\d+)\\.\\d+\\.\\d+$
ARG LLVM_VERSIONS=22
# renovate: datasource=github-releases depName=doxygen/doxygen versioning=regex:^Release_(?<major>\\d+)_(?<minor>\\d+)_(?<patch>\\d+)$
ARG DOXYGEN_RELEASE=Release_1_18_0
"""

RENOVATE = """\
{
  "customManagers": [
    {
      "customType": "regex",
      "managerFilePatterns": ["/^Dockerfile$/"],
      "matchStrings": [
        "# renovate: datasource=(?<datasource>\\\\S+) depName=(?<depName>\\\\S+)(?: versioning=(?<versioning>\\\\S+))?(?: extractVersion=(?<extractVersion>\\\\S+))?\\\\s+ARG \\\\w+=(?<currentValue>\\\\S+)"
      ]
    }
  ]
}
"""


def record(**overrides):
    """A schema-valid promotion record, with `overrides` applied."""
    data = {
        "version": "v1.4",
        "candidate": "v1.4-rc.1",
        "commit": "b5d49ffccff2df287a1f0dcc25b318304c6dcc38",
        "digests": {key: f"sha256:{'0' * 64}" for key in check_release_file.expected_digest_keys()},
        "bumps": {},
    }
    data.update(overrides)
    return data


@contextlib.contextmanager
def repository_with_tags(tags):
    """A throwaway git repository carrying `tags`, made current for the duration.

    `newest_release_before` shells out to `git tag -l` in the working directory, so the
    tag-ordering rule can only be exercised against a real repository.
    """
    with tempfile.TemporaryDirectory() as directory:
        def git(*arguments):
            subprocess.run(["git", "-C", directory, *arguments], check=True, capture_output=True)

        git("init", "-q")
        git("config", "user.email", "test@invalid")
        git("config", "user.name", "test")
        git("commit", "-q", "--allow-empty", "-m", "root")
        for tag in tags:
            git("tag", tag)
        with contextlib.chdir(directory):
            yield


def render(*arguments, changelog=None):
    """render_manifest.py over the inline fixtures, in a throwaway directory."""
    with tempfile.TemporaryDirectory() as directory:
        root = pathlib.Path(directory)
        (root / "Dockerfile").write_text(DOCKERFILE, encoding="utf-8")
        (root / "renovate.json").write_text(RENOVATE, encoding="utf-8")
        if changelog is not None:
            (root / "changelog.md").write_text(changelog, encoding="utf-8")
            arguments += ("--changelog", str(root / "changelog.md"))
        done = subprocess.run(
            [sys.executable, str(HERE / "render_manifest.py"),
             "--dockerfile", str(root / "Dockerfile"),
             "--renovate", str(root / "renovate.json"), *arguments],
            capture_output=True, text=True, check=True,
        )
        return done.stdout


def print_date(body):
    """render_manifest.py --print-date over `body`, the way docker-publish.yml pipes a release body in."""
    done = subprocess.run(
        [sys.executable, str(HERE / "render_manifest.py"), "--print-date"],
        input=body, capture_output=True, text=True, check=True,
    )
    return done.stdout.strip()


class RenderVersion(unittest.TestCase):
    def test_renovate_scheme_names_the_parts(self):
        # Doxygen pins the git tag while the image reports a dotted version.
        self.assertEqual(render_manifest.render_version("Release_1_18_0", DOXYGEN_SCHEME), "1.18.0")

    def test_no_scheme_is_verbatim(self):
        self.assertEqual(render_manifest.render_version("2026.06.24", None), "2026.06.24")
        self.assertEqual(render_manifest.render_version("0.16.0", "loose"), "0.16.0")


class BaseImageDigest(unittest.TestCase):
    """A digest-only move of `ubuntu:24.04` is a different base image, so the diff has to see it."""

    # renovate.json's BASE_IMAGE manager, inline.
    RENOVATE = json.dumps({"customManagers": [{
        "managerFilePatterns": ["/^Dockerfile$/"],
        "matchStrings": ["ARG BASE_IMAGE=(?<depName>[^:@\\s]+):(?<currentValue>[^@\\s]+)"
                         "(@(?<currentDigest>sha256:[a-f0-9]+))?"],
    }]})

    def pins(self, digest):
        return render_manifest.parse(f"ARG BASE_IMAGE=ubuntu:24.04@sha256:{digest}\n", self.RENOVATE)[0]

    def test_the_pin_keeps_the_tag_and_a_shortened_digest(self):
        self.assertEqual(self.pins("4fbb8e6a8395" + "0" * 52), {"ubuntu": "24.04@sha256:4fbb8e6a8395"})

    def test_a_digest_only_move_is_a_bump(self):
        moved = render_manifest.moved_pins(self.pins("168a88c" + "0" * 57), self.pins("4fbb8e6a8395" + "0" * 52))
        self.assertEqual(moved, {"ubuntu": ("24.04@sha256:4fbb8e6a8395", "24.04@sha256:168a88c00000")})

    def test_the_content_table_reads_the_tag_alone(self):
        versions = {"distribution": {"ubuntu": "24.04.5"}}
        introduced = {"distribution": {"ubuntu": "runtime"}}
        rows = render_manifest.content_table({"ubuntu": "24.04@sha256:168a88c00000"}, ["ubuntu"],
                                             {"ubuntu": "Ubuntu"}, {}, versions, introduced)
        self.assertEqual(rows[-1], "| Ubuntu | `24.04` | `24.04.5` | `runtime` |")


class MovedPins(unittest.TestCase):
    def test_repinned(self):
        self.assertEqual(
            render_manifest.moved_pins({"cmake": "4.4.0"}, {"cmake": "4.3.0"}),
            {"cmake": ("4.3.0", "4.4.0")},
        )

    def test_added_and_removed_are_None_on_the_absent_side(self):
        self.assertEqual(
            render_manifest.moved_pins({"new": "1"}, {"gone": "1"}),
            {"gone": ("1", None), "new": (None, "1")},
        )

    def test_unchanged_is_empty(self):
        self.assertEqual(render_manifest.moved_pins({"gcc": "15"}, {"gcc": "15"}), {})


class ChangeRows(unittest.TestCase):
    LABELS = {"gcc-mirror/gcc": "GCC", "doxygen/doxygen": "Doxygen"}
    ORDER = ["gcc-mirror/gcc", "doxygen/doxygen"]

    def test_the_three_forms(self):
        moved = {
            "gcc-mirror/gcc": ("15", "16"),
            "doxygen/doxygen": (None, "Release_1_18_0"),
            "dropped": ("1.0", None),
        }
        self.assertEqual(
            render_manifest.change_rows(moved, self.LABELS, self.ORDER, {}),
            [
                "| GCC | `15` | `16` |",
                "| Doxygen | - | `Release_1_18_0` |",
                "| dropped | `1.0` | - |",
            ],
        )

    def test_display_order_wins_over_the_sorted_input(self):
        moved = {"doxygen/doxygen": ("1", "2"), "gcc-mirror/gcc": ("15", "16")}
        rows = render_manifest.change_rows(moved, self.LABELS, self.ORDER, {})
        self.assertEqual([row.split(" | ")[0] for row in rows], ["| GCC", "| Doxygen"])

    def test_the_renovate_scheme_reaches_the_row(self):
        moved = {"doxygen/doxygen": ("Release_1_17_0", "Release_1_18_0")}
        self.assertEqual(
            render_manifest.change_rows(moved, self.LABELS, self.ORDER, {"doxygen/doxygen": DOXYGEN_SCHEME}),
            ["| Doxygen | `1.17.0` | `1.18.0` |"],
        )


class BumpsYaml(unittest.TestCase):
    def test_a_depName_with_a_slash_stays_quoted(self):
        # The record is YAML and json.dumps is what keeps this dependency-free.
        self.assertEqual(
            render_manifest.bumps_yaml({"doxygen/doxygen": "Release_1_18_0"},
                                       {"doxygen/doxygen": "Release_1_17_0"}, True),
            'bumps:\n  "doxygen/doxygen": { "from": "Release_1_17_0", "to": "Release_1_18_0" }',
        )

    def test_values_are_the_raw_pin_not_the_rendered_version(self):
        emitted = render_manifest.bumps_yaml({"doxygen/doxygen": "Release_1_18_0"},
                                             {"doxygen/doxygen": "Release_1_17_0"}, True)
        self.assertIn("Release_1_17_0", emitted)
        self.assertNotIn("1.17.0", emitted)

    def test_nothing_moved(self):
        self.assertEqual(render_manifest.bumps_yaml({"gcc": "15"}, {"gcc": "15"}, True), "bumps: {}")

    def test_not_diffing_records_no_bump_even_when_the_sides_differ(self):
        self.assertEqual(render_manifest.bumps_yaml({"gcc": "16"}, {"gcc": "15"}, False), "bumps: {}")


class NewestReleaseBefore(unittest.TestCase):
    TAGS = ["v1.0", "v1.9", "v1.10", "v1.10-rc.1", "v2.0"]

    def test_ordered_on_the_parsed_version_not_lexically(self):
        with repository_with_tags(["v1.9", "v1.10"]):
            self.assertEqual(check_release_file.newest_release_before(""), "v1.10")

    def test_pre_releases_are_not_releases(self):
        with repository_with_tags(["v1.9", "v1.10-rc.1"]):
            self.assertEqual(check_release_file.newest_release_before(""), "v1.9")

    def test_the_tag_being_cut_is_excluded(self):
        with repository_with_tags(self.TAGS):
            self.assertEqual(check_release_file.newest_release_before("v2.0"), "v1.10")

    def test_a_release_after_the_tag_is_not_before_it(self):
        # Re-checking a shipped record must diff against what preceded it. Answering 'v2.0' here is
        # what made `--check-bumps` on releases/v1.2.yaml report a Doxygen downgrade.
        with repository_with_tags(self.TAGS):
            self.assertEqual(check_release_file.newest_release_before("v1.0"), "")
            self.assertEqual(check_release_file.newest_release_before("v1.10"), "v1.9")

    def test_an_rc_orders_as_its_target_minor(self):
        with repository_with_tags(self.TAGS):
            self.assertEqual(check_release_file.newest_release_before("v2.0-rc.1"), "v1.10")

    def test_no_tags_is_the_first_release(self):
        with repository_with_tags([]):
            self.assertEqual(check_release_file.newest_release_before("v1.0"), "")

    def test_an_unreadable_tag_list_raises_rather_than_reading_as_no_releases(self):
        # Otherwise a checkout whose tags were never fetched silently cuts v1.0 over an existing one.
        with tempfile.TemporaryDirectory() as directory, contextlib.chdir(directory):
            with self.assertRaises(SystemExit):
                check_release_file.newest_release_before("v1.0")


class DiffingGuard(unittest.TestCase):
    """The `--previous-ref ''` path: the sanctioned way to ask for a manifest with no diff, and the
    only diffing case reachable without a git checkout."""

    def test_no_previous_ref_renders_no_changes_section(self):
        out = render("--tag", "v1.4", "--previous-ref", "")
        self.assertIn("## What's inside v1.4", out)
        self.assertNotIn("### Changes since", out)

    def test_no_previous_ref_records_no_bump(self):
        self.assertEqual(render("--tag", "v1.4", "--previous-ref", "", "--bumps-yaml").strip(),
                         "bumps: {}")

    def test_the_table_carries_every_pin_including_the_exempt_one(self):
        out = render("--tag", "v1.4", "--previous-ref", "")
        self.assertIn("| `20260825T000000Z` |", out)
        self.assertIn("| GCC | `15` |", out)
        self.assertIn("| LLVM | `22` |", out)
        self.assertIn("| Doxygen | `1.18.0` |", out)

    def test_an_unreadable_previous_ref_fails_the_record(self):
        # An unverifiable `bumps: {}` in an immutable record reads exactly like a verified one.
        with self.assertRaises(subprocess.CalledProcessError) as raised:
            render("--tag", "v1.4", "--previous-ref", "v0.0-absent", "--bumps-yaml")
        self.assertIn("::error::cannot diff against v0.0-absent", raised.exception.stderr)

    def test_an_unreadable_previous_ref_is_stated_in_the_note(self):
        out = render("--tag", "v1.4", "--previous-ref", "v0.0-absent")
        self.assertIn("Not comparable against `v0.0-absent`", out)
        self.assertNotIn("No pinned version moved.", out)


class Changelog(unittest.TestCase):
    """What the changelog says is GitHub's answer; where it lands in the note is this script's."""

    BLOCK = ("## What's Changed\n"
             "* a merged pull request by @someone in https://example.invalid/pull/1\n\n"
             "**Full Changelog**: https://example.invalid/compare/v1.3...v1.4")

    def test_it_lands_inside_the_marked_region(self):
        # Outside it, --replace-region would keep the old changelog and stack the new one under it.
        out = render("--tag", "v1.4", "--previous-ref", "", changelog=self.BLOCK)
        region = out.split("<!-- manifest:begin -->")[1].split("<!-- manifest:end -->")[0]
        self.assertIn("**Full Changelog**", region)

    def test_whats_inside_precedes_whats_changed(self):
        out = render("--tag", "v1.4", "--previous-ref", "", changelog=self.BLOCK)
        self.assertLess(out.index("## What's inside v1.4"), out.index("## What's Changed"))


class ReplaceRegion(unittest.TestCase):
    BODY = "Hand-written intro.\n\n<!-- manifest:begin -->\nold table\n<!-- manifest:end -->\n\nTrailing prose."

    def replace(self, body, **kwargs):
        return render_manifest.replace_region(body, kwargs.pop("name", "manifest"),
                                              kwargs.pop("replacement", "NEW"),
                                              kwargs.pop("when_absent", "append"))

    def test_only_the_region_is_replaced(self):
        out = self.replace(self.BODY)
        self.assertIn("Hand-written intro.", out)
        self.assertIn("Trailing prose.", out)
        self.assertIn("NEW", out)
        self.assertNotIn("old table", out)

    def test_absent_region_appends_or_prepends(self):
        self.assertTrue(self.replace("body").endswith("NEW"))
        self.assertTrue(self.replace("body", when_absent="prepend").startswith("NEW"))

    def test_a_missing_end_marker_does_not_eat_the_rest_of_the_body(self):
        # The sed this replaces deleted to end-of-file here, losing every hand-written line.
        with self.assertRaises(SystemExit):
            self.replace("intro\n<!-- manifest:begin -->\ntable\n\nTrailing prose.")

    def test_a_duplicated_region_is_refused(self):
        with self.assertRaises(SystemExit):
            self.replace(self.BODY + "\n" + self.BODY)

    def test_markers_out_of_order_are_refused(self):
        with self.assertRaises(SystemExit):
            self.replace("<!-- manifest:end -->\ntable\n<!-- manifest:begin -->")


class Versions(unittest.TestCase):
    """What the images carry. Collected per stage by cxx-toolchain-versions.sh, recorded, diffed."""

    # The published diamond, inline: `dev` inherits static-analysis, `documentation` branches off
    # `build`, so the two leaves are incomparable and what either installs is new in both.
    DOCKERFILE = ("FROM ${BASE_IMAGE} AS runtime\n"
                  "FROM runtime AS build\n"
                  "FROM build AS static-analysis\n"
                  "FROM build AS documentation\n"
                  "FROM static-analysis AS dev\n")

    COLLECTED = {
        "distribution": {"ubuntu": "24.04.3"},
        "compilers": {"gcc-15": "15.2.0", "clang-22": "22.1.8"},
        "libraries": {
            "libstdc++6": "15",
            "libstdc++6-abi": "GLIBCXX_3.4.34",
            "libstdc++6-cxxabi": "CXXABI_1.3.16",
            "libstdc++6-package": "15.2.0-14ubuntu1~24~ppa1",
            "libc++1-22": "22.1.8",
            "libc++1-22-abi": "LIBCPP_ABI_1",
            "libc++1-22-cxxabi": "libc++abi.so.1",
        },
        "tools": {"lcov": "2.0"},
    }

    # Enough of each group for collected_yaml, which refuses a record with a group reporting nothing.
    WHOLE = "distribution.ubuntu=24.04.3\nlibraries.libstdc++6=15\n"
    TOOLCHAIN = "compilers.gcc-15=15.2.0\ntools.cmake=4.4.0\n"

    def collect(self, bodies):
        """(versions, introduced) from one `<stage>.txt` per stage, as the collection step leaves them."""
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            for stage in check_release_file.NORMAL_STAGES:
                (base / f"{stage}.txt").write_text(bodies.get(stage, ""), encoding="utf-8")
            return render_manifest.merge_collected(render_manifest.collected_by_stage(base),
                                                   render_manifest.stage_parents(self.DOCKERFILE))

    def emit(self, bodies):
        return render_manifest.collected_yaml(*self.collect(bodies))

    def test_fields_survive_a_value_containing_no_separator(self):
        self.assertEqual(render_manifest.read_fields("a=1\n\nb=\nnot a field\n"),
                         {"a": "1", "b": ""})

    def test_the_stage_graph_is_read_out_of_the_dockerfile(self):
        self.assertEqual(
            render_manifest.stage_parents(self.DOCKERFILE),
            {"runtime": None, "build": "runtime", "static-analysis": "build",
             "documentation": "build", "dev": "static-analysis"},
        )

    def test_a_component_its_parent_already_carries_is_not_introduced_again(self):
        _, introduced = self.collect({
            "runtime": self.WHOLE,
            "build": self.WHOLE + self.TOOLCHAIN,
            "static-analysis": self.WHOLE + self.TOOLCHAIN,
            "documentation": self.WHOLE + self.TOOLCHAIN,
            "dev": self.WHOLE + self.TOOLCHAIN,
        })
        self.assertEqual(introduced["tools"]["cmake"], ["build"])

    def test_two_incomparable_stages_each_introduce_it(self):
        # Neither leaf inherits from the other, so lcov is new in both.
        _, introduced = self.collect({
            "runtime": self.WHOLE,
            "build": self.WHOLE + self.TOOLCHAIN,
            "static-analysis": self.WHOLE + self.TOOLCHAIN,
            "documentation": self.WHOLE + self.TOOLCHAIN + "tools.lcov=2.0\n",
            "dev": self.WHOLE + self.TOOLCHAIN + "tools.lcov=2.0\n",
        })
        self.assertEqual(introduced["tools"]["lcov"], ["documentation", "dev"])

    def test_a_component_with_no_version_still_carries_a_stage(self):
        # dpkg does not own vcpkg, and its `version` command answers with a date: presence is all the image states.
        versions, introduced = self.collect({
            "runtime": self.WHOLE,
            "build": self.WHOLE + self.TOOLCHAIN + "tools.vcpkg=-\n",
            "static-analysis": self.WHOLE + self.TOOLCHAIN + "tools.vcpkg=-\n",
            "documentation": self.WHOLE + self.TOOLCHAIN + "tools.vcpkg=-\n",
            "dev": self.WHOLE + self.TOOLCHAIN + "tools.vcpkg=-\n",
        })
        self.assertNotIn("vcpkg", versions["tools"])
        self.assertEqual(introduced["tools"]["vcpkg"], ["build"])

    def test_one_component_cannot_be_two_versions(self):
        with self.assertRaises(SystemExit):
            self.collect({
                "runtime": self.WHOLE,
                "build": self.WHOLE + self.TOOLCHAIN,
                "static-analysis": self.WHOLE + self.TOOLCHAIN,
                "documentation": self.WHOLE + self.TOOLCHAIN + "tools.doxygen=1.18.0\n",
                "dev": self.WHOLE + self.TOOLCHAIN + "tools.doxygen=1.17.0\n",
            })

    def test_a_stage_that_was_not_collected_is_refused(self):
        # An absent stage would hand its components to the one above it as though introduced there.
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            for stage in check_release_file.NORMAL_STAGES[:-1]:
                (base / f"{stage}.txt").write_text(self.WHOLE, encoding="utf-8")
            with self.assertRaises(SystemExit):
                render_manifest.collected_by_stage(base)

    def test_the_companion_keys_fold_into_the_row_they_belong_to(self):
        # libc++1-22 carries no `-package` key, as no record up to v1.7 does.
        self.assertEqual(
            render_manifest.library_rows(self.COLLECTED["libraries"]),
            [
                ("libc++1-22", "22.1.8", "LIBCPP_ABI_1", "libc++abi.so.1", ""),
                ("libstdc++6", "15", "GLIBCXX_3.4.34", "CXXABI_1.3.16", "15.2.0-14ubuntu1~24~ppa1"),
            ],
        )

    def test_cxxabi_is_not_read_as_the_abi_of_a_package_ending_in_cxx(self):
        # `-cxxabi` also ends in `-abi`, so the shorter suffix would invent `libc++1-22-cxx`.
        packages = [row[0] for row in render_manifest.library_rows(self.COLLECTED["libraries"])]
        self.assertNotIn("libc++1-22-cxx", packages)

    def test_a_package_whose_name_ends_in_a_field_keeps_it(self):
        # Only a suffix whose package was collected too is a companion key.
        self.assertEqual(render_manifest.library_rows({"weird-abi": "1"}), [("weird-abi", "1", "", "", "")])

    def test_the_companion_keys_share_their_package_stage(self):
        # One stage per component, not one per collected key.
        introduced = {"libraries": {"libstdc++6": "runtime"}}
        self.assertEqual(render_manifest.libraries_table(self.COLLECTED, introduced)[-1],
                         "| `libstdc++6` | `15` | `GLIBCXX_3.4.34` | `CXXABI_1.3.16` | `15.2.0-14ubuntu1~24~ppa1`"
                         " | `runtime` |")

    def test_only_the_libraries_keep_a_table_of_their_own(self):
        # The compilers and the distribution merge into the pin table; the libraries carry no pin.
        self.assertEqual(render_manifest.libraries_table(self.COLLECTED, {})[1],
                         "| Library | Version | ABI | C++ ABI | Package version | Stage introducing |")

    def test_changes_are_flat_and_in_group_order(self):
        previous = {
            "distribution": {"ubuntu": "24.04.2"},
            "compilers": dict(self.COLLECTED["compilers"], **{"gcc-15": "15.1.0"}),
            "libraries": dict(self.COLLECTED["libraries"], **{"libstdc++6-abi": "GLIBCXX_3.4.33"}),
            "tools": self.COLLECTED["tools"],
        }
        self.assertEqual(
            render_manifest.installed_changes(self.COLLECTED, previous),
            ["| Ubuntu | `24.04.2` | `24.04.3` |",
             "| gcc-15 | `15.1.0` | `15.2.0` |",
             "| libstdc++6 (ABI) | `GLIBCXX_3.4.33` | `GLIBCXX_3.4.34` |"],
        )

    def test_a_library_version_keeps_the_bare_package_name(self):
        previous = dict(self.COLLECTED,
                        libraries=dict(self.COLLECTED["libraries"], **{"libstdc++6": "14"}))
        self.assertEqual(render_manifest.installed_changes(self.COLLECTED, previous),
                         ["| libstdc++6 | `14` | `15` |"])

    def test_a_field_new_to_the_record_on_a_package_both_carry_is_no_change(self):
        # v1.7 recorded no `-package`: the library did not move, the record grew a column.
        libraries = {name: value for name, value in self.COLLECTED["libraries"].items()
                     if not name.endswith("-package")}
        previous = dict(self.COLLECTED, libraries=libraries)
        self.assertEqual(render_manifest.installed_changes(self.COLLECTED, previous), [])
        self.assertEqual(render_manifest.installed_changes(previous, self.COLLECTED), [])

    def test_a_field_one_package_alone_loses_is_a_change(self):
        # libc++1-22 still carries both, so the record has not stopped collecting them.
        for field, label, value in (("abi", "ABI", "GLIBCXX_3.4.34"), ("cxxabi", "C++ ABI", "CXXABI_1.3.16")):
            with self.subTest(field=field):
                libraries = dict(self.COLLECTED["libraries"])
                del libraries[f"libstdc++6-{field}"]
                without = dict(self.COLLECTED, libraries=libraries)
                self.assertEqual(render_manifest.installed_changes(without, self.COLLECTED),
                                 [f"| libstdc++6 ({label}) | `{value}` | - |"])
                self.assertEqual(render_manifest.installed_changes(self.COLLECTED, without),
                                 [f"| libstdc++6 ({label}) | - | `{value}` |"])

    def test_a_package_new_to_the_record_lists_every_field(self):
        libraries = {name: value for name, value in self.COLLECTED["libraries"].items()
                     if not name.startswith("libstdc++6")}
        previous = dict(self.COLLECTED, libraries=libraries)
        self.assertEqual(render_manifest.installed_changes(self.COLLECTED, previous),
                         ["| libstdc++6 | - | `15` |",
                          "| libstdc++6 (ABI) | - | `GLIBCXX_3.4.34` |",
                          "| libstdc++6 (C++ ABI) | - | `CXXABI_1.3.16` |",
                          "| libstdc++6 (package version) | - | `15.2.0-14ubuntu1~24~ppa1` |"])

    def test_library_changes_sort_by_package_then_column(self):
        # As keys, `libc6-i386` sorts between `libc6-abi` and `libc6-package`.
        now = {"libc6": "2.40", "libc6-abi": "GLIBC_2.40", "libc6-package": "2.40-0ubuntu1",
               "libc6-i386": "2.40", "libc6-i386-package": "2.40-0ubuntu1"}
        before = {"libc6": "2.39", "libc6-abi": "GLIBC_2.39", "libc6-package": "2.39-0ubuntu8.9",
                  "libc6-i386": "2.39", "libc6-i386-package": "2.39-0ubuntu8.9"}
        rows = render_manifest.installed_changes({"libraries": now}, {"libraries": before})
        self.assertEqual([row.split(" | ")[0] for row in rows],
                         ["| libc6", "| libc6 (ABI)", "| libc6 (package version)",
                          "| libc6-i386", "| libc6-i386 (package version)"])

    def test_nothing_moved_is_no_rows(self):
        self.assertEqual(render_manifest.installed_changes(self.COLLECTED, self.COLLECTED), [])

    def test_a_group_absent_from_the_previous_record_reads_as_added(self):
        self.assertIn("| gcc-15 | - | `15.2.0` |", render_manifest.installed_changes(self.COLLECTED, {}))

    def test_a_component_that_changed_stage_is_reported(self):
        now = {"tools": {"lcov": "documentation dev"}}
        before = {"tools": {"lcov": "dev"}}
        self.assertEqual(render_manifest.introduced_changes(now, before),
                         ["| lcov | `dev` | `documentation`, `dev` |"])

    def test_a_stage_list_reads_as_it_does_in_the_tables_above(self):
        # One code span per stage, in build order - whatever order the collector wrote them in.
        now = {"tools": {"lcov": "dev documentation"}}
        before = {"tools": {"lcov": "dev"}}
        self.assertEqual(render_manifest.introduced_changes(now, before),
                         ["| lcov | `dev` | `documentation`, `dev` |"])

    def test_a_component_carries_its_display_label(self):
        self.assertEqual(
            render_manifest.introduced_changes({"distribution": {"ubuntu": "runtime build"}},
                                               {"distribution": {"ubuntu": "runtime"}}),
            ["| Ubuntu | `runtime` | `runtime`, `build` |"])

    def test_a_component_present_on_one_side_only_is_left_to_the_table_above(self):
        self.assertEqual(render_manifest.introduced_changes({"tools": {"lcov": "dev"}}, {}), [])

    def test_both_sections_are_read_off_a_record(self):
        # No shipped record carries either section yet, so nothing else reaches this reader.
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "v1.4.yaml"
            path.write_text("version: \"v1.4\"\n"
                            "versions:\n  tools:\n    cmake: \"4.1.2\"\n"
                            "introduced:\n  tools:\n    cmake: \"build\"\n", encoding="utf-8")
            self.assertEqual(render_manifest.record_section(path, "versions"),
                             {"tools": {"cmake": "4.1.2"}})
            self.assertEqual(render_manifest.record_section(path, "introduced"),
                             {"tools": {"cmake": "build"}})

            bare = pathlib.Path(directory) / "v1.3.yaml"
            bare.write_text("version: \"v1.3\"\n", encoding="utf-8")
            self.assertEqual(render_manifest.record_section(bare, "versions"), {})
            self.assertEqual(render_manifest.record_section(bare, "introduced"), {})

    def test_an_ungrouped_key_is_refused(self):
        with self.assertRaises(SystemExit):
            self.collect({stage: "gcc-15=15.2.0\n" for stage in check_release_file.NORMAL_STAGES})

    def test_an_unknown_group_is_refused(self):
        with self.assertRaises(SystemExit):
            self.collect({stage: self.WHOLE + "shells.zsh=5.9\n"
                          for stage in check_release_file.NORMAL_STAGES})

    def test_a_group_reporting_nothing_fails_rather_than_recording_an_empty_one(self):
        # An empty group in an immutable record reads exactly like a collection that found nothing.
        with self.assertRaises(SystemExit):
            self.emit({stage: "compilers.gcc-15=15.2.0\n"
                       for stage in check_release_file.NORMAL_STAGES})

    def test_the_emitted_mapping_quotes_names_carrying_a_plus(self):
        emitted = self.emit({stage: self.WHOLE + self.TOOLCHAIN
                             for stage in check_release_file.NORMAL_STAGES})
        self.assertIn('    "libstdc++6": "15"', emitted)
        self.assertIn('    "libstdc++6": "runtime"', emitted)
        self.assertLess(emitted.index("versions:"), emitted.index("introduced:"))


class Content(unittest.TestCase):
    """The pin table and the installed values that share its rows."""

    LABELS = {"gcc-mirror/gcc": "GCC", "conan": "Conan"}

    def installed(self, name, pinned, versions, introduced=None):
        return render_manifest.installed_cell(name, pinned, versions, introduced or {}, None)

    def test_a_pin_the_images_carry_reads_its_version(self):
        versions = {"compilers": {"gcc-15": "15.2.0"}}
        self.assertEqual(self.installed("gcc-mirror/gcc", "15", versions), "`15.2.0`")

    def test_a_pin_the_images_do_not_carry_reads_as_missing(self):
        versions = {"compilers": {"clang-22": "22.1.8"}}
        self.assertEqual(self.installed("gcc-mirror/gcc", "15", versions), "-")

    def test_a_pin_that_is_installed_and_cannot_state_a_version_reads_the_pin(self):
        # `-` says the images do not have it, which for vcpkg would be false: only its version is
        # unknowable, and the stage is what says so.
        versions = {"tools": {"cmake": "4.4.0"}}
        introduced = {"tools": {"vcpkg": "build"}}
        self.assertEqual(self.installed("microsoft/vcpkg", "2026.06.24", versions, introduced),
                         "`2026.06.24`")

    def test_a_selector_pin_reports_every_major_it_resolved_to(self):
        # `>=15` names no major (docs/IMAGES_VALIDATION.md), so the cell reports what the
        # installer chose, and no row is left over.
        versions = {"compilers": {"gcc-15": "15.2.0", "gcc-16": "16.0.1"}}
        self.assertEqual(self.installed("gcc-mirror/gcc", ">=15", versions), "`15.2.0`, `16.0.1`")
        self.assertEqual(render_manifest.unpinned_rows({"gcc-mirror/gcc": ">=15"}, versions), [])

    def test_a_selector_orders_by_major_rather_than_as_text(self):
        versions = {"compilers": {"gcc-9": "9.5.0", "gcc-10": "10.5.0"}}
        self.assertEqual(self.installed("gcc-mirror/gcc", "all", versions), "`9.5.0`, `10.5.0`")

    def test_a_selector_that_resolved_to_nothing_reads_as_missing(self):
        versions = {"compilers": {"clang-22": "22.1.8"}}
        self.assertEqual(self.installed("gcc-mirror/gcc", ">=15", versions), "-")

    def test_a_group_nothing_was_collected_for_leaves_the_cell_empty(self):
        # A dry run renders with no record, and has nothing to report rather than a missing pin.
        self.assertEqual(self.installed("gcc-mirror/gcc", "15", {}), "")

    def test_a_pin_equal_to_what_shipped_repeats_it(self):
        # An empty cell beside a version reads as "not installed", which is what it never means.
        versions = {"tools": {"conan": "2.31.1"}}
        introduced = {"tools": {"conan": "build"}}
        rows = render_manifest.content_table({"conan": "2.31.1"}, ["conan"], self.LABELS, {},
                                             versions, introduced)
        self.assertEqual(rows[-1], "| Conan | `2.31.1` | `2.31.1` | `build` |")

    def test_a_component_no_pin_accounts_for_reads_apt(self):
        # Installed with no pin is what a reader cannot learn from the Dockerfile, and `apt` is
        # the answer to what fixes its version.
        versions = {"compilers": {"gcc-15": "15.2.0", "gcc-13": "13.4.0"}}
        introduced = {"compilers": {"gcc-15": "build", "gcc-13": "build"}}
        rows = render_manifest.content_table({"gcc-mirror/gcc": "15"}, ["gcc-mirror/gcc"],
                                             self.LABELS, {}, versions, introduced)
        self.assertIn("| gcc-13 | `apt` | `13.4.0` | `build` |", rows)

    def test_a_tool_built_from_a_pin_shares_the_pin_row(self):
        # include-what-you-use is built from source: its pin is what fixes the version, not apt.
        versions = {"tools": {"include-what-you-use": "0.26"}}
        introduced = {"tools": {"include-what-you-use": "static-analysis"}}
        name = "include-what-you-use/include-what-you-use"
        rows = render_manifest.content_table({name: "0.26"}, [name], {name: "include-what-you-use"},
                                             {}, versions, introduced)
        self.assertEqual(rows[2:], ["| include-what-you-use | `0.26` | `0.26` | `static-analysis` |"])

    def test_rows_read_in_build_order(self):
        versions = {"tools": {"lcov": "2.0", "ccache": "4.9.1"}}
        introduced = {"tools": {"lcov": "documentation dev", "ccache": "build"}}
        rows = render_manifest.content_table({}, [], self.LABELS, {}, versions, introduced)
        self.assertLess(rows.index("| ccache | `apt` | `4.9.1` | `build` |"),
                        rows.index("| lcov | `apt` | `2.0` | `documentation`, `dev` |"))

    def test_a_record_with_no_collection_holds_the_pins_alone(self):
        rows = render_manifest.content_table({"conan": "2.31.1"}, ["conan"], self.LABELS, {}, {}, {})
        self.assertEqual(rows, ["| Component | Pinned |", "| --- | --- |", "| Conan | `2.31.1` |"])

    def test_the_summary_names_what_the_table_below_it_holds(self):
        # The two sentences explaining those columns are suppressed with the collection,
        # so columns rendered empty arrive with nothing to account for them.
        note = render("--tag", "v1.4")
        self.assertIn("<b>Full content</b> - every version this release pins", note)
        self.assertNotIn("Stage introducing", note)

    def test_the_distribution_pin_reads_a_key_its_value_does_not_complete(self):
        # `ubuntu` is the whole key; `gcc-{}` takes the pin. Both go through one template.
        versions = {"distribution": {"ubuntu": "24.04.3"}}
        self.assertEqual(self.installed("ubuntu", "24.04", versions), "`24.04.3`")


class Images(unittest.TestCase):
    """The tag surface of one release, generated from the record's own stage keys."""

    def test_every_published_stage_gets_a_row(self):
        rows = render_manifest.images_table("v1.4")
        self.assertEqual(len(rows) - 2, len(check_release_file.NORMAL_STAGES))

    def test_runtime_has_no_cross_variant(self):
        runtime = next(row for row in render_manifest.images_table("v1.4") if row.startswith("| `runtime`"))
        self.assertTrue(runtime.endswith("|  |"))

    def test_dev_carries_its_unprefixed_aliases(self):
        dev = next(row for row in render_manifest.images_table("v1.4") if row.startswith("| `dev`"))
        self.assertIn("`v1.4`", dev)
        self.assertIn("`cross-v1.4`", dev)


class NoteHeading(unittest.TestCase):
    def test_the_date_reaches_the_heading(self):
        self.assertIn("## What's inside v1.4 - 2026-08-25",
                      render("--tag", "v1.4", "--previous-ref", "", "--date", "2026-08-25"))

    def test_no_date_asked_no_date_rendered(self):
        # A local render stays byte-comparable with the one before it.
        self.assertIn("## What's inside v1.4\n", render("--tag", "v1.4", "--previous-ref", ""))

    def test_a_rendered_date_reads_back(self):
        # The promote job re-dates a note from the release it already published, so the heading
        # this renders and the date --print-date recovers have to be the same format.
        note = render("--tag", "v1.4", "--previous-ref", "", "--date", "2026-08-25")
        self.assertEqual("2026-08-25", print_date(note))

    def test_an_undated_note_reads_back_empty(self):
        # A first release, where the caller falls back to today.
        self.assertEqual("", print_date(render("--tag", "v1.4", "--previous-ref", "")))

    def test_the_cross_targets_are_the_ones_binutils_resolves(self):
        note = render("--tag", "v1.4", "--previous-ref", "")
        for target in render_manifest.cross_targets():
            self.assertIn(f"`{target}`", note)


class Validate(unittest.TestCase):
    def test_a_sound_record_reports_nothing(self):
        self.assertEqual(check_release_file.validate("releases/v1.4.yaml", record()), [])

    def test_every_violation_is_reported_not_only_the_first(self):
        broken = record(version="1.4", commit="abc", digests={})
        errors = check_release_file.validate("releases/1.4.yaml", broken)
        self.assertTrue(any("malformed" in error for error in errors))
        self.assertTrue(any("40-hex" in error for error in errors))
        self.assertTrue(any("missing stages" in error for error in errors))

    def test_the_filename_stem_must_match_the_version(self):
        errors = check_release_file.validate("releases/v9.9.yaml", record())
        self.assertTrue(any("does not match" in error for error in errors))

    def test_a_candidate_promotes_to_its_own_minor(self):
        errors = check_release_file.validate("releases/v1.5.yaml", record(version="v1.5"))
        self.assertTrue(any("neither candidate" in error for error in errors))

    def test_a_major_is_the_sanctioned_mismatch(self):
        self.assertEqual(check_release_file.validate("releases/v2.0.yaml", record(version="v2.0")), [])

    def test_digests_are_checked_in_both_directions(self):
        extra = record()
        extra["digests"]["invented"] = f"sha256:{'0' * 64}"
        self.assertTrue(any("unexpected stages" in error
                            for error in check_release_file.validate("releases/v1.4.yaml", extra)))

    def test_a_digest_must_be_sha256_64_hex(self):
        short = record()
        short["digests"]["dev"] = "sha256:abc"
        self.assertTrue(any("digests.dev" in error
                            for error in check_release_file.validate("releases/v1.4.yaml", short)))

    def test_bumps_shape(self):
        errors = check_release_file.validate("releases/v1.4.yaml",
                                             record(bumps={"gcc": {"from": "15"}}))
        self.assertTrue(any("bumps.gcc" in error for error in errors))

    def test_an_unknown_top_level_key_is_refused(self):
        errors = check_release_file.validate("releases/v1.4.yaml", record(unexpected={}))
        self.assertTrue(any("unknown top-level keys" in error for error in errors))

    def test_versions_is_optional(self):
        # Every record cut before the collector existed has none.
        self.assertEqual(check_release_file.validate("releases/v1.4.yaml", record()), [])

    def test_versions_accepts_a_collected_stage(self):
        sound = record(versions={"compilers": {"gcc-15": "15.2.0"}})
        self.assertEqual(check_release_file.validate("releases/v1.4.yaml", sound), [])

    def test_versions_refuses_a_group_nothing_collects(self):
        errors = check_release_file.validate("releases/v1.4.yaml",
                                             record(versions={"shells": {"zsh": "5.9"}}))
        self.assertTrue(any("versions: unexpected groups" in error for error in errors))

    def test_versions_refuses_an_empty_group(self):
        errors = check_release_file.validate("releases/v1.4.yaml", record(versions={"compilers": {}}))
        self.assertTrue(any("versions.compilers: empty" in error for error in errors))

    def test_versions_refuses_a_non_string_value(self):
        errors = check_release_file.validate("releases/v1.4.yaml",
                                             record(versions={"compilers": {"gcc-15": 15}}))
        self.assertTrue(any("versions.compilers.gcc-15" in error for error in errors))

    def test_introduced_refuses_a_stage_that_is_not_published(self):
        errors = check_release_file.validate(
            "releases/v1.4.yaml", record(introduced={"tools": {"gdb": "nosuchstage"}}))
        self.assertTrue(any("introduced.tools.gdb: not a published stage" in error for error in errors))

    def test_introduced_refuses_stages_out_of_build_order(self):
        # Ordered and deduplicated, so two records diff as text rather than as sets.
        errors = check_release_file.validate(
            "releases/v1.4.yaml", record(introduced={"tools": {"lcov": "dev documentation"}}))
        self.assertTrue(any("is not a deduplicated" in error for error in errors))

    def test_every_measured_version_belongs_to_a_component_with_a_stage(self):
        errors = check_release_file.validate(
            "releases/v1.4.yaml",
            record(versions={"compilers": {"gcc-15": "15.2.0"}}, introduced={"compilers": {}}))
        self.assertTrue(any("introduced.compilers.gcc-15: missing" in error for error in errors))

    def test_a_library_companion_key_folds_onto_its_package(self):
        # One stage per component: `-abi` does not need an entry of its own.
        sound = record(
            versions={"libraries": {"libstdc++6": "15", "libstdc++6-abi": "GLIBCXX_3.4.34"}},
            introduced={"libraries": {"libstdc++6": "runtime"}})
        self.assertEqual(check_release_file.validate("releases/v1.4.yaml", sound), [])

    def test_a_component_with_a_stage_and_no_version_is_sound(self):
        # vcpkg is installed and states no version, so `introduced:` is the wider of the two.
        sound = record(versions={"tools": {"cmake": "4.4.0"}},
                       introduced={"tools": {"cmake": "build", "vcpkg": "build"}})
        self.assertEqual(check_release_file.validate("releases/v1.4.yaml", sound), [])


class Targets(unittest.TestCase):
    def test_dev_owns_the_unprefixed_aliases(self):
        self.assertEqual(check_release_file.prefixes("dev"), ["dev-", ""])
        self.assertEqual(check_release_file.prefixes("dev-cross"), ["dev-cross-", "cross-"])

    def test_every_other_stage_is_named_explicitly(self):
        self.assertEqual(check_release_file.prefixes("build"), ["build-"])
        self.assertEqual(check_release_file.prefixes("build-cross"), ["build-cross-"])

    def test_the_plan_covers_every_recorded_stage_and_its_aliases(self):
        captured = io.StringIO()
        with contextlib.redirect_stdout(captured):
            check_release_file.print_targets(record())
        lines = captured.getvalue().splitlines()
        expected = sum(len(check_release_file.prefixes(key))
                       for key in check_release_file.expected_digest_keys())
        self.assertEqual(len(lines), expected)
        self.assertIn(f"sha256:{'0' * 64} v1.4-rc.1 v1.4 latest", lines)
        self.assertIn(f"sha256:{'0' * 64} dev-v1.4-rc.1 dev-v1.4 dev-latest", lines)

    def test_a_records_file_sources_from_its_own_tag(self):
        captured = io.StringIO()
        with contextlib.redirect_stdout(captured):
            check_release_file.print_targets(record(version="v2.0", candidate=None))
        self.assertIn(f"sha256:{'0' * 64} v2.0 v2.0 latest", captured.getvalue().splitlines())


class Compose(unittest.TestCase):
    """Against a library of its own, so renaming a helper in shared.sh cannot turn these red."""

    LIBRARY = """\
failures=0

die() { echo "[${this_script_name}] error: $*" >&2; exit 1; }

warn(){
    echo "[${this_script_name}] $*" >&2
}
"""

    SOURCE = 'source "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../lib/shared.sh"\n'

    # Every position bash starts a command in.
    # The `case` arm carries the most weight: it is how each published script reads its options,
    # so a scan blind to it drops `die` from all of them.
    POSITIONS = {
        "an operator": 'foo || die "x"',
        "a separator": 'foo; die "x"',
        "a case arm": 'case "$1" in * ) die "x" ;; esac',
        "a then branch": 'if foo; then die "x"; fi',
        "an else branch": 'if foo; then foo; else die "x"; fi',
        "a loop body": 'for x in a; do die "x"; done',
        "a condition": 'if die "x"; then foo; fi',
        "a brace group": '{ die "x"; }',
        "a negation": '! die "x"',
    }

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        library = pathlib.Path(directory.name) / "shared.sh"
        library.write_text(self.LIBRARY, encoding="utf-8")
        self.addCleanup(setattr, compose_standalone, "LIBRARY", compose_standalone.LIBRARY)
        compose_standalone.LIBRARY = library

    def compose(self, body):
        return compose_standalone.compose(f"this_script_name=probe\n{self.SOURCE}{body}\n")

    def test_a_helper_is_inlined_from_every_command_position(self):
        for position, body in self.POSITIONS.items():
            with self.subTest(position=position):
                self.assertIn("die()", self.compose(body))

    def test_a_name_that_is_not_a_call_is_left_alone(self):
        # Either one read as a call would fire the check below on a script that is sound.
        self.assertNotIn("die()", self.compose('echo "the die is cast"'))
        self.assertNotIn("die()", self.compose("nodie_here foo"))

    def test_only_the_helpers_a_script_calls_are_inlined(self):
        self.assertNotIn("warn()", self.compose('foo || die "x"'))

    def test_a_script_that_sources_nothing_composes_to_itself(self):
        # Every script the composer is pointed at sources the library, so this is the only
        # exercise of the contract.
        script = 'this_script_name=probe\nusage(){ echo usage; }\nusage\n'
        self.assertEqual(compose_standalone.compose(script), script)

    def test_a_script_that_sources_nothing_is_still_held_to_the_helpers_it_names(self):
        with self.assertRaises(SystemExit) as refusal:
            compose_standalone.compose('this_script_name=probe\ndie "x"\n')
        self.assertIn("die()", str(refusal.exception))

    def test_a_call_the_scan_cannot_see_is_refused_rather_than_dropped(self):
        # Standing in for the next command position calls() cannot read:
        # a scan that finds nothing composes a file naming a helper it does not carry.
        self.addCleanup(setattr, compose_standalone, "calls", compose_standalone.calls)
        compose_standalone.calls = lambda *_: set()
        with self.assertRaises(SystemExit):
            self.compose('die "x"')


class ComposeAptFiles(unittest.TestCase):
    """The apt/ files a composed script answers for, run rather than read."""

    INSTALL = HERE.parent.parent / "install"

    def answer(self, script, name):
        """What apt_file prints for `name` once `script` is composed, or None when it refuses."""
        composed = compose_standalone.compose(script.read_text(encoding="utf-8"),
                                              compose_standalone.apt_files_of(script))
        body = dict(compose_standalone.declarations(composed))["apt_file"]
        result = subprocess.run(["bash", "-c", f'{body}\napt_file "$1"', "probe", name],
                                capture_output=True, text=True)
        return result.stdout if result.returncode == 0 else None

    def test_every_file_comes_out_as_it_went_in(self):
        script = self.INSTALL / "gcc.sh"
        files = compose_standalone.apt_files_of(script)
        self.assertTrue(files)
        for path in files:
            with self.subTest(file=path.name):
                self.assertEqual(self.answer(script, path.name), path.read_text(encoding="utf-8"))

    def test_an_unknown_name_is_refused(self):
        self.assertIsNone(self.answer(self.INSTALL / "gcc.sh", "absent.sources"))

    def test_a_script_with_no_file_of_its_own_is_refused(self):
        script = self.INSTALL / "gcc.sh"
        with self.assertRaises(SystemExit) as refusal:
            compose_standalone.compose(script.read_text(encoding="utf-8"))
        self.assertIn("apt_file()", str(refusal.exception))

    def test_only_the_files_named_for_the_script_are_picked(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "apt").mkdir()
            for name in ("gcc.asc", "gcc-ppa.sources", "gccgo.asc", "llvm.asc"):
                (root / "apt" / name).touch()
            self.assertEqual([path.name for path in compose_standalone.apt_files_of(root / "gcc.sh")],
                             ["gcc-ppa.sources", "gcc.asc"])

    def test_every_source_names_a_key_that_ships_and_has_its_pinning_rules(self):
        # The path in Signed-By is where install_apt_source writes the key.
        # The origin a rule matches is not checked: only the repository states it.
        for source in sorted((self.INSTALL / "apt").glob("*.sources")):
            with self.subTest(source=source.name):
                key = re.search(r"^Signed-By: /etc/apt/keyrings/toolchain-(\S+)$",
                                source.read_text(encoding="utf-8"), re.M)
                self.assertIsNotNone(key)
                self.assertTrue((source.parent / key.group(1)).is_file())
                self.assertTrue(source.with_suffix(".pref").is_file())


class ComposeAll(unittest.TestCase):
    """What `--all` names its output, which is what a release attaches."""

    def test_each_output_is_named_for_the_directory_it_came_from(self):
        # One basename under two directories therefore lands as two assets.
        # The install and checks runs share an output directory, so without the prefix the second
        # overwrites the first, and the upload action's expected-against-attached comparison reads
        # the same shortened list on both sides and passes.
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            out_dir = root / "assets"
            for leaf in ("install", "checks"):
                (root / leaf).mkdir()
                (root / leaf / "probe.sh").write_text("this_script_name=probe\n", encoding="utf-8")
                subprocess.run([sys.executable, str(HERE / "compose_standalone.py"),
                                "--all", str(out_dir), str(root / leaf)],
                               capture_output=True, text=True, check=True)
            self.assertEqual(sorted(path.name for path in out_dir.iterdir()),
                             ["checks_probe.sh", "install_probe.sh"])


class Pins(unittest.TestCase):
    """The one pin invariant that reads past the value: everything after it has to be one version or nothing."""

    # Without the annotation above it, an ARG is also reported as unwatched,
    # and the sound case cannot assert an empty result.
    ANNOTATION = "# renovate: datasource=custom.toolchain-ppa-gcc depName=gcc-mirror/gcc"

    def check(self, declaration):
        problems, _ = check_dependencies_pins.check(f"{self.ANNOTATION}\n{declaration}\n",
                                                    RENOVATE, render_manifest)
        return [message for _, message in problems]

    def test_a_trailing_comment_is_not_a_second_version(self):
        self.assertEqual(self.check("ARG GCC_VERSIONS=15 # the PPA carries one series at a time"), [])

    def test_a_second_version_is_refused(self):
        self.assertIn("GCC_VERSIONS=15 14 carries more than one token",
                      "\n".join(self.check("ARG GCC_VERSIONS=15 14")))

    def test_a_second_version_behind_a_comment_is_refused_naming_the_versions_alone(self):
        problems = self.check("ARG GCC_VERSIONS=15 14 # both series")
        self.assertEqual(len(problems), 1)
        self.assertIn("GCC_VERSIONS=15 14 carries more than one token", problems[0])
        self.assertNotIn("both series", problems[0])


if __name__ == "__main__":
    unittest.main(verbosity=2)
