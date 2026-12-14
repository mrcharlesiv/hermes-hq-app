// [first-run] The new words of the first run ("Hermes arrives"), from the approved mock
// (build/first-run/spec/prototype.src.html, S[0]…S[4]). Today's `OnboardingCopy` strings are left exactly as they are:
// with the switch off the app reads only those. Tests: Tests/Onboarding/FirstRunArrivalTests.swift.

import Foundation

extension OnboardingCopy {
    nonisolated enum Arrival {
        // MARK: Hello

        static let brand = "HQ"
        /// The heading is today's two lines (`Welcome.headingLine1`/`2`).
        static let helloLead = String(localized: "Ask from anywhere. Get a ping the moment it’s done.")
        static let trust = String(localized: "It stays on your computer. Only you get in.")

        // MARK: Where

        static let whereEyebrow = String(localized: "Step 1 of 3")
        /// The heading is today's (`Start.heading`).
        static let whereLead = String(localized: "HQ connects to the Hermes you already use.")
        static let computerTitle = String(localized: "On my computer")
        static let computerText = String(localized: "A Mac, Linux, Windows or a server.")
        /// The Hermes Cloud row is today's words (`Cloud.title`, `Cloud.text`).
        static let noneTitle = String(localized: "I don’t have one yet")
        static let noneText = String(localized: "See the two ways to get one.")
        static let cloudflare = String(localized: "Behind Cloudflare Access?")

        // MARK: The note

        static let noteEyebrow = String(localized: "Step 2 of 3")
        static let noteHeading = String(localized: "Send your Hermes this note.")
        static let noteLead = String(localized: "Send it wherever you already chat with it. Hermes sets up its own computer.")
        static let noteTo = String(localized: "To my Hermes")
        static let readAll = String(localized: "Read it all")
        static let send = String(localized: "Send to My Hermes")
        static let copy = String(localized: "Copy It Instead")
        static let sentHeading = String(localized: "Sent. Hermes is on it.")
        static let sentLead = String(localized: "You can leave. The link brings you right back.")
        static var next: [(title: String, text: String)] {
            [(String(localized: "Hermes sets itself up"), String(localized: "About five minutes. Nothing for you to do.")),
             (String(localized: "It sends you a link"), String(localized: "In the same chat you sent the note to.")),
             (String(localized: "\(DeviceWord.Tap) the link"), String(localized: "It opens HQ, ready to sign in."))]
        }
        /// Today's two ways on from the note (`LetHermes.haveAddress`, `LetHermes.myself`).
        static let haveAddress = OnboardingCopy.LetHermes.haveAddress
        static let myself = OnboardingCopy.LetHermes.myself
        static let wholeNote = String(localized: "The Note")
        static let done = String(localized: "Done")

        /// The start of the note, as the card shows it: its first sentence up to " and sign in" (or the whole first
        /// line), in curly quotes, trailing off.
        static func excerpt(_ note: String) -> String {
            let line = note.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? note
            var cut = line.range(of: " and sign in").map { String(line[..<$0.lowerBound]) } ?? line
            while let last = cut.last, last == "." || last == "," || last == " " { cut.removeLast() }
            return "“" + cut + "…”"
        }

        // MARK: Found

        static let foundEyebrow = String(localized: "Step 3 of 3")
        static let foundHeading = String(localized: "Found your Hermes.")
        static let foundLead = String(localized: "Sign in, so only you can get in.")
        static let reachable = String(localized: "Reachable")
        /// Today's Nous button words (SignInView's).
        static let signInNous = String(localized: "Sign in with Nous")
        static let usePassword = String(localized: "Use a Password Instead")
        static let signingIn = String(localized: "Signing in…")

        // MARK: Hermes is here

        static let hereHeading = String(localized: "Hermes is here.")
        static let hereLead = String(localized: "The same one that runs on your computer. Now it goes where you go.")
        /// Only when the list of bots is in, with the real count: never a guess.
        static func others(_ count: Int) -> String {
            count == 1
                ? String(localized: "and 1 more agent came with it")
                : String(localized: "and \(count) more agents came with it")
        }
        static let sayHello = String(localized: "Say Hello")

        // MARK: First words (in the arriving bot's own chat)

        /// For the person's own Hermes, sent with no bubble once the chat has opened: it writes the first message
        /// itself. Text for an agent: straight apostrophes, as the setup message's.
        static var greetingPrompt: String {
            "I've just connected you to Hermes HQ, the \(device) app for Hermes, for the first time, and I'm looking at this chat on my \(device) right now. "
                + "Say hello in one or two short sentences, in your own voice, and use my name if you know it. "
                + "Tell me I can ask you anything from here and that you'll let me know when it's done. "
                + "Don't use any tools, don't list what you can do, and don't mention this message."
        }
        static let pingTitle = String(localized: "Get a Ping When It’s Done")
        static var pingBody: String { String(localized: "HQ can tell you the moment Hermes finishes or needs you. \(DeviceWord.system) asks next.") }
        static let pingOn = String(localized: "Turn On")
        static let pingsOn = String(localized: "Pings are on.")
        /// Each goes out as a typed message would.
        static let starters = [String(localized: "What can you do for me?"), String(localized: "What are you working on?"), String(localized: "Show me around")]

        // MARK: Shared

        static let back = String(localized: "Back")
        static let globeLabel = String(localized: "A globe that turns to where you are")
        static let faceHint = String(localized: "Double-tap to say hi.")
    }
}
