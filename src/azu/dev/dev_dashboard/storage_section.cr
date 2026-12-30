require "../storage_store"

module Azu
  module Components
    module Dashboard
      # "Storage" tab: the services `azu/storage` knows, what the tables of `azu/storage/cql` hold, and the operations of
      # this process, newest first, from `Dev::StorageStore`. No key, file name or address reaches the dashboard.
      module StorageSection
        STORAGE_ROWS = 100

        abstract def storage : Dev::StorageStore

        private def render_storage : Nil
          services = Instrumentation.storage_services.try(&.call(Azu.current_config))
          unless services
            card "Storage", "storage" do
              empty_state "Storage is not loaded", "Require azu/storage to keep files on disk, S3 or Google Cloud Storage.", "storage"
            end
            return
          end
          render_storage_services(services)
          storage.kept.try { |kept| render_storage_kept(kept) }
          render_storage_tools(storage.tools) unless storage.tools.empty?
          render_storage_operations
        end

        private def render_storage_services(services : Array(Instrumentation::StorageService)) : Nil
          card "Services", "storage", meta: "#{services.size} known" do
            data_table "Storage services", ["Name", "Kind", "Used for"] do
              services.each do |service|
                tr data_filter: "#{service.name} #{service.kind}" do
                  td service.name, class: "azd-mono"
                  td service.kind, class: "azd-mono"
                  td do
                    service.main ? badge(Status::Good, "new files") : text("files kept there before")
                    unless service.durable
                      text " "
                      badge Status::Warn, "lost at restart"
                    end
                  end
                end
              end
            end
          end
        end

        private def render_storage_kept(kept : Instrumentation::StorageKept) : Nil
          card "Kept files", "database", meta: "counted once a minute" do
            facts do
              fact("Files") { text kept.files.to_s }
              fact("Size") { text kept.bytes.humanize_bytes }
              fact("Variants among them") { text kept.variants.to_s }
              fact("Attached to nothing") { text kept.unattached.to_s }
            end
          end
        end

        private def render_storage_tools(tools : Array(Instrumentation::StorageTool)) : Nil
          card "Programs", "terminal", meta: "looked for once a minute" do
            data_table "Programs that read files", ["Needed for", "Program", "Package"] do
              tools.each do |tool|
                tr data_filter: "#{tool.purpose} #{tool.program} #{tool.package}" do
                  td tool.purpose
                  td { tool.program.try { |program| badge(Status::Good, program) } || badge(Status::Warn, "not installed") }
                  td tool.package, class: "azd-mono"
                end
              end
            end
          end
        end

        private def render_storage_operations : Nil
          kept = storage.operations
          card "Operations", "list", meta: kept.empty? ? nil : storage_summary(kept) do
            if kept.empty?
              empty_state "No file was read or written", "Uploads, downloads and deletions of this process appear here.", "storage"
            else
              data_table "Storage operations, newest first", ["Time", "Operation", "Service", "Size", "Outcome", "Duration", "Error"], numbers: ["Size", "Duration"] do
                kept.last(STORAGE_ROWS).reverse_each { |operation| render_storage_row(operation) }
              end
            end
          end
        end

        private def storage_summary(kept : Array(Dev::StorageStore::Operation)) : String
          failed = kept.count(&.error)
          shown = kept.size > STORAGE_ROWS ? "the last #{STORAGE_ROWS} of #{kept.size} operations" : "#{kept.size} operation#{"s" unless kept.size == 1}"
          failed.zero? ? shown : "#{shown}, #{failed} failed"
        end

        private def render_storage_row(operation : Dev::StorageStore::Operation) : Nil
          outcome = operation.error ? "failed" : "done"
          tr data_filter: "#{operation.operation} #{operation.service} #{outcome} #{operation.error}" do
            td operation.at.to_s("%H:%M:%S"), class: "azd-mono", title: operation.at.to_rfc3339
            td operation.operation
            td operation.service, class: "azd-mono"
            td operation.bytes.try(&.humanize_bytes) || "", class: "azd-num"
            td { badge operation.error ? Status::Bad : Status::Good, outcome }
            td Format.ms(operation.duration.total_milliseconds), class: "azd-num"
            td operation.error || "", class: "azd-wrap"
          end
        end
      end
    end
  end
end
