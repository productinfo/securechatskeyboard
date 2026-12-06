import SwiftUI

/// Main view of the containing app.
/// Guides the user through setup and provides access to settings.
@MainActor
struct ContentView: View {

    @State private var isKeyboardEnabled = false
    @State private var isFullAccessGranted = false
    @State private var protocolSnapshot = SignalSnapshot(
        isInitialized: false, accountName: nil, deviceId: nil, contacts: [], messageCount: 0
    )
    @State private var isProtocolBusy = false
    @State private var protocolError: String?
    @State private var isDiagnosticRunning = false
    @State private var hasRunLaunchDiagnostic = false
    @State private var showTestResult = false
    @State private var testResult: E2EProtocolTest.TestResult?
    @State private var showResetConfirmation = false
    @State private var showFullResetConfirmation = false
    @State private var resetStatusMessage: String?

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Setup Section
                Section {
                    SetupStepRow(
                        step: 1,
                        title: "Enable Keyboard",
                        description: "Go to Settings > General > Keyboard > Keyboards > Add New Keyboard > SecureChat",
                        isCompleted: isKeyboardEnabled
                    )

                    SetupStepRow(
                        step: 2,
                        title: "Allow Full Access",
                        description: "Required for clipboard access (encrypt/decrypt). The keyboard never connects to the internet.",
                        isCompleted: isFullAccessGranted
                    )

                    SetupStepRow(
                        step: 3,
                        title: "Protocol Initialized",
                        description: "Signal Protocol keys are generated automatically on first use.",
                        isCompleted: protocolSnapshot.isInitialized
                    )

                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    if isProtocolBusy {
                        Text("Account operation in progress...")
                            .font(.caption)
                    }
                    if let protocolError {
                        Text(protocolError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Setup")
                } footer: {
                    Text("This keyboard encrypts text locally before you send it through any messenger. It never connects to the internet.")
                }

                // MARK: - Security Info Section
                Section {
                    InfoRow(title: "Protocol", value: "Signal Protocol (X3DH + Double Ratchet)")
                    InfoRow(title: "Post-Quantum", value: "Kyber-1024 (PQXDH)")
                    InfoRow(title: "Key Rotation", value: "Every 2 days (automatic)")
                    InfoRow(title: "Key Storage", value: "iOS Keychain (Secure Enclave)")
                    InfoRow(title: "Network Access", value: "None (fully offline)")
                } header: {
                    Text("Security")
                }

                // MARK: - Account Section
                Section {
                    if let name = protocolSnapshot.accountName {
                        InfoRow(title: "Account UUID", value: String(name.prefix(8)) + "...")
                    }
                    InfoRow(
                        title: "Contacts",
                        value: "\(protocolSnapshot.contacts.count)"
                    )
                    InfoRow(
                        title: "Messages",
                        value: "\(protocolSnapshot.messageCount)"
                    )
                } header: {
                    Text("Account")
                }

                // MARK: - Protocol Test
                Section {
                    Button(isDiagnosticRunning ? "Checking local PQ..." : "Run Local PQ Diagnostic") {
                        runDiagnostic()
                    }
                    .disabled(isDiagnosticRunning)

                    if showTestResult, let result = testResult {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: result.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(result.passed ? .green : .red)
                                Text(result.passed ? "ALL CHECKS PASSED" : "DIAGNOSTIC FAILED")
                                    .fontWeight(.bold)
                                    .font(.caption)
                            }
                            ScrollView {
                                Text(result.log)
                                    .font(.system(size: 9, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 200)
                        }
                    }
                } header: {
                    Text("Testing")
                }

                // MARK: - Danger Zone
                Section {
                    Button("Reset All Data", role: .destructive) {
                        showResetConfirmation = true
                    }
                    .disabled(isProtocolBusy)

                    Button("Full Factory Reset (Keychain + Storage)", role: .destructive) {
                        showFullResetConfirmation = true
                    }
                    .disabled(isProtocolBusy)

                    if let msg = resetStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Reset All Data: deletes keys, contacts, messages and re-initializes.\nFull Factory Reset: also wipes the Keychain and encryption master key. Use this if you experience session or decryption errors after reinstalling.")
                }
                .alert("Reset All Data?", isPresented: $showResetConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset", role: .destructive) {
                        submitAccountOperation(.resetConfirmed(.allData),
                                               successMessage: "All data reset. New identity created.")
                    }
                } message: {
                    Text("This will delete all encryption keys, contacts, and message history. A new identity will be generated. This cannot be undone.")
                }
                .alert("Full Factory Reset?", isPresented: $showFullResetConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Factory Reset", role: .destructive) {
                        submitAccountOperation(.resetConfirmed(.factory),
                                               successMessage: "Factory reset complete. New identity created.")
                    }
                } message: {
                    Text("This will completely wipe ALL data including the iOS Keychain entries and the storage encryption key. Use this if sessions are corrupted after a reinstall. This cannot be undone.")
                }

                // MARK: - About
                Section {
                    InfoRow(title: "Version", value: "9.1.0")
                    InfoRow(title: "License", value: "GPL-3.0")
                    InfoRow(title: "Developed by", value: "R00tedbrain")
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("SecureChat Keyboard")
            .onAppear {
                checkStatus()
            }
        }
    }

    private func checkStatus() {
        submitAccountOperation(.reload)

        // The launch flag now runs only the disposable diagnostic, once per view.
        if !hasRunLaunchDiagnostic, ProcessInfo.processInfo.arguments.contains("-RUN_E2E_TEST") {
            hasRunLaunchDiagnostic = true
            runDiagnostic()
        }

        // Note: There is no API to programmatically check if our keyboard extension
        // is enabled or has full access. The user must verify manually.
    }

    private func submitAccountOperation(_ request: SignalRequest, successMessage: String? = nil) {
        guard !isProtocolBusy else { return }
        isProtocolBusy = true
        protocolError = nil
        resetStatusMessage = nil
        SignalProtocolService.shared.submit(request) { reply in
            protocolSnapshot = reply.snapshot
            isProtocolBusy = false
            switch reply.result {
            case .success(.done):
                guard reply.snapshot.isInitialized else {
                    protocolError = SignalServiceError.notInitialized.localizedDescription
                    return
                }
                resetStatusMessage = successMessage
            case .success:
                protocolError = "Unexpected account response."
            case .failure(let error):
                protocolError = error.localizedDescription
            }
        }
    }

    private func runDiagnostic() {
        guard !isDiagnosticRunning else { return }
        isDiagnosticRunning = true
        showTestResult = false
        E2EProtocolTest.runAsync { result in
            testResult = result
            showTestResult = true
            isDiagnosticRunning = false
        }
    }
}

// MARK: - Helper Views

struct SetupStepRow: View {
    let step: Int
    let title: String
    let description: String
    let isCompleted: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isCompleted ? .green : .secondary)
                .font(.title3)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text("Step \(step): \(title)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
        }
        .font(.subheadline)
    }
}

#Preview {
    ContentView()
}
