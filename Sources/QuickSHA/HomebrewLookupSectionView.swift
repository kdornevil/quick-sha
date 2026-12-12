import QuickSHACore
import SwiftUI

struct HomebrewLookupSectionView: View {
    let model: VerificationWindowModel
    @FocusState.Binding var focusedField: VerificationFocusField?
    @Environment(\.colorScheme) private var colorScheme

    private var isSearching: Bool {
        if case .searching = model.lookupPhase {
            return true
        }
        return false
    }

    private var lookupQueryBinding: Binding<String> {
        Binding(
            get: { model.lookupQuery },
            set: { model.updateLookupQuery($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                model.setLookupExpanded(!model.isLookupExpanded)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .rotationEffect(.degrees(model.isLookupExpanded ? 90 : 0))
                        .frame(width: 12, alignment: .center)
                        .accessibilityHidden(true)

                    Text("Find checksum in Homebrew")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("homebrewLookupDisclosure")
            .accessibilityLabel("Find checksum in Homebrew")
            .accessibilityValue(model.isLookupExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Toggles the Homebrew checksum lookup section.")

            if model.isLookupExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text("App name or Homebrew cask")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        TextField("App name or Homebrew cask", text: lookupQueryBinding)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13))
                            .autocorrectionDisabled(true)
                            .focused($focusedField, equals: .lookupQuery)
                            .onSubmit {
                                model.submitLookup()
                            }
                            .accessibilityIdentifier("homebrewSearchField")
                            .accessibilityLabel("App name or Homebrew cask")

                        Button("Search") {
                            model.submitLookup()
                        }
                        .buttonStyle(.bordered)
                        .disabled(isSearching)
                        .accessibilityIdentifier("homebrewSearchButton")
                    }

                    Text("Source: official Homebrew cask JSON API")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("homebrewSourceNote")

                    if let statusText = model.lookupStatusText, !statusText.isEmpty {
                        HStack(spacing: 6) {
                            if isSearching {
                                ProgressView()
                                    .controlSize(.mini)
                                    .accessibilityHidden(true)
                            }
                            Text(statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("homebrewStatusText")
                    }

                    phaseCard
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var phaseCard: some View {
        switch model.lookupPhase {
        case .idle, .searching, .emptyQueryValidation:
            EmptyView()

        case .multipleMatches(let casks):
            multipleMatchesCard(casks)

        case .confirmed(let result):
            confirmedCandidateCard(result)

        case .noResult:
            warningCard(
                title: "No Homebrew result",
                bodyLines: ["Try a different app name or paste a checksum from another source."],
                identifier: "homebrewNoResultCard"
            )

        case .unconfirmed(let caskDisplayName, let token, let reason):
            warningCard(
                title: "Can't confirm this artifact",
                subtitle: "\(caskDisplayName) · \(token)",
                bodyLines: [reason.explanation, HomebrewUnconfirmedReason.blockFooter],
                identifier: "homebrewUnconfirmedCard"
            )

        case .error(let error):
            warningCard(
                title: "Homebrew lookup unavailable",
                bodyLines: [error.localizedMessage],
                identifier: "homebrewErrorCard"
            )
        }
    }

    private func multipleMatchesCard(_ casks: [HomebrewCask]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Select a Homebrew cask")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 4) {
                ForEach(casks, id: \.token) { cask in
                    Button {
                        model.selectCask(cask)
                    } label: {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(cask.primaryDisplayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(nil)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Text("· \(cask.token)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(nil)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Text("Version: \(cask.version ?? "unversioned")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(nil)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("homebrewMatchRow_\(cask.token)")
                    .accessibilityLabel(
                        "\(cask.primaryDisplayName), token \(cask.token), version \(cask.version ?? "unversioned")"
                    )
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .accessibilityIdentifier("homebrewMultiMatchCard")
    }

    private func confirmedCandidateCard(_ result: HomebrewConfirmedResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(Text(result.displayName).font(.subheadline.weight(.semibold))) \(Text("· \(result.token)").font(.caption).foregroundStyle(.secondary))")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                metadataRow(label: "Version", value: result.version, monospaced: false)
                metadataRow(label: "Variant", value: result.variantDescription, monospaced: false)
                metadataRow(label: "Artifact", value: result.artifactFilename, monospaced: false)
                metadataRow(label: "Source", value: result.sourceDisplay, monospaced: true)
            }

            Text(result.sha256)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )
                .accessibilityIdentifier("homebrewCandidateHash")
                .accessibilityLabel("Homebrew SHA-256: \(result.sha256)")

            Button("Use this checksum") {
                model.adoptConfirmedChecksum(result)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("useHomebrewChecksumButton")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .accessibilityIdentifier("homebrewConfirmedCard")
    }

    private func metadataRow(label: String, value: String, monospaced: Bool) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.leading)

            Text(value)
                .font(monospaced ? .system(size: 11.5, design: .monospaced) : .caption)
                .foregroundStyle(.primary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func warningCard(
        title: String,
        subtitle: String? = nil,
        bodyLines: [String],
        identifier: String
    ) -> some View {
        let style = QuickSHAPalette.warning(for: colorScheme)
        return VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(style.foreground)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(style.foreground.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Array(bodyLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption)
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(style.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(style.border, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}
