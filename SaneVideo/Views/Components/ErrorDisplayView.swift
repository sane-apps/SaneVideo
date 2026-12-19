import SwiftUI

/// User-friendly error display with recovery actions
struct ErrorDisplayView: View {
    let error: Error
    let onDismiss: () -> Void
    let onRetry: (() -> Void)?

    @State private var showingDetails = false

    private var isPermissionError: Bool {
        guard let appError = error as? AppError else { return false }
        switch appError {
        case .cameraPermissionDenied, .cameraPermissionRestricted,
             .microphonePermissionDenied, .microphonePermissionRestricted,
             .screenCaptureUnavailable:
            return true
        default:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: errorIcon)
                    .font(.title2)
                    .foregroundColor(errorColor)

                VStack(alignment: .leading, spacing: 4) {
                    Text(errorTitle)
                        .font(.headline)
                    Text(errorMessage)
                        .font(Theme.Typography.support)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }

            if let suggestions = recoverySuggestions, !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Try this:")
                        .font(.system(size: Theme.Typography.fontSizeXS))
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)

                    ForEach(suggestions, id: \.self) { suggestion in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: Theme.Typography.fontSizeXS))
                                .foregroundColor(.green)
                            Text(suggestion)
                                .font(.system(size: Theme.Typography.fontSizeXS))
                                .foregroundStyle(.primary)
                        }
                    }
                }
                .padding(.leading, 32)
            }

            HStack {
                if isPermissionError {
                    Button("Open System Settings") {
                        openPermissionSettings()
                    }
                    .buttonStyle(.borderedProminent)
                } else if let onRetry {
                    Button("Retry") {
                        onRetry()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button("Dismiss") {
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .tint(Theme.Colors.accentSoft)

                if showingDetails {
                    Button("Hide Details") {
                        withAnimation {
                            showingDetails = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .tint(Theme.Colors.accentSoft)
                } else {
                    Button("Show Details") {
                        withAnimation {
                            showingDetails = true
                        }
                    }
                    .buttonStyle(.borderless)
                    .tint(Theme.Colors.accentSoft)
                }
            }
            .padding(.top, 8)

            if showingDetails {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Technical Details:")
                        .font(.system(size: Theme.Typography.fontSizeXS))
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                    Text(error.localizedDescription)
                        .font(.system(size: Theme.Typography.fontSizeXS, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
                .padding()
                .background(Color.stone.opacity(0.1))
                .cornerRadius(8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(20)
    }

    private var errorIcon: String {
        if let appError = error as? AppError {
            switch appError {
            case .cameraPermissionDenied, .cameraPermissionRestricted, .microphonePermissionDenied, .microphonePermissionRestricted, .screenCaptureUnavailable:
                return "exclamationmark.triangle.fill"
            case .exportFailed:
                return "xmark.circle.fill"
            case .recordingEngineError:
                return "video.slash.fill"
            default:
                return "exclamationmark.triangle.fill"
            }
        }
        return "exclamationmark.triangle.fill"
    }

    private var errorColor: Color {
        if let appError = error as? AppError {
            switch appError {
            case .cameraPermissionDenied, .cameraPermissionRestricted, .microphonePermissionDenied, .microphonePermissionRestricted, .screenCaptureUnavailable:
                return .orange
            case .exportFailed:
                return .red
            case .recordingEngineError:
                return .orange
            default:
                return .orange
            }
        }
        return .orange
    }

    private var errorTitle: String {
        if let appError = error as? AppError {
            return appError.userFacingTitle
        }
        return "An Error Occurred"
    }

    private var errorMessage: String {
        if let appError = error as? AppError {
            return appError.userFacingMessage
        }
        return error.localizedDescription
    }

    private var recoverySuggestions: [String]? {
        if let appError = error as? AppError {
            return appError.recoverySuggestions
        }
        return nil
    }

    private func openPermissionSettings() {
        guard let appError = error as? AppError else {
            ServiceContainer.shared.permissionManager.openSystemSettings()
            return
        }

        switch appError {
        case .cameraPermissionDenied, .cameraPermissionRestricted:
            ServiceContainer.shared.permissionManager.openCameraSettings()
        case .microphonePermissionDenied, .microphonePermissionRestricted:
            ServiceContainer.shared.permissionManager.openMicrophoneSettings()
        case .screenCaptureUnavailable:
            ServiceContainer.shared.permissionManager.openScreenRecordingSettings()
        default:
            ServiceContainer.shared.permissionManager.openSystemSettings()
        }
    }
}
