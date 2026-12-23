import SpatiallyCore
import SwiftUI

/// Native iOS SwiftUI In-App AI Chat Assistant wired directly to Spatially's MCP Router & DockKit Gimbal.
/// Supports 100% offline on-device MCP intent execution as well as optional OpenAI / `ai-proxy` endpoints.
struct AIChatView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var draftMessage = ""
    @State private var showBackendSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.sm) {
                            quickPromptBar

                            ForEach(viewModel.chatMessages) { msg in
                                messageBubble(msg)
                                    .id(msg.id)
                            }
                        }
                        .padding(SpatiallyTokens.Spacing.md)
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
            .background(SpatiallyTokens.surfaceGrouped)
            .navigationTitle("AI Copilot")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showBackendSheet = true
                    } label: {
                        Label("Backend", systemImage: "cpu")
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
        VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
            HStack {
                Label(
                    viewModel.chatConfig.mode == .onDeviceMCP ? "On-Device MCP Assistant" : viewModel.chatConfig.model,
                    systemImage: "sparkles"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(SpatiallyTokens.accent)

                Spacer()

                Text(viewModel.dockKitState.isDocked ? viewModel.dockKitState.accessoryName : "DockKit Ready")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.xs) {
                    HStack(spacing: SpatiallyTokens.Spacing.xs) {
                        ForEach(SpatiallyAIChatEngine.quickPrompts, id: \.self) { prompt in
                            Button {
                                sendPrompt(prompt)
                            } label: {
                                Text(prompt)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: SpatiallyTokens.minTouchTarget)
                                    .liquidGlassCapsule(interactive: true, fallbackFill: SpatiallyTokens.surfaceSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.bottom, SpatiallyTokens.Spacing.xs)
    }

    private func messageBubble(_ message: AIChatMessage) -> some View {
        let isUser = message.role == .user
        return HStack {
            if isUser { Spacer(minLength: 42) }

            VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(isUser ? (colorScheme == .dark ? Color.black : Color.white) : SpatiallyTokens.labelPrimary)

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
                                        .foregroundStyle(SpatiallyTokens.accent)
                                }
                                Text(call.resultPreview)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SpatiallyTokens.surfacePrimary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            .padding(SpatiallyTokens.Spacing.sm)
            .background(
                isUser ? SpatiallyTokens.accent : SpatiallyTokens.surfaceSecondary,
                in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous)
            )

            if !isUser { Spacer(minLength: 28) }
        }
    }

    private var inputBar: some View {
        HStack(spacing: SpatiallyTokens.Spacing.xs) {
            TextField("指令控制相機、Flow 3 Pro 雲台或 3D 匯出…", text: $draftMessage, axis: .vertical)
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
                    .foregroundStyle(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : SpatiallyTokens.accent)
                    .minimumTouchTarget()
            }
            .buttonStyle(.plain)
            .disabled(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isChatResponding)
            .accessibilityLabel("Send message to AI Copilot")
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.xs)
        .padding(.vertical, SpatiallyTokens.Spacing.xxs)
        .liquidGlassPanel(cornerRadius: SpatiallyTokens.Radius.panel, interactive: true)
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, SpatiallyTokens.Spacing.xs)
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

    var body: some View {
        NavigationStack {
            Form {
                Section("AI Engine Mode") {
                    Picker("Backend", selection: $viewModel.chatConfig.mode) {
                        ForEach(AIChatBackendMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                }

                if viewModel.chatConfig.mode == .openAICompatible {
                    Section("OpenAI / ai-proxy Endpoint") {
                        TextField("Endpoint URL", text: $viewModel.chatConfig.endpointURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        TextField("Model", text: $viewModel.chatConfig.model)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("API Key (optional for local ai-proxy)", text: $viewModel.chatConfig.apiKey)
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .minimumTouchTarget()
                }
            }
        }
    }
}
