import AppKit

/// What a shelf says when an action is over.
struct ActionSaid {
    var words: String
    var failed = false

    static let failed = ActionSaid(words: "FAILED", failed: true)

    /// How many characters the display of the narrowest shelf shows whole: its 51 columns of dots hold eight
    /// characters of five dots with a gap between.
    static let room = 8

    /// The words for work on several things of which some may have gone wrong.
    static func counted(_ done: String, failures: Int, of count: Int) -> ActionSaid {
        if failures == 0 { return ActionSaid(words: done) }
        let words = "\(failures) FAILED"
        return failures >= count || words.count > room ? .failed : ActionSaid(words: words, failed: true)
    }
}

/// Runs the work of actions off the main thread and keeps each shelf's display telling what is going on.
///
/// Several actions can run on one shelf at once. Each works on the files it was given when it began and, when
/// it is done, changes the shelf on the main thread by looking its items up again: so two of them never see
/// the shelf half changed, and one that finds its items gone simply adds what it made.
@MainActor
enum ActionRunner {
    private static let queue = DispatchQueue(label: "actions", qos: .userInitiated, attributes: .concurrent)
    private static var running: [UUID: [(token: Int, words: String)]] = [:]
    private static var lastToken = 0
    /// Until when a shelf's display is showing how an action ended.
    private static var resultUntil: [UUID: CFTimeInterval] = [:]
    private static let resultSeconds: CFTimeInterval = 1.4

    /// The sound of something gone wrong. A check counts instead of sounding.
    static var beep: () -> Void = { NSSound.beep() }

    static func isBusy(_ shelf: UUID) -> Bool { running[shelf]?.isEmpty == false }

    /// Does `work` in the background while the shelf says `busy`, then `finish` on the main thread, which
    /// changes the shelf and returns what to say. `work` is handed a way to say how far along it is.
    static func run<T>(on controller: ShelfController, saying busy: String, work: @escaping @Sendable (_ say: @escaping @Sendable (String) -> Void) throws -> T, finish: @escaping @MainActor (Result<T, Error>) -> ActionSaid) {
        lastToken += 1
        let token = lastToken
        let shelf = controller.shelfID
        running[shelf, default: []].append((token, busy))
        controller.view.hold(busy)
        let say: @Sendable (String) -> Void = { [weak controller] words in
            DispatchQueue.main.async {
                guard let index = running[shelf]?.firstIndex(where: { $0.token == token }) else { return }
                running[shelf]?[index].words = words
                // Only the action begun last speaks, and not over the word another has just finished with.
                if running[shelf]?.last?.token == token, now() >= resultUntil[shelf] ?? 0 { controller?.view.hold(words) }
            }
        }
        queue.async { [weak controller] in
            let result = Result { try work(say) }
            DispatchQueue.main.async {
                running[shelf]?.removeAll { $0.token == token }
                if running[shelf]?.isEmpty == true { running[shelf] = nil }
                let said = finish(result)
                if said.failed { beep() }
                guard let controller else { return }
                controller.view.hold(nil)
                controller.view.flash(said.words, seconds: resultSeconds)
                guard running[shelf] != nil else {
                    resultUntil[shelf] = nil
                    return
                }
                // Something else is still at work here: once this word has been read, the display goes back to it.
                resultUntil[shelf] = now() + resultSeconds
                DispatchQueue.main.asyncAfter(deadline: .now() + resultSeconds) { [weak controller] in
                    guard let words = running[shelf]?.last?.words, let controller, now() >= resultUntil[shelf] ?? 0 else { return }
                    controller.view.hold(words)
                }
            }
        }
    }
}
