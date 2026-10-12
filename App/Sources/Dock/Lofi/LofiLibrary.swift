import AVFoundation
import AppKit
import Observation
import SwiftUI

/// One song in the lofi playlist. They are free-to-use tracks from the Internet Archive, kept on this Mac.
struct LofiTrack: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    /// The Internet Archive item and file it comes from.
    let item: String
    let file: String
    let bytes: Int
    let seconds: Int

    var remoteURL: URL? {
        var components = URLComponents(string: "https://archive.org/download/\(item)")
        components?.path += "/" + file
        return components?.url
    }
}

enum LofiLibrary {
    /// Free-to-use songs, mixed so neighbours differ: Chillhop Raw Cuts, royalty-free beats shared for anyone, and
    /// ciij's Creative Commons (BY 4.0) songs. Interleaved so the loop never plays one source for long.
    static let tracks: [LofiTrack] = [
        LofiTrack(id: "c01", title: "Bistro (Intro)", artist: "Plusma", item: "chillhop-raw-cuts", file: "Plusma - Chillhop Raw Cuts - 01 Bistro (Intro).mp3", bytes: 3244918, seconds: 135),
        LofiTrack(id: "t01", title: "Hanging Lanterns", artist: "Kalaido", item: "kalaido-hanging-lanterns_202101", file: "Kalaido - Hanging Lanterns.mp3", bytes: 5657672, seconds: 234),
        LofiTrack(id: "j01", title: "hhhhhhh", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "1.hhhhhhh.mp3", bytes: 3364961, seconds: 135),
        LofiTrack(id: "c02", title: "Kakuna", artist: "Glue70", item: "chillhop-raw-cuts", file: "Glue70 - Chillhop Raw Cuts - 02 Kakuna.mp3", bytes: 3133639, seconds: 128),
        LofiTrack(id: "t02", title: "First Snow", artist: "Kerusu", item: "kalaido-hanging-lanterns_202101", file: "Kerusu - First Snow.mp3", bytes: 4095833, seconds: 193),
        LofiTrack(id: "j02", title: "Wasted", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "10. Wasted.mp3", bytes: 3434607, seconds: 130),
        LofiTrack(id: "c03", title: "Breakfast", artist: "Monma", item: "chillhop-raw-cuts", file: "Monma - Chillhop Raw Cuts - 03 Breakfast.mp3", bytes: 3913432, seconds: 169),
        LofiTrack(id: "t03", title: "Waves", artist: "Matt Quentin", item: "kalaido-hanging-lanterns_202101", file: "Matt Quentin - Waves.mp3", bytes: 4104540, seconds: 202),
        LofiTrack(id: "j03", title: "He's been gone a while now", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "2. He's been gone a while now.mp3", bytes: 3055367, seconds: 125),
        LofiTrack(id: "c04", title: "Lament (ft. Plusma)", artist: "Philanthrope", item: "chillhop-raw-cuts", file: "Philanthrope - Chillhop Raw Cuts - 04 Lament (ft. Plusma).mp3", bytes: 2845352, seconds: 114),
        LofiTrack(id: "t04", title: "Onion", artist: "Lukrembo", item: "kalaido-hanging-lanterns_202101", file: "Onion (Prod. by Lukrembo).mp3", bytes: 2528350, seconds: 117),
        LofiTrack(id: "j04", title: "WhaleCry", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "3. WhaleCry.mp3", bytes: 3204097, seconds: 133),
        LofiTrack(id: "c05", title: "Time", artist: "Bassti", item: "chillhop-raw-cuts", file: "Bassti - Chillhop Raw Cuts - 05 Time.mp3", bytes: 2245525, seconds: 96),
        LofiTrack(id: "t05", title: "Dancing On My Own", artist: "Outgoing Hikikomori", item: "kalaido-hanging-lanterns_202101", file: "Outgoing Hikikomori - Dancing On My Own (No copyright lo fi beat).mp3", bytes: 3054664, seconds: 151),
        LofiTrack(id: "j05", title: "Slacker MIDI", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "4. Slacker MIDI.mp3", bytes: 3674887, seconds: 155),
        LofiTrack(id: "c06", title: "Double Cheese with Fries (ft. Flitz&Suppe)", artist: "Omaure", item: "chillhop-raw-cuts", file: "Omaure - Chillhop Raw Cuts - 06 Double Cheese with Fries (ft. Flitz&Suppe).mp3", bytes: 3236216, seconds: 143),
        LofiTrack(id: "t06", title: "Tranquillity", artist: "", item: "kalaido-hanging-lanterns_202101", file: "Tranquillity - Chill Lofi Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 3488905, seconds: 192),
        LofiTrack(id: "j06", title: "On Hold", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "5. On Hold.mp3", bytes: 2526092, seconds: 99),
        LofiTrack(id: "c07", title: "Freedom", artist: "Juan RIOS", item: "chillhop-raw-cuts", file: "Juan RIOS - Chillhop Raw Cuts - 07 Freedom.mp3", bytes: 4131266, seconds: 166),
        LofiTrack(id: "t07", title: "Herbal Tea", artist: "Artificial.Music", item: "kalaido-hanging-lanterns_202101", file: "[Non Copyrighted Music] Artificial.Music - Herbal Tea [Lo-fi].mp3", bytes: 3866468, seconds: 185),
        LofiTrack(id: "j07", title: "Trading Cards", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "6. Trading Cards.mp3", bytes: 2897060, seconds: 121),
        LofiTrack(id: "c08", title: "-ｘｐｋｔ", artist: "invention_", item: "chillhop-raw-cuts", file: "invention_ - Chillhop Raw Cuts - 08 -ｘｐｋｔ.mp3", bytes: 2896451, seconds: 126),
        LofiTrack(id: "t08", title: "Deep Space", artist: "", item: "kalaido-hanging-lanterns_202101", file: "deep space - Ambient Lofi Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 3279560, seconds: 162),
        LofiTrack(id: "j08", title: "The Friends You've Lost Along The Way", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "7. The Friends You've Lost Along The Way.mp3", bytes: 2960826, seconds: 122),
        LofiTrack(id: "c09", title: "Puguliese", artist: "Flughand", item: "chillhop-raw-cuts", file: "Flughand - Chillhop Raw Cuts - 09 Puguliese.mp3", bytes: 1587319, seconds: 73),
        LofiTrack(id: "t09", title: "Defective", artist: "", item: "kalaido-hanging-lanterns_202101", file: "defective - LofiTrap Style Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 2679598, seconds: 129),
        LofiTrack(id: "j09", title: "Bodega Cats", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "8. Bodega Cats.mp3", bytes: 3759274, seconds: 157),
        LofiTrack(id: "c10", title: "Lonely", artist: "idealism", item: "chillhop-raw-cuts", file: "idealism - Chillhop Raw Cuts - 10 Lonely.mp3", bytes: 3037705, seconds: 120),
        LofiTrack(id: "t10", title: "Finite", artist: "", item: "kalaido-hanging-lanterns_202101", file: "finite - Lofi Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 2757615, seconds: 128),
        LofiTrack(id: "j10", title: "Adenosine", artist: "ciij", item: "247-lofi-beats-to-cry-hyperventilate-to", file: "9. Adenosine.mp3", bytes: 3407497, seconds: 138),
        LofiTrack(id: "c11", title: "Breeze", artist: "The Deli", item: "chillhop-raw-cuts", file: "The Deli - Chillhop Raw Cuts - 11 Breeze.mp3", bytes: 3477091, seconds: 132),
        LofiTrack(id: "t11", title: "Car Radio", artist: "Flovry", item: "kalaido-hanging-lanterns_202101", file: "flovry - car radio.mp3", bytes: 3440742, seconds: 162),
        LofiTrack(id: "c12", title: "Shimmer", artist: "Limes", item: "chillhop-raw-cuts", file: "Limes - Chillhop Raw Cuts - 12 Shimmer.mp3", bytes: 3175041, seconds: 128),
        LofiTrack(id: "t12", title: "Take Care", artist: "けｍ SURF", item: "kalaido-hanging-lanterns_202101", file: "けｍ SURF - Take Care.mp3", bytes: 2725864, seconds: 131),
        LofiTrack(id: "c13", title: "Gardens", artist: "Otesla", item: "chillhop-raw-cuts", file: "Otesla - Chillhop Raw Cuts - 13 Gardens.mp3", bytes: 3297533, seconds: 128),
        LofiTrack(id: "t13", title: "Rain", artist: "", item: "kalaido-hanging-lanterns_202101", file: "(FREE) Lo-fi Type Beat - Rain.mp3", bytes: 5098229, seconds: 230),
        LofiTrack(id: "c14", title: "fallback", artist: "emune", item: "chillhop-raw-cuts", file: "emune - Chillhop Raw Cuts - 14 fallback.mp3", bytes: 4760258, seconds: 195),
        LofiTrack(id: "t14", title: "Bread", artist: "Lukrembo", item: "kalaido-hanging-lanterns_202101", file: "(no copyright music) jazz type beat bread royalty free youtube music prod. by lukrembo.mp3", bytes: 3367399, seconds: 160),
        LofiTrack(id: "c15", title: "Chinua", artist: "Made in M", item: "chillhop-raw-cuts", file: "Made in M - Chillhop Raw Cuts - 15 Chinua.mp3", bytes: 2473987, seconds: 100),
        LofiTrack(id: "t15", title: "Chill Jazzy", artist: "KaizanBlu", item: "kalaido-hanging-lanterns_202101", file: "[No Copyright Music] Chill Jazzy Lofi Hip-Hop Beat (Copyright Free) Music By KaizanBlu.mp3", bytes: 3183341, seconds: 148),
        LofiTrack(id: "c16", title: "De Orfeu", artist: "Coryayo", item: "chillhop-raw-cuts", file: "Coryayo - Chillhop Raw Cuts - 16 De Orfeu.mp3", bytes: 2173193, seconds: 104),
        LofiTrack(id: "t16", title: "Tame The Beast", artist: "Lofi Lion", item: "lofi-lion-tame-the-beast", file: "LofiLion-TameTheBeast.mp3", bytes: 6963270, seconds: 174),
        LofiTrack(id: "c17", title: "mirage", artist: "drwn.", item: "chillhop-raw-cuts", file: "drwn. - Chillhop Raw Cuts - 17 mirage.mp3", bytes: 2309409, seconds: 96),
        LofiTrack(id: "t17", title: "Days Like These", artist: "The Digitized Maker", item: "soundcloud-557089965", file: "No_Copyright_Music_Chill_Lofi_Hip_Hop_Instrumental_Copyright_Free_Music_-_Days_Like_These-557089965.mp3", bytes: 4441651, seconds: 278),
        LofiTrack(id: "c18", title: "Trey Gowdy", artist: "Tusken", item: "chillhop-raw-cuts", file: "Tusken - Chillhop Raw Cuts - 18 Trey Gowdy.mp3", bytes: 3304897, seconds: 146),
        LofiTrack(id: "t18", title: "At My Front Door", artist: "DJ Quads", item: "soundcloud-484939842", file: "DJ_Quads_-_At_My_Front_Door_Chill_No_Copyright_Lofi_Hip_Hop_Music-484939842.mp3", bytes: 2475571, seconds: 155),
    ]
}
