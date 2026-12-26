import ObjectiveC
import UIKit

/// Temporary: writes what happens during a drag in the queue to a file.
enum Probe {
    private static let file: FileHandle? = {
        let url = URL.documentsDirectory.appending(path: "probe.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    static func log(_ text: String) {
        file?.write(Data("\(String(format: "%.3f", Date().timeIntervalSince1970)) \(text)\n".utf8))
    }

    static func stack(_ text: String) {
        log(text)
        for line in Thread.callStackSymbols.dropFirst(2).prefix(28) { log("      \(line)") }
    }

    static func install() {
        watch(UICollectionView.self, ["InteractiveMovement", "reloadData", "eorder"])
        watchState()
    }

    /// Logs every call of the class's own methods whose name contains one of the words.
    private static func watch(_ type: AnyClass, _ words: [String]) {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(type, &count) else { return }
        defer { free(methods) }
        for index in 0..<Int(count) {
            let method = methods[index]
            let selector = method_getName(method)
            let name = NSStringFromSelector(selector)
            guard words.contains(where: name.contains), let code = method_getTypeEncoding(method) else { continue }
            let encoding = String(cString: code)
            let kind = encoding.filter { !$0.isNumber }
            let old = method_getImplementation(method)
            var block: Any?
            switch kind {
            case "v@:":
                typealias Call = @convention(c) (AnyObject, Selector) -> Void
                let call = unsafeBitCast(old, to: Call.self)
                let new: @convention(block) (AnyObject) -> Void = { this in
                    stack("CALL \(name)")
                    call(this, selector)
                }
                block = new
            case "v@:B":
                typealias Call = @convention(c) (AnyObject, Selector, Bool) -> Void
                let call = unsafeBitCast(old, to: Call.self)
                let new: @convention(block) (AnyObject, Bool) -> Void = { this, flag in
                    stack("CALL \(name) \(flag)")
                    call(this, selector, flag)
                }
                block = new
            default:
                break
            }
            log("METHOD \(name) \(kind) \(block == nil ? "" : "watched")")
            if let block { method_setImplementation(method, imp_implementationWithBlock(block)) }
        }
    }

    /// Logs each gesture that ends, fails or is cancelled while the queue is open.
    private static func watchState() {
        let selector = NSSelectorFromString("setState:")
        guard let method = class_getInstanceMethod(UIGestureRecognizer.self, selector) else { return }
        typealias Call = @convention(c) (AnyObject, Selector, Int) -> Void
        let call = unsafeBitCast(method_getImplementation(method), to: Call.self)
        let new: @convention(block) (AnyObject, Int) -> Void = { this, state in
            if state != 0, let gesture = this as? UIGestureRecognizer {
                log("GESTURE \(state) \(Swift.type(of: gesture)) on \(gesture.view.map { "\(Swift.type(of: $0))" } ?? "-")")
            }
            call(this, selector, state)
        }
        method_setImplementation(method, imp_implementationWithBlock(new))
    }
}
