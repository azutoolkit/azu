# Files removed and copied by jobs: `require "azu/storage/joobq"` after `azu/storage/cql` and `azu/joobq`, and before the
# models that say `dependent: :purge_later`.
#
#   JoobQ.configure do
#     queue Azu::CONFIG.storage.purge_queue, 2, Azu::Storage::PurgeJob
#     queue Azu::CONFIG.storage.mirror_queue, 2, Azu::Storage::MirrorJob # with a `Service::Mirror`
#     queue Azu::CONFIG.storage.analyze_queue, 1, Azu::Storage::AnalyzeJob # with `Blob#analyze_later`
#     scheduler { every 1.day, Azu::Storage::SweepJob }
#   end
require "./cql"
require "./analysis"
require "../joobq/joobq"

module Azu
  module Storage
    class Configuration
      # The queues of `PurgeJob`, `MirrorJob` and `AnalyzeJob`: one runs one kind of job.
      property purge_queue : String = "storage_purge"
      property mirror_queue : String = "storage_mirror"
      property analyze_queue : String = "storage_analyze"
    end

    # Deletes a blob nothing is attached to, and its file. It has the file's key, so that a try after the row is gone still
    # finds the file: what the service refuses is tried again by JoobQ.
    struct PurgeJob
      include ::JoobQ::Job
      include ::Azu::Jobs::Traced

      getter blob_id : Int64
      getter key : String
      getter service_name : String

      def initialize(@blob_id : Int64, @key : String, @service_name : String, queue : String = Storage.config.purge_queue)
        @queue = queue
      end

      def perform
        blob = Blob.find?(blob_id)
        return if blob && !blob.forget
        Storage.config[service_name].delete(key)
      end
    end

    # Brings the mirrors of one file up to date (`Service::Mirror#sync`).
    struct MirrorJob
      include ::JoobQ::Job
      include ::Azu::Jobs::Traced

      getter key : String
      getter content_type : String?
      getter service_name : String

      def initialize(@key : String, @content_type : String?, @service_name : String, queue : String = Storage.config.mirror_queue)
        @queue = queue
      end

      def perform
        mirror = Storage.config[service_name].as?(Service::Mirror)
        raise ServiceError.new("The #{service_name} service is no mirror") unless mirror
        mirror.sync(key, content_type)
      end
    end

    # Does what `Blob#analyze` does. JoobQ tries again when the machine was busy, or the service did not answer.
    struct AnalyzeJob
      include ::JoobQ::Job
      include ::Azu::Jobs::Traced

      getter blob_id : Int64

      def initialize(@blob_id : Int64, queue : String = Storage.config.analyze_queue)
        @queue = queue
      end

      def perform
        blob = Blob.find?(blob_id)
        blob.analyze if blob && !blob.analyzed?
      rescue NotFound # deleted meanwhile
      end
    end

    # Purges the blobs nothing was ever attached to, or that a lost job left: an upload whose form was never sent. Runs in
    # the scheduler, and gives each blob to a `PurgeJob`.
    struct SweepJob
      include ::JoobQ::Job

      # Younger ones may still be attached.
      getter older_than_hours : Int32

      def initialize(@older_than_hours : Int32 = 48)
      end

      def perform
        count = 0
        Blob.each_unattached(older_than_hours.hours) { |blob| count += 1 if blob.purge_later }
        Log.info { "#{count} unattached files are being deleted" } if count > 0
      end
    end

    class Blob
      # Has a job do what `purge` does, once the transaction around this commits. Without the queue's Redis the blob stays
      # for `SweepJob`, and the answer is false; inside a transaction it is always true.
      def purge_later : Bool
        job = PurgeJob.new(id!, key, service_name)
        queued = true
        self.class.schema.on_commit { queued = Storage.enqueue(job) }
        queued
      end

      # Has a job do what `analyze` does, once the transaction around this commits. False when it could not be queued.
      def analyze_later : Bool
        job = AnalyzeJob.new(id!)
        queued = true
        self.class.schema.on_commit { queued = Storage.enqueue(job) }
        queued
      end

      # :nodoc:
      def purge_after_detaching : Nil
        purge_later
      end
    end

    abstract class Attached
      # Detaches the files at once, and has a job delete them unless another record has them too.
      def purge_later : Nil
        remove(files, Dependent::PurgeLater)
      end
    end

    abstract class Service
      class Mirror
        # Has a `MirrorJob` make each copy from now on, so that an upload waits for the primary only. The worker needs the
        # same mirror under the same name in its `config.storage`.
        def sync_later : self
          @later = ->(key : String, content_type : String?) do
            sync(key, content_type) unless Storage.enqueue(MirrorJob.new(key, content_type, name))
            nil
          end
          self
        end
      end
    end

    # :nodoc:
    # Answers false when the job could not be queued: what the job is for has a second way to happen.
    def self.enqueue(job : ::JoobQ::Job) : Bool
      ::JoobQ.enqueue(job)
      true
    rescue ex
      Log.error { "A #{job.class.name} could not be queued: #{ex.class.name}" }
      false
    end
  end
end
