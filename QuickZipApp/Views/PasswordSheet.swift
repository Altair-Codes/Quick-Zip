import SwiftUI

struct PasswordSheet: View {
    let archiveName: String
    let errorMessage: String?
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var password: String = ""
    @State private var revealPassword: Bool = false
    @State private var localValidationError: String? = nil
    @State private var passwordShake: Int = 0
    @Environment(\.quickSuitePalette) private var palette

    private var activeErrorMessage: String? {
        if let local = localValidationError, !local.isEmpty {
            return local
        }
        if let remote = errorMessage, !remote.isEmpty {
            return remote
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 30, height: 30)
                    .background(palette.selectionBg, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                Text(L10n.text("password_sheet.title"))
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
            }

            Text(L10n.format("password_sheet.prompt", archiveName))
                .font(QuickSuiteTypography.body)
                .foregroundStyle(palette.secondaryText)

            HStack(alignment: .top, spacing: 12) {
                Text("解压密码")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        QuickZipInputField(
                            placeholder: L10n.text("password_sheet.placeholder"),
                            text: $password,
                            isSecure: !revealPassword,
                            isError: activeErrorMessage != nil,
                            shakeTrigger: passwordShake,
                            autoFocus: true,
                            onSubmit: { submitIfValid() }
                        )
                        .accessibilityLabel(L10n.text("password_sheet.placeholder"))
                        .onChange(of: password) { _, newValue in
                            if !newValue.isEmpty {
                                localValidationError = nil
                            }
                        }

                        Button {
                            revealPassword.toggle()
                        } label: {
                            Image(systemName: revealPassword ? "eye.slash" : "eye")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: QuickSuiteGeometry.formControlHeight, height: QuickSuiteGeometry.formControlHeight)
                                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                        .strokeBorder(palette.controlBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(revealPassword ? "隐藏密码" : "显示密码")
                    }

                    if let err = activeErrorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.danger.fg)
                    }
                }
            }

            HStack {
                Spacer()

                Button(L10n.text("common.cancel")) {
                    password = ""
                    onCancel()
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("password_sheet.continue")) {
                    submitIfValid()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 450)
        .quickZipSheetGlass()
        .onAppear {
            if let errorMessage, !errorMessage.isEmpty {
                DispatchQueue.main.async {
                    passwordShake += 1
                }
            }
        }
        .onChange(of: errorMessage) { _, newError in
            if let newError, !newError.isEmpty {
                passwordShake += 1
            }
        }
        .onDisappear {
            password = ""
        }
    }

    private func submitIfValid() {
        guard !password.isEmpty else {
            localValidationError = "请输入解压密码"
            passwordShake += 1
            return
        }
        let submitted = password
        password = ""
        localValidationError = nil
        onSubmit(submitted)
    }
}
