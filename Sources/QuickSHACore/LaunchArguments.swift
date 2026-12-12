import Foundation

public enum AppearanceOverride: String, Sendable, Equatable {
    case light
    case dark
}

public struct LaunchArguments: Sendable, Equatable {
    public let filePaths: [String]
    public let homebrewBaseURL: URL?
    public let minimumWindow: Bool
    public let appearance: AppearanceOverride?

    public init(
        filePaths: [String] = [],
        homebrewBaseURL: URL? = nil,
        minimumWindow: Bool = false,
        appearance: AppearanceOverride? = nil
    ) {
        self.filePaths = filePaths
        self.homebrewBaseURL = homebrewBaseURL
        self.minimumWindow = minimumWindow
        self.appearance = appearance
    }
}

public enum LaunchArgumentsParser {
    public static func parse(
        _ arguments: [String],
        allowDebugOverrides: Bool
    ) -> LaunchArguments {
        var filePaths: [String] = []
        var homebrewBaseURL: URL?
        var minimumWindow = false
        var appearance: AppearanceOverride?

        var index = 0
        while index < arguments.count {
            let arg = arguments[index]

            if arg == "--file" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1]
                    if !value.isEmpty {
                        filePaths.append(value)
                    }
                    index += 2
                    continue
                }
            } else if arg.hasPrefix("--file=") {
                let value = String(arg.dropFirst("--file=".count))
                if !value.isEmpty {
                    filePaths.append(value)
                }
                index += 1
                continue
            } else if arg == "--homebrew-base-url" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1]
                    if allowDebugOverrides {
                        homebrewBaseURL = validateDebugBaseURL(value)
                    }
                    index += 2
                    continue
                }
            } else if arg.hasPrefix("--homebrew-base-url=") {
                if allowDebugOverrides {
                    let value = String(arg.dropFirst("--homebrew-base-url=".count))
                    homebrewBaseURL = validateDebugBaseURL(value)
                }
                index += 1
                continue
            } else if arg == "--minimum-window" {
                if allowDebugOverrides {
                    minimumWindow = true
                }
                index += 1
                continue
            } else if arg == "--appearance" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1]
                    if allowDebugOverrides {
                        appearance = AppearanceOverride(rawValue: value.lowercased())
                    }
                    index += 2
                    continue
                }
            } else if arg.hasPrefix("--appearance=") {
                if allowDebugOverrides {
                    let value = String(arg.dropFirst("--appearance=".count))
                    appearance = AppearanceOverride(rawValue: value.lowercased())
                }
                index += 1
                continue
            }

            index += 1
        }

        return LaunchArguments(
            filePaths: filePaths,
            homebrewBaseURL: homebrewBaseURL,
            minimumWindow: minimumWindow,
            appearance: appearance
        )
    }

    private static func validateDebugBaseURL(_ value: String) -> URL? {
        guard let url = URL(string: value, encodingInvalidCharacters: false),
              (try? HomebrewConfiguration.validated(baseURL: url, allowInsecureLocalhost: true)) != nil else {
            return nil
        }
        return url
    }
}
