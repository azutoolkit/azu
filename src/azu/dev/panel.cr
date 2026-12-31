require "../component"
require "../ui/widgets"

module Azu
  module Dev
    # A dashboard tab of a library or the app. `content` writes it with the Markup DSL and the dashboard's widgets
    # (`card`, `data_table`, `badge`, `facts`, `workflow`, `part_tabs(panel_id, ...)`, `empty_state`, ...), so every value is escaped and it looks like the
    # built-in tabs. It is rendered again on every live refresh, by a new object, so it reads its data in `content`.
    #
    # ```
    # class QueuePanel < Azu::Dev::Panel
    #   def content : Nil
    #     card "Queue", "clock" do
    #       paragraph "#{Queue.size} waiting"
    #       action_button "Empty it", "empty", confirm: "Drop every waiting job?"
    #     end
    #   end
    #
    #   def perform(action : String, value : String) : String
    #     return super unless action == "empty"
    #     Queue.clear
    #     "Emptied"
    #   end
    # end
    #
    # Azu::Dev.panel("queue", "Queue", "What waits, and who waits for it") { QueuePanel.new }
    # ```
    abstract class Panel
      include Component
      include Components::Dashboard::Widgets

      alias Status = Components::Dashboard::Status

      # An action that was not done. Its message is shown to the person.
      class Refused < Exception
      end

      abstract def content : Nil

      # A small number next to the tab's label; nothing for 0.
      def count : Int32
        0
      end

      # Does what one of the panel's `action_button`s asked for and answers the sentence to show. Only a browser on this
      # machine, on the dashboard's own page, gets here (`LocalRequest.refusal`). Return soon: start long work in a fiber
      # or a process, and show how it goes in `content`.
      def perform(action : String, value : String) : String
        raise Refused.new("This panel has no action #{action.inspect}")
      end

      # Replaced when the panel is registered: which panel a button belongs to.
      # :nodoc:
      property panel_id : String = ""

      # A button that calls `perform` with `action` and `value`, after the person confirmed `confirm`.
      # `primary` is for the one that is most likely wanted.
      private def action_button(label : String, action : String, value : String = "", confirm : String? = nil, primary : Bool = false) : Nil
        attributes = {type: "button", class: primary ? "azd-btn azd-btn-primary" : "azd-btn", data_action: "panel-run", data_panel: panel_id, data_run: action, data_value: value}
        if confirm
          button label, **attributes, data_confirm: confirm
        else
          button label, **attributes
        end
      end

      # A text field with a button: `perform` gets `action` and what was typed. It keeps what is in it through a refresh.
      # `pattern` is what the browser takes; check it in `perform` too.
      private def action_field(name : String, label : String, action : String, placeholder : String = "", pattern : String = ".+") : Nil
        tag "form", id: "azd-field-#{panel_id}-#{action}", class: "azd-action-field", data_form: "panel", data_panel: panel_id, data_run: action, data_keep: nil do
          label class: "azd-field" do
            span name, class: "azd-field-name"
            input name: "value", class: "azd-input azd-mono", required: "", pattern: pattern, placeholder: placeholder, autocomplete: "off", spellcheck: "false"
          end
          button label, type: "submit", class: "azd-btn azd-btn-primary"
        end
      end
    end

    # The panels added with `Azu::Dev.panel`.
    class Panels
      record Definition, id : String, label : String, summary : String, icon : String, group : String, remote : Bool, block : Proc(Panel) do
        def build : Panel
          panel = block.call
          panel.panel_id = id
          panel
        end
      end

      ID = /\A[a-z][a-z0-9-]*\z/

      class_property instance : Panels = Panels.new

      def initialize
        @definitions = {} of String => Definition
        @mutex = Mutex.new
      end

      def define(definition : Definition) : Nil
        raise ArgumentError.new("A panel's id has lower-case letters, digits and dashes: #{definition.id.inspect}") unless definition.id.matches?(ID)
        @mutex.synchronize do
          raise ArgumentError.new("The panel #{definition.id.inspect} is already defined") if @definitions.has_key?(definition.id)
          @definitions[definition.id] = definition
        end
      end

      def definitions : Array(Definition)
        @mutex.synchronize { @definitions.values }
      end

      def [](id : String) : Definition
        @mutex.synchronize { @definitions[id]? } || raise Panel::Refused.new("There is no panel #{id.inspect}")
      end
    end

    # Adds a tab to the dashboard; the block makes its `Panel`, once per page. `group` is the sidebar section it goes
    # under and `icon` one of `ui/icons.svg`. With `remote`, the tab is also shown to whoever was let in to a deployment
    # through `azu/dev/remote`, without its buttons working: say so only when `content` shows no secret and nobody's data. Raises `ArgumentError` for an id already taken.
    def self.panel(id : String, label : String, summary : String = "", *, icon : String = "panel", group : String = "Tools", remote : Bool = false,
                   &block : -> Panel) : Nil
      if Components::DevDashboardComponent::TABS.any? { |tab| tab.id == id }
        raise ArgumentError.new("The dashboard has a tab #{id.inspect} of its own")
      end
      Panels.instance.define(Panels::Definition.new(id, label, summary, icon, group, remote, block))
    end
  end
end
