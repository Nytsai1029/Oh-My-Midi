import Foundation

/// Intel's Open Image Denoise, loaded at run time from its own library. Without it, pictures need more samples and keep some grain.
public final class Denoiser {
    private typealias Handle = OpaquePointer
    private let library: UnsafeMutableRawPointer, device: Handle
    private let newBuffer: @convention(c) (Handle, Int) -> Handle?, releaseBuffer: @convention(c) (Handle) -> Void
    private let write: @convention(c) (Handle, Int, Int, UnsafeRawPointer) -> Void, read: @convention(c) (Handle, Int, Int, UnsafeMutableRawPointer) -> Void
    private let newFilter: @convention(c) (Handle, UnsafePointer<CChar>) -> Handle?, releaseFilter: @convention(c) (Handle) -> Void
    private let setImage: @convention(c) (Handle, UnsafePointer<CChar>, Handle, Int32, Int, Int, Int, Int, Int) -> Void
    private let setBool: @convention(c) (Handle, UnsafePointer<CChar>, Bool) -> Void, setInt: @convention(c) (Handle, UnsafePointer<CChar>, Int32) -> Void
    private let commit: @convention(c) (Handle) -> Void, execute: @convention(c) (Handle) -> Void
    private let deviceError: @convention(c) (Handle, UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32

    /// A filter prepared for one picture size.
    private struct Bench { var size: SIMD2<Int>; var isQuick: Bool; var filter: Handle; var buffers: [Handle] }
    private var bench: Bench?

    /// `folder` holds the libraries of an Open Image Denoise release.
    public init?(folder: URL) {
        guard let library = dlopen(folder.appending(path: "libOpenImageDenoise.2.dylib").path, RTLD_NOW | RTLD_LOCAL) else { return nil }
        func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: T.self) } }
        guard let newDevice = load("oidnNewDevice", (@convention(c) (Int32) -> Handle?).self), let commitDevice = load("oidnCommitDevice", (@convention(c) (Handle) -> Void).self),
              let newBuffer = load("oidnNewBuffer", (@convention(c) (Handle, Int) -> Handle?).self), let releaseBuffer = load("oidnReleaseBuffer", (@convention(c) (Handle) -> Void).self),
              let write = load("oidnWriteBuffer", (@convention(c) (Handle, Int, Int, UnsafeRawPointer) -> Void).self),
              let read = load("oidnReadBuffer", (@convention(c) (Handle, Int, Int, UnsafeMutableRawPointer) -> Void).self),
              let newFilter = load("oidnNewFilter", (@convention(c) (Handle, UnsafePointer<CChar>) -> Handle?).self), let releaseFilter = load("oidnReleaseFilter", (@convention(c) (Handle) -> Void).self),
              let setImage = load("oidnSetFilterImage", (@convention(c) (Handle, UnsafePointer<CChar>, Handle, Int32, Int, Int, Int, Int, Int) -> Void).self),
              let setBool = load("oidnSetFilterBool", (@convention(c) (Handle, UnsafePointer<CChar>, Bool) -> Void).self), let setInt = load("oidnSetFilterInt", (@convention(c) (Handle, UnsafePointer<CChar>, Int32) -> Void).self),
              let commit = load("oidnCommitFilter", (@convention(c) (Handle) -> Void).self), let execute = load("oidnExecuteFilter", (@convention(c) (Handle) -> Void).self),
              let deviceError = load("oidnGetDeviceError", (@convention(c) (Handle, UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32).self),
              let device = newDevice(5) ?? newDevice(0) else { dlclose(library); return nil } // Metal, or whatever there is
        commitDevice(device)
        guard deviceError(device, nil) == 0 else { return nil }
        self.library = library; self.device = device
        self.newBuffer = newBuffer; self.releaseBuffer = releaseBuffer; self.write = write; self.read = read
        self.newFilter = newFilter; self.releaseFilter = releaseFilter; self.setImage = setImage; self.setBool = setBool; self.setInt = setInt
        self.commit = commit; self.execute = execute; self.deviceError = deviceError
    }

    /// Removes the grain from a picture of light, guided by the surfaces' colour and direction.
    func clean(_ picture: Plane, albedo: Plane, normal: Plane, isQuick: Bool = false) -> Plane {
        let bytes = picture.values.count * 4, size = SIMD2(picture.width, picture.height)
        if bench?.size != size || bench?.isQuick != isQuick {
            if let bench { releaseFilter(bench.filter); bench.buffers.forEach(releaseBuffer) }
            bench = nil
            guard let filter = newFilter(device, "RT") else { return picture }
            let buffers = (0..<4).compactMap { _ in newBuffer(device, bytes) }
            guard buffers.count == 4 else { return picture }
            for (name, buffer) in zip(["color", "albedo", "normal", "output"], buffers) { setImage(filter, name, buffer, 3, size.x, size.y, 0, 0, 0) }
            setBool(filter, "hdr", true)
            setInt(filter, "quality", isQuick ? 5 : 6)
            commit(filter)
            bench = Bench(size: size, isQuick: isQuick, filter: filter, buffers: buffers)
        }
        let b = bench!
        for (plane, buffer) in zip([picture, albedo, normal], b.buffers) { plane.values.withUnsafeBytes { write(buffer, 0, bytes, $0.baseAddress!) } }
        execute(b.filter)
        guard deviceError(device, nil) == 0 else { return picture }
        var out = picture
        out.values.withUnsafeMutableBytes { read(b.buffers[3], 0, bytes, $0.baseAddress!) }
        return out
    }
}
