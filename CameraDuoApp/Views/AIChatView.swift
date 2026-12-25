import CameraDuoCore
import SwiftUI

/// Native iOS SwiftUI In-App AI Chat Assistant wired directly to Camera Duo's MCP Router & DockKit Gimbal.
/// Supports 100% offline on-device MCP intent execution as well as optional OpenAI / `ai-proxy` endpoints.
struct AIChatView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.colorScheme) private var colorScheme
    var onDismiss: (() -> Void)? = nil

    @State private var draftMessage = ""
    @State private var showBackendSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.sm) {
                            quickPromptBar

                            ForEach(viewModel.chatMessages) { msg in
                                messageBubble(msg)
                                    .id(msg.id)
                            }
                        }
                        .padding(CameraDuoTokens.Spacing.md)
                    }
                    .onChange(of: viewModel.chatMessages.count) { _, _ in
                        if let last = viewModel.chatMessages.last {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }

                inputBar
            }
            .background(CameraDuoTokens.surfaceGrouped)
            .navigationTitle(viewModel.t(.aiCopilotTitle))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if let onDismiss {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(viewModel.t(.doneButton)) {
                            onDismiss()
                        }
                        .minimumTouchTarget()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showBackendSheet = true
                    } label: {
                        Label(viewModel.t(.aiBackendButton), systemImage: "cpu")
                            .minimumTouchTarget()
                    }
                    .accessibilityLabel("Configure AI Chat backend")
                }
            }
            .sheet(isPresented: $showBackendSheet) {
                AIChatBackendSheet()
            }
        }
    }

    private var quickPromptBar: some View {
        VStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.xs) {
            HStack {
                Label(
                    viewModel.chatConfig.mode == .onDeviceMCP ? viewModel.t(.aiOnDeviceAssistant) : viewModel.chatConfig.model,
                    systemImage: "sparkles"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(CameraDuoTokens.accent)

                Spacer()

                Text(viewModel.dockKitState.isDocked ? viewModel.dockKitState.accessoryName : viewModel.t(.aiDockKitReady))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            let localizedPrompts = [
                viewModel.t(.aiQuickPrompt1),
                viewModel.t(.aiQuickPrompt2),
                viewModel.t(.aiQuickPrompt3),
                viewModel.t(.aiQuickPrompt4)
            ]

            ScrollView(.horizontal, showsIndicators: false) {
                LiquidGlassCluster(spacing: CameraDuoTokens.Spacing.xs) {
                    HStack(spacing: CameraDuoTokens.Spacing.xs) {
                        ForEach(Array(localizedPrompts.enumerated()), id: \.offset) { idx, prompt in
                            Button {
                                sendPrompt(prompt)
                            } label: {
                                Text(prompt)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: CameraDuoTokens.minTouchTarget)
                                    .liquidGlassCapsule(interactive: true, fallbackFill: CameraDuoTokens.surfaceSecondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("aiQuickPrompt_\(idx)")
                        }
                    }
                }
            }
        }
        .padding(.bottom, CameraDuoTokens.Spacing.xs)
    }

    private func messageBubble(_ message: AIChatMessage) -> some View {
        let isUser = message.role == .user
        return HStack {
            if isUser { Spacer(minLength: 42) }

            VStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.xs) {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(isUser ? (colorScheme == .dark ? Color.black : Color.white) : CameraDuoTokens.labelPrimary)

                if !message.toolInvocations.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(message.toolInvocations) { call in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Image(systemName: call.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(call.succeeded ? Color.green : Color.orange)
                                    Text(call.toolName)
                                        .font(.caption.monospaced().weight(.semibold))
                                        .foregroundStyle(CameraDuoTokens.accent)
                                }
                                Text(call.resultPreview)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CameraDuoTokens.surfacePrimary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            .padding(CameraDuoTokens.Spacing.sm)
            .background(
                isUser ? CameraDuoTokens.accent : CameraDuoTokens.surfaceSecondary,
                in: RoundedRectangle(cornerRadius: CameraDuoTokens.Radius.panel, style: .continuous)
            )

            if !isUser { Spacer(minLength: 28) }
        }
    }

    private var inputBar: some View {
        HStack(spacing: CameraDuoTokens.Spacing.xs) {
            TextField(viewModel.t(.aiInputPlaceholder), text: $draftMessage, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .submitLabel(.send)
                .onSubmit {
                    submitDraft()
                }

            Button {
                submitDraft()
            } label: {
                Image(systemName: viewModel.isChatResponding ? "ellipsis" : "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : CameraDuoTokens.accent)
                    .minimumTouchTarget()
            }
            .buttonStyle(.plain)
            .disabled(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isChatResponding)
            .accessibilityLabel("Send message to AI Copilot")
        }
        .padding(.horizontal, CameraDuoTokens.Spacing.xs)
        .padding(.vertical, CameraDuoTokens.Spacing.xxs)
        .liquidGlassPanel(cornerRadius: CameraDuoTokens.Radius.panel, interactive: true)
        .padding(.horizontal, CameraDuoTokens.Spacing.md)
        .padding(.vertical, CameraDuoTokens.Spacing.xs)
    }

    private func submitDraft() {
        let trimmed = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draftMessage = ""
        sendPrompt(trimmed)
    }

    private func sendPrompt(_ text: String) {
        viewModel.sendChatPrompt(text)
    }
}

private struct AIChatBackendSheet: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isTestingConnection = false
    @State private var connectionTestStatus: String?
    @State private var connectionTestSucceeded: Bool?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Provider", selection: Binding(
                        get: { viewModel.chatConfig.mode },
                        set: { newMode in
                            viewModel.selectChatBackendMode(newMode)
                            connectionTestStatus = nil
                        }
                    )) {
                        ForEach(AIChatBackendMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("aiProviderPicker")
                } header: {
                    Text("AI Provider (Gemini · Claude · LiteLLM)")
                } footer: {
                    Text("All remote providers receive Camera Duo's live MCP tool schemas and execute approved camera, OLED blackout, tracking, and DockKit controls on-device.")
                }

                if viewModel.chatConfig.mode != .onDeviceMCP {
                    Section(viewModel.chatConfig.mode.displayName) {
                        TextField("Endpoint URL", text: $viewModel.chatConfig.endpointURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .accessibilityIdentifier("aiEndpointURLField")

                        TextField("Model", text: $viewModel.chatConfig.model)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("aiModelField")

                        if !viewModel.chatConfig.mode.suggestedModels.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(viewModel.chatConfig.mode.suggestedModels, id: \.self) { presetModel in
                                        let selected = viewModel.chatConfig.model == presetModel
                                        Button {
                                            viewModel.chatConfig.model = presetModel
                                            viewModel.persistChatConfig()
                                        } label: {
                                            Text(presetModel)
                                                .font(.caption2.monospaced().weight(selected ? .bold : .medium))
                                                .foregroundStyle(selected ? Color.black : Color.primary)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(
                                                    selected ? CameraDuoTokens.accent : CameraDuoTokens.surfaceSecondary,
                                                    in: Capsule()
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        SecureField(viewModel.chatConfig.mode.apiKeyPlaceholder, text: $viewModel.chatConfig.apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("aiAPIKeyField")

                        Button {
                            viewModel.persistChatConfig()
                            isTestingConnection = true
                            connectionTestStatus = nil
                            Task {
                                let res = await viewModel.testChatBackendConnection()
                                isTestingConnection = false
                                connectionTestSucceeded = res.ok
                                connectionTestStatus = res.message
                            }
                        } label: {
                            HStack {
                                if isTestingConnection {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "bolt.horizontal.circle")
                                }
                                Text(isTestingConnection ? "Testing connection…" : "Test Connection")
                            }
                        }
                        .disabled(isTestingConnection)
                        .accessibilityIdentifier("aiTestConnectionButton")

                        if let status = connectionTestStatus {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(connectionTestSucceeded == true ? Color.green : Color.orange)
                        }
                    }
                }

                Section {
                    Button("Clear Conversation", role: .destructive) {
                        viewModel.resetChatConversation()
                    }
                    .minimumTouchTarget()
                }
            }
            .navigationTitle("AI Copilot Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear {
                viewModel.persistChatConfig()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        viewModel.persistChatConfig()
                        dismiss()
                    }
                    .minimumTouchTarget()
                }
            }
        }
    }
}
