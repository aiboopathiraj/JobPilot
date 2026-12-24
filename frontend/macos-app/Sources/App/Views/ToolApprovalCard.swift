import SwiftUI

/// Inline approval card for a sensitive tool call. Tool execution is simulated
/// in Phase 1, but the safety rule is already real: nothing continues until the
/// user explicitly chooses Approve once or Deny.
struct ToolApprovalCard: View {
    let toolCall: ToolCall
    @ObservedObject var session: ChatSession
    let messageID: UUID

    private var isActiveApproval: Bool {
        session.runState == .awaitingApproval
            && session.pendingApprovalMessageID == messageID
            && toolCall.status == .pendingApproval
    }

    private var isSubmitting: Bool {
        isActiveApproval && session.submittingApprovalID == toolCall.id
    }

    private var riskTint: Color {
        switch toolCall.risk {
        case .low: return JPTheme.success
        case .medium: return JPTheme.warning
        case .high: return JPTheme.danger
        }
    }

    private var headerTitle: String {
        switch toolCall.status {
        case .pendingApproval: return isActiveApproval ? "Approval required" : "Approval request"
        case .approved: return "Approved"
        case .denied: return "Denied"
        case .running: return "Running tool"
        case .succeeded: return "Tool completed"
        case .failed: return "Tool not completed"
        }
    }

    private var headerIcon: String {
        switch toolCall.status {
        case .pendingApproval: return "exclamationmark.shield.fill"
        case .approved: return "checkmark.shield.fill"
        case .denied: return "hand.raised.fill"
        case .running: return "gearshape.fill"
        case .succeeded: return "checkmark.seal.fill"
        case .failed: return "xmark.octagon.fill"
        }
    }

    private var headerTint: Color {
        switch toolCall.status {
        case .pendingApproval: return riskTint
        case .approved, .running, .succeeded: return JPTheme.success
        case .denied, .failed: return JPTheme.secondaryText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: headerIcon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(headerTint)
                Text(headerTitle)
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 8)
                StatusPill(text: toolCall.risk.displayName, tint: riskTint)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(toolCall.toolName)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
                if !toolCall.summary.isEmpty {
                    Text(toolCall.summary)
                        .font(.system(size: 12))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("ARGUMENTS")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(JPTheme.tertiaryText)

                ScrollView(.vertical) {
                    Text(JPFormat.prettyJSON(toolCall.argumentsJSON))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color(nsColor: .labelColor))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 92)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.72))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(JPTheme.hairline.opacity(0.6), lineWidth: 1)
                )
            }

            footer
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.48))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(riskTint.opacity(isActiveApproval ? 0.50 : 0.20), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var footer: some View {
        switch toolCall.status {
        case .pendingApproval:
            if isActiveApproval {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = session.approvalError {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundColor(JPTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .scaleEffect(0.62)
                                .frame(width: 14, height: 14)
                            Text("Waiting for agent…")
                                .font(.system(size: 11))
                                .foregroundColor(JPTheme.secondaryText)
                        }
                        Spacer(minLength: 8)
                        Button("Deny") {
                            Task { await session.respondToApproval(id: toolCall.id, decision: .deny) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isSubmitting)

                        Button("Approve once") {
                            Task { await session.respondToApproval(id: toolCall.id, decision: .approve) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(JPTheme.accent)
                        .disabled(isSubmitting)
                    }
                }
            } else {
                footerLine(
                    icon: "clock.fill",
                    tint: JPTheme.secondaryText,
                    text: "This request is no longer waiting for a decision. Retry the reply to review it again."
                )
            }

        case .approved:
            footerLine(icon: "checkmark.circle.fill", tint: JPTheme.success, text: "Approved — waiting for the tool to start…")

        case .running:
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .scaleEffect(0.62)
                    .frame(width: 14, height: 14)
                Text("Running the approved tool…")
                    .font(.system(size: 11.5))
                    .foregroundColor(JPTheme.secondaryText)
                Spacer(minLength: 0)
            }

        case .denied:
            footerLine(icon: "hand.raised.fill", tint: JPTheme.secondaryText, text: "Denied by you. The tool was not run.")

        case .succeeded:
            footerLine(
                icon: "checkmark.circle.fill",
                tint: JPTheme.success,
                text: toolCall.resultSummary ?? "Completed."
            )

        case .failed:
            footerLine(
                icon: "xmark.octagon.fill",
                tint: toolCall.status == .failed && toolCall.resultSummary == "Cancelled before a decision." ? JPTheme.secondaryText : JPTheme.danger,
                text: toolCall.resultSummary ?? "This tool did not complete."
            )
        }
    }

    private func footerLine(icon: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tint)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundColor(JPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
