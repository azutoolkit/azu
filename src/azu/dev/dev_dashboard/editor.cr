module Azu
  module Components
    module Dashboard
      # The code editor of the SQL editor and the CQL Runner, run by `editor.js` with the colours and the suggestions of
      # its language. Without the script it is a plain text field.
      module Editor
        private def render_editor(id : String, title : String, shortcuts : String, value : String = "", placeholder : String = "") : Nil
          label title, for: id, class: "azd-sr"
          div class: "azd-editor azd-mono" do
            div class: "azd-editor-lines", aria_hidden: "true"
            div class: "azd-editor-body" do
              pre class: "azd-editor-paint", aria_hidden: "true"
              textarea id: id, rows: "4", wrap: "off", spellcheck: "false", autocomplete: "off", autocapitalize: "off",
                placeholder: placeholder, aria_autocomplete: "list", aria_controls: "#{id}-suggest", aria_describedby: "#{id}-check", aria_keyshortcuts: shortcuts do
                text value
              end
              tag "ul", id: "#{id}-suggest", class: "azd-suggest", role: "listbox", aria_label: "Suggestions", hidden: nil
            end
          end
          div id: "#{id}-check", class: "azd-sql-check", role: "status"
        end

        # A list the scripts fill from localStorage; choosing an entry puts it back in the editor.
        private def render_history(id : String, title : String) : Nil
          label title, for: id, class: "azd-sr"
          tag "select", id: id, class: "azd-input azd-history" do
            option title, value: ""
          end
        end
      end
    end
  end
end
