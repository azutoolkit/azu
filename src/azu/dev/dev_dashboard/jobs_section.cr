require "../../job_store"

module Azu
  module Components
    module Dashboard
      # "Jobs" tab: the background jobs this process enqueued or ran, newest first, from `JobStore` (filled by
      # `azu/joobq`). The store is per process: a job that a separate worker runs stays "enqueued" here.
      module JobsSection
        JOB_ROWS = 100

        abstract def jobs : JobStore

        private def render_jobs : Nil
          kept = jobs.jobs
          card "Background jobs", "clock", meta: kept.empty? ? nil : jobs_summary(kept) do
            if kept.empty?
              empty_state "No background jobs recorded",
                "Jobs this process enqueues or runs appear here once the app requires azu/joobq and calls Azu::Jobs.install.", "clock"
            else
              data_table "Background jobs, newest first", ["Job", "Queue", "State", "Request", "Duration", "Error"] do
                kept.last(JOB_ROWS).reverse_each { |job| render_job_row(job) }
              end
            end
          end
        end

        # Counts over every kept job (as the count next to the tab), and how many of them the table shows.
        private def jobs_summary(kept : Array(JobMetric)) : String
          states = kept.tally_by(&.state).map { |state, count| "#{count} #{state}" }.join(", ")
          shown = kept.size > JOB_ROWS ? "the last #{JOB_ROWS} of #{kept.size} jobs" : "#{kept.size} job#{"s" unless kept.size == 1}"
          "#{shown}: #{states}"
        end

        private def render_job_row(job : JobMetric) : Nil
          tr data_filter: "#{job.job_class} #{job.queue} #{job.state} #{job.request_id} #{job.id} #{job.error}" do
            td job.job_class || "n/a", class: "azd-mono", title: job.id
            td job.queue, class: "azd-mono"
            td { badge job_status(job), job.state }
            td { span job.request_id || "n/a", class: "azd-mono azd-trunc" }
            td job.duration_ms.try { |elapsed| Format.ms(elapsed) } || "n/a", class: "azd-num"
            if error = job.error
              td error, class: "azd-wrap", title: error
            else
              td "", class: "azd-wrap"
            end
          end
        end

        private def job_status(job : JobMetric) : Status
          case job.state
          when "completed"      then Status::Good
          when "failed", "dead" then Status::Bad
          when "retrying"       then Status::Warn
          else                       Status::Idle
          end
        end
      end
    end
  end
end
