import Foundation

/// Calls back when something in a folder changes. Atomic writes replace the
/// file, so a watch on the file itself goes silent after the first one.
@MainActor
final class FolderWatcher {
    private let source: any DispatchSourceFileSystemObject
    /// False once the folder itself was deleted or moved away.
    private(set) var isValid = true

    init?(_ folder: URL, onChange: @escaping @MainActor () -> Void) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .rename, .delete], queue: .main)
        source.setCancelHandler { close(descriptor) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.source.data.isDisjoint(with: [.rename, .delete]) { self.isValid = false }
                onChange()
            }
        }
        source.resume()
    }

    /// Must be called when done; it closes the folder.
    func cancel() { source.cancel() }
}
