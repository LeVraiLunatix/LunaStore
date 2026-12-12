import Foundation

struct Approval: Identifiable {
    let candidate: Candidate
    let bridge: Bridge?
    let job: Job
    var local: LocalPlan? = nil

    func discard() async {
        local?.clear()
        await bridge?.discard(job)
    }
    var id: String { job.id }

    func pending(previous: Managed?) -> Pending {
        let audit = candidate.audit
        return Pending(job: job, name: audit.name, bundle: audit.bundle, version: audit.version,
                       build: audit.build, fileName: candidate.file.lastPathComponent,
                       origin: candidate.listing?.origin ?? (candidate.digest == previous?.digest ? previous?.origin : nil),
                       icon: candidate.listing?.icon ?? (candidate.digest == previous?.digest ? previous?.icon : nil))
    }
}
