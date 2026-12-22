import SwiftUI

/// Credits and license notices for the word lists, models, emoji and themes bundled with the app.
struct DataCreditsView: View {
    var body: some View {
        List {
            Section("Vocabulary") {
                note("Adapted from Hermit Dave’s FrequencyWords, based on OpenSubtitles 2018. We filtered fragments, restored contractions and added device vocabulary. The adapted list uses the same license.")
                link("FrequencyWords", "https://github.com/hermitdave/FrequencyWords")
                link("OpenSubtitles 2018", "https://opus.nlpl.eu/legacy/OpenSubtitles-v2018.php")
                link("License (CC BY-SA 4.0)", "https://creativecommons.org/licenses/by-sa/4.0/")
            }
            Section("Suggestions and corrections") {
                note("The models include word and phrase frequencies from Google Books Ngram data. We filtered, combined and rescaled the counts.")
                link("Google Books Ngram Frequency lists", "https://github.com/orgtre/google-books-ngram-frequency")
                link("Google Books Ngram data", "https://storage.googleapis.com/books/ngrams/books/datasetsv3.html")
                link("License (CC BY 3.0)", "https://creativecommons.org/licenses/by/3.0/")
                note("Word pairs also come from SymSpell’s English bigram dictionary, derived from Google Books Ngram data and SCOWL.\nCopyright (c) 2018 Wolf Garbe. MIT License, below.")
                link("SymSpell", "https://github.com/wolfgarbe/SymSpell")
                link("SCOWL", "http://wordlist.aspell.net/")
                note("Conversation frequencies were computed from Topical-Chat.\nCopyright Amazon.com, Inc. or its affiliates.")
                link("Topical-Chat", "https://github.com/alexa/Topical-Chat")
                link("License (CDLA-Sharing 1.0)", "https://cdla.dev/sharing-1-0/")
            }
            Section("Swipe typing") {
                note("The gesture model was trained on FUTO’s swipe recordings.\nCopyright (c) 2025 FUTO. MIT License, below.")
                link("FUTO swipe dataset", "https://huggingface.co/datasets/futo-org/swipe.futo.org")
            }
            Section("Emoji") {
                note("Emoji names and keywords come from Unicode Emoji and CLDR.\nCopyright © 1991-2026 Unicode, Inc.")
                link("License (Unicode License v3)", "https://www.unicode.org/license.txt")
            }
            Section("Color themes") {
                note("Popular palettes come from iTerm2-Color-Schemes. Each theme belongs to its author.\nCopyright (c) 2011 to Present Mark Badolato. MIT License, below.")
                link("iTerm2-Color-Schemes", "https://github.com/mbadolato/iTerm2-Color-Schemes")
            }
            Section("MIT License") {
                note(Self.mitLicense).textSelection(.enabled)
            }
        }
        .navigationTitle("Data and Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote)
    }

    private func link(_ title: String, _ address: String) -> some View {
        Link(title, destination: URL(string: address)!)
    }

    private static let mitLicense = """
        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """
}
