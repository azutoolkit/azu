require "./browse_section"
require "./data_provider"

module Azu
  module Components
    module Dashboard
      # "Database" tab, in two sections: Activity, what the app asked of the database, and Browse (`BrowseSection`), what
      # is in it. Without an active CQL monitor Activity collapses into one explanatory "n/a" card.
      module DatabaseSection
        include BrowseSection

        VIEWS = {"activity" => "Activity", "browse" => "Browse"}

        private abstract def provider : DashboardDataProvider
        # Whether the page is for somebody on another machine, who gets no tool.
        private abstract def remote? : Bool

        # `database.js` shows one section at a time; without it both are there.
        private def render_database : Nil
          return render_database_activity if remote?
          div class: "azd-seg", role: "group", aria_label: "Sections of the Database tab" do
            VIEWS.each do |view, name|
              button name, type: "button", class: "azd-seg-btn", data_action: "database-view", data_view: view, aria_pressed: (view == "activity").to_s
            end
          end
          div id: "azd-database-activity", class: "azd-view", data_database: "activity" { render_database_activity }
          div id: "azd-database-browse", class: "azd-view", data_database: "browse" { render_browse }
        end

        private def render_database_activity : Nil
          db = provider.database_stats
          unless db.active
            card "Database monitoring", "database" do
              empty_state "n/a", "CQL performance monitoring is not active. Require \"azu/cql\" and call Azu::CQL.configure to collect every query through CQL::Telemetry and see queries, slow statements and N+1 patterns here.", "database"
            end
            return
          end

          render_database_kpis(db)
          render_n_plus_one
          render_recent_queries
          render_slow_queries
          render_query_patterns
          render_database_transactions
          render_database_pool
        end

        # Green under 5 ms, yellow under 50 ms, red beyond: the thresholds for a single statement.
        private def query_status(ms : Float64) : Status
          Status.ceiling(ms, 5.0, 50.0)
        end

        # Statements an ORM integration (`azu/cql`) recorded, each tagged with the request that ran it.
        private def render_recent_queries : Nil
          return unless provider.store_backed?
          queries = provider.recent_queries
          card "Recent queries", "logs", meta: "the newest #{DatabaseData::RECENT_QUERIES}, with the request that ran them" do
            if queries.empty?
              empty_state "No queries recorded yet", "Hit an endpoint that talks to the database.", "database"
            else
              flags = queries.map { |query| provider.query_flags(query) }
              flag_list "queries", "Which queries to show", queries.size, query_flag_counts(flags) do
                data_table "Recent queries", ["Time", "SQL", "Rows", "Request", "Call site"], numbers: ["Rows"] do
                  queries.each_with_index { |query, index| render_recent_query(query, flags[index]) }
                end
              end
            end
          end
        end

        QUERY_FLAGS = {"slow" => "Slow", "n1" => "N+1", "failed" => "Failed"}

        private def query_flag_counts(flags : Array(Array(String))) : Hash(String, {String, Int32})
          counts = flags.flatten.tally
          QUERY_FLAGS.map { |flag, name| {flag, {name, counts.fetch(flag, 0)}} }.to_h
        end

        private def render_recent_query(query : QueryMetric, flags : Array(String)) : Nil
          tr data_filter: query.sql, data_flags: flags.join(' ') do
            td { render_query_time(query, flags) }
            td class: "azd-mono azd-wrap azd-sql-cell" do
              text query.sql
              copy_button "SQL", query.sql
              open_in_editor query.sql
              paragraph "params: #{query.params.join(", ")}", class: "azd-muted" if query.params_shown?
              paragraph "tag: #{query.context}", class: "azd-muted" if query.context
              paragraph query.error.to_s, class: "azd-muted" if query.error?
            end
            td query.rows.try(&.to_s) || "-", class: "azd-num"
            td class: "azd-keep" do
              trace_link provider.trace_url(query.request_id), [query.method, query.path].compact.join(" ").presence || "-"
              paragraph query.endpoint.to_s, class: "azd-muted" if query.endpoint
            end
            td query.caller || "-", class: "azd-mono azd-keep"
          end
        end

        private def render_query_time(query : QueryMetric, flags : Array(String)) : Nil
          badge query_status(query.duration_ms), Format.ms(query.duration_ms)
          badge Status::Bad, "Error" if query.error?
          badge Status::Warn, "N+1" if flags.includes?("n1")
          paragraph "waited #{Format.ms(query.pool_wait_ms)} for a connection", class: "azd-muted" if query.pool_wait_ms >= DatabaseData::POOL_WAIT_NOTICE_MS
        end

        private def render_database_transactions : Nil
          return unless provider.store_backed?
          transactions = provider.database_transactions
          card "Transactions", "tracing", meta: "open, committed or rolled back" do
            if transactions.empty?
              empty_state "No transactions yet", "Wrap writes in Azu::CQL.transaction (or schema.transaction) to see them here.", "database"
            else
              data_table "Transactions", ["Transaction", "State", "Queries", "Duration", "Request"], numbers: ["Queries", "Duration"] do
                transactions.each do |transaction|
                  tr data_filter: nil do
                    td "##{transaction.id}#{" (nested)" if transaction.nested}"
                    td do
                      badge transaction_status(transaction.state), transaction.state.tr("_", " ")
                      paragraph transaction.error.to_s, class: "azd-muted" if transaction.error
                    end
                    td transaction.query_count.to_s, class: "azd-num"
                    td transaction.state == "open" ? "running" : Format.ms(transaction.duration_ms), class: "azd-num"
                    td transaction.endpoint || transaction.request_id || "-"
                  end
                end
              end
            end
          end
        end

        private def transaction_status(state : String) : Status
          case state
          when "committed"   then Status::Good
          when "rolled_back" then Status::Bad
          else                    Status::Idle
          end
        end

        private def render_database_pool : Nil
          return unless provider.store_backed?
          card "Connection pool", "database" do
            if pool = provider.database_pool
              usage = pool.usage_percent
              meter usage, Status.ceiling(usage, 60.0, 85.0), "Connections in use"
              facts do
                fact "In use", pool.active.to_s
                fact "Open", pool.open.to_s
                fact "Idle", pool.idle.to_s
                fact "Limit", pool.max > 0 ? pool.max.to_s : "unbounded"
                fact "Pool waits", pool_waits_text
                provider.database_adapter_name.try { |name| fact "Database", name }
                provider.database_connection_source.try { |source| fact "Connections", source }
              end
              paragraph "No connection is open yet; the pool connects on the first query.", class: "azd-muted" if pool.open == 0
            else
              empty_state "No pool information", "Define the schema with Azu::CQL.schema, or attach it with Azu::CQL.attach, to see pool usage.", "database"
            end
          end
        end

        # "none" or how many statements waited for a connection and the longest wait: a pool that is too small.
        private def pool_waits_text : String
          db = provider.database_stats
          return "none" if db.pool_waits == 0
          "#{db.pool_waits} statements, longest #{Format.ms(db.max_pool_wait_ms)}"
        end

        # Puts a statement in the SQL editor, where the reader fills in its values.
        private def open_in_editor(sql : String) : Nil
          return unless provider.sql_playground? && Azu::SQLCheck.new(sql, provider.database_dialect).query?
          icon_button "Open in the SQL editor", "terminal", "sql-open", data_sql: sql
        end

        private def render_database_kpis(db : DatabaseData::DatabaseStats) : Nil
          div class: "azd-grid azd-kpis" do
            kpi "Queries", "database" do
              failed = db.errors > 0 ? ", #{db.errors} failed" : ""
              kpi_value Format.number(db.queries), caption: "#{db.patterns} unique patterns, avg #{Format.ms(db.avg_ms)}#{failed}"
            end
            slow = zero_is_good(db.slow, Status::Warn)
            kpi "Slow queries", "clock", slow, slow.good? ? "Clear" : "Slow" do
              kpi_value db.slow.to_s, caption: "#{db.very_slow} over 500 ms"
            end
            n_plus_one = zero_is_good(db.n_plus_one, Status::Bad)
            kpi "N+1 patterns", "alert", n_plus_one, n_plus_one.good? ? "Clear" : "Detected" do
              kpi_value db.n_plus_one.to_s, caption: "#{db.critical} critical, #{db.high} high"
            end
            health = Status.floor(db.health.to_f, 90.0, 70.0)
            wording = health.pick("Healthy", "Fair", "Poor")
            kpi("Health", "tracing", health, wording) do
              kpi_value db.health.to_s, "/100", caption: "Slowest query #{Format.ms(db.max_ms)}"
            end
          end
        end

        private def render_slow_queries : Nil
          queries = provider.slow_queries
          card "Slow queries", "clock", meta: "slowest first" do
            if queries.empty?
              empty_state "No slow queries", "Every recorded statement finished under the slow-query threshold.", "database"
            else
              ul class: "azd-queries" do
                queries.each { |query| render_slow_query(query) }
              end
            end
          end
        end

        private def render_slow_query(query : DatabaseData::SlowQuery) : Nil
          li data_filter: query.sql do
            div class: "azd-query-meta" do
              badge Status.latency(query.ms), Format.ms(query.ms)
              span "#{query.rows} rows", class: "azd-muted"
              span "waited #{Format.ms(query.pool_wait_ms)} for a connection", class: "azd-muted" if query.pool_wait_ms >= DatabaseData::POOL_WAIT_NOTICE_MS
              time Format.clock(query.at), datetime: query.at.to_rfc3339, class: "azd-muted"
            end
            if query.request || query.caller
              paragraph class: "azd-muted azd-mono" do
                query.request.try { |request| trace_link provider.trace_url(query.request_id), request }
                query.caller.try { |place| text query.request ? " at #{place}" : place }
              end
            end
            paragraph query.error.to_s, class: "azd-muted" if query.error
            code_block query.sql, "SQL"
            open_in_editor query.sql
          end
        end

        private def render_query_patterns : Nil
          patterns = provider.query_patterns
          card "Query patterns", "logs", meta: "most executed first" do
            if patterns.empty?
              empty_state "No query patterns recorded", "Patterns appear as queries run.", "logs"
            else
              data_table "Query patterns", ["Pattern", "Executions", "Average", "Score"], numbers: ["Executions", "Average"] do
                patterns.each do |pattern|
                  tr data_filter: nil do
                    td class: "azd-mono azd-wrap azd-sql-cell" do
                      text pattern.sql
                    end
                    td Format.number(pattern.executions), class: "azd-num"
                    td Format.ms(pattern.avg_ms), class: "azd-num"
                    td { badge Status.floor(pattern.score, 80.0, 60.0), pattern.score.round(0).to_i.to_s }
                  end
                end
              end
            end
          end
        end

        private def render_n_plus_one : Nil
          issues = provider.n_plus_one_issues
          card "N+1 analysis", "alert" do
            if issues.empty?
              empty_state "No N+1 patterns detected", "Repeated per-row queries would be listed here.", "check"
            else
              ul class: "azd-queries" do
                issues.each { |issue| render_n_plus_one_issue(issue) }
              end
            end
          end
        end

        private def render_n_plus_one_issue(issue : DatabaseData::NPlusOneIssue) : Nil
          sql = issue.sql
          li data_filter: issue.message do
            div class: "azd-query-meta" do
              badge n_plus_one_status(issue.severity), issue.severity.capitalize
              if sql
                strong "#{issue.count} times in one request"
                span "seen in #{issue.requests} request#{"s" unless issue.requests == 1}", class: "azd-muted"
                span issue.place, class: "azd-mono azd-muted azd-wrap"
              end
              copy_button "N+1 issue", issue.message unless sql
            end
            sql ? code_block(sql, "SQL") : paragraph(issue.message)
            issue.hint.try { |hint| paragraph hint, class: "azd-hint" }
          end
        end

        private def n_plus_one_status(severity : String) : Status
          case severity
          when "critical" then Status::Bad
          when "high"     then Status::Warn
          else                 Status::Idle
          end
        end
      end
    end
  end
end
