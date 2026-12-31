require "./status"

module Azu
  module Components
    module Dashboard
      # Reusable building blocks shared by every section.
      #
      # Mixed into DevDashboardComponent, so each method renders through the
      # Markup DSL: every dynamic text and attribute value is HTML-escaped there.
      # `raw` is reserved for static markup and numeric SVG coordinates.
      #
      # Wrappers that take a block capture it (`&block : ->` and `block.call`)
      # because Crystal cannot `yield` from inside the DSL's own captured block.
      module Widgets
        VERBS = %w[GET POST PUT PATCH DELETE]

        # Markup has no `p` (Kernel#p is taken) and its `para` emits a non-standard
        # <para> element, so paragraphs go through `tag`.
        private def paragraph(content : String, **attrs) : Nil
          tag("p", **attrs) { text content }
        end

        private def paragraph(**attrs, &block : ->) : Nil
          tag("p", **attrs) { block.call }
        end

        # Inline SVG referencing a symbol from the page's icon sprite.
        private def icon(name : String, classes : String = "") : Nil
          raw %(<svg class="azd-icon #{::HTML.escape(classes)}" aria-hidden="true" focusable="false"><use href="#i-#{::HTML.escape(name)}"/></svg>)
        end

        # Card with a titled header; `meta` is a muted note on its right, and `tools` draws the buttons after it.
        private def card(title : String, icon_name : String, meta : String? = nil, tools : Proc(Nil)? = nil, &block : ->) : Nil
          section class: "azd-card" do
            header class: "azd-card-head" do
              icon icon_name
              h3 title
              span meta, class: "azd-card-meta" if meta
              if tools
                div(class: "azd-card-tools") { tools.call.as(Nil) }
              end
            end
            div class: "azd-card-body" do
              block.call
            end
          end
        end

        # Headline metric card. `status` adds a badge captioned `badge_text`. With `opens`, a tab and the flag to narrow its
        # list to (`flag_list`; "" for all), the whole card is a button that goes there.
        private def kpi(label : String, icon_name : String, status : Status? = nil, badge_text : String = "", opens : {String, String}? = nil, &block : ->) : Nil
          article class: "azd-card azd-kpi" do
            header class: "azd-kpi-head" do
              icon icon_name
              h3 do
                if opens
                  button label, type: "button", class: "azd-kpi-open", data_action: "show", data_tab: opens[0], data_flag: opens[1]
                else
                  text label
                end
              end
              badge(status, badge_text) if status
            end
            block.call
          end
        end

        # Big number with an optional unit; a nil value renders the explicit "n/a" state.
        private def kpi_value(value : String?, unit : String = "", caption : String? = nil) : Nil
          div class: "azd-kpi-stat" do
            paragraph(class: value ? "azd-kpi-value" : "azd-kpi-value is-na") do
              text value || "n/a"
              span unit, class: "azd-unit" unless unit.empty? || value.nil?
            end
            paragraph caption, class: "azd-kpi-sub" if caption
          end
        end

        private def badge(status : Status, label : String) : Nil
          span class: "azd-badge #{status.css}" do
            span class: "azd-dot", aria_hidden: "true"
            text label
          end
        end

        private def na : Nil
          span "n/a", class: "azd-na"
        end

        # Renders the block for a present value, otherwise the "n/a" state.
        private def present(value : T?, & : T ->) : Nil forall T
          value.nil? ? na : yield(value)
        end

        # Good when there is nothing to report, otherwise `otherwise`.
        private def zero_is_good(count : Int, otherwise : Status) : Status
          count.zero? ? Status::Good : otherwise
        end

        # Colour-coded HTTP verb; anything else (cache, component, ...) gets the neutral style.
        private def verb_chip(tag : String) : Nil
          span tag, class: "azd-verb v-#{VERBS.includes?(tag) ? tag.downcase : "other"}"
        end

        # Path segments as text, with `:param` and `*glob` segments highlighted.
        private def render_path(path : String) : Nil
          path.split('/').each_with_index do |segment, i|
            text "/" if i > 0
            if segment.starts_with?(':') || segment.starts_with?('*')
              span segment, class: "azd-param"
            else
              text segment
            end
          end
        end

        # Icon-only button wired to a `data-action`; the label is its accessible name.
        private def icon_button(label : String, icon_name : String, action : String, **attrs) : Nil
          button(**{type: "button", class: "azd-icon-btn", data_action: action, aria_label: label, title: label}.merge(attrs)) do
            icon icon_name
          end
        end

        # Icon button copying `value`; without one the script copies the nearest
        # `.azd-code` block, or the search text of the enclosing `[data-filter]` row.
        private def copy_button(label : String, value : String? = nil) : Nil
          icon_button "Copy #{label}", "copy", "copy", data_copy: value
        end

        # Text that opens the trace at *url* (in the drawer, when the script runs), or plain text without one.
        private def trace_link(url : String?, label : String) : Nil
          url ? a(label, href: url, class: "azd-link", data_action: "trace") : text(label)
        end

        # A row of buttons that narrows one list to the rows with a flag: `flags` names each flag and says how many rows
        # have it. The list goes in the block, its rows carrying `data_flags` (separated by spaces) and `data_filter`.
        private def flag_list(id : String, label : String, total : Int32, flags : Hash(String, {String, Int32}), &block : ->) : Nil
          div class: "azd-flag-list", data_flag_list: id do
            div class: "azd-seg", role: "group", aria_label: label do
              flag_button "", "All", total
              flags.each { |flag, (name, count)| flag_button flag, name, count }
            end
            paragraph "Nothing in this list matches the filters.", class: "azd-muted azd-flag-none", hidden: nil
            block.call
          end
        end

        private def flag_button(flag : String, name : String, count : Int32) : Nil
          button type: "button", class: "azd-seg-btn", data_action: "flag", data_flag: flag, aria_pressed: flag.empty?.to_s do
            text name
            span count.to_s, class: "azd-count"
          end
        end

        # Monospace block with a copy button, for SQL and other copyable text.
        private def code_block(source : String, label : String) : Nil
          div class: "azd-code" do
            pre source
            copy_button label
          end
        end

        private def sparkline(values : Array(Float64), label : String) : Nil
          return if values.size < 2

          low, high = values.minmax
          span_y = high > low ? high - low : 1.0
          points = values.map_with_index do |value, i|
            "#{(i * 100.0 / (values.size - 1)).round(1)},#{(30 - (value - low) / span_y * 28).round(1)}"
          end.join(' ')
          raw %(<svg class="azd-spark" viewBox="0 0 100 32" preserveAspectRatio="none" role="img" aria-label="#{::HTML.escape(label)}">) +
              %(<polygon points="0,32 #{points} 100,32"/><polyline points="#{points}"/></svg>)
        end

        private def meter(percent : Float64, status : Status, label : String) : Nil
          div class: "azd-meter #{status.css}", role: "meter", aria_label: label, aria_valuemin: "0", aria_valuemax: "100",
            aria_valuenow: percent.round(1).to_s do
            div class: "azd-meter-fill", style: "width: #{percent.clamp(0.0, 100.0).round(1)}%"
          end
        end

        # The parts of a tab, one shown at a time: a row of buttons, then `part` for each. *tab* is the tab's id; the open
        # part is in the address (`#catalog/data`) and stays open through a refresh.
        private def part_tabs(tab : String, parts : Hash(String, {String, Int32?}), &block : String ->) : Nil
          div class: "azd-seg azd-parts", role: "group", aria_label: "Parts of this page" do
            parts.each_with_index do |(part, (name, count)), index|
              button type: "button", class: "azd-seg-btn", data_action: "part", data_tab: tab, data_part: part, aria_pressed: index == 0 ? "true" : "false" do
                text name
                span count.to_s, class: "azd-count" if count
              end
            end
          end
          parts.each_key do |part|
            div(id: "azd-#{tab}-#{part}", class: "azd-view", data_part_of: "#{tab}/#{part}") { block.call(part) }
          end
        end

        # One step of a `workflow`. `state` is the word on its badge, `notes` are the lines under its name, each with the state
        # it is in. *running* is for the step that is being done now.
        record FlowStep, name : String, about : String, status : Status, state : String, notes : Array({Status, String}) = [] of {Status, String},
          running : Bool = false do
          def phase : String
            return "failed" if status.bad?
            return "running" if running
            status.good? ? "done" : status.warn? ? "warn" : "pending"
          end
        end

        # Steps one after another, from the first down to the finish. A rocket is at the step that failed, runs or comes next
        # (`dev_dashboard/workflow.js`). *description* says which workflow it is: with the same one a refresh animates what
        # changed. While it is *moving* the page asks for news every other second.
        private def workflow(id : String, description : String, steps : Array(FlowStep), moving : Bool = steps.any?(&.running)) : Nil
          current = %w[failed running warn pending].compact_map { |phase| steps.index(&.phase.==(phase)) }.first?
          div id: "azd-flow-#{id}", class: "azd-flow", role: "group", aria_label: description, data_flow: nil, data_moving: moving.to_s do
            flow_head(steps, current)
            div class: "azd-flow-track" do
              ol class: "azd-flow-steps" do
                steps.each_with_index { |step, index| flow_step_row(step, index, current == index) }
              end
              flow_end(steps, current)
              div(class: "azd-flow-rocket", aria_hidden: "true") { icon "rocket" }
            end
          end
        end

        private def flow_head(steps : Array(FlowStep), current : Int32?) : Nil
          done = steps.count(&.phase.==("done"))
          div class: "azd-flow-head" do
            strong(current ? "#{steps[current].name}: #{steps[current].state}" : "Every step is done", class: "azd-flow-now", role: "status")
            span "#{done} of #{steps.size}", class: "azd-flow-count"
            button "Replay", type: "button", class: "azd-btn azd-flow-replay", data_action: "flow-replay"
          end
          div class: "azd-flow-meter", aria_hidden: "true" do
            steps.each { |step| tag("i", data_state: step.phase) { } }
          end
        end

        private def flow_step_row(step : FlowStep, index : Int32, current : Bool) : Nil
          li class: "azd-flow-step", data_state: step.phase, data_current: current.to_s, style: "--i: #{index}" do
            span class: "azd-flow-rail", aria_hidden: "true" do
              3.times { tag("i") { } }
            end
            span class: "azd-flow-mark", aria_hidden: "true" do
              span (index + 1).to_s
              icon "check", "is-done"
              icon "close", "is-failed"
              icon "alert", "is-warn"
            end
            div class: "azd-flow-body" do
              strong step.name, class: "azd-mono"
              badge step.status, step.state
              paragraph step.about unless step.about.empty?
              flow_notes(step.notes) unless step.notes.empty?
            end
          end
        end

        private def flow_notes(notes : Array({Status, String})) : Nil
          div class: "azd-flow-notes" do
            notes.each { |status, note| span note, class: "azd-flow-note", data_status: status.to_s.downcase }
          end
        end

        private def flow_end(steps : Array(FlowStep), current : Int32?) : Nil
          div class: "azd-flow-end", data_state: current ? "pending" : "done", data_current: current.nil?.to_s, style: "--i: #{steps.size}" do
            span(class: "azd-flow-mark", aria_hidden: "true") { icon "flag" }
            div(class: "azd-flow-body") { strong(current ? "Finish" : "Finished") }
          end
        end

        # A labelled field of a dialog's form, with a hint under its name.
        private def form_field(name : String, hint : String, &block : ->) : Nil
          label class: "azd-field" do
            span name, class: "azd-field-name"
            small hint, class: "azd-muted"
            block.call
          end
        end

        # What a dialog's form ends with: why it was refused, Cancel, and the button that sends it.
        private def render_dialog_actions(submit : String) : Nil
          paragraph "", class: "azd-sql-error", data_problem: nil, role: "alert", hidden: nil
          div class: "azd-dialog-actions" do
            button "Cancel", type: "button", class: "azd-btn", data_action: "dialog-close"
            button submit, type: "submit", class: "azd-btn azd-btn-primary"
          end
        end

        private def empty_state(title : String, hint : String, icon_name : String = "check") : Nil
          div class: "azd-empty" do
            icon icon_name
            paragraph title, class: "azd-empty-title"
            paragraph hint
          end
        end

        # Label/value rows; use `fact` inside the block.
        private def facts(&block : ->) : Nil
          dl class: "azd-facts" do
            block.call
          end
        end

        private def fact(label : String, &block : ->) : Nil
          div class: "azd-fact" do
            dt label
            dd do
              block.call
            end
          end
        end

        private def fact(label : String, value : String) : Nil
          fact(label) { text value }
        end

        # Table inside a keyboard-scrollable region, so wide tables work on narrow screens. The columns named in `numbers`
        # are aligned right, as their cells are with the class `azd-num`.
        private def data_table(description : String, columns : Array(String), numbers : Array(String) = [] of String, &block : ->) : Nil
          div class: "azd-scroll", role: "group", aria_label: description, tabindex: "0" do
            table class: "azd-table" do
              caption description, class: "azd-sr"
              thead do
                tr { columns.each { |column| th column, scope: "col", class: numbers.includes?(column) ? "azd-num" : nil } }
              end
              tbody do
                block.call
              end
            end
          end
        end
      end
    end
  end
end
