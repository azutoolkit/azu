require "../instrumentation"

module Azu
  module Jobs
    # What the development dashboard's catalog says about JoobQ: the job classes this process has queues for, and the
    # schedules it declares. Read from the configuration; Redis is not asked.
    module Catalog
      alias Entry = Instrumentation::CatalogEntry

      def self.jobs(config : ::JoobQ::Configure = ::JoobQ.config) : Array(Entry)
        config.queues.values.group_by(&.job_type.as(String)).map do |name, queues|
          Entry.new(name, {"queue" => queues.map(&.name.as(String)).join(", "), "workers" => queues.sum(0, &.total_workers.as(Int32)).to_s})
        end
      end

      def self.schedules(config : ::JoobQ::Configure = ::JoobQ.config) : Array(Entry)
        entries = [] of Entry
        config.schedulers.each do |scheduler|
          scheduler.recurring_scheduler.jobs.each_value { |job| entries << every(job.interval, job.job) }
          # A cron block is code, so which job it enqueues is not known.
          scheduler.cron_scheduler.jobs.each_value { |job| entries << cron(job.pattern, job.timezone.name) }
        end
        config.scheduler_configs.each do |group|
          group[:recurring_jobs].each { |job| entries << every(job[:interval], job[:job]) }
          group[:cron_jobs].each { |job| entries << cron(job[:pattern], group[:timezone], job[:job]) }
        end
        entries.uniq(&.name)
      end

      private def self.every(interval : Time::Span, job : String) : Entry
        Entry.new("#{job} every #{interval}", {"every" => interval.to_s}, [{"jobs", job}])
      end

      private def self.cron(pattern : String, zone : String, job : String? = nil) : Entry
        facts = {"cron" => pattern, "time zone" => zone}
        facts["job"] = "chosen by its block" unless job
        Entry.new([job, "cron #{pattern}"].compact.join(' '), facts, job ? [{"jobs", job}] : [] of {String, String})
      end
    end
  end

  Instrumentation.catalog("jobs") { Jobs::Catalog.jobs }
  Instrumentation.catalog("schedules") { Jobs::Catalog.schedules }
end
