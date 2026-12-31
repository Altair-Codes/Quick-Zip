import SwiftUI

struct PasswordSheet: View {
    let archiveName: String
    let errorMessage: String?
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var password: String = ""
    @FocusState private var isPasswordFocused: Bool
    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 30, height: 30)
                    .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                Text(L10n.text("password_sheet.title"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.text)
            }

            Text(L10n.format("password_sheet.prompt", archiveName))
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryText)

            SecureField(L10n.text("password_sheet.placeholder"), text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($isPasswordFocused)
                .onSubmit {
                    submitIfValid()
                }
                .accessibilityLabel(L10n.text("password_sheet.placeholder"))

            if let errorMessage, !errorMessage.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()

                Button(L10n.text("common.cancel")) {
                    password = ""
                    onCancel()
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("password_sheet.continue")) {
                    submitIfValid()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 400)
        .background(palette.canvas)
        .onAppear {
            isPasswordFocused = true
        }
        .onDisappear {
            password = ""
        }
    }

    private func submitIfValid() {
        guard !password.isEmpty else { return }
        let submitted = password
        password = ""
        onSubmit(submitted)
    }
}
