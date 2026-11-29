import Foundation

// Jobs: work outside Decaffeinate (an agent session, a build) that says when it starts and when it is done, with
// `open -g "decaffeinate://start?id=<id>"` and `open -g "decaffeinate://done?id=<id>"`. When the last open job is
// done while Decaffeinate holds a closed Mac awake, the Mac goes to sleep instead of waiting for a cutoff.
// Each caller opens and closes its own job: a done for an id that isn't open, or a URL Decaffeinate doesn't
// understand, changes nothing. So the URLs can only make the Mac sleep sooner, never keep it awake longer, and any
// process may send them. Open jobs live in memory: quitting Decaffeinate forgets them.

let jobURLScheme = "decaffeinate"

// The open jobs after a URL, and whether it closed the last one.
func afterJobURL(_ url: URL, jobs: Set<String>) -> (jobs: Set<String>, lastDone: Bool) {
    guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.scheme?.lowercased() == jobURLScheme,
          let id = c.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return (jobs, false) }
    switch c.host?.lowercased() {
    case "start":
        return (jobs.union([id]), false)
    case "done" where jobs.contains(id):
        let left = jobs.subtracting([id])
        return (left, left.isEmpty)
    default:
        return (jobs, false)
    }
}

func jobsTitle(_ count: Int) -> String { "Sleep when jobs are done: \(count) running" }
