import CoreAudio
import Foundation

/// A CoreAudio property listener that can actually be removed.
///
/// This uses the function-pointer API (`AudioObjectAddPropertyListener`), not
/// `AudioObjectAddPropertyListenerBlock`. In testing, a listener added from
/// Swift with the block API kept firing after the matching remove call had
/// returned noErr, presumably because the closure reaches C as a different
/// block object each time and cannot be matched. A function pointer plus a
/// context pointer was removed correctly.
///
/// Create, install and remove on `queue`; the handler runs on `queue`.
final class PropertyListener {
    let objectID: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let handler: () -> Void
    private var context: Unmanaged<ListenerContext>?

    init(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        queue: DispatchQueue,
        handler: @escaping () -> Void
    ) {
        self.objectID = objectID
        self.address = addr(selector)
        self.queue = queue
        self.handler = handler
    }

    @discardableResult
    func install() -> OSStatus {
        guard context == nil else { return noErr }
        let ctx = Unmanaged.passRetained(ListenerContext(self))
        let status = AudioObjectAddPropertyListener(objectID, &address, listenerProc, ctx.toOpaque())
        if status == noErr {
            context = ctx
        } else {
            ctx.release()
        }
        return status
    }

    /// Safe to call when the object is already gone; the status is not useful
    /// either way, since CoreAudio reports noErr even when nothing was removed.
    func remove() {
        guard let ctx = context else { return }
        AudioObjectRemovePropertyListener(objectID, &address, listenerProc, ctx.toOpaque())
        context = nil
        // The context is deliberately never released: the HAL may still be
        // inside the callback on its own thread, and it holds a raw pointer.
        // That costs about 80 bytes per removed listener, which happens once
        // per device reconnect; `leaks` reports it as a ListenerContext.
    }

    fileprivate func fire() {
        queue.async { [weak self] in
            guard let self, self.context != nil else { return }
            self.handler()
        }
    }

    deinit { remove() }
}

/// What the HAL's raw context pointer refers to. It outlives the listener, so
/// a callback that arrives late finds a nil reference instead of freed memory.
private final class ListenerContext {
    weak var listener: PropertyListener?
    init(_ listener: PropertyListener) { self.listener = listener }
}

private let listenerProc: AudioObjectPropertyListenerProc = { _, _, _, clientData in
    if let clientData {
        Unmanaged<ListenerContext>.fromOpaque(clientData).takeUnretainedValue().listener?.fire()
    }
    return noErr
}
