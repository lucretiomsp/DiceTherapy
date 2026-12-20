import AudioToolbox

/// Identity of the DiceTherapy AU. Must match `AudioComponents` in AUExtension/Info.plist.
enum AudioUnitInfo {
    static let name = "Domenico Cipriani: DiceTherapy"
    static let version: UInt32 = 0x0001_0000  // 1.0.0; bump with the Info.plist `version` so hosts refresh their cache

    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_MusicDevice,  // 'aumu'
        componentSubType: fourCC("dthr"),
        componentManufacturer: fourCC("Dcip"),
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static func fourCC(_ s: String) -> FourCharCode {
        s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }
}
