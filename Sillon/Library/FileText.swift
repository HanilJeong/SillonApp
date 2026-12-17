import Foundation

/// Les propriétés d'un fichier écrites en clair : « 320 kbps », « 44,1 kHz ».
enum FileText {
    static func bitRate(_ kbps: Int) -> String {
        String(localized: "\(kbps) kbps")
    }

    static func sampleRate(_ hertz: Double) -> String {
        (hertz / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kHz"
    }

    static func channels(_ count: Int) -> String {
        switch count {
        case 1: String(localized: "Mono")
        case 2: String(localized: "Stéréo")
        default: String(localized: "\(count) canaux")
        }
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
