import CoreModels
import DesignSystem
import RunnerEngine
import SwiftData
import SwiftUI

public struct AddRunnerWizardSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AppPreferencesStore.self) private var preferences
    @Query(sort: \GitHubAccountEntity.connectedAt, order: .reverse) private var accounts: [GitHubAccountEntity]

    @State private var viewModel: AddRunnerWizardViewModel
    @State private var provisioningTask: Task<Void, Never>?

    @Query private var runners: [RunnerEntity]
    @State private var confirmsOpenRepositories = false

    private let pool: RunnerPoolEntity?

    public init(viewModel: AddRunnerWizardViewModel = AddRunnerWizardViewModel(), pool: RunnerPoolEntity? = nil) {
        self.pool = pool
        _viewModel = State(initialValue: viewModel)
    }

    public var body: some View {
        @Bindable var bindableVM = viewModel
        let accountKey = accounts.first(where: { $0.isActive })?.keychainAccountKey

        VStack(alignment: .leading, spacing: 14) {
            headerSection

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    scopePickerSection(bindableVM: bindableVM)
                    RunnerTargetSelection(viewModel: viewModel)
                    instanceCountAndNamingSection(bindableVM: bindableVM)
                    labelsSection(bindableVM: bindableVM)
                    RunnerWorkspaceHelp()
                    launchAgentSection(bindableVM: bindableVM)
                }
                .padding(.vertical, 2)
            }

            Divider()

            // Outside the scroll view: a message below the visible part would look as if nothing happened.
            RunnerProvisioningFeedback(progress: viewModel.provisioningProgressMessage, errorMessage: viewModel.errorMessage)
            if viewModel.hasTargetLoadFailed {
                Button(AppLocalization.string("Try Again", locale: locale), systemImage: "arrow.clockwise") {
                    Task { await viewModel.loadGitHubTargets(forAccountKey: accountKey, selectDefaults: pool == nil) }
                }
                .disabled(viewModel.isLoadingTargets || viewModel.isProvisioning)
            }

            footerActions
        }
        .padding(22)
        .frame(minWidth: 560, idealWidth: 680, minHeight: 420, idealHeight: 680)
        .background(OctoTheme.surfaceLowest)
        .task(id: viewModel.targetAccount(forKey: accountKey)) {
            await viewModel.loadGitHubTargets(forAccountKey: accountKey, selectDefaults: pool == nil)
        }
        .task(id: viewModel.organizationSelection(forAccountKey: accountKey)) {
            await viewModel.loadRunnerGroups(forAccountKey: accountKey)
        }
        .task(id: runners.map(\.name)) {
            viewModel.takenNames = Set(runners.map(\.name)).union(await viewModel.runnerFolderNames())
        }
        .confirmationDialog(Text("Create runners for a public repository?", bundle: .module), isPresented: $confirmsOpenRepositories,
                            titleVisibility: .visible) {
            Button(role: .destructive, action: createRunners) { Text("Create Anyway", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: {
            let open = viewModel.repositoriesOpenToOthers
            Text(verbatim: PublicRepositoryWarning.summary(publicNames: open.isPublic, unknownNames: open.unknown, locale: locale) + "\n\n"
                + AppLocalization.string("Pull requests from other people could run code on this Mac with your user account.", locale: locale))
        }
        .interactiveDismissDisabled(viewModel.isProvisioning)
        .onDisappear { provisioningTask?.cancel() }
    }

    private var headerSection: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus.rectangle.on.folder.fill")
                .font(.system(size: 22))
                .foregroundStyle(OctoTheme.accentBlue)
                .frame(width: 40, height: 40)
                .background(OctoTheme.surfaceHigh, in: .rect(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(AppLocalization.string("Add Self-Hosted Runner Setup Wizard", locale: locale))
                    .font(.system(size: 17, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(pool.map { AppLocalization.string("Local pool: \($0.name)", locale: locale) }
                    ?? AppLocalization.string("Configure target scope, parallel runner instances, labels & automatic background start.", locale: locale))
                    .font(.system(size: 12))
                    .foregroundStyle(OctoTheme.secondaryText)
            }
            Spacer()
        }
    }

    private func infoCallout(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(OctoTheme.accentBlue)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(OctoTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OctoTheme.surfaceLow, in: .rect(cornerRadius: 6))
    }

    private func scopePickerSection(bindableVM: AddRunnerWizardViewModel) -> some View {
        @Bindable var vm = bindableVM
        return VStack(alignment: .leading, spacing: 8) {
            Text(AppLocalization.string("1. Runner Registration Scope", locale: locale))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OctoTheme.secondaryText)

            Picker(AppLocalization.string("Scope", locale: locale), selection: $vm.selectedScope) {
                Text(AppLocalization.string("Single Repository", locale: locale)).tag(RunnerScopeType.repository)
                Text(AppLocalization.string("Personal Account (Multi-Repo)", locale: locale)).tag(RunnerScopeType.personalMultiRepo)
                Text(AppLocalization.string("Organization", locale: locale)).tag(RunnerScopeType.organization)
            }
            .pickerStyle(.menu)
            .accessibilityLabel(AppLocalization.string("Runner registration scope", locale: locale))
            .accessibilityHint(AppLocalization.string("Select one repository, several repositories, or an organization", locale: locale))

            infoCallout(AppLocalization.string(String.LocalizationValue(stringLiteral: vm.scopeExplanationText), locale: locale))
        }
        .padding(12)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }

    private func instanceCountAndNamingSection(bindableVM: AddRunnerWizardViewModel) -> some View {
        @Bindable var vm = bindableVM
        return VStack(alignment: .leading, spacing: 8) {
            Text(AppLocalization.string("3. Base Runner Prefix & Parallel Instance Count", locale: locale))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OctoTheme.secondaryText)

            infoCallout(
                AppLocalization.string("GitHub requires a unique name for each runner. The Base Prefix (e.g. 'mac-runner') is combined with the instance number ('mac-runner-1', 'mac-runner-2'). Each instance has its own work folder, so several jobs can run at the same time. All runners share your user account: the folders do not protect repositories from each other. Two or more instances form a local pool named after the repository.", locale: locale)
            )

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLocalization.string("Base Runner Prefix", locale: locale))
                        .font(.system(size: 11))
                        .foregroundStyle(OctoTheme.secondaryText)
                    TextField("mac-runner", text: $vm.baseNamePrefix)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }

                Divider()
                    .frame(height: 36)

                Stepper(value: $vm.instanceCount, in: 1...8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLocalization.string("Instances: \(vm.instanceCount)", locale: locale))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                        Text(AppLocalization.string("Separate work folders", locale: locale))
                            .font(.system(size: 10))
                            .foregroundStyle(OctoTheme.secondaryText)
                    }
                }
            }

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(vm.plannedNameExamples, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(OctoTheme.accentBlue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(OctoTheme.surfaceHigh, in: .rect(cornerRadius: 5))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(12)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }

    private func labelsSection(bindableVM: AddRunnerWizardViewModel) -> some View {
        @Bindable var vm = bindableVM
        return VStack(alignment: .leading, spacing: 8) {
            Text(AppLocalization.string("4. Runner Labels (Workflow 'runs-on' Matching)", locale: locale))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OctoTheme.secondaryText)

            infoCallout(
                AppLocalization.string("GitHub Actions workflows use 'runs-on: [self-hosted, macos, arm64]' to route jobs to matching runners. Click any label below to toggle it or add custom capability tags (like 'fastlane').", locale: locale)
            )

            WrappingLayout {
                ForEach(vm.availableDefaultLabels, id: \.self) { label in
                    let isSelected = vm.selectedLabels.contains(label)
                    Button {
                        vm.toggleLabel(label)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11))
                                .accessibilityHidden(true)
                            Text(label)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(isSelected ? .white : .primary)
                        .background(
                            isSelected ? OctoTheme.accentFill : OctoTheme.surfaceHigh,
                            in: .rect(cornerRadius: 6)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            HStack(spacing: 8) {
                TextField(AppLocalization.string("Add custom label (e.g. fastlane, testflight)…", locale: locale), text: $vm.customLabelInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit {
                        vm.addCustomLabel()
                    }
                Button(AppLocalization.string("Add Label", locale: locale), systemImage: "plus", action: vm.addCustomLabel)
                    .buttonStyle(.bordered)
                    .disabled(vm.customLabelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }

    private func launchAgentSection(bindableVM: AddRunnerWizardViewModel) -> some View {
        @Bindable var vm = bindableVM
        return Toggle(isOn: $vm.registerLaunchAgent) {
            VStack(alignment: .leading, spacing: 2) {
                Text(AppLocalization.string("Automatic Background Start (Run on macOS Login)", locale: locale))
                    .font(.system(size: 12, weight: .semibold))
                Text("Installs a runner LaunchAgent that starts at login. The restart policy and PATH come from Settings.", bundle: .module)
                    .font(.system(size: 11))
                    .foregroundStyle(OctoTheme.secondaryText)
            }
        }
        .toggleStyle(.switch)
        .padding(12)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
    }

    private var footerActions: some View {
        HStack {
            Button(AppLocalization.string(viewModel.provisioningCompleted ? "Done" : "Cancel", locale: locale)) {
                provisioningTask?.cancel()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(viewModel.isProvisioning && !viewModel.canCancelProvisioning)

            Spacer()

            Button {
                let open = viewModel.repositoriesOpenToOthers
                if open.isPublic.isEmpty && open.unknown.isEmpty { createRunners() }
                else { confirmsOpenRepositories = true }
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isProvisioning {
                        ProgressView().controlSize(.small)
                        Text(AppLocalization.string("Provisioning…", locale: locale))
                    } else {
                        Image(systemName: "bolt.fill")
                        Text(AppLocalization.string("Create & Start (\(viewModel.plannedRunnerCount))", locale: locale))
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(OctoTheme.accentFill)
            .disabled(viewModel.isProvisioning || viewModel.provisioningCompleted || viewModel.plannedRunnerCount == 0)
            .accessibilityLabel(AppLocalization.string("Create and start runners: \(viewModel.plannedRunnerCount)", locale: locale))
            .accessibilityHint(AppLocalization.string("Creates the selected number of instances for every selected target", locale: locale))
        }
    }

    private func createRunners() {
        let configuration = RunnerLaunchConfiguration(runtimePolicy: preferences.runtimePolicy, inheritHostPath: preferences.inheritHostPath)
        let account = accounts.first(where: { $0.isActive })
        let login = account?.login
        let key = account?.keychainAccountKey
        provisioningTask = Task {
            let ok = await viewModel.provisionAndPersistRunners(
                accountLogin: login,
                keychainAccountKey: key,
                modelContext: modelContext,
                configuration: configuration,
                poolID: pool?.id
            )
            if ok && !Task.isCancelled && viewModel.errorMessage == nil {
                dismiss()
            }
        }
    }
}

#Preview("AddRunnerWizardSheet — Step 3 Setup Wizard") {
    AddRunnerWizardSheet()
        .environment(AppPreferencesStore())
        .preferredColorScheme(.dark)
}
