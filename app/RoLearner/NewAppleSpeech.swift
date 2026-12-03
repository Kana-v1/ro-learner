import Foundation
import Speech

/// Whether Apple's iOS 26 recognisers can transcribe Romanian on this phone.
/// SpeechTranscriber is Apple's newer, more accurate on-device model; no
/// published list says whether it covers Romanian, and the phone's own list
/// is the only sure answer. DictationTranscriber is the older dictation model
/// under a new interface. Shown on the Whisper test screen and logged.
enum NewAppleSpeech {
    static func check() async -> String {
        guard #available(iOS 26.0, *) else { return "Apple's new recognisers need iOS 26." }
        let speech = await SpeechTranscriber.supportedLocales.map(\.identifier).sorted()
        let dictation = await DictationTranscriber.supportedLocales.map(\.identifier).sorted()
        Log.write("SpeechTranscriber locales (\(speech.count)): \(speech.joined(separator: " "))", "speech")
        Log.write("DictationTranscriber locales (\(dictation.count)): \(dictation.joined(separator: " "))", "speech")
        let romanian = { (ids: [String]) in ids.contains { $0.hasPrefix("ro") } }
        return "Apple's new recogniser (SpeechTranscriber): Romanian "
            + (romanian(speech) ? "supported" : "not supported") + " (\(speech.count) languages). "
            + "Dictation model (DictationTranscriber): Romanian "
            + (romanian(dictation) ? "supported" : "not supported") + " (\(dictation.count) languages)."
    }
}
