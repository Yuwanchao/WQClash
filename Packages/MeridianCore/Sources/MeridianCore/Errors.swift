import Foundation
import os

public enum MeridianError: Error, Equatable, LocalizedError, Sendable {
    case occupied(UInt16), portPermission(UInt16), portCheckFailed, noFreePort
    case anotherInstance, unavailable, timedOut, coreExited, unsafeConfiguration, missingHelper
    case invalidYAML, invalidURL, invalidSubscription, invalidResponse, missingSubscriptionLink, invalidOverride
    case invalidProfileName, uriSubscription
    case status(Int), staleSelection, noMeasurement, direct, unsupportedProfile, oversized, fileAccess
    case proxyConflict, proxyPermission, proxyWrite, proxyRestore, proxyPreflight
    case invalidPort, portRecovery, originUnavailable

    public var errorDescription: String? {
        switch self {
        case .occupied(let port): "端口 \(port) 已被占用。请换一个端口，或关闭占用它的应用后重试。"
        case .portPermission(let port): "系统未允许监听端口 \(port)，请换一个端口。"
        case .portCheckFailed: "无法检查本机端口，请稍后重试。"
        case .noFreePort: "无法为内核分配空闲端口，请稍后重试。"
        case .anotherInstance: "另一个 WQClash 正在使用该工作目录。"
        case .unavailable: "无法连接本机内核。"
        case .timedOut: "内核在限定时间内未就绪，请重试。"
        case .coreExited: "内核意外退出，已停止本次运行。"
        case .unsafeConfiguration: "运行配置与本机端口、局域网或 TUN 限制不符。"
        case .missingHelper: "未找到随应用安装的 mihomo。"
        case .invalidYAML: "YAML 无法解析或未通过内核校验，旧配置已保留。"
        case .invalidURL: "请填写有效的 HTTPS 订阅链接（不支持局域网或本机地址）。"
        case .invalidSubscription: "需要包含代理节点或代理集合的 Clash YAML。"
        case .invalidProfileName: "订阅名称不能包含链接或换行符。"
        case .uriSubscription: "该链接返回了节点 URI 列表，请使用 Clash / Mihomo 格式订阅链接。"
        case .invalidResponse: "服务返回了无法识别的数据。"
        case .missingSubscriptionLink: "请先补充这份订阅的 HTTPS 链接。当前节点仍可使用。"
        case .invalidOverride: "覆写必须是 YAML 映射，且不能更改控制端口、监听地址或 TUN 等受保护字段。"
        case .status(let code): "请求未成功（HTTP \(code)）。"
        case .staleSelection: "节点或分组发生变化，已重新读取内核状态。"
        case .noMeasurement: "未能经 WQClash 获取检测结果，请检查节点与路由。"
        case .direct: "请先选择真实订阅中的代理节点，再发起外部检测。"
        case .unsupportedProfile: "配置含外部文件路径、额外监听端口或不受支持的提供器。"
        case .oversized: "该配置超过 12 MB 上限。"
        case .fileAccess: "无法保存本地配置，请检查目录权限。"
        case .invalidPort: "请输入 1 至 65535 之间的整数端口号。"
        case .portRecovery: "内核未能切回原端口，请重新启动内核。"
        case .originUnavailable: "未能直连识别出发城市，已保留原设置。可手动选择城市。"
        case .proxyConflict: "网络服务不可用，或已有自动代理、代理认证或相同端口的手动代理。请先检查系统网络设置。"
        case .proxyPermission: "当前账户没有修改网络设置的权限。可在单个应用中使用 WQClash 本机端口。"
        case .proxyWrite: "系统代理未能生效，请检查当前网络服务及其他代理客户端。"
        case .proxyRestore: "未能恢复原有代理，请重试关闭系统代理，或在系统网络设置中检查本机代理端口。"
        case .proxyPreflight: "当前线路未通过联网检查，系统代理未切换。请换一个可用节点重试。"
        }
    }
}

final class RejectRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    private let allowHTTPSRedirects: Bool
    private let redirects = OSAllocatedUnfairLock(initialState: [Int: Int]())
    private let metrics: (@Sendable (URLSessionTaskMetrics) -> Void)?

    init(allowHTTPSRedirects: Bool = false, metrics: (@Sendable (URLSessionTaskMetrics) -> Void)? = nil) {
        self.allowHTTPSRedirects = allowHTTPSRedirects
        self.metrics = metrics
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        redirects.withLock { _ = $0.removeValue(forKey: task.taskIdentifier) }
        self.metrics?(metrics)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition,URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.cancelAuthenticationChallenge,nil)
            return
        }
        completionHandler(.performDefaultHandling,nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard allowHTTPSRedirects,
              let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty,
              !SecureSubscriptionSource.isBlockedHost(host) else {
            completionHandler(nil)
            return
        }
        let allowed = redirects.withLock { counts -> Bool in
            let next = (counts[task.taskIdentifier] ?? 0) + 1
            counts[task.taskIdentifier] = next
            return next <= 5
        }
        guard allowed else {
            completionHandler(nil)
            return
        }
        var clean = request
        if clean.url?.host?.caseInsensitiveCompare(response.url?.host ?? "") != .orderedSame {
            clean.setValue(nil, forHTTPHeaderField: "Authorization")
            clean.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(clean)
    }
}
