require "./registry"
require "../job_store"

module Azu
  class ExceptionPage
    # The "Jobs" signals: the background jobs the failing request enqueued, from `JobStore` (filled by `azu/joobq`).
    # A request that fails after `SomeJob.enqueue` has still enqueued it: the panel says so.
    module JobsPanel
      extend self

      ROWS = 25

      def build(report : Report, store : JobStore = JobStore.instance) : Array(Panel)
        return [] of Panel unless request_id = report.request.id

        jobs = store.for_request(request_id)
        return [] of Panel if jobs.empty?

        failed = jobs.count(&.failed?)
        stats = [
          Stat.new("Enqueued by this request", jobs.size.to_s),
          Stat.new("Failed", failed.to_s, failed.zero? ? Tone::Good : Tone::Bad),
        ]
        rows = jobs.last(ROWS).map { |job| [job.job_class || "", job.queue, job.state, job.id, job.error || ""] }
        note = jobs.size > ROWS ? "The last #{ROWS} of #{jobs.size} jobs." : nil
        hint = Hint.new("This request enqueued #{jobs.size} #{jobs.size == 1 ? "job" : "jobs"} before it failed",
          "They are in the queue and will run although the request did not succeed. Enqueue with " \
          "`Azu::Jobs.enqueue_later` to hold a job until the response is a success.", Tone::Warn)

        [Panel.new("Jobs", "overview", stats, ["Job", "Queue", "State", "Id", "Error"], rows, [hint], note)]
      end
    end

    on_panels { |report| JobsPanel.build(report) }
  end
end
