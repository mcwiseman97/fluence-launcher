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
    /// Tracks are free to use: royalty-free beats shared for anyone, plus one Creative Commons (BY 4.0) track.
    static let tracks: [LofiTrack] = [
        LofiTrack(id: "t01", title: "Hanging Lanterns", artist: "Kalaido", item: "kalaido-hanging-lanterns_202101", file: "Kalaido - Hanging Lanterns.mp3", bytes: 5657672, seconds: 234),
        LofiTrack(id: "t02", title: "First Snow", artist: "Kerusu", item: "kalaido-hanging-lanterns_202101", file: "Kerusu - First Snow.mp3", bytes: 4095833, seconds: 193),
        LofiTrack(id: "t03", title: "Waves", artist: "Matt Quentin", item: "kalaido-hanging-lanterns_202101", file: "Matt Quentin - Waves.mp3", bytes: 4104540, seconds: 202),
        LofiTrack(id: "t04", title: "Onion", artist: "Lukrembo", item: "kalaido-hanging-lanterns_202101", file: "Onion (Prod. by Lukrembo).mp3", bytes: 2528350, seconds: 117),
        LofiTrack(id: "t05", title: "Dancing On My Own", artist: "Outgoing Hikikomori", item: "kalaido-hanging-lanterns_202101", file: "Outgoing Hikikomori - Dancing On My Own (No copyright lo fi beat).mp3", bytes: 3054664, seconds: 151),
        LofiTrack(id: "t06", title: "Tranquillity", artist: "", item: "kalaido-hanging-lanterns_202101", file: "Tranquillity - Chill Lofi Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 3488905, seconds: 192),
        LofiTrack(id: "t07", title: "Herbal Tea", artist: "Artificial.Music", item: "kalaido-hanging-lanterns_202101", file: "[Non Copyrighted Music] Artificial.Music - Herbal Tea [Lo-fi].mp3", bytes: 3866468, seconds: 185),
        LofiTrack(id: "t08", title: "Deep Space", artist: "", item: "kalaido-hanging-lanterns_202101", file: "deep space - Ambient Lofi Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 3279560, seconds: 162),
        LofiTrack(id: "t09", title: "Defective", artist: "", item: "kalaido-hanging-lanterns_202101", file: "defective - LofiTrap Style Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 2679598, seconds: 129),
        LofiTrack(id: "t10", title: "Finite", artist: "", item: "kalaido-hanging-lanterns_202101", file: "finite - Lofi Hip Hop Beat (FREE FOR PROFIT USE).mp3", bytes: 2757615, seconds: 128),
        LofiTrack(id: "t11", title: "Car Radio", artist: "Flovry", item: "kalaido-hanging-lanterns_202101", file: "flovry - car radio.mp3", bytes: 3440742, seconds: 162),
        LofiTrack(id: "t12", title: "Take Care", artist: "けｍ SURF", item: "kalaido-hanging-lanterns_202101", file: "けｍ SURF - Take Care.mp3", bytes: 2725864, seconds: 131),
        LofiTrack(id: "t13", title: "Rain", artist: "", item: "kalaido-hanging-lanterns_202101", file: "(FREE) Lo-fi Type Beat - Rain.mp3", bytes: 5098229, seconds: 230),
        LofiTrack(id: "t14", title: "Bread", artist: "Lukrembo", item: "kalaido-hanging-lanterns_202101", file: "(no copyright music) jazz type beat bread royalty free youtube music prod. by lukrembo.mp3", bytes: 3367399, seconds: 160),
        LofiTrack(id: "t15", title: "Chill Jazzy", artist: "KaizanBlu", item: "kalaido-hanging-lanterns_202101", file: "[No Copyright Music] Chill Jazzy Lofi Hip-Hop Beat (Copyright Free) Music By KaizanBlu.mp3", bytes: 3183341, seconds: 148),
        LofiTrack(id: "t16", title: "Tame The Beast", artist: "Lofi Lion", item: "lofi-lion-tame-the-beast", file: "LofiLion-TameTheBeast.mp3", bytes: 6963270, seconds: 174),
        LofiTrack(id: "t17", title: "Days Like These", artist: "The Digitized Maker", item: "soundcloud-557089965", file: "No_Copyright_Music_Chill_Lofi_Hip_Hop_Instrumental_Copyright_Free_Music_-_Days_Like_These-557089965.mp3", bytes: 4441651, seconds: 278),
        LofiTrack(id: "t18", title: "At My Front Door", artist: "DJ Quads", item: "soundcloud-484939842", file: "DJ_Quads_-_At_My_Front_Door_Chill_No_Copyright_Lofi_Hip_Hop_Music-484939842.mp3", bytes: 2475571, seconds: 155),
    ]
}
