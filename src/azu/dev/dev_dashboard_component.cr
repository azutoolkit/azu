require "html"
require "../component"
require "./performance_metrics"
require "./performance_reporter"
require "./development_tools"
require "../cache"
require "./dev_dashboard/data_provider"
require "../ui/widgets"
require "./dev_dashboard/overview_section"
require "./dev_dashboard/routes_section"
require "./dev_dashboard/catalog_section"
require "./dev_dashboard/box_page"
require "./dev_dashboard/logs_section"
require "./dev_dashboard/errors_section"
require "./dev_dashboard/tracing_section"
require "./dev_dashboard/traces_section"
require "./dev_dashboard/database_section"
require "./dev_dashboard/jobs_section"
require "./dev_dashboard/mail_section"
require "./dev_dashboard/storage_section"
require "./dev_dashboard/mailbox_section"
require "./dev_dashboard/features_section"
require "./dev_dashboard/cache_section"
require "./dev_dashboard/components_section"
require "./dev_dashboard/config_section"
require "./dev_dashboard/cql_section"
require "./dev_dashboard/rest_section"
require "./dev_dashboard/tasks_section"
require "./panel"
require "./remote_view"

module Azu
  module Components
    # The development dashboard: one self-contained HTML document (inline CSS, JS
    # and SVG icons; no CDN, webfont or other external request: Mermaid, the one library, is embedded too) showing live
    # runtime diagnostics for the app it is mounted in.
    #
    # ## Component breakdown
    #
    # * Header and quick filter: `render_header` and `render_filter`; `.azd-top`, `applyFilters` in the script
    # * Sidebar and tabs: `render_nav` and `render_panels`; `.azd-nav`, ARIA tablist driven by `selectTab`
    # * Command palette: `render_palette`, a native modal `<dialog>`; `.azd-palette`, `openPalette`
    # * Requests and the trace drawer: `TracesSection`, `render_drawer`; `.azd-drawer`, `openTrace`
    # * Lists narrowed by a flag: `Widgets#flag_list`; `[data-flag-list]`, `setFlag`
    # * Theme and toast: the header theme button and the `#azd-toast` live region; `light-dark()` tokens, `setTheme`, `toast`
    # * KPI and metric cards: `Widgets#kpi` and `Widgets#card`; `.azd-kpi`, `.azd-card`, `.azd-spark`
    # * Log viewer and request inspector: `LogsSection`, one `<details>` drawer per entry; level toggles, `.azd-log`
    # * Route tree: `RoutesSection#render_route_tree`; `.azd-tree`, colour-coded `.azd-verb` chips
    # * Middleware graph: `RoutesSection#render_pipeline`; a Mermaid flowchart (request down, response back up; `drawCharts` in the script, Mermaid served at `<path>/mermaid.js`) over the `.azd-pipeline` list it replaces
    # * Catalog: `CatalogSection`; the architecture map (`map.js`) and the tables (`erd.js`) are diagrams on one canvas (`canvas.js`), each with a list under it
    # * Database: `DatabaseSection` (Activity) and `BrowseSection` (rows and the SQL editor, run by `database.js`)
    # * Tracing, Cache, Components, Config: one `*Section` module each
    #
    # Files, in `dev_dashboard/` unless named otherwise:
    # * `dashboard_snapshot.cr`, next to this one (`Dev::DashboardSnapshot`): every number shown, memoized per render
    # * `*_section.cr`: one mixin per tab, rendering through the Markup DSL
    # * `widgets.cr`, `status.cr`, `format.cr`, `dashboard.css`, `theme_boot.js`, `icons.svg`, in `src/azu/ui/`: building blocks,
    #   vocabulary and looks, shared with the exception page
    # * `dashboard.js`, `editor.js`, `database.js`, `cql.js`, `rest.js`, `workflow.js`, `canvas.js`,
    #   `erd.js`, `map.js`: scripts embedded at compile time
    #
    # ## State handling
    #
    # The server renders every tab up front, so the data needs no script (without it
    # a `<noscript>` rule simply stacks all panels). `dashboard.js` keeps one `state` object (active tab,
    # filter text, verb and level toggles, auto-refresh) and a soft refresh swaps
    # only the `[data-live]` regions, so a refresh never loses the open tab or filters. Inside those, a node with
    # `data-keep` (and an id) is carried over as it is: the forms and results of the Tools tabs.
    # Theme and sidebar choices persist in localStorage (guarded, so blocked storage
    # simply means defaults).
    #
    # ## Styling
    #
    # All CSS lives under the `.azd` body class using custom-property design tokens
    # (colours via `light-dark()`, so one declaration serves both themes), keeping it
    # from leaking into any host page.
    #
    # ## Security
    #
    # Request data is attacker-controlled. Every dynamic value goes through the
    # Markup DSL (`HTML.escape`d as text or attribute); `raw` only carries static
    # assets and numeric SVG data, and the script reads the DOM with `textContent`.
    class DevDashboardComponent
      include Component
      include Dashboard::Widgets
      include Dashboard::OverviewSection
      include Dashboard::RoutesSection
      include Dashboard::CatalogSection
      include Dashboard::LogsSection
      include Dashboard::ErrorsSection
      include Dashboard::TracingSection
      include Dashboard::TracesSection
      include Dashboard::DatabaseSection
      include Dashboard::JobsSection
      include Dashboard::MailSection
      include Dashboard::StorageSection
      include Dashboard::MailboxSection
      include Dashboard::FeaturesSection
      include Dashboard::CacheSection
      include Dashboard::ComponentsSection
      include Dashboard::ConfigSection
      include Dashboard::CQLSection
      include Dashboard::RestSection
      include Dashboard::TasksSection

      alias Status = Dashboard::Status

      # One navigation entry; `group` titles the sidebar section it appears under.
      record Tab, id : String, label : String, icon : String, group : String, summary : String

      TABS = [
        Tab.new("overview", "Overview", "overview", "Monitor", "Health, traffic and runtime at a glance"),
        Tab.new("requests", "Requests", "logs", "Monitor", "What each request and job did: open one for its queries, cache reads, mail and calls over time"),
        Tab.new("logs", "Logs", "list", "Monitor", "Requests, cache operations and component events as they happen"),
        Tab.new("errors", "Errors", "alert", "Monitor", "Every server error since boot, grouped by where it was raised; open one for its exception page"),
        Tab.new("routes", "Routes", "routes", "Application", "Every registered endpoint, and the middleware a request goes through"),
        Tab.new("catalog", "Catalog", "map", "Application", "What the app is made of: a map whose boxes open, and its tables, jobs and mailers"),
        Tab.new("components", "Components", "components", "Application", "Live component lifecycle"),
        Tab.new("mail", "Mail", "mail", "Application", "The deliveries azu/mail attempted (mailer, transport and outcome, never the message) and the previews of the app's mailers"),
        Tab.new("mailbox", "Mailbox", "inbox", "Application", "The mail others send to the app: how far each one got and which mailbox took it (never an address or a subject)"),
        Tab.new("storage", "Storage", "storage", "Application", "Where azu/storage keeps files, how many there are, and each upload, download and deletion (never a name or an address)"),
        Tab.new("features", "Features", "flag", "Application", "The feature flags and what decides each one right now"),
        Tab.new("tracing", "Tracing", "tracing", "Performance", "Where request time goes: latency, the slowest requests and endpoints, and your own spans"),
        Tab.new("database", "Database", "database", "Performance", "Query statistics, slow statements and N+1 patterns; the rows of each table and an SQL editor"),
        Tab.new("jobs", "Jobs", "clock", "Performance", "The background jobs this process enqueued or ran, and the request behind each"),
        Tab.new("cache", "Cache", "cache", "Performance", "Hit rate, operation mix and recent operations"),
        Tab.new("cql", "CQL Runner", "code", "Tools", "Run CQL against the development database; changes are rolled back unless you commit them"),
        Tab.new("rest", "REST Client", "send", "Tools", "Call this app's routes through its real handler chain"),
        Tab.new("tasks", "Task Runner", "play", "Tools", "The tasks of the app, from src/tasks"),
        Tab.new("config", "Config", "config", "System", "The secrets and settings of the app, and what it runs with"),
      ]

      STYLES     = {{ read_file("#{__DIR__}/../ui/dashboard.css") }}
      SCRIPT     = {{ read_file("#{__DIR__}/dev_dashboard/dashboard.js") }}
      EDITOR     = {{ read_file("#{__DIR__}/dev_dashboard/editor.js") }}
      DATABASE   = {{ read_file("#{__DIR__}/dev_dashboard/database.js") }}
      RUNNER     = {{ read_file("#{__DIR__}/dev_dashboard/cql.js") }}
      REST       = {{ read_file("#{__DIR__}/dev_dashboard/rest.js") }}
      WORKFLOW   = {{ read_file("#{__DIR__}/dev_dashboard/workflow.js") }}
      CANVAS     = {{ read_file("#{__DIR__}/dev_dashboard/canvas.js") }}
      ERD        = {{ read_file("#{__DIR__}/dev_dashboard/erd.js") }}
      MAP        = {{ read_file("#{__DIR__}/dev_dashboard/map.js") }}
      THEME_BOOT = {{ read_file("#{__DIR__}/../ui/theme_boot.js") }}
      ICONS      = {{ read_file("#{__DIR__}/../ui/icons.svg") }}

      getter metrics : PerformanceMetrics
      getter log : ::Log
      getter start_time : Time
      # Where the dashboard is mounted, for links to its own routes (a kept error's page).
      getter path : String
      getter errors : ErrorStore
      getter jobs : JobStore
      getter mail : Dev::MailStore
      getter storage : Dev::StorageStore
      getter mailbox : Dev::MailboxStore
      # Set when the page is for somebody on another machine (`azu/dev/remote`).
      getter remote : Dev::RemoteView?

      private def remote? : Bool
        !@remote.nil?
      end

      # Whether the page has the tools that change *kind*: always on the developer's machine, and elsewhere in edit mode.
      private def edits?(kind : String) : Bool
        (view = @remote) ? view.edits?(kind) : true
      end

      private getter provider : DashboardDataProvider

      # The tabs of `TABS` and of `Azu::Dev.panel`, each of those after the last one of its group.
      private getter tabs : Array(Tab) do
        own = (view = @remote) ? TABS.select { |tab| view.shows?(tab.id) } : TABS.dup
        panels.each_with_object(own) do |panel, all|
          tab = Tab.new(panel.id, panel.label, panel.icon, panel.group, panel.summary)
          all.insert((all.rindex { |other| other.group == tab.group } || all.size - 1) + 1, tab)
        end
      end

      @panels = {} of String => Dev::Panel

      # What an added panel shows is unknown here, so another machine sees the ones that were declared for it.
      private def panels : Array(Dev::Panels::Definition)
        all = Dev::Panels.instance.definitions
        remote? ? all.select(&.remote) : all
      end

      # The added panel by its tab id, built once per page.
      private def added_panel(id : String) : Dev::Panel?
        @panels[id]? || panels.find { |panel| panel.id == id }.try { |panel| @panels[id] = panel.build }
      end

      # `start_time` should be when the app booted (the handler passes its own), so
      # uptime is meaningful even though a component is built per request.
      def initialize(metrics : PerformanceMetrics? = nil, @log : ::Log = Azu.current_config.log, @start_time : Time = Time.utc,
                     @path : String = Handler::DevDashboard::DEFAULT_PATH, @errors : ErrorStore = ErrorStore.instance,
                     @jobs : JobStore = JobStore.instance, @mail : Dev::MailStore = Dev::MailStore.instance,
                     @storage : Dev::StorageStore = Dev::StorageStore.instance,
                     @mailbox : Dev::MailboxStore = Dev::MailboxStore.instance, @remote : Dev::RemoteView? = nil)
        @metrics = metrics || Azu.current_config.performance_monitor.try(&.metrics) || PerformanceMetrics.new
        @provider = DashboardDataProvider.new(@metrics, @start_time, @log, @errors, @path)
      end

      # The dashboard is a whole document, so it skips Component#render's
      # `<div data-spark-view>` wrapper (which also pushed the doctype out of first
      # position and put the page in quirks mode).
      def render : String
        content
        to_s
      ensure
        @view = IO::Memory.new
      end

      def content : Nil
        raw "<!DOCTYPE html>"
        html lang: "en" do
          head do
            meta charset: "utf-8"
            meta name: "viewport", content: "width=device-width, initial-scale=1"
            meta name: "color-scheme", content: "dark light"
            title "Azu Development Dashboard"
            link rel: "icon", href: "data:,"
            style { raw STYLES }
            noscript { style { raw ".azd .azd-panel { display: block; }" } }
          end
          body class: "azd" do
            script { raw THEME_BOOT }
            raw ICONS
            a "Skip to content", href: "#azd-main", class: "azd-skip"
            div class: "azd-shell" do
              render_sidebar
              div class: "azd-content" do
                render_header
                render_main
              end
            end
            render_palette
            render_drawer
            render_box_drawer
            unless remote?
              render_setting_dialog
              render_flag_dialog
            end
            render_change_dialog if @remote.try(&.edit.present?)
            div id: "azd-toast", class: "azd-toast", role: "status", aria_live: "polite"
            div id: "azd-announce", class: "azd-sr", role: "status", aria_live: "polite"
            script { raw EDITOR }
            script { raw DATABASE }
            unless remote?
              script { raw RUNNER }
              script { raw REST }
            end
            script { raw WORKFLOW }
            script { raw CANVAS }
            script { raw ERD }
            script { raw MAP }
            script { raw SCRIPT }
          end
        end
      end

      private def render_header : Nil
        header class: "azd-top" do
          h1 "Azu Development Dashboard", class: "azd-sr"
          button type: "button", class: "azd-icon-btn azd-side-toggle", data_action: "sidebar", title: "Collapse sidebar ([)", aria_label: "Collapse sidebar",
            aria_expanded: "true", aria_controls: "azd-nav", aria_keyshortcuts: "[" do
            icon "sidebar"
          end
          render_filter
          span Azu.current_config.env.to_s.downcase, class: "azd-chip azd-env"
          render_actions
        end
      end

      private def render_filter : Nil
        div class: "azd-filter" do
          icon "search"
          label "Filter this view", for: "azd-filter", class: "azd-sr"
          input id: "azd-filter", type: "search", placeholder: "Filter this page", autocomplete: "off", spellcheck: "false"
          kbd "/"
        end
      end

      private def render_actions : Nil
        div class: "azd-actions" do
          button type: "button", class: "azd-btn", data_action: "palette", aria_haspopup: "dialog", aria_keyshortcuts: "Control+K Meta+K" do
            icon "search"
            span "Search", class: "azd-btn-label"
            kbd "Ctrl K", class: "azd-mod"
          end
          button type: "button", class: "azd-btn", data_action: "auto", aria_pressed: "true", title: "Toggle live auto-refresh" do
            span class: "azd-live-dot"
            span "Live", id: "azd-updated"
            span class: "azd-btn-label", id: "azd-age"
          end
          icon_button "Refresh now", "refresh", "refresh"
          icon_button "Clear recorded metrics", "trash", "clear" unless remote?
          button type: "button", class: "azd-icon-btn", data_action: "theme", aria_label: "Switch theme" do
            icon "sun", "azd-sun"
            icon "moon", "azd-moon"
          end
        end
      end

      private def render_sidebar : Nil
        div class: "azd-side" do
          a href: "#overview", class: "azd-brand", data_action: "tab", data_tab: "overview", aria_label: "Azu Dev" do
            icon "gem"
            span "Azu", class: "azd-side-label"
            span "Dev", class: "azd-brand-tag azd-side-label"
          end
          render_nav
        end
      end

      private def render_nav : Nil
        nav id: "azd-nav", class: "azd-nav", aria_label: "Dashboard sections" do
          div class: "azd-tablist", role: "tablist", aria_orientation: "vertical" do
            previous_group = nil
            tabs.each_with_index do |tab, index|
              span tab.group, class: "azd-nav-group", aria_hidden: "true" unless tab.group == previous_group
              previous_group = tab.group
              render_tab(tab, index.zero?)
            end
          end
        end
      end

      private def render_tab(tab : Tab, selected : Bool) : Nil
        button type: "button", role: "tab", id: "tab-#{tab.id}", class: "azd-tab", data_action: "tab", data_tab: tab.id,
          aria_controls: "panel-#{tab.id}", aria_selected: selected.to_s, tabindex: selected ? "0" : "-1" do
          icon tab.icon
          span tab.label, class: "azd-tab-label"
          render_tab_count(tab)
        end
      end

      # Small count next to a tab label; always rendered (hidden when empty) so a
      # live refresh can fill it in.
      private def render_tab_count(tab : Tab) : Nil
        count, status = case tab.id
                        when "routes"   then {provider.routes.size, Status::Idle}
                        when "logs"     then {provider.recent_errors.size, Status::Bad}
                        when "errors"   then {errors.size, Status::Bad}
                        when "database" then {provider.database_stats.slow, Status::Warn}
                        when "jobs"     then {jobs.jobs.count(&.failed?), Status::Bad}
                        when "mail"     then {mail.failed, Status::Bad}
                        when "storage"  then {storage.failed, Status::Bad}
                        when "mailbox"  then {mailbox.failed, Status::Bad}
                        else                 {panel_count(tab.id), Status::Idle}
                        end
        span count.zero? ? "" : count.to_s, id: "count-#{tab.id}", class: "azd-count #{status.css}", data_live: nil
      end

      private def render_main : Nil
        main id: "azd-main", class: "azd-main", tabindex: "-1" do
          render_exposure_banner
          div id: "azd-panels", data_live: nil do
            render_panels
          end
        end
      end

      # `Handler::DevDashboard` serves in development only; a program that renders the component itself in production or staging shows a warning.
      private def render_exposure_banner : Nil
        @remote.try { |view| return render_remote_banner(view) }
        env = Azu.current_config.env
        return unless env.production? || env.staging?

        div class: "azd-banner", role: "alert" do
          icon "alert"
          text "This dashboard is exposed in #{env.to_s.downcase}. It reveals process internals: remove Azu::Handler::DevDashboard from the handler list or restrict access to it."
        end
      end

      private def render_remote_banner(view : Dev::RemoteView) : Nil
        div id: "azd-remote", class: "azd-banner azd-remote#{" is-edit" if view.edit.present?}", data_live: nil do
          icon "alert"
          strong view.environment.upcase
          span "#{view.app}, instance #{view.instance}"
          if view.edit.empty?
            span "Read-only for #{view.person}"
          else
            strong "EDIT MODE"
            span "#{view.person} may ask for changes of #{view.edit.join(", ")}. Each one waits for an answer in the terminal"
          end
          span "Ends in #{view.minutes_left} min, at #{view.ends_at.to_utc.to_s("%H:%M")} UTC"
        end
      end

      # How a change that was asked for goes: dashboard.js fills it in. Nothing in it can answer the question.
      private def render_change_dialog : Nil
        dialog id: "azd-change", class: "azd-dialog", aria_labelledby: "azd-change-title" do
          h2 "Change", id: "azd-change-title"
          div id: "azd-change-state", aria_live: "polite"
          div class: "azd-dialog-actions" do
            button "Close", type: "button", class: "azd-btn", data_action: "dialog-close"
          end
        end
      end

      private def render_panels : Nil
        tabs.each_with_index do |tab, index|
          section id: "panel-#{tab.id}", class: "azd-panel#{" is-active" if index.zero?}", role: "tabpanel", aria_labelledby: "tab-#{tab.id}" do
            header class: "azd-panel-head" do
              h2 tab.label
              paragraph tab.summary
            end
            render_tab_content(tab.id)
          end
        end
      end

      private def render_tab_content(id : String) : Nil
        case id
        when "overview"   then render_overview
        when "requests"   then render_traces
        when "logs"       then render_logs
        when "errors"     then render_errors
        when "routes"     then render_routes
        when "catalog"    then render_catalog
        when "components" then render_components
        when "config"     then render_config
        else                   render_module_tab(id)
        end
      end

      # The tabs of the opt-in modules in the "Application" group.
      private def render_module_tab(id : String) : Nil
        case id
        when "mail"     then render_mail
        when "storage"  then render_storage
        when "mailbox"  then render_mailbox
        when "features" then render_features
        else                 render_performance_tab(id)
        end
      end

      # The tabs of the "Performance" group.
      private def render_performance_tab(id : String) : Nil
        case id
        when "tracing"  then render_tracing
        when "database" then render_database
        when "jobs"     then render_jobs
        when "cache"    then render_cache
        else                 render_tool_tab(id)
        end
      end

      # The tabs of the "Tools" group.
      private def render_tool_tab(id : String) : Nil
        case id
        when "cql"   then render_cql
        when "rest"  then render_rest
        when "tasks" then render_tasks
        else              render_added_panel(id)
        end
      end

      private def panel_count(id : String) : Int32
        added_panel(id).try(&.count) || 0
      rescue
        0
      end

      # A panel that fails shows why, and leaves the rest of the dashboard alone.
      private def render_added_panel(id : String) : Nil
        return unless panel = added_panel(id)
        raw panel.render
      rescue ex
        log.error(exception: ex) { "The dashboard panel #{id} failed" }
        empty_state "This panel failed", "#{ex.class}: #{ex.message}", "alert"
      end

      # The trace of one request or job, beside the list it was opened from: dashboard.js puts the content of the trace's
      # page in it. A native modal <dialog>, like the palette.
      private def render_drawer : Nil
        dialog id: "azd-drawer", class: "azd-drawer", aria_label: "Trace" do
          header class: "azd-drawer-head" do
            a "Open as a page", href: "#requests", id: "azd-drawer-page", class: "azd-link"
            icon_button "Close", "close", "drawer-close"
          end
          div id: "azd-drawer-body", class: "azd-drawer-body azd-trace-page", tabindex: "-1"
        end
      end

      # Everything about one box of the architecture map (`BoxPage`), beside the map, which stays in use: not a modal.
      private def render_box_drawer : Nil
        aside id: "azd-box", class: "azd-box", aria_label: "The selected box", hidden: nil do
          header class: "azd-drawer-head" do
            div class: "azd-box-steps" do
              icon_button "Previous box", "chevron", "box-back", disabled: true
              icon_button "Next box", "chevron", "box-forward", disabled: true
            end
            a "Open as a page", href: "#catalog", id: "azd-box-page", class: "azd-link"
            icon_button "Close", "close", "box-close"
          end
          div id: "azd-box-body", class: "azd-drawer-body azd-box-page", tabindex: "-1"
        end
      end

      # Ctrl/Cmd+K palette. A native modal <dialog> supplies the focus trap, Esc to
      # close and an inert page behind it; the combobox/listbox roles are wired up
      # by dashboard.js, which fills the list from the page's own routes, logs and tabs.
      private def render_palette : Nil
        dialog id: "azd-palette", class: "azd-palette", aria_label: "Command palette" do
          div class: "azd-palette-box" do
            div class: "azd-palette-input" do
              icon "search"
              input id: "azd-palette-input", type: "text", role: "combobox", aria_expanded: "true", aria_controls: "azd-palette-list",
                aria_autocomplete: "list", aria_label: "Search routes, logs and tabs", placeholder: "Search routes, logs and tabs",
                autocomplete: "off", spellcheck: "false"
              kbd "Esc"
            end
            ul id: "azd-palette-list", class: "azd-palette-list", role: "listbox", aria_label: "Results"
            paragraph "Up and Down to move, Enter to open, Esc to close", class: "azd-palette-hint"
          end
        end
      end
    end
  end
end
