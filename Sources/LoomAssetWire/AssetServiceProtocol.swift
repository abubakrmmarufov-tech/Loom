import Foundation

#if canImport(ObjectiveC)
@objc public protocol LoomAssetServiceProtocol {
    func prepare(_ input: Data, operation: Int32, reply: @escaping (Int32, Data?, NSDictionary?) -> Void)
}
#endif

public enum LoomAssetServiceInterface {
    public static let bundleName = "LoomAssetService.xpc"
    public static let maxPendingBytes = 64 << 20
    public static let maxRequests = 8

    public enum Operation: Int32, CaseIterable {
        case archive = 1
        case installedPackage = 2
        case json = 3
        case widgetState = 4
        case storeRegistry = 5
        case storeBlob = 6
        case pluginMetadata = 7
        case localization = 8
        case widgetCallback = 9

        public var maxInputBytes: Int {
            switch self {
            case .archive: return LoomAssetArchivePayload.maximumInputBytes
            case .installedPackage: return 32 << 20
            case .pluginMetadata: return LoomAssetValuePayload.Limits.pluginMetadata.inputBytes
            case .json: return LoomAssetValuePayload.Limits.json.inputBytes
            case .widgetState: return LoomAssetValuePayload.Limits.widgetState.inputBytes
            case .widgetCallback: return LoomAssetValuePayload.Limits.widgetCallback.inputBytes
            case .storeRegistry, .localization: return LoomAssetValuePayload.Limits.storeRegistry.inputBytes
            case .storeBlob: return LoomAssetValuePayload.Limits.storeBlob.inputBytes
            }
        }

        public var valueLimits: LoomAssetValuePayload.Limits? {
            switch self {
            case .archive, .installedPackage: return nil
            case .json: return .json
            case .pluginMetadata: return .pluginMetadata
            case .widgetState: return .widgetState
            case .widgetCallback: return .widgetCallback
            case .storeRegistry, .localization: return .storeRegistry
            case .storeBlob: return .storeBlob
            }
        }

        public var requiresRecord: Bool {
            switch self {
            case .widgetState, .widgetCallback, .storeBlob, .localization: return true
            case .archive, .installedPackage, .json, .storeRegistry, .pluginMetadata: return false
            }
        }

        public var maxReplyBytes: Int {
            valueLimits?.replyBytes ?? LoomAssetArchivePayload.maximumReplyBytes
        }

        public var executionSeconds: TimeInterval { valueLimits == nil ? 10 : 2 }
        public var totalSeconds: TimeInterval { valueLimits == nil ? 15 : 3 }
    }

    public enum Status: Int32, CaseIterable {
        case success
        case malformed
        case unavailable
        case busy
    }

    #if canImport(ObjectiveC)
    public static func make() -> NSXPCInterface {
        let interface = NSXPCInterface(with: LoomAssetServiceProtocol.self)
        let classes = NSSet(objects: NSDictionary.self, NSString.self, NSData.self) as! Set<AnyHashable>
        interface.setClasses(classes, for: #selector(LoomAssetServiceProtocol.prepare(_:operation:reply:)), argumentIndex: 2, ofReply: true)
        return interface
    }
    #endif
}
