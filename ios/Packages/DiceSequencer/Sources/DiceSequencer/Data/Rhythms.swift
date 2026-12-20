// Coypu world rhythms (src/Coypu/Integer.extension.st), as js/data/rhythms.js. `N name` tiles the pattern to N steps.

public struct WorldRhythm: Hashable, Sendable {
    public let name: String
    public let pat: [Int]
    public let origin: String

    init(_ name: String, _ pat: String, _ origin: String) {
        self.name = name
        self.pat = pat.map { $0 == "1" ? 1 : 0 }
        self.origin = origin
    }
}

public let WORLD: [WorldRhythm] = [
    WorldRhythm("adowa", "00010101", "Ashanti, Ghana"),
    WorldRhythm("aksak", "1010001000", "Balkan, pseudo aksak"),
    WorldRhythm("banda", "10110110", "Haiti, cinquillo"),
    WorldRhythm("bembe", "1001001010010010", "Afro-Cuban, 16 pulses"),
    WorldRhythm("bomba", "10011110", "Puerto Rico"),
    WorldRhythm("bossa", "1001001001001000", "Brazil"),
    WorldRhythm("claveSon", "1001001000101000", "Cuba"),
    WorldRhythm("cumbiaClave", "1000101010001010", "Colombia"),
    WorldRhythm("gahu", "1001001000100010", "Ewe people"),
    WorldRhythm("plena", "1001010010010100", "Puerto Rico"),
    WorldRhythm("rumba", "1001000100101000", "Cuba"),
    WorldRhythm("shiko", "1000101000101000", "West Africa, Caribbean"),
    WorldRhythm("sikyi", "00010101", "Ashanti, Ghana"),
    WorldRhythm("soukous", "1001001000110000", "Central Africa"),
    WorldRhythm("tresillo", "10010010", "Cuba"),
    WorldRhythm("trueAksak", "1010101001010", "Balkan aksak, 13 pulses"),
    WorldRhythm("tumbao", "10011010", "Habanera, tumbao"),
]
