import CoreMIDI
import Foundation

/// Listens to every connected MIDI source, and appears to other apps as a destination called "Oh My Midi".
final class MIDIInput {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var virtual = MIDIEndpointRef()
    private var connected: Set<MIDIEndpointRef> = []
    /// Called on a CoreMIDI thread with a status byte and two data bytes.
    var onMessage: ((UInt8, UInt8, UInt8) -> Void)?
    var onSourcesChange: (([String]) -> Void)?

    func start() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("Oh My Midi" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connect() } }
        }
        MIDIInputPortCreateWithProtocol(client, "Input" as CFString, ._1_0, &port) { [weak self] list, _ in self?.receive(list) }
        MIDIDestinationCreateWithProtocol(client, "Oh My Midi" as CFString, ._1_0, &virtual) { [weak self] list, _ in self?.receive(list) }
        connect()
    }

    private func connect() {
        var names: [String] = []
        for index in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(index)
            if connected.insert(source).inserted { MIDIPortConnectSource(port, source, nil) }
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            if let name = name?.takeRetainedValue() as String? { names.append(name) }
        }
        onSourcesChange?(names)
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        for packet in list.unsafeSequence() {
            for word in packet.sequence() where word >> 28 == 2 {
                onMessage?(UInt8(word >> 16 & 0xFF), UInt8(word >> 8 & 0x7F), UInt8(word & 0x7F))
            }
        }
    }
}
