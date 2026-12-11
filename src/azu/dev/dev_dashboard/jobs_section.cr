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
          recent = jobs.jobs
          card "Background jobs", "clock", meta: recent.empty? ? nil : jobs_summary(recent) do
            if recent.empty?
              empty_state "No background jobs recorded",
                "Jobs this process enqueues or runs appear here once the app requires azu/joobq and calls Azu::Jobs.install.", "clock"
            else
              data_table "Background jobs, newest first", ["Job", "Queue", "State", "Request", "Time", "Error"] do
                recent.last(JOB_ROWS).reverse_each { |job| render_job_row(job) }
              end
            end
          end
        end

        private def jobs_summary(recent : Array(JobMetric)) : String
          states = recent.tally_by(&.state).map { |state, count| "#{count} #{state}" }.join(", ")
          "#{recent.size} job#{"s" unless recent.size == 1}: #{states}"
        end

        private def render_job_row(job : JobMetric) : Nil
          tr data_filter: "#{job.job_class} #{job.queue} #{job.state} #{job.request_id} #{job.error}" do
            td job.job_class || "n/a", class: "azd-mono", title: job.id
            td job.queue, class: "azd-mono"
            td { badge job_status(job), job.state }
            td job.request_id || "n/a", class: "azd-mono azd-trunc"
            td job.duration_ms.try { |elapsed| Format.ms(elapsed) } || "n/a", class: "azd-num"
            td job.error || "", class: "azd-wrap", title: job.error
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
