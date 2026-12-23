import FitVaultCore
import SwiftUI

struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var removesData = false

    let confirm: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Uninstall FitVault?")
                    .font(.title3.weight(.semibold))
                Text("The app moves to the Trash. It also stops opening at login, disconnects from your AI apps and removes the fitvault command.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) {
                UninstallOption(
                    title: "Keep my data",
                    detail: "Your Garmin history, plans and logs stay on this Mac, with your saved Garmin key and sign-in. Install FitVault again to pick up where you left off.",
                    symbol: "internaldrive.fill",
                    color: .green,
                    selected: !removesData
                ) {
                    removesData = false
                }
                UninstallOption(
                    title: "Remove my data too",
                    detail: removalDetail,
                    symbol: "trash.fill",
                    color: .red,
                    selected: removesData
                ) {
                    removesData = true
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                SettingsNote("Your data is in \(AppLocation.display(model.vault.paths.root)).")
                SettingsNote("Nothing changes in your Garmin account either way.")
            }
            HStack {
                if model.syncing {
                    Text("Available when the current sync finishes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(removesData ? "Uninstall and Remove Data" : "Uninstall and Keep Data", role: .destructive) {
                    confirm(removesData)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(removesData ? .red : .accentColor)
                .disabled(model.syncing)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 460)
    }

    var removalDetail: String {
        guard let backups = Uninstaller.separateBackups(model: model) else {
            return "Your Garmin history, plans, logs and backups move to the Trash. Your saved Garmin key and sign-in are deleted."
        }
        return "Your Garmin history, plans and logs move to the Trash. Your saved Garmin key and sign-in are deleted. Backups in \(AppLocation.display(backups)) stay."
    }
}

struct UninstallOption: View {
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, color: color, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .fontWeight(.medium)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(selected ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.04)))
            .overlay(shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
