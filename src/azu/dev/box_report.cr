require "../job_store"
require "./catalog_map"
require "./error_store"
require "./llm_store"
require "./mail_store"
require "./performance_metrics"
require "./source"
require "./storage_store"
require "./trace"

module Azu
  module Dev
    # Everything this process knows about one box of the architecture map: what needs attention, how it did, what a change
    # to it reaches, and what it is made of. It records nothing itself: it reads the catalog, the traces and the stores that
    # the dashboard's tabs show, and no database is asked. The map's drawer shows it (`Components::BoxPage`), and
    # `<path>/catalog/box.json` answers it as JSON.
    class BoxReport
      include JSON::Serializable

      enum Level
        Bad
        Warn
        Info
      end

      # Something to look at. `link` leads to the evidence, from the dashboard's path: `errors/<id>`, `traces/<id>`.
      record Finding, level : Level, text : String, link : String? = nil do
        include JSON::Serializable
      end

      # Another box this one uses, or is used by; `through` is the box between them when it is not joined directly.
      record Link, name : String, seen : Bool, note : String? = nil, through : String? = nil do
        include JSON::Serializable
      end

      # How often something ran, and how it went. Times are milliseconds. The percentiles are nil below `ENOUGH` calls.
      # `refused` counts the answers from 400 to 499.
      record Numbers, calls : Int32, failed : Int32, refused : Int32, p50 : Float64?, p95 : Float64?, p99 : Float64?, slowest : Float64? do
        include JSON::Serializable

        def self.of(times : Array(Float64), failed : Int32, refused : Int32 = 0, calls : Int32 = times.size) : Numbers
          sorted = times.sort
          at = ->(share : Float64) { sorted[(share * sorted.size).ceil.to_i - 1] if sorted.size >= ENOUGH }
          new(calls, failed, refused, at.call(0.5), at.call(0.95), at.call(0.99), sorted.last?)
        end

        def failure_rate : Float64
          calls.zero? ? 0.0 : failed * 100.0 / calls
        end
      end

      ENOUGH = 20

      # One route of a service.
      record Route, endpoint : Catalog::Endpoint, source : String?, numbers : Numbers?, uses : Array(String)? do
        include JSON::Serializable

        # The link that opens the handler in the editor `AZU_EDITOR` names.
        @[JSON::Field(ignore: true)]
        getter editor_url : String?

        def initialize(@endpoint, @source, @numbers, @uses, @editor_url = nil)
        end
      end

      # The same operation, however often it ran: a statement without its values, or a call to a host.
      record Operation, text : String, count : Int32, total : Float64, slowest : Float64, failed : Int32, writes : Bool, callers : Array(String) do
        include JSON::Serializable
      end

      # What failed, as the Errors tab groups it.
      record Failure, exception : String, message : String, location : String?, count : Int32, last_seen : Time, link : String? do
        include JSON::Serializable
      end

      # A key of another table that refers to this one.
      record Referrer, table : String, columns : Array(String), references : Array(String) do
        include JSON::Serializable
      end

      getter v : Int32 = 1
      # `services/Orders`
      getter box : String
      getter section : String
      getter name : String
      # False when the app was only seen using it.
      getter? declared : Bool
      getter findings = [] of Finding
      # What `numbers` counts, in words; nil for a box that has none, such as a schedule.
      getter counted : String?
      getter numbers : Numbers?
      # What its catalog entry says, and what was counted besides: the queue of a job, the tokens of a model.
      getter facts = {} of String => String
      getter used_by = [] of Link
      # What uses it through something else.
      getter reaches = [] of Link
      getter uses = [] of Link
      getter routes = [] of Route
      getter table : DatabaseAdapter::Table?
      getter referrers = [] of Referrer
      getter models = [] of DatabaseAdapter::Model
      # The costliest first.
      getter operations = [] of Operation
      # The operations beside those in `operations`.
      getter more_operations : Int32 = 0
      getter previews = [] of String
      getter failures = [] of Failure
      # The newest traces, and then the slowest of the others.
      @[JSON::Field(converter: JSON::ArrayConverter(Azu::Dev::BoxReport::Summary))]
      getter traces = [] of Trace

      # :nodoc: A trace in one line, without its operations.
      module Summary
        def self.to_json(trace : Trace, json : JSON::Builder) : Nil
          trace.summary.to_json(json)
        end
      end

      MAX_OPERATIONS =  12
      MAX_REACH      = 100
      NEWEST         =   6
      SLOWEST        =   4
      SLOW_MS        = TraceStore::SLOW_MS

      # Where the numbers come from.
      record Stores,
        metrics : PerformanceMetrics,
        seen : Seen = Seen.instance,
        traces : TraceStore = TraceStore.instance,
        queries : QueryStore = QueryStore.instance,
        errors : ErrorStore = ErrorStore.instance,
        jobs : JobStore = JobStore.instance,
        mail : MailStore = MailStore.instance,
        llm : LLMStore = LLMStore.instance,
        storage : StorageStore = StorageStore.instance

      @[JSON::Field(ignore: true)]
      @stores : Stores
      @[JSON::Field(ignore: true)]
      @catalog : Catalog
      # The kept traces of what uses this box, newest first.
      @[JSON::Field(ignore: true)]
      @related = [] of Trace

      # The report of the box *box* (`tables/orders`), nil when the map has none of that name.
      def self.find(box : String, stores : Stores, config : Configuration = Azu.current_config) : BoxReport?
        section, _, name = box.partition('/')
        catalog = Catalog.new(config, stores.queries.adapter)
        map = CatalogMap.new(catalog, stores.seen, Int32::MAX)
        return unless map.boxes.any?(&.node.==({section, name}))
        new({section, name}, catalog, map, stores, config)
      end

      def initialize(node : Seen::Node, @catalog : Catalog, map : CatalogMap, @stores : Stores, config : Configuration)
        @section, @name = node
        @box = "#{@section}/#{@name}"
        @declared = declared_box?
        entry = @catalog.sections[@section]?.try(&.find(&.name.==(@name)))
        entry.try { |found| @facts.merge!(found.facts.reject { |_, value| value.empty? }) }
        join(node, map)
        @related = related_traces
        describe(config)
        newest = @related.first(NEWEST)
        @traces = newest + (@related - newest).sort_by { |trace| -(trace.duration || 0.0) }.first(SLOWEST)
        @findings.sort_by!(&.level.value)
      end

      private def describe(config : Configuration) : Nil
        case @section
        when "services"     then describe_service(config)
        when "tables"       then describe_table
        when "jobs", "runs" then describe_jobs
        when "mailers"      then describe_mailer
        when "hosts"        then describe_host
        when "models"       then describe_model
        when "stores"       then describe_store
        end
      end

      # As a person or an agent reads it, for a design document or a prompt.
      def to_markdown : String
        String.build do |io|
          io << "# " << @name << " (" << @section.rchop('s') << ")\n"
          @facts.each { |fact, value| io << "- " << fact << ": " << value << '\n' }
          numbers.try { |found| markdown_numbers(io, found) }
          markdown_list(io, "Needs attention", @findings.map { |finding| "#{finding.level.to_s.downcase}: #{finding.text}" })
          markdown_list(io, "Used by", @used_by.map { |link| markdown_link(link) })
          markdown_list(io, "A change also reaches", @reaches.map { |link| markdown_link(link) })
          markdown_list(io, "Uses", @uses.map { |link| markdown_link(link) })
          markdown_list(io, "Endpoints", @routes.map { |route| "`#{route.endpoint.id}` #{route.endpoint.access}, #{route.source || route.endpoint.handler}" })
          markdown_list(io, "Columns", @table.try(&.columns.map { |column| "`#{column.name}` #{column.type}#{"?" if column.null}" }) || [] of String)
          markdown_list(io, "Operations", @operations.map { |one| "`#{one.text}` #{one.count} times, #{one.total.round(1)} ms in all" })
        end
      end

      private def markdown_numbers(io : IO, found : Numbers) : Nil
        io << "- " << @counted << ": " << found.calls << " calls, " << found.failed << " failed"
        found.p95.try { |time| io << ", p95 " << time.round(1) << " ms" }
        io << '\n'
      end

      private def markdown_list(io : IO, title : String, lines : Array(String)) : Nil
        return if lines.empty?
        io << "\n## " << title << '\n'
        lines.each { |line| io << "- " << line << '\n' }
      end

      private def markdown_link(link : Link) : String
        about = [link.seen ? "seen" : "declared", link.note, link.through.try { |box| "through #{box}" }].compact.join(", ")
        "#{link.name} (#{about})"
      end

      private def declared_box? : Bool
        case @section
        when "services" then true
        when "tables"   then !!@catalog.tables.try(&.any?(&.name.==(@name)))
        else                 !!@catalog.sections[@section]?.try(&.any?(&.name.==(@name)))
        end
      end

      private def find(level : Level, text : String, link : String? = nil) : Nil
        @findings << Finding.new(level, text, link)
      end

      # ---------- what it is joined to ----------

      private def join(node : Seen::Node, map : CatalogMap) : Nil
        name = ->(one : Seen::Node) { "#{one[0]}/#{one[1]}" }
        lines = map.lines.reject { |line| line.from == line.to }
        @uses = links(lines.select(&.from.==(node)), &.to)
        @used_by = links(lines.select(&.to.==(node)), &.from)

        users = lines.group_by(&.to)
        known = Set{node}
        known.concat(users[node]?.try(&.map(&.from)) || [] of Seen::Node)
        waiting = known.to_a - [node]
        while (box = waiting.shift?) && @reaches.size < MAX_REACH
          users[box]?.try &.each do |line|
            next unless known.add?(line.from)
            @reaches << Link.new(name.call(line.from), line.seen, line.note, name.call(box))
            waiting << line.from
          end
        end
      end

      # A box joined both ways, by a foreign key and by what was seen, is one link; what is declared says more.
      private def links(lines : Array(CatalogMap::Line), & : CatalogMap::Line -> Seen::Node) : Array(Link)
        lines.group_by { |line| yield line }.map do |(section, name), all|
          line = all.find { |one| !one.seen } || all.first
          Link.new("#{section}/#{name}", line.seen, all.compact_map(&.note).uniq!.join("; ").presence)
        end.sort_by!(&.name)
      end

      private def related_traces : Array(Trace)
        node = {@section, @name}
        handlers = @section == "services" ? members.map(&.handler) : [] of String
        @stores.traces.traces.select do |trace|
          trace.touched.includes?(node) || (trace.kind.job? ? of_box?(trace.endpoint, trace.path) : handlers.includes?(trace.endpoint))
        end
      end

      # A step of a run is a job too, in the queue "runs" and named `<run>/<step>`.
      private def of_box?(job : String?, queue : String) : Bool
        return job == @name if @section == "jobs" && queue != "runs"
        @section == "runs" && queue == "runs" && job.try(&.rpartition('/')[0]) == @name
      end

      private def spans(source : Trace::Source) : Array(Trace::Span)
        @related.flat_map(&.spans).select(&.source.==(source))
      end

      # ---------- services ----------

      private def members : Array(Catalog::Endpoint)
        (@catalog.endpoints + @catalog.channels).select(&.service.==(@name))
      end

      private def describe_service(config : Configuration) : Nil
        sources = {} of String => {String, Int32}
        config.router.leaf_routes.each { |(_, route, _)| route.target.source.try { |source| sources[route.target.handler_name] = source } }
        used = @stores.seen.lines
        requests = @stores.metrics.recent_requests(Int32::MAX)
        all = [] of PerformanceMetrics::RequestMetric
        @routes = members.map do |endpoint|
          mine = requests.select { |request| served?(endpoint, request.endpoint, request.method, request.path) }
          all.concat(mine)
          numbers = request_numbers(mine) if endpoint.method != "WS" && @stores.metrics.enabled
          check_route(endpoint, numbers, config)
          frame = sources[endpoint.handler]?.try { |(file, line)| frame(file, line) }
          uses = used[{"endpoints", endpoint.handler}]?.try(&.map { |(section, name)| "#{section}/#{name}" }.sort!)
          Route.new(endpoint, frame.try(&.location), numbers, uses, frame.try(&.editor_url))
        end
        @counted = "Requests"
        @numbers = request_numbers(all) if @stores.metrics.enabled
        add_errors
        statements = @stores.queries.queries(limit: QueryStore::MAX_QUERIES).select { |query| ours?(query.endpoint, query.method, query.path) }
        add_statements(statements)
        database_time
        find_repeated { |alert| ours?(alert.endpoint, nil, alert.path) }
      end

      private def request_numbers(requests : Array(PerformanceMetrics::RequestMetric)) : Numbers
        Numbers.of(requests.map(&.processing_time), requests.count(&.status_code.>=(500)), requests.count { |request| 400 <= request.status_code < 500 })
      end

      private def database_time : Nil
        times = @related.compact_map(&.totals.find(&.[0].sql?).try(&.[2]))
        return if @related.empty?
        @facts["database time per request"] = "#{(times.sum / @related.size).round(2)} ms, over #{@related.size} traces"
      end

      # Whether *endpoint* served a request that the stores know by the last part of its handler's name and by its path.
      private def served?(endpoint : Catalog::Endpoint, name : String?, method : String?, path : String?) : Bool
        return false unless name && {endpoint.handler, endpoint.handler.rpartition("::")[2], endpoint.path}.includes?(name)
        return false if method && endpoint.method != "WS" && method != endpoint.method && !(method == "HEAD" && endpoint.method == "GET")
        path.nil? || BoxReport.matches?(endpoint.path, path)
      end

      private def ours?(name : String?, method : String?, path : String?) : Bool
        members.any? { |endpoint| served?(endpoint, name, method, path) }
      end

      # Whether the route *pattern* (`/orders/:id`) is one *path* could have taken.
      def self.matches?(pattern : String, path : String) : Bool
        wanted = pattern.split('/', remove_empty: true)
        given = path.partition('?')[0].split('/', remove_empty: true)
        wanted.each_with_index do |segment, index|
          return true if segment.starts_with?('*')
          return false unless part = given[index]?
          return false unless segment.starts_with?(':') || segment == part
        end
        wanted.size == given.size
      end

      private def frame(file : String, line : Int32) : ExceptionPage::Frame
        ExceptionPage::Frame.parse("#{file}:#{line}:1 in 'call'")
      end

      private def check_route(endpoint : Catalog::Endpoint, numbers : Numbers?, config : Configuration) : Nil
        writes = !%w[GET HEAD OPTIONS WS].includes?(endpoint.method)
        if endpoint.access == "none declared" && config.auth.enabled?
          find(writes ? Level::Warn : Level::Info, "#{endpoint.id} declares no access rule")
        elsif endpoint.access == "public" && writes
          find Level::Info, "Anyone may call #{endpoint.id}: it is public and it writes"
        end
        return unless numbers
        if numbers.failed > 0
          find Level::Bad, "#{numbers.failed} of #{numbers.calls} requests to #{endpoint.id} failed with a 5xx", trace_link(endpoint, &.failed?)
        end
        find_slow endpoint.id, numbers, trace_link(endpoint, &.slow?)
      end

      private def find_slow(what : String, numbers : Numbers, link : String? = nil) : Nil
        if (time = numbers.p95) && time >= SLOW_MS
          find Level::Warn, "#{what} is slow: p95 is #{time.round.to_i} ms", link
        elsif numbers.p95.nil? && (time = numbers.slowest) && time >= SLOW_MS
          find Level::Warn, "#{what} took #{time.round.to_i} ms at its slowest", link
        end
      end

      private def trace_link(endpoint : Catalog::Endpoint, & : Trace -> Bool) : String?
        @related.find { |trace| trace.endpoint == endpoint.handler && trace.method == endpoint.method && yield(trace) }.try { |trace| "traces/#{trace.id}" }
      end

      private def add_errors : Nil
        @failures = @stores.errors.groups.compact_map do |group|
          method, _, path = group.request_line.partition(' ')
          next unless ours?(group.route, method, path)
          Failure.new(group.exception_class, group.message, group.location, group.count, group.last_seen, group.latest_id.try { |id| "errors/#{id}" })
        end
      end

      # ---------- statements and tables ----------

      private def find_repeated(& : NPlusOneAlert -> Bool) : Nil
        alerts = @stores.queries.n_plus_one(Azu.current_config.database.n_plus_one_threshold).select { |alert| yield alert }
        alerts.uniq(&.normalized_sql).first(5).each do |alert|
          trace = alert.request_id.try { |id| @related.find(&.request_id.==(id)) }
          text = "N+1: #{alert.normalized_sql[0, 160]} ran #{alert.count} times in one request to #{alert.endpoint || alert.path}"
          find Level::Warn, [text, alert.suggestion].compact.join(". "), trace.try { |found| "traces/#{found.id}" }
        end
      end

      private def add_statements(queries : Array(QueryMetric)) : Nil
        operations = queries.group_by(&.normalized_sql).map do |text, all|
          Operation.new(text, all.size, all.sum(&.duration_ms), all.max_of(&.duration_ms), all.count(&.error?), !all.first.select?, all.compact_map(&.caller).uniq!.first(3))
        end
        keep operations
        limit = Azu.current_config.database.slow_query_ms
        slow = operations.count(&.slowest.>=(limit))
        find Level::Warn, "#{slow} statement#{"s" unless slow == 1} took longer than #{limit.round.to_i} ms", "#database" if slow > 0
        failed = operations.sum(&.failed)
        find Level::Bad, "#{failed} statement#{"s" unless failed == 1} failed", "#database" if failed > 0
      end

      private def keep(operations : Array(Operation)) : Nil
        @operations = operations.sort_by { |one| -one.total }.first(MAX_OPERATIONS)
        @more_operations = operations.size - @operations.size
      end

      private def describe_table : Nil
        tables = @catalog.tables
        @table = tables.try(&.find(&.name.==(@name)))
        adapter = @stores.queries.adapter
        @models = adapter.try(&.models).try(&.select(&.table.==(@name))) || [] of DatabaseAdapter::Model
        tables.try &.each do |other|
          other.references.each { |key| @referrers << Referrer.new(other.name, key.columns, key.references) if key.table == @name }
        end
        named = {} of String => Bool
        queries = @stores.queries.queries(limit: QueryStore::MAX_QUERIES).select do |query|
          named.put_if_absent(query.normalized_sql) { QueryAnalysis.tables(query.normalized_sql).includes?(@name) }
        end
        @counted = "Statements"
        @numbers = Numbers.of(queries.map(&.duration_ms), queries.count(&.error?))
        reads = queries.count(&.select?)
        @facts["reads and writes"] = "#{reads} read, #{queries.size - reads} write" unless queries.empty?
        add_statements(queries)
        find_repeated(&.table.==(@name))
        if table = @table
          check_table(table, tables || [] of DatabaseAdapter::Table)
        elsif tables
          find Level::Warn, "The app uses this table, and its schema does not declare it"
        end
      end

      private def check_table(table : DatabaseAdapter::Table, tables : Array(DatabaseAdapter::Table)) : Nil
        find Level::Warn, "It has no primary key" if table.columns.none?(&.primary)
        table.references.each do |key|
          columns = key.columns.join(", ")
          find Level::Bad, "#{columns} refers to #{key.table}, which the schema does not declare" if tables.none?(&.name.==(key.table))
          next if indexed?(table, key.columns)
          find Level::Warn, "No declared index starts with #{columns}: a join on it, or deleting a row of #{key.table}, reads the whole table"
        end
      end

      # MySQL makes an index for each foreign key itself.
      private def indexed?(table : DatabaseAdapter::Table, columns : Array(String)) : Bool
        return true if @stores.queries.adapter.try(&.adapter_name).try(&.downcase.includes?("mysql"))
        return true if columns.size == 1 && table.columns.any? { |column| column.unique && column.name == columns.first }
        primary = table.columns.select(&.primary).map(&.name)
        (table.indexes.map(&.columns) << primary).any? { |index| index.first(columns.size).to_set == columns.to_set }
      end

      # ---------- the others ----------

      private def describe_jobs : Nil
        jobs = @stores.jobs.jobs.select { |job| of_box?(job.job_class, job.queue) }
        failed = jobs.select(&.failed?)
        @counted = @section == "runs" ? "Steps" : "Jobs"
        @numbers = numbers = Numbers.of(jobs.compact_map(&.duration_ms), failed.size, calls: jobs.size)
        jobs.tally_by(&.state).each { |state, count| @facts[state] = count.to_s }
        failed.group_by { |job| {job.job_class, job.error} }.each do |(name, error), all|
          find Level::Bad, "#{name} failed #{all.size} time#{"s" unless all.size == 1}: #{error || "no error was given"}", @related.find(&.failed?).try { |trace| "traces/#{trace.id}" }
        end
        find_slow "It", numbers, @related.find(&.slow?).try { |trace| "traces/#{trace.id}" }
        waiting = jobs.count(&.state.==("enqueued"))
        find Level::Info, "#{waiting} wait, or run in another process, which this one does not hear of" if waiting > 0
        keep_spans
      end

      # The statements a job sent, from its traces.
      private def keep_spans : Nil
        keep(spans(:sql).group_by { |span| span.statement || span.name }.map do |text, all|
          operation text, all, writes: !all.first.pattern
        end)
      end

      private def operation(text : String, all : Array(Trace::Span), failed : Int32 = all.count(&.error), writes : Bool = false) : Operation
        Operation.new(text, all.size, all.sum(&.duration), all.max_of(&.duration), failed, writes, all.compact_map(&.caller).uniq!.first(3))
      end

      private def describe_mailer : Nil
        mails = @stores.mail.deliveries.select(&.event.origin.==(@name))
        failed = mails.reject(&.delivered?)
        @counted = "Mails"
        @numbers = Numbers.of(mails.map(&.event.duration.total_milliseconds), failed.size)
        @facts["through"] = mails.map(&.event.transport).uniq!.join(", ") unless mails.empty?
        unless failed.empty?
          find Level::Bad, "#{failed.size} of #{mails.size} mails failed: #{failed.compact_map(&.event.error).uniq!.join(", ")}", "#mail"
        end
        @previews = (Instrumentation.mail_previews.try(&.call) || [] of Instrumentation::MailPreview).map(&.name).select(&.starts_with?("#{@name}#"))
      end

      private def describe_host : Nil
        calls = spans(:http).select { |span| to_host?(span.name) }
        broken = ->(span : Trace::Span) { !span.error.nil? || !!span.detail.try(&.starts_with?("answered 5")) }
        failed = calls.count(&broken)
        @counted = "Calls, in the kept traces"
        @numbers = numbers = Numbers.of(calls.map(&.duration), failed, calls.count { |span| !!span.detail.try(&.starts_with?("answered 4")) })
        if failed > 0
          trace = @related.find(&.spans.any? { |span| span.source.http? && to_host?(span.name) && broken.call(span) })
          find Level::Bad, "#{failed} of #{calls.size} calls failed", trace.try { |found| "traces/#{found.id}" }
        end
        find_slow "It", numbers
        keep calls.group_by(&.name).map { |text, all| operation text, all, all.count(&broken), writes: !text.starts_with?("GET ") }
      end

      private def to_host?(call : String) : Bool
        call.partition(' ')[2].partition('/')[0] == @name
      end

      private def describe_model : Nil
        calls = @stores.llm.calls.map(&.event).select(&.model.==(@name))
        failed = calls.select(&.error)
        @counted = "Calls"
        @numbers = numbers = Numbers.of(calls.map(&.duration.total_milliseconds), failed.size)
        unless calls.empty?
          @facts["tokens in"] = calls.sum { |call| call.tokens_in || 0_i64 }.to_s
          @facts["tokens out"] = calls.sum { |call| call.tokens_out || 0_i64 }.to_s
          calls.tally_by(&.outcome).each { |outcome, count| @facts[outcome] = count.to_s }
          @facts["different prompts"] = calls.uniq(&.prompt_sha256).size.to_s
        end
        find Level::Bad, "#{failed.size} of #{calls.size} calls failed: #{failed.compact_map(&.error).uniq!.join(", ")}" unless failed.empty?
        find_slow "It", numbers
      end

      private def describe_store : Nil
        if kind = @name.rchop?(" cache")
          describe_cache @stores.metrics.recent_caches(Int32::MAX).select(&.store_type.==(kind))
        elsif service = @name.rchop?(" files")
          events = @stores.storage.operations.select(&.service.==(service))
          @counted = "Operations on files"
          @numbers = Numbers.of(events.map(&.duration.total_milliseconds), events.count(&.error))
          events.tally_by(&.operation).each { |operation, count| @facts[operation] = count.to_s }
        else
          commands = spans(:redis)
          @counted = "Commands, in the kept traces"
          @numbers = Numbers.of(commands.map(&.duration), commands.count(&.error))
          keep commands.group_by(&.name).map { |text, all| operation text, all }
        end
        failed = @numbers.try(&.failed) || 0
        find Level::Bad, "#{failed} operation#{"s" unless failed == 1} failed" if failed > 0
      end

      private def describe_cache(operations : Array(PerformanceMetrics::CacheMetric)) : Nil
        @counted = "Operations"
        @numbers = Numbers.of(operations.map(&.processing_time), operations.count(&.error))
        reads = operations.reject(&.hit.nil?)
        @facts["hit rate"] = "#{(reads.count(&.hit?) * 100.0 / reads.size).round(1)}% of #{reads.size} reads" unless reads.empty?
        operations.tally_by(&.operation).each { |operation, count| @facts[operation] = count.to_s }
      end
    end
  end
end
