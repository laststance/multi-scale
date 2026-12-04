import Foundation

/// The `multi-scale:` URLs through which launchers and automations drive zoom.
///
/// URLs are the transport only: after parsing they are the same `AppTarget`
/// and `ZoomAction` as the command line, so a launcher cannot do anything the
/// CLI cannot already ask the agent to do.
public enum AutomationURL {
  public static let scheme = "multi-scale"

  /// Parses one automation URL.
  ///
  /// Supported forms:
  /// - `multi-scale://zoom?app=Notes&percent=150`
  /// - `multi-scale://zoom-in?app=frontmost`
  /// - `multi-scale://zoom-out?app=com.example.Notes`
  /// - `multi-scale://reset?app=pid:123`
  ///
  /// The `app` parameter is optional and means the frontmost app when absent.
  ///
  /// - Parameter url: The URL handed to the app by Launch Services.
  /// - Returns: The target and action, or a usage failure with MS2004 for an
  ///   action and MS0002 for a malformed URL.
  public static func parse(_ url: URL) -> Result<(target: AppTarget, action: ZoomAction), MSFailure> {
    guard url.scheme?.lowercased() == scheme, let verb = url.host?.lowercased() else {
      return .failure(MSFailure(.usage, what: Strings.Failures.unknownCommand(url.absoluteString)))
    }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return .failure(MSFailure(.usage, what: Strings.Failures.unknownCommand(url.absoluteString)))
    }
    var parameters: [String: String] = [:]
    for item in components.queryItems ?? [] {
      guard let value = item.value else { continue }
      parameters[item.name.lowercased()] = value
    }
    let target = ControlParsing.target(parameters["app"] ?? "frontmost")

    switch verb {
    case "zoom":
      guard let percent = parameters["percent"] else {
        return .failure(MSFailure(.notAZoomStep, what: Strings.Failures.notAStep("missing percent")))
      }
      return ControlParsing.action(percent).map { (target, $0) }
    case "zoom-in": return .success((target, .zoomIn))
    case "zoom-out": return .success((target, .zoomOut))
    case "reset": return .success((target, .reset))
    default:
      return .failure(MSFailure(.usage, what: Strings.Failures.unknownCommand(url.absoluteString)))
    }
  }

  /// Builds the URL of an idempotent percentage zoom.
  public static func zoom(target: AppTarget, percent: Int) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = "zoom"
    components.queryItems = [
      URLQueryItem(name: "app", value: describe(target)),
      URLQueryItem(name: "percent", value: String(percent)),
    ]
    return components.url
  }

  /// The target as the URL and CLI write it.
  private static func describe(_ target: AppTarget) -> String {
    switch target {
    case .frontmost: return "frontmost"
    case .pid(let pid): return "pid:\(pid)"
    case .bundleID(let id): return id
    case .name(let name): return name
    }
  }
}
