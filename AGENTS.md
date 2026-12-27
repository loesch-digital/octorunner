# Project Rules & Workflow Guidelines (`octorunner`)

These rules apply permanently to all agents working in this repository:

## 1. Git Branching, Worktrees & Commit Discipline
- **Feature Branches & Worktrees:** Never develop features directly on `main`. Always develop each feature/milestone on a dedicated feature branch (e.g. `feat/step-01-infrastructure`, `feat/step-02-github-auth`) or isolated git worktree (`git worktree` / subagent `Workspace: "share"` or `"branch"`).
- **Worktree Cleanup:** After the feature PR has been merged and verification is complete, remove its development worktree from a different checkout with `git worktree remove <path>` and run `git worktree prune`. Git removes ignored build artifacts along with the checkout. If removal reports local changes or untracked files, preserve and resolve those before retrying; do not force removal. CI and release jobs remove repo-local DerivedData and SwiftPM build products after uploading diagnostics and publishing artifacts.
- **Frequent Commits & Pushes:** Commit and push progress regularly after logical sub-steps using semantic commit messages (`feat:`, `fix:`, `docs:`, `chore:`).
- **Pull Requests & Merging:** Always open a GitHub Pull Request (`gh pr create`) to merge feature branches into `main` (`gh pr merge --merge --delete-branch`) so `main` is always the consolidated, verified state.
- **Releases:** Only a person starts a release, by pushing a tag `vX.Y.Z` on `main`. Merges and dependency updates never publish anything. Agents push no tag without an explicit order. See `docs/release-signing.md`.

## 2. Critical Thinking & Architecture Validation
- Always question and verify technical assumptions before implementing them. `docs/ARCHITECTURE.md` holds the decisions, `docs/README.md` the index. One document per topic: correct or delete it when a change makes it wrong.
- Do not blindly use legacy or mismatched APIs (e.g., use direct Swift 6 Actor process supervision + `SMAppService.mainApp` instead of writing dynamic plists into a signed app bundle).

## 3. Mandatory Agent Skills
Before writing or reviewing code in their respective domains, follow the guidelines in:
- `.agents/skills/swiftui-pro/SKILL.md`
- `.agents/skills/swift-security-expert/SKILL.md`
- `.agents/skills/swiftdata-pro/SKILL.md`
- `.agents/skills/swift-concurrency-pro/SKILL.md`

## 4. Visual Assets & Icons
- Ensure all app icons (`AppIcon.appiconset` and `docs/assets/app_icon.png`) maintain a 100% transparent RGBA background (`hasAlpha: yes`) without white borders, and use vector SVGs (`menubar_icon.svg`) or `scripts/generate-app-icons.swift` for multi-resolution scaling. The generated icons are committed: run the script after changing `docs/assets/app_icon.png`.

## 5. TDD, CI/CD & Latest Versions Policy
- **Strict Latest Versions Only:** Never hardcode versions from memory. Look up the latest version and pin it: actions to a commit, Fastlane in `Gemfile.lock`, XcodeGen in `scripts/install-xcodegen.sh`.
- **Test-Driven Development (Strict Red → Green → Refactor):** For every new feature, module, or bugfix, always write or update the failing unit/UI test first (`swift test` → Red), then implement the production code until the test passes (`swift test` → Green), covering models, actors, security/keychain, UI layout (`NSHostingView`), and API decoding before merging and releasing.
- **CI/CD Verification:** Every push and merge must pass the GitHub Actions CI pipeline (`.github/workflows/ci.yml`).
- **Tests and the installed app:** Debug builds and tests have their own identity (`AppIdentity`, bundle ID `io.octorunner.macos.debug`) with their own data, Keychain service, and service labels. Keep it that way: a test must never use live runner folders, the login Keychain, the clipboard, or GitHub. Safe on any Mac: `swift test --package-path Packages/OctoRunnerKit --no-parallel` and `python3 -m unittest discover -s scripts/tests`. The UI tests start the Debug app and belong on CI, not on a Mac whose runners are working.
- **Texts and examples:** Every text needs English and German. Unused keys fail the tests. The repository is public: no private paths, runner names, or project names in code, tests, or documents.
