"""Execute workflow shell blocks with local boundary stubs; no GitHub writes."""
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[2]


def workflow_run(workflow, step):
    source = (ROOT / ".github/workflows" / workflow).read_text()
    block = source.split(f"      - name: {step}\n", 1)[1].split("\n      - name:", 1)[0]
    lines = block.split("        run: |\n", 1)[1].splitlines()
    shell = []
    for line in lines:
        if line.strip() and not line.startswith("          "):
            break
        shell.append(line)
    return textwrap.dedent("\n".join(shell))


class WorkflowCommandTests(unittest.TestCase):
    def test_only_a_pushed_tag_starts_a_release(self):
        source = (ROOT / ".github/workflows/release.yml").read_text()
        triggers = source.split("\non:\n", 1)[1].split("\n\n", 1)[0]
        self.assertEqual(triggers, '  push:\n    tags:\n      - "v*"')
        for workflow in (ROOT / ".github/workflows").glob("*.yml"):
            with self.subTest(workflow=workflow.name):
                text = workflow.read_text()
                self.assertNotIn("release.yml", text)
                if workflow.name != "release.yml":
                    self.assertNotIn("${{ secrets.", text)
                    self.assertNotIn("secrets: inherit", text)
                    self.assertNotIn("git/refs", text)

    def test_actions_are_pinned_to_commits(self):
        for workflow in (ROOT / ".github/workflows").glob("*.yml"):
            for action in re.findall(r"uses: (.+)$", workflow.read_text(), re.MULTILINE):
                with self.subTest(workflow=workflow.name, action=action):
                    if not action.startswith("./"):
                        self.assertRegex(action, r"^[\w-]+/[\w-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$")

    def test_release_tools_are_pinned(self):
        source = (ROOT / ".github/workflows/release.yml").read_text()
        self.assertNotIn("brew install", source)
        self.assertNotIn("ssh-keyscan", source)
        self.assertIn('BUNDLE_FROZEN: "true"', source)
        self.assertRegex((ROOT / "Gemfile").read_text(), r'gem "fastlane", "\d+\.\d+\.\d+"')
        self.assertRegex((ROOT / "Gemfile.lock").read_text(), r"(?m)^  fastlane \(\d+\.\d+\.\d+\) sha256=[0-9a-f]{64}$")

    def test_xcodegen_with_another_checksum_is_not_installed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "curl").write_text('#!/usr/bin/env bash\nwhile [[ "$1" != -o ]]; do shift; done\nprintf changed > "$2"\n')
            (root / "curl").chmod(0o755)
            result = subprocess.run(
                ["bash", str(ROOT / "scripts/install-xcodegen.sh"), str(root / "tools")],
                env={**os.environ, "PATH": f"{root}:{os.environ['PATH']}"}, capture_output=True, text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((root / "tools").exists())

    def test_homebrew_publisher_only_stages_the_octorunner_cask(self):
        publisher = workflow_run("release.yml", "Update Homebrew Tap (loesch-digital/tap)")
        self.assertIn("loesch-digital/homebrew-tap", publisher)
        self.assertEqual(re.findall(r"^git add (.+)$", publisher, re.MULTILINE), ["Casks/octorunner.rb"])
        self.assertIn('scripts/release_tools.py cask "v${VERSION}" "${SHA256}"', publisher)
        self.assertIn("&& steps.order.outputs.latest == 'true'", (ROOT / ".github/workflows/release.yml").read_text())

    def test_build_workflows_clean_only_build_artifacts_even_after_failure(self):
        for workflow in ("ci.yml", "release.yml"):
            with self.subTest(workflow=workflow), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                source = (ROOT / ".github/workflows" / workflow).read_text()
                step = "Clean workspace build artifacts"
                self.assertIn(f"- name: {step}\n        if: always()", source)
                self.assertGreater(source.index(f"- name: {step}"), source.rindex("uses: actions/upload-artifact"))
                paths = [root / path for path in ["DerivedData", "Packages/OctoRunnerKit/.build", "dist", "source"]]
                for path in paths:
                    path.mkdir(parents=True)
                    (path / "file").touch()
                subprocess.run(["bash", "-euo", "pipefail", "-c", workflow_run(workflow, step)], cwd=root, check=True)
                self.assertTrue(all(not path.exists() for path in paths[:2]))
                self.assertTrue(all((path / "file").exists() for path in paths[2:]))

    def test_build_workflows_pin_the_toolchain_available_on_each_hosted_image(self):
        for workflow, image, version in (
            ("ci.yml", "macos-26-intel", "26.6"),
            ("release.yml", "xcode-27", "27.2"),
        ):
            with self.subTest(workflow=workflow):
                source = (ROOT / ".github/workflows" / workflow).read_text()
                self.assertEqual(re.findall(r"^    runs-on: ((?:macos|xcode)-.+)$", source, re.MULTILINE), [image])
                self.assertIn(f"DEVELOPER_DIR: /Applications/Xcode_{version}.app/Contents/Developer", source)
                self.assertNotIn("matrix.", source)
        release_build = workflow_run("ci.yml", "Build OctoRunner.app (Release)")
        self.assertIn("ARCHS=arm64", release_build)
        self.assertIn("ONLY_ACTIVE_ARCH=NO", release_build)

    def test_ci_skips_the_mac_build_only_for_website_changes(self):
        source = (ROOT / ".github/workflows/ci.yml").read_text()
        self.assertIn("- name: Detect website-only changes\n", source)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*arguments):
                return subprocess.check_output(["git", *arguments], cwd=root, text=True).strip()

            git("init", "--quiet")
            git("config", "user.name", "Workflow Test")
            git("config", "user.email", "workflow@example.test")
            git("commit", "--quiet", "--allow-empty", "-m", "Base")
            base = git("rev-parse", "HEAD")
            output = root / "outputs"
            for paths, expected in [
                (["website/index.html", ".github/workflows/website.yml"], "true"),
                (["website/style.css", "App/OctoRunnerApp.swift"], "false"),
            ]:
                with self.subTest(paths=paths):
                    for name in paths:
                        path = root / name
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_text("change")
                        git("add", name)
                    git("commit", "--quiet", "-m", "Update files")
                    output.write_text("")
                    result = subprocess.run(
                        ["bash", "-euo", "pipefail", "-c", workflow_run("ci.yml", "Detect website-only changes")],
                        cwd=root, env={**os.environ, "GITHUB_EVENT_NAME": "pull_request",
                                       "BASE_SHA": base, "GITHUB_SHA": git("rev-parse", "HEAD"),
                                       "GITHUB_OUTPUT": str(output)}, capture_output=True, text=True,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(output.read_text(), f"website_only={expected}\n")

    def test_dispatched_ci_builds_only_a_pinned_main_commit(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

            git("init", "--quiet")
            git("config", "user.name", "Workflow Test")
            git("config", "user.email", "workflow@example.test")
            git("commit", "--quiet", "--allow-empty", "-m", "Checked commit")
            commit = git("rev-parse", "HEAD")
            git("update-ref", "refs/remotes/origin/main", commit)
            git("commit", "--quiet", "--allow-empty", "-m", "Unmerged commit")
            unmerged = git("rev-parse", "HEAD")
            output = root / "outputs"

            for event, ref, checked_out, requested, valid in [
                ("workflow_dispatch", "refs/heads/main", commit, commit, True),
                ("workflow_run", "refs/heads/main", commit, commit, True),
                ("workflow_run", "refs/heads/another", commit, commit, False),
                ("workflow_run", "refs/heads/main", unmerged, commit, False),
                ("workflow_run", "refs/heads/main", unmerged, unmerged, False),
            ]:
                with self.subTest(event=event, ref=ref, checked_out=checked_out, requested=requested):
                    git("checkout", "--quiet", "--detach", checked_out)
                    output.write_text("")
                    result = subprocess.run(
                        ["bash", "-euo", "pipefail", "-c", workflow_run("ci.yml", "Detect website-only changes")],
                        cwd=root, env={**os.environ, "GITHUB_EVENT_NAME": event, "GITHUB_REF": ref,
                                       "CHECKED_COMMIT": requested, "BASE_SHA": "", "GITHUB_SHA": checked_out,
                                       "GITHUB_OUTPUT": str(output)}, capture_output=True, text=True,
                    )
                    self.assertEqual(result.returncode == 0, valid, result.stderr)
                    self.assertEqual(output.read_text(), "website_only=false\n" if valid else "")

    def run_step(self, workflow, step, command, stub, extra_env=None, cwd=None):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            executable = root / command
            executable.write_text("#!/usr/bin/env bash\n" + stub)
            executable.chmod(0o755)
            return subprocess.run(
                ["bash", "-euo", "pipefail", "-c", workflow_run(workflow, step)],
                cwd=cwd,
                env={**os.environ, "PATH": f"{root}:{os.environ['PATH']}", **(extra_env or {})},
                capture_output=True, text=True,
            )

    def test_release_workflow_extracts_beta_distribution_policy(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "outputs"
            result = subprocess.run(
                ["bash", "-euo", "pipefail", "-c", workflow_run("release.yml", "Extract Release Version from Git Tag")],
                cwd=ROOT, env={**os.environ, "TAG": "v0.5.0-beta.1", "GITHUB_OUTPUT": str(output)},
                capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            values = dict(line.split("=", 1) for line in output.read_text().splitlines())
            self.assertEqual(values.get("bundle_version"), "0.5.0")
            self.assertEqual(values.get("update_homebrew"), "false")

    def test_dependabot_merges_only_the_exact_successfully_tested_minor_or_patch_head(self):
        repo = "loesch-digital/octorunner"
        head = "a" * 40
        jobs = [
            {"name": "Detect app changes", "conclusion": "success"},
            {"name": "Build and test the macOS app", "conclusion": "success"},
            {"name": "Swift 6 Strict Concurrency & macOS App Build", "conclusion": "success"},
        ]
        pull = {
            "number": 123,
            "state": "open",
            "draft": False,
            "user": {"login": "dependabot[bot]"},
            "base": {"ref": "main", "repo": {"full_name": repo}},
            "head": {"ref": "dependabot/github_actions/actions/checkout-7.0.2", "sha": head,
                     "repo": {"full_name": repo}},
        }
        patch = "  update-type: version-update:semver-patch"
        minor = "  update-type: version-update:semver-minor"
        stub = r"""
case "$1 $2" in
  'api --paginate')
    case "$4" in
      "repos/$REPO/actions/runs/12/attempts/2/jobs") printf '%s\n' "$JOBS" ;;
      "repos/$REPO/commits/$HEAD_SHA/pulls") printf '%s\n' "$PULLS" ;;
      *) exit 20 ;;
    esac ;;
  "api repos/$REPO/commits/$HEAD_SHA") printf '%s\n' "$MESSAGE" ;;
  'pr merge') printf '%s\n' "$*" ;;
  'pr view') printf '%s\n' "$MERGE_SHA" ;;
  *) exit 21 ;;
esac
"""
        for label, run_jobs, pulls, message, eligible in [
            ("patch", jobs, [pull], patch, True),
            ("minor and patch", jobs, [pull], f"{minor}\n{patch}", True),
            ("major inside group", jobs, [pull], f"{minor}\n  update-type: version-update:semver-major", False),
            ("missing metadata", jobs, [pull], "Bump a dependency", False),
            ("unrelated prose", jobs, [pull], f"release note {patch}", False),
            ("skipped macOS", [jobs[0], {**jobs[1], "conclusion": "skipped"}, jobs[2]], [pull], patch, False),
            ("missing macOS", [jobs[0], jobs[2]], [pull], patch, False),
            ("failed job", [jobs[0], {**jobs[1], "conclusion": "failure"}, jobs[2]], [pull], patch, False),
            ("ambiguous", jobs, [pull, {**pull, "number": 124}], patch, False),
            ("different author", jobs, [{**pull, "user": {"login": "someone"}}], patch, False),
            ("different head", jobs, [{**pull, "head": {**pull["head"], "sha": "b" * 40}}], patch, False),
            ("different base", jobs, [{**pull, "base": {**pull["base"], "ref": "release"}}], patch, False),
            ("fork", jobs, [{**pull, "head": {**pull["head"], "repo": {"full_name": "fork/octorunner"}}}], patch, False),
            ("draft", jobs, [{**pull, "draft": True}], patch, False),
            ("release tool", jobs, [{**pull, "head": {**pull["head"], "ref": "dependabot/bundler/fastlane-2.244.0"}}],
             patch, False),
        ]:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                output = Path(directory) / "outputs"
                output.touch()
                merge = "c" * 40
                result = self.run_step("dependabot-automerge.yml", "Merge when eligible", "gh", stub, {
                    "REPO": repo, "RUN_ID": "12", "RUN_ATTEMPT": "2", "HEAD_SHA": head,
                    "JOBS": json.dumps([{"jobs": run_jobs}]), "PULLS": json.dumps([pulls]), "MESSAGE": message,
                    "MERGE_SHA": merge, "GITHUB_OUTPUT": str(output),
                })
                self.assertEqual(result.returncode, 0, result.stderr)
                actual_merges = [line for line in result.stdout.splitlines() if line.startswith("pr merge")]
                expected = [f"pr merge 123 --repo {repo} --merge --match-head-commit {head}"] if eligible else []
                self.assertEqual(actual_merges, expected)
                self.assertEqual(output.read_text(), f"sha={merge}\n" if eligible else "")

    def test_a_failed_publication_never_overwrites_a_release(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "release.zip"
            archive.write_bytes(b"synthetic archive")
            result = self.run_step("release.yml", "Publish New GitHub Release", "gh", '''
case "$2" in
  view) echo offline >&2; exit 1 ;;
  upload) echo archive-overwritten; exit 0 ;;
  create) echo release-already-exists >&2; exit 1 ;;
esac
''', {"TAG": "v0.4.3", "LATEST": "true", "ZIP_PATH": str(archive)}, cwd=ROOT)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("release-already-exists", result.stderr)
            self.assertNotIn("archive-overwritten", result.stdout)

    def test_a_second_run_uses_the_published_archive_for_homebrew(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = root / "release.zip"
            archive.write_bytes(b"rebuilt archive")
            output = root / "outputs"
            result = self.run_step("release.yml", "Publish New GitHub Release", "gh", '''
case "$1 $2 $3" in
  'release view v0.13.4') echo false ;;
  'release download v0.13.4') printf 'published archive' > "$ZIP_PATH" ;;
  *) exit 20 ;;
esac
''', {"TAG": "v0.13.4", "LATEST": "true", "ZIP_PATH": str(archive), "GITHUB_OUTPUT": str(output)}, cwd=root)
            self.assertEqual(result.returncode, 0, result.stderr)
            checksum = hashlib.sha256(b"published archive").hexdigest()
            self.assertEqual(output.read_text(), f"sha256={checksum}\n")


if __name__ == "__main__":
    unittest.main()
