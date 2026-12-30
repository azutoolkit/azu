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
              shown = kept.last(JOB_ROWS)
              states = shown.tally_by(&.state).to_h { |state, count| {state, {state.capitalize, count}} }
              flag_list "jobs", "Which jobs to show", shown.size, states do
                data_table "Background jobs, newest first", ["Job", "State", "Queue", "Request", "Duration", "Error"], numbers: ["Duration"] do
                  shown.reverse_each { |job| render_job_row(job) }
                end
              end
            end
          end
        end

        private def jobs_summary(kept : Array(JobMetric)) : String
          kept.size > JOB_ROWS ? "the last #{JOB_ROWS} of #{kept.size} jobs" : "#{kept.size} job#{"s" unless kept.size == 1}"
        end

        private def render_job_row(job : JobMetric) : Nil
          tr data_filter: "#{job.job_class} #{job.queue} #{job.state} #{job.request_id} #{job.id} #{job.error}", data_flags: job.state do
            td job.job_class || "n/a", class: "azd-mono", title: job.id
            td { badge job_status(job), job.state }
            td job.queue, class: "azd-mono"
            td { present(job.request_id) { |request| span request, class: "azd-mono azd-trunc" } }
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
